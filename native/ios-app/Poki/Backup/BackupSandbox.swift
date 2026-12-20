import Foundation

/// One folder the sandbox feature has explicitly opened to backups. `name` is a single safe path
/// component, and backup entries are stored as "<name>/<relative path>". A backup never walks the
/// app container; only these folders are listed or written.
struct BackupSandboxRoot: Equatable, Sendable {
    let name: String
    let url: URL

    init?(name: String, url: URL) {
        guard BackupSandbox.isSafeComponent(name) else { return nil }
        self.name = name
        self.url = url
    }
}

struct BackupSandboxRestoreResult: Equatable, Sendable {
    var written: Int = 0
    var skipped: Int = 0
    var warnings: [String] = []
}

/// Lists files from allowlisted sandbox folders and writes included ones back on restore.
enum BackupSandbox {
    static let maxFiles = 500
    /// A file larger than this is listed (name, size, SHA-256) but its contents are not included.
    static let maxListedFileBytes = 64 * 1024 * 1024
    /// Per-file and total budgets for contents carried inside the backup.
    static let maxContentFileBytes = 1024 * 1024
    static let maxContentTotalBytes = 8 * 1024 * 1024

    /// File or folder names that are never listed or copied, wherever they sit inside a sandbox folder:
    /// credentials, keys, pairing/signing material, diagnostics and logs.
    static let sensitiveFragments = [
        "key", "secret", "token", "password", "passwd", "credential", "cookie", "auth",
        "pairing", "identity", "signing", "probe", "diagnostic", "backup",
    ]
    static let excludedDirectoryNames: Set<String> = ["logs", "log", "backups", "snapshots", "tmp", "temp", "diagnostics"]
    static let excludedExtensions: Set<String> = ["log", "ips", "crash"]

    static func isSafeComponent(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        return !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }

    /// A relative path made of safe components only: no absolute paths, no `.` or `..`, no backslashes.
    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { isSafeComponent(String($0)) }
    }

    static func shouldExclude(relativePath: String, isDirectory: Bool) -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return true }
        for component in components {
            if component.hasPrefix(".") { return true }
            let lower = component.lowercased()
            if sensitiveFragments.contains(where: { lower.contains($0) }) { return true }
        }
        if isDirectory {
            return excludedDirectoryNames.contains(components.last?.lowercased() ?? "")
        }
        if let last = components.last, let ext = last.split(separator: ".").last.map({ String($0).lowercased() }), last.contains(".") {
            if excludedExtensions.contains(ext) { return true }
        }
        return false
    }

    /// Lists regular files under one allowlisted root, sorted by path. Hidden entries, symlinks,
    /// sensitive names, logs and files over the listing cap are left out. A file is never read past
    /// the listing cap, and one whose contents are not carried is hashed in chunks. Contents are
    /// included only when asked for and while inside the per-file and total budgets.
    static func scan(root: BackupSandboxRoot, includeContents: Bool, fileManager: FileManager = .default) -> [BackupSandboxEntry] {
        let rootURL = root.url.standardizedFileURL
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else {
            return []
        }
        let basePath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        var entries: [BackupSandboxEntry] = []
        var includedBytes = 0
        for case let url as URL in enumerator {
            guard entries.count < maxFiles else { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(basePath) else { continue }
            let relative = String(path.dropFirst(basePath.count))
            let isDirectory = values.isDirectory == true
            if isDirectory {
                if shouldExclude(relativePath: relative, isDirectory: true) { enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true, isSafeRelativePath(relative) else { continue }
            if shouldExclude(relativePath: relative, isDirectory: false) { continue }
            // The size is known before any read: a sandbox file can be gigabytes, and reading it
            // first only to discard it is how the backup screen ran the app out of memory.
            guard let size = values.fileSize, size <= maxListedFileBytes else { continue }
            let wantsContent = includeContents && size <= maxContentFileBytes && includedBytes + size <= maxContentTotalBytes
            let data = wantsContent ? try? Data(contentsOf: url, options: .mappedIfSafe) : nil
            if wantsContent, data == nil { continue }
            var entry = BackupSandboxEntry(
                path: root.name + "/" + relative,
                size: size,
                modifiedAt: PokimuseBackupCodec.iso8601(values.contentModificationDate ?? Date(timeIntervalSince1970: 0)),
                sha256: "",
                contentBase64: nil
            )
            if let data, data.count <= maxContentFileBytes, includedBytes + data.count <= maxContentTotalBytes {
                entry.size = data.count
                entry.sha256 = BackupSHA256.hex(data)
                entry.contentBase64 = data.base64EncodedString()
                includedBytes += data.count
            } else {
                // Not carried inside the backup: hash it from a read loop instead of loading it.
                guard let sha = try? hash(fileAt: url) else { continue }
                entry.sha256 = sha
            }
            entries.append(entry)
        }
        return entries.sorted { $0.path < $1.path }
    }

    /// SHA-256 of a file read in chunks, so hashing never depends on the file fitting in memory.
    static func hash(fileAt url: URL, chunkSize: Int = 256 * 1024) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = BackupSHA256.Hasher()
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(chunk)
        }
        return hasher.finalizeHex()
    }

    /// True when any existing component between the root and the target is a symbolic link, which
    /// could redirect a write outside the allowlisted folder.
    static func hasSymlinkComponent(relativePath: String, under root: URL, fileManager: FileManager = .default) -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        guard components.count > 1 else { return false }
        var current = root.standardizedFileURL
        for component in components.dropLast() {
            current.appendPathComponent(component)
            guard fileManager.fileExists(atPath: current.path) else { return false }
            let values = try? URL(fileURLWithPath: current.path).resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true { return true }
        }
        return false
    }

    /// Writes files whose contents are in the backup. Manifest-only entries are left alone. Files
    /// outside the allowlisted roots, with unsafe paths or through symlinks are skipped with a warning.
    /// Merge writes only files that do not exist yet; replace overwrites included files and keeps
    /// files the backup does not mention.
    static func restore(entries: [BackupSandboxEntry], roots: [BackupSandboxRoot], mode: BackupRestoreMode, fileManager: FileManager = .default) -> BackupSandboxRestoreResult {
        var result = BackupSandboxRestoreResult()
        var rootByName: [String: URL] = [:]
        for root in roots { rootByName[root.name] = root.url.standardizedFileURL }
        var handled: Set<String> = []
        for entry in entries {
            guard isSafeRelativePath(entry.path), let slash = entry.path.firstIndex(of: "/") else {
                result.warnings.append("Skipped sandbox entry with an unsafe path: \(entry.path)")
                continue
            }
            let name = String(entry.path[..<slash])
            let relative = String(entry.path[entry.path.index(after: slash)...])
            guard let rootURL = rootByName[name], isSafeRelativePath(relative) else {
                result.warnings.append("Skipped sandbox entry outside the allowed folders: \(entry.path)")
                continue
            }
            guard !hasSymlinkComponent(relativePath: relative, under: rootURL, fileManager: fileManager) else {
                result.warnings.append("Skipped sandbox entry through a symbolic link: \(entry.path)")
                continue
            }
            guard let base64 = entry.contentBase64 else { continue }
            guard let data = Data(base64Encoded: base64), data.count <= maxContentFileBytes else {
                result.warnings.append("Skipped sandbox file with missing or oversized content: \(entry.path)")
                continue
            }
            guard handled.insert(entry.path).inserted else {
                result.warnings.append("Skipped a duplicate sandbox entry: \(entry.path)")
                continue
            }
            let target = rootURL.appendingPathComponent(relative).standardizedFileURL
            let basePath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
            guard target.path.hasPrefix(basePath) else {
                result.warnings.append("Skipped sandbox entry outside the allowed folders: \(entry.path)")
                continue
            }
            if let existing = try? target.resourceValues(forKeys: [.isSymbolicLinkKey]), existing.isSymbolicLink == true {
                result.warnings.append("Skipped sandbox entry that would write through a symbolic link: \(entry.path)")
                continue
            }
            if mode == .merge, fileManager.fileExists(atPath: target.path) {
                result.skipped += 1
                continue
            }
            do {
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
                result.written += 1
            } catch {
                result.warnings.append("Could not write sandbox file \(entry.path): \(error.localizedDescription)")
            }
        }
        return result
    }
}
