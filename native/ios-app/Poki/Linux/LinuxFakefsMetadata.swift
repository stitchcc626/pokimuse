//
//  LinuxFakefsMetadata.swift
//  Poki
//
//  Host-side transactional helpers for the iSH fakefs SQLite metadata
//  (rootfs/meta.db). The bundled rootfs defines:
//
//    CREATE TABLE stats (inode integer primary key, stat blob);
//    CREATE TABLE paths (path blob primary key, inode integer references stats(inode));
//
//  `path` is the guest path as raw UTF-8 bytes (the root "/" is stored as a
//  zero-length blob). `stat` is a 16-byte little-endian struct ish_stat:
//  mode, uid, gid, rdev. Directories use mode 0o040755.
//
//  Every mutating operation runs inside BEGIN IMMEDIATE ... COMMIT and rolls
//  back on failure. These helpers are meant to run before the iSH kernel opens
//  meta.db (startup self-check and pre-boot directory preparation).
//

import Foundation
import SQLite3

/// Counts reported by the startup fakefs self-check. All fields are zero when
/// meta.db is already healthy, which makes the repair idempotent.
struct LinuxFakefsRepairSummary: Equatable {
    var orphanStatsRemoved = 0
    var orphanPathsRemoved = 0
    var statsCreated = 0
    var statsRepaired = 0
    var pathsRegistered = 0
    var directoriesEnsured = 0
    var workspaceQuarantined = false
    var workspaceQuarantineRemoved = false

    var totalRepairs: Int {
        orphanStatsRemoved + orphanPathsRemoved + statsCreated
            + statsRepaired + pathsRegistered + directoriesEnsured
            + (workspaceQuarantined ? 1 : 0) + (workspaceQuarantineRemoved ? 1 : 0)
    }

    mutating func merge(_ other: LinuxFakefsRepairSummary) {
        orphanStatsRemoved += other.orphanStatsRemoved
        orphanPathsRemoved += other.orphanPathsRemoved
        statsCreated += other.statsCreated
        statsRepaired += other.statsRepaired
        pathsRegistered += other.pathsRegistered
        directoriesEnsured += other.directoriesEnsured
        workspaceQuarantined = workspaceQuarantined || other.workspaceQuarantined
        workspaceQuarantineRemoved = workspaceQuarantineRemoved || other.workspaceQuarantineRemoved
    }
}

enum LinuxFakefsError: Error, LocalizedError, Equatable {
    case invalidPath
    case databaseUnavailable
    case sourceNotFound
    case destinationExists
    case ioFailure
    case sqlite(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath:
            return "invalid fakefs path"
        case .databaseUnavailable:
            return "fakefs meta.db is missing, unreadable or corrupt"
        case .sourceNotFound:
            return "fakefs rename source path does not exist"
        case .destinationExists:
            return "fakefs rename destination already exists"
        case .ioFailure:
            return "could not create the host data directory"
        case .sqlite(let message):
            return "fakefs meta.db error: \(message)"
        }
    }
}

struct LinuxFakefsMetadata {
    /// Rootfs directory that contains `data/` and `meta.db`.
    let rootfsPath: URL

    init(rootfsPath: URL) {
        self.rootfsPath = rootfsPath
    }

    var metaDBPath: URL {
        rootfsPath.appendingPathComponent("meta.db")
    }

    private static let directoryMode: UInt32 = 0o040755
    private static let fileTypeMask: UInt32 = 0o170000
    private static let directoryType: UInt32 = 0o040000
    private static let statSize = 16

    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    // MARK: - Public transactional API

    /// Ensures `linuxPath` and every ancestor (`/`, `/var`, `/var/poki`, ...)
    /// have a directory stat and a paths row in one transaction, and creates
    /// the matching host directory under `rootfs/data` without touching
    /// existing content.
    @discardableResult
    func ensureDirectory(linuxPath: String) throws -> LinuxFakefsRepairSummary {
        guard let canonical = Self.canonicalPath(linuxPath) else {
            throw LinuxFakefsError.invalidPath
        }
        guard let db = openDatabase() else {
            throw LinuxFakefsError.databaseUnavailable
        }
        defer { sqlite3_close(db) }

        do {
            return try inTransaction(db) {
                var summary = LinuxFakefsRepairSummary()
                try ensureDirectoryChain(db, canonical: canonical, summary: &summary)
                return summary
            }
        } catch {
            NSLog("[PokiLinux] fakefs ensureDirectory failed: %@", String(describing: error))
            throw error
        }
    }

    /// Renames `source` and its whole subtree by rewriting the existing paths
    /// rows to the new prefix. Inodes and stats rows are preserved, and no new
    /// metadata rows or empty directories are created. Fails without modifying
    /// anything when the source is missing or the destination conflicts.
    @discardableResult
    func renamePath(from source: String, to destination: String) throws -> Int {
        guard let from = Self.canonicalPath(source),
              let to = Self.canonicalPath(destination),
              from != "/", to != "/" else {
            throw LinuxFakefsError.invalidPath
        }
        guard let db = openDatabase() else {
            throw LinuxFakefsError.databaseUnavailable
        }
        defer { sqlite3_close(db) }

        if from == to { return 0 }
        if to.hasPrefix(from + "/") {
            // Moving a directory into its own subtree.
            throw LinuxFakefsError.invalidPath
        }
        if from.hasPrefix(to + "/") {
            // The destination is an ancestor of the source (and normally exists).
            throw LinuxFakefsError.destinationExists
        }

        do {
            return try inTransaction(db) {
                let fromBlob = Self.pathBlob(from)
                let toBlob = Self.pathBlob(to)
                let fromPrefix = Data((from + "/").utf8)
                let toPrefix = Data((to + "/").utf8)

                guard try lookupInode(db, pathBlob: fromBlob) != nil else {
                    throw LinuxFakefsError.sourceNotFound
                }
                let targetRows = try collectSubtreeRows(db, pathBlob: toBlob, prefixBlob: toPrefix)
                guard targetRows.isEmpty else {
                    throw LinuxFakefsError.destinationExists
                }

                let sourceRows = try collectSubtreeRows(db, pathBlob: fromBlob, prefixBlob: fromPrefix)
                var updates: [(old: Data, new: Data)] = []
                updates.reserveCapacity(sourceRows.count)
                for row in sourceRows {
                    let oldPath = row.path
                    let newPath: Data
                    if oldPath == fromBlob {
                        newPath = toBlob
                    } else if oldPath.starts(with: fromPrefix) {
                        var renamed = toPrefix
                        renamed.append(contentsOf: oldPath.dropFirst(fromPrefix.count))
                        newPath = renamed
                    } else {
                        continue
                    }
                    updates.append((old: oldPath, new: newPath))
                }

                let update = try prepare(db, "UPDATE paths SET path = ?1 WHERE path = ?2")
                defer { sqlite3_finalize(update) }
                var changed = 0
                for pair in updates {
                    sqlite3_reset(update)
                    sqlite3_clear_bindings(update)
                    bindBlob(update, 1, pair.new)
                    bindBlob(update, 2, pair.old)
                    try stepDone(update, db: db)
                    guard sqlite3_changes(db) == 1 else {
                        throw LinuxFakefsError.sqlite("rename update conflict")
                    }
                    changed += 1
                }
                return changed
            }
        } catch {
            NSLog("[PokiLinux] fakefs rename failed: %@", String(describing: error))
            throw error
        }
    }

    /// Deletes the paths rows for `linuxPath` and its descendants, then drops
    /// each removed inode's stats row only when no paths row references it
    /// anymore (hard-linked inodes stay alive). Returns the number of paths
    /// rows removed.
    @discardableResult
    func removePath(_ linuxPath: String) throws -> Int {
        guard let canonical = Self.canonicalPath(linuxPath), canonical != "/" else {
            throw LinuxFakefsError.invalidPath
        }
        guard let db = openDatabase() else {
            throw LinuxFakefsError.databaseUnavailable
        }
        defer { sqlite3_close(db) }

        do {
            return try inTransaction(db) {
                let blob = Self.pathBlob(canonical)
                let prefix = Data((canonical + "/").utf8)
                let rows = try collectSubtreeRows(db, pathBlob: blob, prefixBlob: prefix)
                guard !rows.isEmpty else { return 0 }

                let removedPaths: Int = try {
                    let deletePaths = try prepare(
                        db, "DELETE FROM paths WHERE path = ?1 OR substr(path, 1, ?2) = ?3")
                    defer { sqlite3_finalize(deletePaths) }
                    bindBlob(deletePaths, 1, blob)
                    sqlite3_bind_int(deletePaths, 2, Int32(prefix.count))
                    bindBlob(deletePaths, 3, prefix)
                    try stepDone(deletePaths, db: db)
                    return Int(sqlite3_changes(db))
                }()

                let inodes = Set(rows.map { $0.inode })
                let deleteStats = try prepare(
                    db,
                    "DELETE FROM stats WHERE inode = ?1 AND NOT EXISTS (SELECT 1 FROM paths WHERE inode = ?1)")
                defer { sqlite3_finalize(deleteStats) }
                for inode in inodes {
                    sqlite3_reset(deleteStats)
                    sqlite3_clear_bindings(deleteStats)
                    sqlite3_bind_int64(deleteStats, 1, inode)
                    try stepDone(deleteStats, db: db)
                }
                return removedPaths
            }
        } catch {
            NSLog("[PokiLinux] fakefs remove failed: %@", String(describing: error))
            throw error
        }
    }

    /// Guest bucket placeholders that are always bootstrapped under
    /// /var/poki (mirrors the per-session route buckets).
    private static let baseBucketNames = ["workspace", "attachments", "offloads", "browser"]

    /// Startup self-check and repair, run before the iSH kernel opens meta.db.
    ///
    /// Order of operations:
    ///   1. If the workspace path exists but its stat is missing, not a
    ///      directory or malformed, move the original path record (same inode,
    ///      same stats row, no copy, no new directory) to
    ///      `<workspace>.broken-<timestamp>` with the public `renamePath`.
    ///   2. In one transaction remove orphan stats and paths rows whose stat is
    ///      missing.
    ///   3. Bootstrap /var, /var/poki, the workspace, the base buckets and
    ///      existing /var/poki/<bucket> directory placeholders by calling the
    ///      public transactional `ensureDirectory` for each path.
    ///   4. Register missing parent directories for any other existing path.
    ///   5. If the quarantined record still exists and its host data directory
    ///      is missing or empty, clear its metadata with the public
    ///      `removePath`; a quarantine with content is kept intact.
    ///
    /// Idempotent; logs counts only. `onOperation` is an optional diagnostic
    /// trace used by tests to observe the production API calls. Returns nil
    /// after logging when meta.db is missing, unreadable or corrupt.
    static func repairWorkspace(
        rootfsPath: URL,
        workspacePath: String = "/var/poki/workspace",
        now: Date = Date(),
        onOperation: ((String) -> Void)? = nil
    ) -> LinuxFakefsRepairSummary? {
        let metadata = LinuxFakefsMetadata(rootfsPath: rootfsPath)
        guard let workspace = canonicalPath(workspacePath), workspace != "/" else {
            NSLog("[PokiLinux] fakefs self-check skipped: invalid workspace path")
            return nil
        }

        // Step 1: inspect and, when needed, quarantine the broken workspace
        // record before cleanup touches any paths rows.
        var quarantinePath: String?
        do {
            guard let inspectDB = metadata.openDatabase() else { return nil }
            defer { sqlite3_close(inspectDB) }
            if try metadata.workspaceNeedsQuarantine(inspectDB, workspace: workspace) {
                quarantinePath = try metadata.uniqueQuarantinePath(
                    inspectDB, workspace: workspace, now: now)
            }
        } catch {
            NSLog("[PokiLinux] fakefs self-check failed: %@", String(describing: error))
            return nil
        }

        var summary = LinuxFakefsRepairSummary()
        if let quarantine = quarantinePath {
            do {
                try metadata.renamePath(from: workspace, to: quarantine)
                summary.workspaceQuarantined = true
                onOperation?("renamePath(\(workspace) -> \(quarantine))")
            } catch {
                NSLog("[PokiLinux] fakefs self-check quarantine failed: %@", String(describing: error))
                return nil
            }
        }

        // Step 2: drop orphan stats and dangling paths in one transaction.
        do {
            guard let db = metadata.openDatabase() else { return nil }
            defer { sqlite3_close(db) }
            let cleanup = try metadata.inTransaction(db) { () -> LinuxFakefsRepairSummary in
                var step = LinuxFakefsRepairSummary()
                step.orphanStatsRemoved = try metadata.execute(
                    db,
                    "DELETE FROM stats WHERE NOT EXISTS (SELECT 1 FROM paths WHERE paths.inode = stats.inode)")
                step.orphanPathsRemoved = try metadata.execute(
                    db,
                    "DELETE FROM paths WHERE NOT EXISTS (SELECT 1 FROM stats WHERE stats.inode = paths.inode)")
                return step
            }
            summary.merge(cleanup)
        } catch {
            NSLog("[PokiLinux] fakefs self-check failed: %@", String(describing: error))
            return nil
        }

        // Step 3: canonical directories, base buckets and existing bucket
        // placeholders all go through the public ensureDirectory transaction.
        var directoriesToEnsure: [String] = []
        func addDirectory(_ path: String) {
            if !directoriesToEnsure.contains(path) {
                directoriesToEnsure.append(path)
            }
        }
        addDirectory("/var")
        addDirectory("/var/poki")
        addDirectory(workspace)
        for bucket in Self.baseBucketNames {
            addDirectory("/var/poki/" + bucket)
        }
        do {
            guard let db = metadata.openDatabase() else { return nil }
            defer { sqlite3_close(db) }
            let excluded = Set([workspace, quarantinePath].compactMap { $0 })
            for child in try metadata.existingDirectChildren(db, of: "/var/poki")
            where !excluded.contains(child) {
                let blob = Self.pathBlob(child)
                if let inode = try metadata.lookupInode(db, pathBlob: blob),
                   let stat = try metadata.lookupStat(db, inode: inode),
                   stat.count == Self.statSize,
                   Self.isDirectoryStat(stat) {
                    addDirectory(child)
                }
            }
        } catch {
            NSLog("[PokiLinux] fakefs self-check failed: %@", String(describing: error))
            return nil
        }
        for directory in directoriesToEnsure {
            do {
                let step = try metadata.ensureDirectory(linuxPath: directory)
                summary.merge(step)
                onOperation?("ensureDirectory(\(directory))")
            } catch {
                NSLog("[PokiLinux] fakefs self-check failed: %@", String(describing: error))
                return nil
            }
        }

        // Step 4: register missing parent directories for every other path.
        do {
            guard let db = metadata.openDatabase() else { return nil }
            defer { sqlite3_close(db) }
            let parents = try metadata.inTransaction(db) { () -> LinuxFakefsRepairSummary in
                var step = LinuxFakefsRepairSummary()
                let existing = try metadata.allExistingPaths(db)
                for rawPath in existing {
                    guard let canonical = Self.canonicalPath(rawPath), canonical != "/" else { continue }
                    for ancestor in Self.chain(from: canonical).dropLast() {
                        let blob = Self.pathBlob(ancestor)
                        if try metadata.lookupInode(db, pathBlob: blob) == nil {
                            try metadata.ensureDirectoryNode(db, canonical: ancestor, summary: &step)
                        }
                    }
                }
                return step
            }
            summary.merge(parents)
        } catch {
            NSLog("[PokiLinux] fakefs self-check failed: %@", String(describing: error))
            return nil
        }

        // Step 5: clean up an empty quarantine; keep one that has host content.
        if let quarantine = quarantinePath {
            do {
                if try metadata.pathExists(quarantine), metadata.quarantineDataIsEmpty(quarantine) {
                    _ = try metadata.removePath(quarantine)
                    summary.workspaceQuarantineRemoved = true
                    onOperation?("removePath(\(quarantine))")
                }
            } catch {
                NSLog("[PokiLinux] fakefs self-check failed: %@", String(describing: error))
                return nil
            }
        }

        NSLog("[PokiLinux] fakefs self-check repaired=%ld orphanStats=%ld orphanPaths=%ld statsCreated=%ld statsRepaired=%ld pathsRegistered=%ld dirsEnsured=%ld workspaceQuarantined=%ld quarantineRemoved=%ld",
              summary.totalRepairs,
              summary.orphanStatsRemoved,
              summary.orphanPathsRemoved,
              summary.statsCreated,
              summary.statsRepaired,
              summary.pathsRegistered,
              summary.directoriesEnsured,
              summary.workspaceQuarantined ? 1 : 0,
              summary.workspaceQuarantineRemoved ? 1 : 0)
        return summary
    }

    /// True when the workspace path record exists but cannot represent a valid
    /// directory (dangling paths row, malformed stat blob or non-directory).
    private func workspaceNeedsQuarantine(_ db: OpaquePointer, workspace: String) throws -> Bool {
        let blob = Self.pathBlob(workspace)
        guard let inode = try lookupInode(db, pathBlob: blob) else { return false }
        guard let stat = try lookupStat(db, inode: inode) else { return true }
        return stat.count != Self.statSize || !Self.isDirectoryStat(stat)
    }

    /// `<workspace>.broken-<unix millis>`, with a numeric suffix only when an
    /// older quarantine from the same millisecond still exists.
    private func uniqueQuarantinePath(_ db: OpaquePointer, workspace: String, now: Date) throws -> String {
        let millis = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        let base = "\(workspace).broken-\(millis)"
        var candidate = base
        var suffix = 2
        while try lookupInode(db, pathBlob: Self.pathBlob(candidate)) != nil {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }

    private func pathExists(_ canonical: String) throws -> Bool {
        guard let db = openDatabase() else { throw LinuxFakefsError.databaseUnavailable }
        defer { sqlite3_close(db) }
        return try lookupInode(db, pathBlob: Self.pathBlob(canonical)) != nil
    }

    /// A quarantine host directory is considered empty when the corresponding
    /// data directory does not exist or has no entries. A file or non-empty
    /// directory means content exists and its metadata must be kept.
    private func quarantineDataIsEmpty(_ canonical: String) -> Bool {
        let url = hostDataURL(for: canonical)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return true
        }
        guard isDirectory.boolValue else { return false }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return entries.isEmpty
    }

    // MARK: - Path helpers

    /// Normalizes an absolute guest path. Returns nil for relative paths,
    /// NUL bytes and `..` traversal. The root is "/".
    static func canonicalPath(_ raw: String) -> String? {
        guard raw.hasPrefix("/"), !raw.contains("\0") else { return nil }
        var components: [String] = []
        for component in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." { return nil }
            components.append(String(component))
        }
        return "/" + components.joined(separator: "/")
    }

    private static func pathBlob(_ canonical: String) -> Data {
        canonical == "/" ? Data() : Data(canonical.utf8)
    }

    /// Full chain from root to the canonical path, inclusive.
    private static func chain(from canonical: String) -> [String] {
        guard canonical != "/" else { return ["/"] }
        var result = ["/"]
        var current = ""
        for component in canonical.split(separator: "/") {
            current += "/" + component
            result.append(current)
        }
        return result
    }

    private static func isDirectoryStat(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let bytes = [UInt8](data.prefix(4))
        let mode = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        return (mode & fileTypeMask) == directoryType
    }

    /// Builds the 16-byte directory stat with mode 0o040755, preserving
    /// uid/gid/rdev from an existing stat when present.
    private static func directoryStat(preserving existing: Data?) -> Data {
        var bytes = [UInt8](repeating: 0, count: statSize)
        if let existing {
            for index in 0..<min(existing.count, statSize) {
                bytes[index] = existing[existing.startIndex + index]
            }
        }
        var mode = directoryMode.littleEndian
        withUnsafeBytes(of: &mode) { raw in
            for index in 0..<4 {
                bytes[index] = raw[index]
            }
        }
        return Data(bytes)
    }

    // MARK: - Database access

    /// Opens meta.db read-write (never creating it) and validates that the
    /// fakefs tables can be queried. Logs and returns nil when missing/corrupt.
    private func openDatabase() -> OpaquePointer? {
        let path = metaDBPath.path
        guard FileManager.default.fileExists(atPath: path) else {
            NSLog("[PokiLinux] fakefs meta.db missing; skipping metadata operation")
            return nil
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil)
        guard rc == SQLITE_OK, let db = handle else {
            NSLog("[PokiLinux] fakefs meta.db open failed (code=%d); skipping metadata operation", rc)
            if let handle { sqlite3_close(handle) }
            return nil
        }
        sqlite3_busy_timeout(db, 1000)
        guard schemaLooksValid(db) else {
            NSLog("[PokiLinux] fakefs meta.db schema invalid or corrupt; skipping metadata operation")
            sqlite3_close(db)
            return nil
        }
        return db
    }

    private func schemaLooksValid(_ db: OpaquePointer) -> Bool {
        var check: OpaquePointer?
        let tableSQL = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN ('paths', 'stats')"
        guard sqlite3_prepare_v2(db, tableSQL, -1, &check, nil) == SQLITE_OK, let check else {
            return false
        }
        let count = sqlite3_step(check) == SQLITE_ROW ? Int(sqlite3_column_int(check, 0)) : -1
        sqlite3_finalize(check)
        guard count == 2 else { return false }

        for sql in ["SELECT path, inode FROM paths LIMIT 1", "SELECT inode, stat FROM stats LIMIT 1"] {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return false
            }
            let rc = sqlite3_step(stmt)
            // A valid empty table steps to DONE; rows step to ROW.
            let ok = rc == SQLITE_ROW || rc == SQLITE_DONE
            sqlite3_finalize(stmt)
            guard ok else { return false }
        }
        return true
    }

    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    @discardableResult
    private func execute(_ db: OpaquePointer, _ sql: String) throws -> Int {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    private func stepDone(_ stmt: OpaquePointer, db: OpaquePointer) throws {
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func inTransaction<T>(_ db: OpaquePointer, _ body: () throws -> T) throws -> T {
        try execute(db, "BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute(db, "COMMIT")
            return value
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private func bindBlob(_ stmt: OpaquePointer, _ index: Int32, _ data: Data) {
        if data.isEmpty {
            // The root path is a zero-length blob, not NULL.
            sqlite3_bind_zeroblob(stmt, index, 0)
        } else {
            data.withUnsafeBytes { raw in
                _ = sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(raw.count), Self.transient)
            }
        }
    }

    private func columnBlob(_ stmt: OpaquePointer, _ column: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(stmt, column))
        guard count > 0, let pointer = sqlite3_column_blob(stmt, column) else { return Data() }
        return Data(bytes: pointer, count: count)
    }

    // MARK: - Metadata queries

    private func lookupInode(_ db: OpaquePointer, pathBlob: Data) throws -> Int64? {
        let stmt = try prepare(db, "SELECT inode FROM paths WHERE path = ?1")
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, pathBlob)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return sqlite3_column_int64(stmt, 0) }
        if rc == SQLITE_DONE { return nil }
        throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
    }

    private func lookupStat(_ db: OpaquePointer, inode: Int64) throws -> Data? {
        let stmt = try prepare(db, "SELECT stat FROM stats WHERE inode = ?1")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, inode)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return columnBlob(stmt, 0) }
        if rc == SQLITE_DONE { return nil }
        throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
    }

    /// First stats row that no paths row references and whose mode is a
    /// directory. Used to re-attach an orphan directory instead of allocating
    /// a new inode when registering a missing directory path.
    private func firstOrphanDirectoryInode(_ db: OpaquePointer) throws -> (inode: Int64, stat: Data)? {
        let stmt = try prepare(
            db,
            "SELECT s.inode, s.stat FROM stats s WHERE NOT EXISTS (SELECT 1 FROM paths p WHERE p.inode = s.inode)")
        defer { sqlite3_finalize(stmt) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let stat = columnBlob(stmt, 1)
                if stat.count == Self.statSize, Self.isDirectoryStat(stat) {
                    return (sqlite3_column_int64(stmt, 0), stat)
                }
            } else if rc == SQLITE_DONE {
                return nil
            } else {
                throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    private func collectSubtreeRows(
        _ db: OpaquePointer,
        pathBlob: Data,
        prefixBlob: Data
    ) throws -> [(path: Data, inode: Int64)] {
        let stmt = try prepare(
            db, "SELECT path, inode FROM paths WHERE path = ?1 OR substr(path, 1, ?2) = ?3")
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, pathBlob)
        sqlite3_bind_int(stmt, 2, Int32(prefixBlob.count))
        bindBlob(stmt, 3, prefixBlob)
        var rows: [(path: Data, inode: Int64)] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                rows.append((path: columnBlob(stmt, 0), inode: sqlite3_column_int64(stmt, 1)))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
        return rows
    }

    private func allExistingPaths(_ db: OpaquePointer) throws -> [String] {
        let stmt = try prepare(db, "SELECT path FROM paths")
        defer { sqlite3_finalize(stmt) }
        var paths: [String] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let data = columnBlob(stmt, 0)
                if let decoded = String(data: data, encoding: .utf8) {
                    paths.append(decoded)
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
        return paths
    }

    private func existingDirectChildren(_ db: OpaquePointer, of parent: String) throws -> [String] {
        let prefix = Data((parent + "/").utf8)
        let stmt = try prepare(db, "SELECT path FROM paths WHERE substr(path, 1, ?1) = ?2")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(prefix.count))
        bindBlob(stmt, 2, prefix)
        var children: [String] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let data = columnBlob(stmt, 0)
                guard data.count > prefix.count else { continue }
                let remainder = Data(data.dropFirst(prefix.count))
                if let name = String(data: remainder, encoding: .utf8), !name.isEmpty, !name.contains("/") {
                    children.append(parent + "/" + name)
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw LinuxFakefsError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
        return children
    }

    // MARK: - Directory node repair

    private func ensureDirectoryChain(
        _ db: OpaquePointer,
        canonical: String,
        summary: inout LinuxFakefsRepairSummary
    ) throws {
        for directory in Self.chain(from: canonical) {
            try ensureDirectoryNode(db, canonical: directory, summary: &summary)
        }
    }

    private func ensureDirectoryNode(
        _ db: OpaquePointer,
        canonical: String,
        summary: inout LinuxFakefsRepairSummary
    ) throws {
        let blob = Self.pathBlob(canonical)
        if let inode = try lookupInode(db, pathBlob: blob) {
            if let stat = try lookupStat(db, inode: inode) {
                if stat.count != Self.statSize || !Self.isDirectoryStat(stat) {
                    let repaired = Self.directoryStat(preserving: stat)
                    let update = try prepare(db, "UPDATE stats SET stat = ?1 WHERE inode = ?2")
                    defer { sqlite3_finalize(update) }
                    bindBlob(update, 1, repaired)
                    sqlite3_bind_int64(update, 2, inode)
                    try stepDone(update, db: db)
                    summary.statsRepaired += 1
                }
            } else {
                // The paths row points at a missing stat: fill it in under the
                // same inode so the path stays valid and the inode is stable.
                let stat = Self.directoryStat(preserving: nil)
                let insert = try prepare(db, "INSERT INTO stats (inode, stat) VALUES (?1, ?2)")
                defer { sqlite3_finalize(insert) }
                sqlite3_bind_int64(insert, 1, inode)
                bindBlob(insert, 2, stat)
                try stepDone(insert, db: db)
                summary.statsCreated += 1
            }
        } else if let orphan = try firstOrphanDirectoryInode(db) {
            let desired = Self.directoryStat(preserving: orphan.stat)
            if desired != orphan.stat {
                let update = try prepare(db, "UPDATE stats SET stat = ?1 WHERE inode = ?2")
                defer { sqlite3_finalize(update) }
                bindBlob(update, 1, desired)
                sqlite3_bind_int64(update, 2, orphan.inode)
                try stepDone(update, db: db)
                summary.statsRepaired += 1
            }
            let insert = try prepare(db, "INSERT INTO paths (path, inode) VALUES (?1, ?2)")
            defer { sqlite3_finalize(insert) }
            bindBlob(insert, 1, blob)
            sqlite3_bind_int64(insert, 2, orphan.inode)
            try stepDone(insert, db: db)
            summary.pathsRegistered += 1
        } else {
            let stat = Self.directoryStat(preserving: nil)
            let insertStat = try prepare(db, "INSERT INTO stats (stat) VALUES (?1)")
            defer { sqlite3_finalize(insertStat) }
            bindBlob(insertStat, 1, stat)
            try stepDone(insertStat, db: db)
            let inode = sqlite3_last_insert_rowid(db)
            guard inode > 0 else {
                throw LinuxFakefsError.sqlite("invalid inode allocated")
            }
            let insertPath = try prepare(db, "INSERT INTO paths (path, inode) VALUES (?1, ?2)")
            defer { sqlite3_finalize(insertPath) }
            bindBlob(insertPath, 1, blob)
            sqlite3_bind_int64(insertPath, 2, inode)
            try stepDone(insertPath, db: db)
            summary.statsCreated += 1
            summary.pathsRegistered += 1
        }

        if try ensureHostDirectory(canonical) {
            summary.directoriesEnsured += 1
        }
    }

    // MARK: - Host data directories

    private func hostDataURL(for canonical: String) -> URL {
        var url = rootfsPath.appendingPathComponent("data", isDirectory: true)
        if canonical != "/" {
            for component in canonical.split(separator: "/") {
                url.appendPathComponent(String(component), isDirectory: true)
            }
        }
        return url
    }

    /// Creates the host directory mirrored under rootfs/data. Existing
    /// directories and their contents are left untouched. Returns true when
    /// the directory did not exist before.
    private func ensureHostDirectory(_ canonical: String) throws -> Bool {
        let url = hostDataURL(for: canonical)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue { return false }
            throw LinuxFakefsError.ioFailure
        }
        do {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: nil)
            return true
        } catch {
            throw LinuxFakefsError.ioFailure
        }
    }
}
