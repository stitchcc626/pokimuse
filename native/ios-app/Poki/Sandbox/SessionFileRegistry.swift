// SessionFileRegistry.swift — pokimuse
// Persistent, per-conversation index of files produced in the Muse sandbox workspace, the app's
// visible folders (Documents and Application Support/PokiMuse/Files), and chat attachments. The
// index lives at Application Support/PokiMuse/SessionFiles/index.json: written atomically and
// loaded tolerantly (a damaged or missing file yields an empty index, never a crash).
//
// Every path is canonicalized and confined to the safe roots before it is recorded, previewed,
// shared or deleted; sensitive names (keys, backups, logs, credentials, update packages) and
// symbolic links are refused, mirroring AppFileStore's visibility rule.
import Foundation

enum SessionFileSource: String, Codable, CaseIterable, Sendable {
    case muse
    case poki
    case attachment
}

struct SessionFileEntry: Codable, Equatable, Identifiable, Sendable {
    let sessionID: String
    let path: String
    let name: String
    let source: SessionFileSource
    var size: Int64
    var modifiedAt: Date
    var addedAt: Date

    var id: String { sessionID + "|" + path }
}

/// One conversation's files, ordered newest modification first.
struct SessionFileGroup: Identifiable, Equatable, Sendable {
    let sessionID: String
    let entries: [SessionFileEntry]

    var id: String { sessionID }
    var updatedAt: Date { entries.map(\.modifiedAt).max() ?? .distantPast }
    var sources: [SessionFileSource] {
        let present = Set(entries.map(\.source))
        return SessionFileSource.allCases.filter { present.contains($0) }
    }
}

/// A conversation's time span, used to attribute files that sit in a shared folder (Documents,
/// PokiMuse Files, the rootfs workspace) to the conversation they belong to.
struct SessionFileWindow: Equatable, Sendable {
    let id: String
    let started: Date
    let updated: Date

    init(id: String, started: Date, updated: Date) {
        self.id = id
        self.started = min(started, updated)
        self.updated = max(started, updated)
    }

    func distance(to date: Date) -> TimeInterval {
        if date < started { return started.timeIntervalSince(date) }
        if date > updated { return date.timeIntervalSince(updated) }
        return 0
    }
}

enum SessionFileRegistryError: LocalizedError, Equatable {
    case unsafePath(String)
    case notFound(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .unsafePath(let path): return "\(Self.display(path)): path is outside the allowed file roots"
        case .notFound(let path): return "\(Self.display(path)): No such file or directory"
        case .io(let message): return message
        }
    }

    static func display(_ path: String) -> String {
        path.replacingOccurrences(of: "\0", with: "\\0")
    }
}

/// The in-memory index is guarded by `lock`, so one registry is safe to use from the main actor
/// and from the Muse tool threads (which snapshot and record the shared workspace).
final class SessionFileRegistry: @unchecked Sendable {
    static let shared = SessionFileRegistry()

    /// Files discovered outside any conversation's own folder and outside every time window.
    static let unassignedSessionID = "unassigned"
    static let indexFolderName = "SessionFiles"
    static let indexFileName = "index.json"
    static let indexVersion = 1
    static let defaultDiscoveryWindow: TimeInterval = 24 * 60 * 60
    static let maxEntries = 5000
    static let didChangeNotification = Notification.Name("poki.sessionFiles.didChange")

    private struct ConfinedRoot {
        let raw: URL
        let canonical: URL
    }

    private struct StoredIndex: Codable {
        var version: Int
        var entries: [SessionFileEntry]
    }

    private struct FileInfo {
        let url: URL
        let size: Int64
        let modified: Date
    }

    /// Application Support/PokiMuse/SessionFiles/index.json.
    let indexURL: URL
    /// Shared Muse workspace roots (the legacy rootfs/data/var/poki/workspace path).
    let workspaceRoots: [URL]
    /// Application Support/Poki/LinuxSessions: each <dir>/workspace belongs to one session.
    let sessionWorkspacesRoot: URL?
    /// Visible app folders shared by Poki: Documents and Application Support/PokiMuse/Files.
    let visibleRoots: [URL]

    private let fm: FileManager
    private let lock = NSLock()
    private var entries: [SessionFileEntry] = []
    private var loaded = false

    static func defaultIndexURL(fileManager: FileManager = .default) -> URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent(SandboxFileSystem.folderName, isDirectory: true)
            .appendingPathComponent(indexFolderName, isDirectory: true)
            .appendingPathComponent(indexFileName, isDirectory: false)
    }

    convenience init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Documents", isDirectory: true)
        let pokiMuse = support.appendingPathComponent(SandboxFileSystem.folderName, isDirectory: true)
        let pokiSupport = support.appendingPathComponent("Poki", isDirectory: true)
        self.init(
            indexURL: pokiMuse
                .appendingPathComponent(Self.indexFolderName, isDirectory: true)
                .appendingPathComponent(Self.indexFileName, isDirectory: false),
            workspaceRoots: [
                // The legacy LinuxRootfs/data/var/poki/workspace tree lives inside the iSH fakefs
                // host storage. Deleting files there from the host would bypass libfakefs's
                // meta.db (LinuxFakefsMetadata), so it is deliberately not an indexable/deletable
                // root; only the per-session workspaces under LinuxSessions are listed.
            ],
            sessionWorkspacesRoot: pokiSupport.appendingPathComponent("LinuxSessions", isDirectory: true),
            visibleRoots: [
                documents,
                pokiMuse.appendingPathComponent(AppFileStore.userFilesFolderName, isDirectory: true),
            ],
            fileManager: fm
        )
    }

    /// - Parameters:
    ///   - indexURL: the index file; its parent folder is created on the first save.
    ///   - workspaceRoots: shared Muse workspace roots (legacy rootfs path).
    ///   - sessionWorkspacesRoot: folder whose <session>/workspace subfolders belong to one session.
    ///   - visibleRoots: Documents and Application Support/PokiMuse/Files.
    init(indexURL: URL,
         workspaceRoots: [URL] = [],
         sessionWorkspacesRoot: URL? = nil,
         visibleRoots: [URL] = [],
         fileManager: FileManager = .default) {
        self.indexURL = indexURL.standardizedFileURL
        self.workspaceRoots = workspaceRoots.map(\.standardizedFileURL)
        self.sessionWorkspacesRoot = sessionWorkspacesRoot?.standardizedFileURL
        self.visibleRoots = visibleRoots.map(\.standardizedFileURL)
        self.fm = fileManager
    }

    // MARK: - Recording

    /// Records existing regular files under `sessionID`. Paths are absolute host paths or file
    /// URLs; anything outside the safe roots, a symlink, a directory or a sensitive name is
    /// skipped. A path already recorded for the same session is updated in place (size,
    /// modification date, name, source) while its original `addedAt` is kept.
    @discardableResult
    func record(sessionID: String, paths: [String], source: SessionFileSource, at date: Date = Date()) -> [SessionFileEntry] {
        let session = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !session.isEmpty else { return [] }
        var recorded: [SessionFileEntry] = []
        var changed = false
        var rootsBySource: [SessionFileSource: [ConfinedRoot]] = [:]
        lock.lock()
        ensureLoadedLocked()
        // id -> position, so recording a batch is O(paths + entries) instead of O(paths × entries).
        var positions: [String: Int] = [:]
        for (index, entry) in entries.enumerated() where positions[entry.id] == nil {
            positions[entry.id] = index
        }
        for path in paths {
            guard let rawURL = Self.fileURL(fromPath: path) else { continue }
            guard let info = inspect(rawURL, source: source, roots: &rootsBySource) else { continue }
            let entry = SessionFileEntry(
                sessionID: session,
                path: info.url.path,
                name: info.url.lastPathComponent,
                source: source,
                size: info.size,
                modifiedAt: info.modified,
                addedAt: date
            )
            if let index = positions[entry.id] {
                var updated = entry
                updated.addedAt = entries[index].addedAt
                if updated != entries[index] {
                    entries[index] = updated
                    changed = true
                }
                recorded.append(entries[index])
            } else {
                positions[entry.id] = entries.count
                entries.append(entry)
                recorded.append(entry)
                changed = true
            }
        }
        if entries.count > Self.maxEntries {
            trimLocked()
            changed = true
        }
        if changed { saveLocked() }
        lock.unlock()
        if changed { notifyChange() }
        return recorded
    }

    @discardableResult
    func record(sessionID: String, urls: [URL], source: SessionFileSource, at date: Date = Date()) -> [SessionFileEntry] {
        record(sessionID: sessionID, paths: urls.map(\.path), source: source, at: date)
    }

    /// Records Muse workspace files by their guest paths (for example /var/poki/workspace/a.txt),
    /// attributed to the conversation `sessionID`. The guest path is mapped through PokiFsRouter
    /// with the sandbox's shared workspace session (`muse-mode`), which is the folder the Muse
    /// tools and terminal actually write to.
    @discardableResult
    func recordMuseGuestPaths(sessionID: String,
                              guestPaths: [String],
                              workspaceSession: String = MuseSandboxTools.workspaceSession,
                              at date: Date = Date()) -> [SessionFileEntry] {
        let router = PokiFsRouter.shared
        let urls = guestPaths.compactMap { router.hostURL(forGuest: $0, session: workspaceSession) }
        return record(sessionID: sessionID, urls: urls, source: .muse, at: date)
    }

    /// Records every regular file currently in the shared Muse workspace (the folder behind
    /// /var/poki/workspace, LinuxSessions/muse-mode/workspace) under the conversation
    /// `sessionID`. Call after a Muse turn to pick up files that shell commands created.
    @discardableResult
    func recordMuseWorkspace(sessionID: String,
                             workspaceSession: String = MuseSandboxTools.workspaceSession,
                             at date: Date = Date()) -> [SessionFileEntry] {
        let root = museWorkspaceURL(forSession: workspaceSession) ?? workspaceRoots.first
        guard let root else { return [] }
        let files = regularFiles(under: root)
        return record(sessionID: sessionID, paths: files.map(\.path), source: .muse, at: date)
    }

    /// Stamp of one shared-workspace file, compared before and after a tool call so only the
    /// files that call created or changed are attributed to the conversation.
    struct WorkspaceFileStamp: Equatable, Sendable {
        let path: String
        let size: Int64
        let modified: Date
    }

    /// Snapshot of the shared Muse workspace (host folders behind /var/poki/workspace) taken
    /// before a tool call. Pure file metadata; the index is not changed.
    func museWorkspaceSnapshot(workspaceSession: String = MuseSandboxTools.workspaceSession) -> [String: WorkspaceFileStamp] {
        var roots: [URL] = []
        if let root = museWorkspaceURL(forSession: workspaceSession) { roots.append(root) }
        roots += workspaceRoots
        var stamps: [String: WorkspaceFileStamp] = [:]
        var rootsBySource: [SessionFileSource: [ConfinedRoot]] = [:]
        for root in roots {
            for url in regularFiles(under: root) {
                guard let info = inspect(url, source: .muse, roots: &rootsBySource) else { continue }
                stamps[info.url.path] = WorkspaceFileStamp(path: info.url.path, size: info.size, modified: info.modified)
            }
        }
        return stamps
    }

    /// Records only the files that appeared or changed since `snapshot`, under `sessionID`.
    /// A changed path gets a single owner: entries for that path in other conversations are
    /// dropped first, so a shared workspace file never appears under two conversations.
    @discardableResult
    func recordMuseWorkspaceChanges(sessionID: String,
                                    since snapshot: [String: WorkspaceFileStamp],
                                    workspaceSession: String = MuseSandboxTools.workspaceSession,
                                    at date: Date = Date()) -> [SessionFileEntry] {
        let after = museWorkspaceSnapshot(workspaceSession: workspaceSession)
        let changed = after.values.filter { stamp in
            guard let old = snapshot[stamp.path] else { return true }
            return old.size != stamp.size || old.modified != stamp.modified
        }.map(\.path)
        guard !changed.isEmpty else { return [] }
        let changedPaths = Set(changed)
        var recorded: [SessionFileEntry] = []
        var indexChanged = false
        lock.lock()
        ensureLoadedLocked()
        // One critical section: drop the path from any other conversation, then record it for this
        // one, so a concurrent writer can never leave the same path under two owners.
        let beforeCount = entries.count
        entries.removeAll { $0.sessionID != sessionID && changedPaths.contains($0.path) }
        if entries.count != beforeCount { indexChanged = true }
        var positions: [String: Int] = [:]
        for (index, entry) in entries.enumerated() where positions[entry.id] == nil {
            positions[entry.id] = index
        }
        var rootsBySource: [SessionFileSource: [ConfinedRoot]] = [:]
        for path in changed {
            guard let rawURL = Self.fileURL(fromPath: path) else { continue }
            guard let info = inspect(rawURL, source: .muse, roots: &rootsBySource) else { continue }
            let entry = SessionFileEntry(
                sessionID: sessionID,
                path: info.url.path,
                name: info.url.lastPathComponent,
                source: .muse,
                size: info.size,
                modifiedAt: info.modified,
                addedAt: date
            )
            if let index = positions[entry.id] {
                var updated = entry
                updated.addedAt = entries[index].addedAt
                if updated != entries[index] {
                    entries[index] = updated
                    indexChanged = true
                }
                recorded.append(entries[index])
            } else {
                positions[entry.id] = entries.count
                entries.append(entry)
                recorded.append(entry)
                indexChanged = true
            }
        }
        if entries.count > Self.maxEntries {
            trimLocked()
            indexChanged = true
        }
        if indexChanged { saveLocked() }
        lock.unlock()
        if indexChanged { notifyChange() }
        return recorded
    }

    /// The host folder behind /var/poki/workspace for one session, when it exists or can be created
    /// by PokiFsRouter. Falls back to the shared rootfs workspace when no per-session root is set.
    func museWorkspaceURL(forSession sessionID: String) -> URL? {
        if let root = sessionWorkspacesRoot {
            return root
                .appendingPathComponent(Self.sessionDirectoryName(sessionID), isDirectory: true)
                .appendingPathComponent("workspace", isDirectory: true)
        }
        return workspaceRoots.first
    }

    // MARK: - Queries

    func entries(forSession sessionID: String) -> [SessionFileEntry] {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        return Self.sorted(entries.filter { $0.sessionID == sessionID })
    }

    /// Every conversation that owns at least one file, newest modification first; the
    /// unassigned bucket always comes last. Session titles are supplied by the caller from
    /// SessionStore, which keeps the conversation metadata.
    func allSessions() -> [SessionFileGroup] {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        var bySession: [String: [SessionFileEntry]] = [:]
        for entry in entries { bySession[entry.sessionID, default: []].append(entry) }
        var groups = bySession.map { SessionFileGroup(sessionID: $0.key, entries: Self.sorted($0.value)) }
        groups.sort { lhs, rhs in
            let lhsUnassigned = lhs.sessionID == Self.unassignedSessionID
            let rhsUnassigned = rhs.sessionID == Self.unassignedSessionID
            if lhsUnassigned != rhsUnassigned { return !lhsUnassigned }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.sessionID < rhs.sessionID
        }
        return groups
    }

    func totalCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        return entries.count
    }

    static func sorted(_ list: [SessionFileEntry]) -> [SessionFileEntry] {
        list.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            let ordered = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric])
            if ordered != .orderedSame { return ordered == .orderedAscending }
            return lhs.path < rhs.path
        }
    }

    // MARK: - File operations

    /// A safe canonical URL for sharing or inspecting the entry; nil when the file is gone,
    /// is a symlink, or sits outside the roots allowed for its source.
    func safeURL(for entry: SessionFileEntry) -> URL? {
        inspect(URL(fileURLWithPath: entry.path), source: entry.source)?.url
    }

    /// Resolves the shareable URL of many entries at once: each source's roots are canonicalized
    /// once for the whole batch instead of once per entry.
    func safeURLs(for entries: [SessionFileEntry]) -> [String: URL] {
        var rootsBySource: [SessionFileSource: [ConfinedRoot]] = [:]
        var urls: [String: URL] = [:]
        urls.reserveCapacity(entries.count)
        for entry in entries {
            if let info = inspect(URL(fileURLWithPath: entry.path), source: entry.source, roots: &rootsBySource) {
                urls[entry.id] = info.url
            }
        }
        return urls
    }

    func canShare(_ entry: SessionFileEntry) -> Bool {
        safeURL(for: entry) != nil
    }

    /// Reads a bounded preview of the entry after the same containment check.
    func preview(_ entry: SessionFileEntry) throws -> FilePreviewTarget {
        guard let info = inspect(URL(fileURLWithPath: entry.path), source: entry.source) else {
            throw SessionFileRegistryError.unsafePath(entry.path)
        }
        let content = try FilePreviewReader.read(url: info.url, fileManager: fm)
        return FilePreviewTarget(name: entry.name, url: info.url, content: content, canShare: true)
    }

    /// Deletes the file on disk and drops its index entry. The file must be a regular file
    /// inside the roots allowed for its recorded source; a directory, symlink or other path is
    /// refused. When the file is already gone only the stale index entry is removed.
    func deleteFile(_ entry: SessionFileEntry) throws {
        var removed = false
        var failure: SessionFileRegistryError?
        lock.lock()
        ensureLoadedLocked()
        if let index = entries.firstIndex(where: { $0.sessionID == entry.sessionID && $0.path == entry.path }) {
            let stored = entries[index]
            let raw = URL(fileURLWithPath: stored.path)
            if let info = inspect(raw, source: stored.source) {
                do {
                    try fm.removeItem(at: info.url)
                    entries.remove(at: index)
                    removed = true
                } catch {
                    failure = .io((error as NSError).localizedDescription)
                }
            } else if entryExists(atPath: stored.path) {
                failure = .unsafePath(stored.path)
            } else {
                entries.remove(at: index)
                removed = true
            }
        } else {
            failure = .notFound(entry.path)
        }
        if removed { saveLocked() }
        lock.unlock()
        if removed { notifyChange() }
        if let failure { throw failure }
    }

    /// Drops one entry from the index without touching the file on disk.
    @discardableResult
    func remove(sessionID: String, path: String) -> Bool {
        var removed = false
        lock.lock()
        ensureLoadedLocked()
        let before = entries.count
        entries.removeAll { $0.sessionID == sessionID && $0.path == path }
        removed = entries.count != before
        if removed { saveLocked() }
        lock.unlock()
        if removed { notifyChange() }
        return removed
    }

    /// Removes index entries whose file no longer exists or no longer passes the path rules.
    /// Returns how many entries were dropped.
    @discardableResult
    func pruneMissing() -> Int {
        lock.lock()
        ensureLoadedLocked()
        let snapshot = entries
        lock.unlock()

        var rootsBySource: [SessionFileSource: [ConfinedRoot]] = [:]
        var gone: [String: SessionFileEntry] = [:]
        for entry in snapshot {
            if let info = inspect(URL(fileURLWithPath: entry.path), source: entry.source, roots: &rootsBySource),
               info.url.path == entry.path {
                continue
            }
            gone[entry.id] = entry
        }
        guard !gone.isEmpty else { return 0 }

        lock.lock()
        // Drop only entries still exactly as inspected: a concurrent record may have refreshed one.
        let before = entries.count
        entries.removeAll { entry in gone[entry.id] == entry }
        let pruned = before - entries.count
        if pruned > 0 {
            saveLocked()
        }
        lock.unlock()
        if pruned > 0 { notifyChange() }
        return pruned
    }

    // MARK: - Persistence

    /// Re-reads index.json from disk. A missing, empty or damaged file yields an empty index.
    func reload() {
        lock.lock()
        loaded = false
        ensureLoadedLocked()
        lock.unlock()
    }

    private func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        entries = Self.loadEntries(from: indexURL)
    }

    static func loadEntries(from url: URL) -> [SessionFileEntry] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        guard let stored = try? JSONDecoder().decode(StoredIndex.self, from: data) else { return [] }
        return Array(stored.entries.prefix(maxEntries))
    }

    private func saveLocked() {
        do {
            let folder = indexURL.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(StoredIndex(version: Self.indexVersion, entries: entries))
            try data.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // Keep the in-memory index usable even when a disk write fails; the next change retries.
            let reason = (error as NSError).localizedDescription
            Task { @MainActor in AppLog.shared.add("files", "session file index save failed: \(reason)") }
        }
    }

    private func trimLocked() {
        guard entries.count > Self.maxEntries else { return }
        let newest = entries.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            return lhs.id < rhs.id
        }
        entries = Array(newest.prefix(Self.maxEntries))
    }

    private func notifyChange() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            }
        }
    }

    // MARK: - Discovery of existing files

    /// Walks the Muse workspaces and the visible app roots and adds files that are not indexed
    /// yet. Files in a per-session workspace (`LinuxSessions/<session>/workspace`) belong to that
    /// session; files in the shared roots are attributed to the nearest conversation within
    /// `timeWindow`, otherwise to the unassigned bucket. Existing entries are never moved.
    @discardableResult
    func discover(sessions: [SessionFileWindow], now: Date = Date(), timeWindow: TimeInterval = SessionFileRegistry.defaultDiscoveryWindow) -> [SessionFileEntry] {
        struct Candidate {
            let url: URL
            let source: SessionFileSource
            let sessionID: String?
        }
        var candidates: [Candidate] = []

        if let sessionsRoot = sessionWorkspacesRoot {
            let sharedDirectory = Self.sessionDirectoryName(MuseSandboxTools.workspaceSession)
            let children = (try? fm.contentsOfDirectory(at: sessionsRoot, includingPropertiesForKeys: nil, options: [])) ?? []
            for child in children {
                let workspace = child.appendingPathComponent("workspace", isDirectory: true)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: workspace.path, isDirectory: &isDir), isDir.boolValue else { continue }
                // The sandbox tools and terminal share one workspace folder (muse-mode), so its
                // files are attributed by modification time like the other shared roots.
                let directoryName = child.lastPathComponent
                var attributedSession: String?
                if directoryName != sharedDirectory {
                    let decoded = Self.sessionID(fromDirectoryName: directoryName)
                    guard !decoded.isEmpty, decoded != Self.unassignedSessionID else { continue }
                    attributedSession = decoded
                }
                for file in regularFiles(under: workspace) {
                    candidates.append(Candidate(url: file, source: .muse, sessionID: attributedSession))
                }
            }
        }
        for root in workspaceRoots {
            for file in regularFiles(under: root) {
                candidates.append(Candidate(url: file, source: .muse, sessionID: nil))
            }
        }
        for root in visibleRoots {
            for file in regularFiles(under: root) {
                candidates.append(Candidate(url: file, source: .poki, sessionID: nil))
            }
        }

        // Inspect before taking the lock: canonicalization and stat calls are the expensive part
        // and do not depend on the index.
        var inspected: [(candidate: Candidate, info: FileInfo)] = []
        var rootsBySource: [SessionFileSource: [ConfinedRoot]] = [:]
        for candidate in candidates {
            guard let info = inspect(candidate.url, source: candidate.source, roots: &rootsBySource) else { continue }
            inspected.append((candidate, info))
        }
        var added: [SessionFileEntry] = []
        var changed = false
        lock.lock()
        ensureLoadedLocked()
        var known = Set(entries.map(\.path))
        for (candidate, info) in inspected {
            guard !known.contains(info.url.path) else { continue }
            let session: String
            if let fixed = candidate.sessionID, !fixed.isEmpty {
                session = fixed
            } else if let matched = Self.attribute(date: info.modified, to: sessions, timeWindow: timeWindow) {
                session = matched
            } else {
                session = Self.unassignedSessionID
            }
            let entry = SessionFileEntry(
                sessionID: session,
                path: info.url.path,
                name: info.url.lastPathComponent,
                source: candidate.source,
                size: info.size,
                modifiedAt: info.modified,
                addedAt: now
            )
            entries.append(entry)
            known.insert(info.url.path)
            added.append(entry)
            changed = true
        }
        if entries.count > Self.maxEntries {
            trimLocked()
            changed = true
        }
        if changed { saveLocked() }
        lock.unlock()
        if changed { notifyChange() }
        return added
    }

    /// Picks the conversation whose [started, updated] span is closest to `date`, within
    /// `timeWindow`; ties go to the more recently updated conversation, then the smaller id.
    static func attribute(date: Date, to sessions: [SessionFileWindow], timeWindow: TimeInterval) -> String? {
        var best: (id: String, distance: TimeInterval, updated: Date)?
        for session in sessions where !session.id.isEmpty && session.id != unassignedSessionID {
            let distance = session.distance(to: date)
            guard distance <= timeWindow else { continue }
            if let current = best {
                let closer = distance < current.distance
                let sameDistanceLater = distance == current.distance && session.updated > current.updated
                let sameUpdateSmallerID = distance == current.distance && session.updated == current.updated && session.id < current.id
                if closer || sameDistanceLater || sameUpdateSmallerID {
                    best = (session.id, distance, session.updated)
                }
            } else {
                best = (session.id, distance, session.updated)
            }
        }
        return best?.id
    }

    /// Regular files below `root`, never descending into or returning symbolic links. Entries
    /// whose names fail AppFileStore.isSafeEntryName are skipped along with their subtrees.
    private func regularFiles(under root: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return [] }
        var results: [URL] = []
        var stack: [URL] = [root]
        while let directory = stack.popLast() {
            let children = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])) ?? []
            for child in children {
                let name = child.lastPathComponent
                guard !name.isEmpty, name != ".", name != "..", AppFileStore.isSafeEntryName(name) else { continue }
                let attrs = try? fm.attributesOfItem(atPath: child.path)
                let type = attrs?[.type] as? FileAttributeType
                if type == .typeDirectory {
                    stack.append(child)
                } else if type == .typeRegular {
                    results.append(child)
                }
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    // MARK: - Path rules

    /// Maps an entry to the host file it names, or nil when it is not a regular file inside a
    /// root allowed for its source (missing files, symlinks, traversal, sensitive names and
    /// outside paths all yield nil).
    private func inspect(_ rawURL: URL, source: SessionFileSource) -> FileInfo? {
        var rootsBySource: [SessionFileSource: [ConfinedRoot]] = [:]
        return inspect(rawURL, source: source, roots: &rootsBySource)
    }

    /// `roots` caches each source's confined roots for one operation, so a loop over many files
    /// does not re-enumerate the session workspaces (and re-canonicalize each one) per file.
    private func inspect(_ rawURL: URL,
                         source: SessionFileSource,
                         roots rootsBySource: inout [SessionFileSource: [ConfinedRoot]]) -> FileInfo? {
        let raw = rawURL.standardizedFileURL
        guard raw.path.hasPrefix("/"), !raw.path.contains("\0") else { return nil }
        guard !raw.pathComponents.contains("..") else { return nil }
        guard let attrs = try? fm.attributesOfItem(atPath: raw.path) else { return nil }
        guard (attrs[.type] as? FileAttributeType) == .typeRegular else { return nil }
        guard let canonical = try? PathConfinement.canonicalURL(for: raw, fileManager: fm) else { return nil }
        guard canonical.pathComponents.count > 1, !canonical.pathComponents.contains("..") else { return nil }
        for root in confinedRoots(for: source, cache: &rootsBySource) {
            guard PathConfinement.isContained(raw, in: root.raw),
                  PathConfinement.isContained(canonical, in: root.canonical) else { continue }
            let rawComponents = raw.pathComponents
            let rawRootCount = root.raw.pathComponents.count
            guard rawComponents.count > rawRootCount else { continue }
            let canonicalComponents = canonical.pathComponents
            let canonicalRootCount = root.canonical.pathComponents.count
            guard canonicalComponents.count > canonicalRootCount else { continue }
            if rawComponents[rawRootCount...].contains(where: { !AppFileStore.isSafeEntryName($0) }) { return nil }
            if canonicalComponents[canonicalRootCount...].contains(where: { !AppFileStore.isSafeEntryName($0) }) { return nil }
            let canonicalAttrs = (try? fm.attributesOfItem(atPath: canonical.path)) ?? attrs
            let size = (canonicalAttrs[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (canonicalAttrs[.modificationDate] as? Date) ?? Date.distantPast
            return FileInfo(url: canonical, size: size, modified: modified)
        }
        return nil
    }

    private func canonicalRoots(_ rawRoots: [URL]) -> [ConfinedRoot] {
        rawRoots.compactMap { raw in
            let standardized = raw.standardizedFileURL
            guard let canonical = try? PathConfinement.canonicalURL(for: standardized, fileManager: fm) else { return nil }
            return ConfinedRoot(raw: standardized, canonical: canonical)
        }
    }

    private func museRoots() -> [ConfinedRoot] {
        var roots = canonicalRoots(workspaceRoots)
        if let sessionsRoot = sessionWorkspacesRoot {
            let children = (try? fm.contentsOfDirectory(at: sessionsRoot, includingPropertiesForKeys: nil, options: [])) ?? []
            for child in children {
                let workspace = child.appendingPathComponent("workspace", isDirectory: true)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: workspace.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let standardized = workspace.standardizedFileURL
                guard let canonical = try? PathConfinement.canonicalURL(for: standardized, fileManager: fm) else { continue }
                roots.append(ConfinedRoot(raw: standardized, canonical: canonical))
            }
        }
        return roots
    }

    private func roots(for source: SessionFileSource) -> [ConfinedRoot] {
        switch source {
        case .muse: return museRoots()
        case .poki, .attachment: return canonicalRoots(visibleRoots)
        }
    }

    private func confinedRoots(for source: SessionFileSource,
                               cache: inout [SessionFileSource: [ConfinedRoot]]) -> [ConfinedRoot] {
        if let cached = cache[source] { return cached }
        let resolved = roots(for: source)
        cache[source] = resolved
        return resolved
    }

    private func entryExists(atPath path: String) -> Bool {
        fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil
    }

    // MARK: - Helpers

    static func fileURL(fromPath path: String) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        if trimmed.hasPrefix("/") { return URL(fileURLWithPath: trimmed).standardizedFileURL }
        guard let url = URL(string: trimmed), url.isFileURL else { return nil }
        return url.standardizedFileURL
    }

    /// Mirrors PokiFsRouter.directoryName(for:): plain ids stay verbatim, anything else is
    /// hex encoded behind a "%" prefix so the mapping stays injective and cannot escape.
    static func sessionDirectoryName(_ session: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        if !session.isEmpty, session != ".", session != "..",
           session.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
            return session
        }
        return "%" + session.utf8.map { String(format: "%02x", $0) }.joined()
    }

    static func sessionID(fromDirectoryName name: String) -> String {
        guard name.hasPrefix("%") else { return name }
        let hex = String(name.dropFirst())
        guard !hex.isEmpty, hex.count % 2 == 0 else { return name }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return name }
            bytes.append(byte)
            index = next
        }
        return String(bytes: bytes, encoding: .utf8) ?? name
    }
}

/// Pure presentation helpers for the session files page (labels, titles, search and ordering).
enum SessionFilePresentation {
    static func sourceLabel(_ source: SessionFileSource) -> String {
        switch source {
        case .muse: return ModeCopy.text(en: "Muse Sandbox", zhHans: "Muse 沙箱", zhHant: "Muse 沙箱")
        case .poki: return ModeCopy.text(en: "Poki", zhHans: "Poki", zhHant: "Poki")
        case .attachment: return ModeCopy.text(en: "Attachment", zhHans: "附件", zhHant: "附件")
        }
    }

    static func unassignedTitle() -> String {
        ModeCopy.text(en: "Unassigned", zhHans: "未归属", zhHant: "未歸屬")
    }

    static func shortSessionID(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= 8 ? trimmed : String(trimmed.prefix(8))
    }

    /// The conversation's title: custom name first, then the chat model's name, then the stored
    /// title, falling back to the short id when the session is gone.
    static func sessionTitle(customName: String?, autoName: String?, title: String?, sessionID: String) -> String {
        for candidate in [customName, autoName, title] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return shortSessionID(sessionID)
    }

    static func matches(query: String, name: String, sessionTitle: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        return name.lowercased().contains(q) || sessionTitle.lowercased().contains(q)
    }

    /// Filters groups by a search query: a matching session title keeps the whole group, otherwise
    /// only entries whose name, source or path contains the query survive.
    static func filteredGroups(_ groups: [SessionFileGroup], query: String, title: (String) -> String) -> [SessionFileGroup] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return groups }
        return groups.compactMap { group in
            let groupTitle = title(group.sessionID)
            if groupTitle.lowercased().contains(q) { return group }
            let matching = group.entries.filter { entry in
                entry.name.lowercased().contains(q)
                    || entry.source.rawValue.lowercased().contains(q)
                    || sourceLabel(entry.source).lowercased().contains(q)
                    || entry.path.lowercased().contains(q)
            }
            guard !matching.isEmpty else { return nil }
            return SessionFileGroup(sessionID: group.sessionID, entries: matching)
        }
    }

    /// Orders groups by SessionStore's conversation order; conversations missing from that order
    /// follow by latest modification, and the unassigned bucket stays last.
    static func orderedGroups(_ groups: [SessionFileGroup], sessionOrder: [String]) -> [SessionFileGroup] {
        var rank: [String: Int] = [:]
        for (index, id) in sessionOrder.enumerated() where rank[id] == nil { rank[id] = index }
        return groups.sorted { lhs, rhs in
            let lhsUnassigned = lhs.sessionID == SessionFileRegistry.unassignedSessionID
            let rhsUnassigned = rhs.sessionID == SessionFileRegistry.unassignedSessionID
            if lhsUnassigned != rhsUnassigned { return !lhsUnassigned }
            let lhsRank = rank[lhs.sessionID] ?? Int.max
            let rhsRank = rank[rhs.sessionID] ?? Int.max
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.sessionID < rhs.sessionID
        }
    }
}
