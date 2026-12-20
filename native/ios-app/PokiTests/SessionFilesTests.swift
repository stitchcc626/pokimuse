// SessionFilesTests.swift — pokimuse
// Pure-logic tests for the per-conversation file index and the session files presentation:
// recording/dedupe/update, source roots, deletion, persistence roundtrip and corrupt-index
// tolerance, session ordering, sensitive-name and path safety (traversal, siblings, symlinks),
// unassigned/time-window discovery, pruneMissing, and presentation helpers.
import XCTest
@testable import Poki

final class SessionFilesTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var documents: URL!
    private var userFiles: URL!
    private var rootfsWorkspace: URL!
    private var sessionsRoot: URL!
    private var indexURL: URL!
    private var registry: SessionFileRegistry!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("pokimuse-sessionfiles-\(UUID().uuidString)", isDirectory: true)
        documents = base.appendingPathComponent("Documents", isDirectory: true)
        userFiles = base.appendingPathComponent("PokiMuse/Files", isDirectory: true)
        rootfsWorkspace = base.appendingPathComponent("Poki/LinuxRootfs/data/var/poki/workspace", isDirectory: true)
        sessionsRoot = base.appendingPathComponent("Poki/LinuxSessions", isDirectory: true)
        indexURL = base.appendingPathComponent("PokiMuse/SessionFiles/index.json")
        for directory in [documents!, userFiles!, rootfsWorkspace!, sessionsRoot!] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        registry = makeRegistry()
    }

    override func tearDownWithError() throws {
        if let base { try? fm.removeItem(at: base) }
    }

    private func makeRegistry() -> SessionFileRegistry {
        SessionFileRegistry(
            indexURL: indexURL,
            workspaceRoots: [rootfsWorkspace],
            sessionWorkspacesRoot: sessionsRoot,
            visibleRoots: [documents, userFiles]
        )
    }

    @discardableResult
    private func write(_ text: String, to url: URL, modified: Date? = nil) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        if let modified { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    private func setModified(_ url: URL, _ date: Date) throws {
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    // MARK: - Recording

    func testRecordDeduplicatesAndUpdatesMetadata() throws {
        let file = try write("aaa", to: sessionsRoot.appendingPathComponent("sess-1/workspace/a.txt"))
        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        let secondDate = Date(timeIntervalSince1970: 1_700_000_500)

        let first = registry.record(sessionID: "sess-1", paths: [file.path], source: .muse, at: firstDate)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].sessionID, "sess-1")
        XCTAssertEqual(first[0].name, "a.txt")
        XCTAssertEqual(first[0].source, .muse)
        XCTAssertEqual(first[0].size, 3)
        XCTAssertEqual(first[0].addedAt, firstDate)
        XCTAssertEqual(registry.totalCount(), 1)

        try Data("longer-content".utf8).write(to: file, options: .atomic)
        try setModified(file, secondDate)
        let second = registry.record(sessionID: "sess-1", paths: [file.path], source: .muse, at: secondDate)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second[0].size, Int64("longer-content".utf8.count))
        XCTAssertEqual(second[0].addedAt, firstDate, "dedupe keeps the original addedAt")
        XCTAssertEqual(second[0].modifiedAt, secondDate)
        XCTAssertEqual(registry.totalCount(), 1, "the same session and path never duplicate")
        XCTAssertEqual(registry.entries(forSession: "sess-1").count, 1)

        // The same path recorded for another conversation is a separate entry.
        let other = registry.record(sessionID: "sess-2", paths: [file.path], source: .muse, at: secondDate)
        XCTAssertEqual(other.count, 1)
        XCTAssertEqual(registry.totalCount(), 2)
    }

    func testRecordSkipsNonExistentDirectoriesAndWrongSourceRoots() throws {
        let doc = try write("hello", to: documents.appendingPathComponent("note.txt"))
        // A Documents file is not inside a Muse workspace root.
        XCTAssertTrue(registry.record(sessionID: "s1", paths: [doc.path], source: .muse).isEmpty)
        // The same file is accepted for the Poki source.
        let recorded = registry.record(sessionID: "s1", paths: [doc.path], source: .poki)
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].source, .poki)

        XCTAssertTrue(registry.record(sessionID: "s1", paths: [documents.path], source: .poki).isEmpty, "directories are not files")
        XCTAssertTrue(registry.record(sessionID: "s1", paths: [documents.appendingPathComponent("missing.txt").path], source: .poki).isEmpty)
        XCTAssertTrue(registry.record(sessionID: "", paths: [doc.path], source: .poki).isEmpty)
    }

    // MARK: - Deletion, prune, remove

    func testDeleteFileRemovesFileAndEntry() throws {
        let doc = try write("bye", to: documents.appendingPathComponent("delete-me.txt"))
        let entry = try XCTUnwrap(registry.record(sessionID: "s1", paths: [doc.path], source: .poki).first)
        try registry.deleteFile(entry)
        XCTAssertFalse(fm.fileExists(atPath: doc.path))
        XCTAssertTrue(registry.entries(forSession: "s1").isEmpty)
        XCTAssertEqual(registry.totalCount(), 0)
    }

    func testPruneMissingAndRemoveOnlyDropsIndexEntries() throws {
        let kept = try write("keep", to: documents.appendingPathComponent("keep.txt"))
        let gone = try write("gone", to: documents.appendingPathComponent("gone.txt"))
        registry.record(sessionID: "s1", paths: [kept.path, gone.path], source: .poki)
        try fm.removeItem(at: gone)
        XCTAssertEqual(registry.pruneMissing(), 1)
        XCTAssertEqual(registry.entries(forSession: "s1").map(\.name), ["keep.txt"])

        XCTAssertTrue(registry.remove(sessionID: "s1", path: kept.path))
        XCTAssertTrue(fm.fileExists(atPath: kept.path), "remove only edits the index")
        XCTAssertEqual(registry.totalCount(), 0)
        XCTAssertFalse(registry.remove(sessionID: "s1", path: kept.path))
    }

    // MARK: - Persistence

    func testRoundtripPersistenceAndCorruptIndexIsTolerated() throws {
        let file = try write("persist", to: documents.appendingPathComponent("persist.txt"),
                             modified: Date(timeIntervalSince1970: 1_700_100_000))
        let saved = try XCTUnwrap(registry.record(sessionID: "s1", paths: [file.path], source: .poki).first)
        XCTAssertTrue(fm.fileExists(atPath: indexURL.path))

        let reopened = makeRegistry()
        reopened.reload()
        XCTAssertEqual(reopened.entries(forSession: "s1"), [saved])

        try fm.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not valid json".utf8).write(to: indexURL, options: .atomic)
        let damaged = makeRegistry()
        damaged.reload()
        XCTAssertEqual(damaged.totalCount(), 0, "a damaged index loads as empty instead of crashing")
        XCTAssertTrue(damaged.allSessions().isEmpty)
        // Recording still works after a damaged load and rewrites a valid index.
        XCTAssertEqual(damaged.record(sessionID: "s1", paths: [file.path], source: .poki).count, 1)
        let recovered = makeRegistry()
        recovered.reload()
        XCTAssertEqual(recovered.totalCount(), 1)
    }

    // MARK: - Ordering

    func testAllSessionsOrdersNewestFirstWithUnassignedLast() throws {
        let old = try write("old", to: documents.appendingPathComponent("old.txt"),
                            modified: Date(timeIntervalSince1970: 1_700_000_000))
        let new = try write("new", to: documents.appendingPathComponent("new.txt"),
                            modified: Date(timeIntervalSince1970: 1_700_900_000))
        _ = try write("stray", to: documents.appendingPathComponent("stray.txt"),
                      modified: Date(timeIntervalSince1970: 1_700_500_000))
        registry.record(sessionID: "s1", paths: [old.path], source: .poki)
        registry.record(sessionID: "s2", paths: [new.path], source: .poki)

        let discovered = registry.discover(sessions: [], now: Date(timeIntervalSince1970: 1_700_950_000))
        XCTAssertEqual(discovered.map(\.name), ["stray.txt"])
        XCTAssertEqual(discovered.first?.sessionID, SessionFileRegistry.unassignedSessionID)

        let groups = registry.allSessions()
        XCTAssertEqual(groups.map(\.sessionID), ["s2", "s1", SessionFileRegistry.unassignedSessionID])
    }

    func testEntriesWithinSessionSortByModificationDateThenName() throws {
        let older = try write("a", to: documents.appendingPathComponent("a.txt"),
                              modified: Date(timeIntervalSince1970: 1_700_000_100))
        let newer = try write("b", to: documents.appendingPathComponent("b.txt"),
                              modified: Date(timeIntervalSince1970: 1_700_000_900))
        let tieB = try write("c", to: documents.appendingPathComponent("b2.txt"),
                             modified: Date(timeIntervalSince1970: 1_700_000_900))
        registry.record(sessionID: "s1", paths: [older.path, newer.path, tieB.path], source: .poki)
        XCTAssertEqual(registry.entries(forSession: "s1").map(\.name), ["b.txt", "b2.txt", "a.txt"])
    }

    // MARK: - Sensitive names and path safety

    func testSensitiveNamesAreFilteredFromRecordAndDiscovery() throws {
        let safeText = try write("ok", to: documents.appendingPathComponent("notes.txt"))
        let sensitive = [
            "key.txt", "api_token.json", "password.txt", "secret.md", "pairing.plist",
            "credentials.json", "vault.json", "cookie.txt", "settings.json", "app.ipa",
            "profile.mobileprovision", "cert.p12", "backup.zip",
        ]
        for name in sensitive {
            _ = try write("hidden", to: documents.appendingPathComponent(name))
        }
        let logDir = try write("log", to: documents.appendingPathComponent("logs/run.txt"))
        let backupDir = try write("bak", to: documents.appendingPathComponent("backups/data.bin"))

        let recorded = registry.record(
            sessionID: "s1",
            paths: [safeText.path] + sensitive.map { documents.appendingPathComponent($0).path } + [logDir.path, backupDir.path],
            source: .poki
        )
        XCTAssertEqual(recorded.map(\.name), ["notes.txt"])

        let discovered = registry.discover(sessions: [], timeWindow: 365 * 24 * 3600)
        XCTAssertTrue(discovered.isEmpty, "discovery obeys the same sensitive-name filter")
    }

    func testPathSafetyRejectsTraversalOutsideRootsAndSiblings() throws {
        let outsideDir = base.appendingPathComponent("Outside", isDirectory: true)
        let outside = try write("SECRET", to: outsideDir.appendingPathComponent("secret.txt"))
        let sibling = try write("SECRET", to: base.appendingPathComponent("Documents2/secret.txt"))

        XCTAssertTrue(registry.record(sessionID: "s1", paths: [outside.path], source: .poki).isEmpty)
        XCTAssertTrue(registry.record(sessionID: "s1", paths: [sibling.path], source: .poki).isEmpty)
        XCTAssertTrue(registry.record(sessionID: "s1", paths: ["../Outside/secret.txt"], source: .poki).isEmpty)
        XCTAssertTrue(registry.record(sessionID: "s1", paths: ["Documents/note.txt"], source: .poki).isEmpty)
        XCTAssertNil(SessionFileRegistry.fileURL(fromPath: "relative/path.txt"))
        XCTAssertNotNil(SessionFileRegistry.fileURL(fromPath: outside.path))
        XCTAssertNotNil(SessionFileRegistry.fileURL(fromPath: outside.absoluteString))
    }

    func testSymlinksAreNeverRecordedOrFollowed() throws {
        let outsideDir = base.appendingPathComponent("Outside", isDirectory: true)
        let outside = try write("SECRET", to: outsideDir.appendingPathComponent("secret.txt"))
        let link = documents.appendingPathComponent("innocent.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)

        XCTAssertTrue(registry.record(sessionID: "s1", paths: [link.path], source: .poki).isEmpty)

        // A symlink to another file inside Documents is refused too: entries are regular files only.
        let real = try write("inside", to: documents.appendingPathComponent("real.txt"))
        let innerLink = documents.appendingPathComponent("alias.txt")
        try fm.createSymbolicLink(at: innerLink, withDestinationURL: real)
        XCTAssertTrue(registry.record(sessionID: "s1", paths: [innerLink.path], source: .poki).isEmpty)
        XCTAssertEqual(registry.discover(sessions: []).map(\.name), ["real.txt"], "discovery returns only the regular file, never a symlink")
    }

    func testForgedIndexEntriesCannotPreviewOrDeleteOutsideFiles() throws {
        let outsideDir = base.appendingPathComponent("Outside", isDirectory: true)
        let outside = try write("SECRET", to: outsideDir.appendingPathComponent("secret.txt"))
        let sibling = try write("SECRET", to: base.appendingPathComponent("Documents2/secret.txt"))
        let key = try write("SECRET", to: documents.appendingPathComponent("key.txt"))
        let symlinkTarget = try write("SECRET", to: outsideDir.appendingPathComponent("target.txt"))
        let link = documents.appendingPathComponent("link.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: symlinkTarget)

        let forged: [[String: Any]] = [outside.path, sibling.path, key.path, link.path].enumerated().map { index, path in
            [
                "sessionID": "s1",
                "path": path,
                "name": (path as NSString).lastPathComponent,
                "source": "poki",
                "size": 1,
                "modifiedAt": 0,
                "addedAt": 0,
                "unused": index,
            ]
        }
        try fm.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "entries": forged])
        try data.write(to: indexURL, options: .atomic)

        let loaded = makeRegistry()
        loaded.reload()
        let entries = loaded.entries(forSession: "s1")
        XCTAssertEqual(entries.count, 4)
        for entry in entries {
            XCTAssertNil(loaded.safeURL(for: entry), "\(entry.path) must not resolve")
            XCTAssertFalse(loaded.canShare(entry))
            XCTAssertThrowsError(try loaded.preview(entry))
            XCTAssertThrowsError(try loaded.deleteFile(entry))
        }
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
        XCTAssertTrue(fm.fileExists(atPath: sibling.path))
        XCTAssertTrue(fm.fileExists(atPath: key.path))
        XCTAssertTrue(fm.fileExists(atPath: symlinkTarget.path))

        // pruneMissing drops the forged/unsafe entries from the index without touching the files.
        XCTAssertEqual(loaded.pruneMissing(), 4)
        XCTAssertEqual(loaded.totalCount(), 0)
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
    }

    // MARK: - Sources, preview, share URL

    func testMuseWorkspaceFilePreviewAndShareURL() throws {
        let file = try write("hello muse", to: sessionsRoot.appendingPathComponent("sess-a/workspace/out.txt"))
        let entry = try XCTUnwrap(registry.record(sessionID: "sess-a", paths: [file.path], source: .muse).first)
        XCTAssertEqual(entry.source, .muse)
        let url = try XCTUnwrap(registry.safeURL(for: entry))
        XCTAssertTrue(registry.canShare(entry))
        let target = try registry.preview(entry)
        XCTAssertEqual(target.name, "out.txt")
        XCTAssertEqual(target.content, .text("hello muse", truncated: false))
        XCTAssertTrue(target.canShare)
        XCTAssertTrue(fm.fileExists(atPath: url.path))
    }

    // MARK: - Discovery and time-window attribution

    func testDiscoveryAttributesFilesBySessionFolderWindowOrUnassigned() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let s1Start = t0
        let s1End = t0.addingTimeInterval(3600)
        let s2Start = t0.addingTimeInterval(10 * 3600)
        let s2End = t0.addingTimeInterval(11 * 3600)
        let windows = [
            SessionFileWindow(id: "s1", started: s1Start, updated: s1End),
            SessionFileWindow(id: "s2", started: s2Start, updated: s2End),
        ]

        // Per-session Muse workspace: belongs to its directory's session regardless of windows.
        let sessionFile = try write("muse", to: sessionsRoot.appendingPathComponent("s1/workspace/tool.txt"), modified: s2End)
        // The shared muse-mode workspace (what the Muse tools and terminal write to) is attributed
        // by modification time, never shown as a session called "muse-mode".
        let sharedMuse = try write("shared", to: sessionsRoot.appendingPathComponent("\(MuseSandboxTools.workspaceSession)/workspace/report.txt"), modified: s2Start.addingTimeInterval(300))
        // Shared legacy workspace: attributed by modification time.
        let legacy = try write("legacy", to: rootfsWorkspace.appendingPathComponent("old.txt"), modified: s2Start.addingTimeInterval(600))
        // Visible roots: Documents and PokiMuse Files share the same time-window attribution.
        let doc = try write("doc", to: documents.appendingPathComponent("inside.txt"), modified: s1Start.addingTimeInterval(120))
        let userFile = try write("user", to: userFiles.appendingPathComponent("u.txt"), modified: s1End.addingTimeInterval(3600))
        // A file far outside every window lands in the unassigned bucket.
        let stray = try write("stray", to: documents.appendingPathComponent("stray.txt"), modified: t0.addingTimeInterval(30 * 24 * 3600))

        let added = registry.discover(sessions: windows, now: t0, timeWindow: 24 * 3600)
        XCTAssertEqual(Set(added.map(\.name)), Set(["tool.txt", "report.txt", "old.txt", "inside.txt", "u.txt", "stray.txt"]))
        XCTAssertTrue(registry.entries(forSession: "s1").allSatisfy { $0.name != "report.txt" })
        XCTAssertEqual(registry.entries(forSession: "s1").map(\.name).sorted(), ["inside.txt", "tool.txt", "u.txt"])
        XCTAssertEqual(registry.entries(forSession: "s2").map(\.name).sorted(), ["old.txt", "report.txt"])
        XCTAssertTrue(registry.entries(forSession: "muse-mode").isEmpty, "the shared workspace folder is never a session of its own")
        XCTAssertEqual(registry.entries(forSession: SessionFileRegistry.unassignedSessionID).map(\.name), ["stray.txt"])
        XCTAssertEqual(registry.entries(forSession: "s1").first { $0.name == "tool.txt" }?.source, .muse)
        XCTAssertEqual(registry.entries(forSession: "s1").first { $0.name == "inside.txt" }?.source, .poki)
        XCTAssertEqual(registry.entries(forSession: "s1").first { $0.name == "u.txt" }?.source, .poki)
        XCTAssertNotNil(doc)
        XCTAssertNotNil(userFile)
        XCTAssertNotNil(legacy)
        XCTAssertNotNil(sessionFile)
        XCTAssertNotNil(sharedMuse)
        XCTAssertNotNil(stray)

        // A second discovery pass adds nothing: files are already indexed.
        XCTAssertTrue(registry.discover(sessions: windows, now: t0).isEmpty)

        // Existing entries are never moved by discovery.
        let doc2 = try write("doc2", to: documents.appendingPathComponent("keep-session.txt"), modified: s2Start)
        registry.record(sessionID: "custom-session", paths: [doc2.path], source: .poki)
        XCTAssertTrue(registry.discover(sessions: windows, now: t0).isEmpty)
        XCTAssertEqual(registry.entries(forSession: "custom-session").map(\.name), ["keep-session.txt"])
    }

    func testAttributeChoosesNearestWindowWithinTolerance() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let s1 = SessionFileWindow(id: "s1", started: t0, updated: t0.addingTimeInterval(100))
        let s2 = SessionFileWindow(id: "s2", started: t0.addingTimeInterval(1000), updated: t0.addingTimeInterval(1100))
        let windows = [s1, s2]

        XCTAssertEqual(SessionFileRegistry.attribute(date: t0.addingTimeInterval(50), to: windows, timeWindow: 5000), "s1")
        XCTAssertEqual(SessionFileRegistry.attribute(date: t0.addingTimeInterval(1050), to: windows, timeWindow: 5000), "s2")
        XCTAssertEqual(SessionFileRegistry.attribute(date: t0.addingTimeInterval(550), to: windows, timeWindow: 5000), "s2", "equidistant: the later updated interval wins")
        XCTAssertNil(SessionFileRegistry.attribute(date: t0.addingTimeInterval(9000), to: windows, timeWindow: 5000))
        XCTAssertNil(SessionFileRegistry.attribute(date: t0, to: [], timeWindow: 5000))

        // A window given with reversed dates is normalized; a date inside has distance 0.
        let reversed = SessionFileWindow(id: "rev", started: t0.addingTimeInterval(200), updated: t0)
        XCTAssertEqual(reversed.started, t0)
        XCTAssertEqual(reversed.updated, t0.addingTimeInterval(200))
        XCTAssertEqual(reversed.distance(to: t0.addingTimeInterval(100)), 0)
        XCTAssertEqual(SessionFileRegistry.attribute(date: t0, to: [s2, reversed], timeWindow: 5000), "rev")
    }

    func testMuseWorkspaceURLAndSessionDirectoryEncoding() throws {
        let id = "0f8fad5b-d9cb-469f-a165-70867728950e"
        let url = try XCTUnwrap(registry.museWorkspaceURL(forSession: id))
        XCTAssertEqual(url.lastPathComponent, "workspace")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, id)
        XCTAssertEqual(url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path, sessionsRoot.standardizedFileURL.path)
        XCTAssertEqual(SessionFileRegistry.sessionDirectoryName(id), id)
        XCTAssertEqual(SessionFileRegistry.sessionDirectoryName("a/b"), "%612f62")
        XCTAssertEqual(SessionFileRegistry.sessionID(fromDirectoryName: SessionFileRegistry.sessionDirectoryName("a/b")), "a/b")
        XCTAssertEqual(SessionFileRegistry.sessionID(fromDirectoryName: "plain-id"), "plain-id")

        // recordMuseWorkspace scans the shared muse-mode workspace and attributes the files to
        // the conversation id passed by the caller (ChatModel's sessionID).
        let file = try write("scan", to: sessionsRoot.appendingPathComponent("\(MuseSandboxTools.workspaceSession)/workspace/scan.txt"))
        let recorded = registry.recordMuseWorkspace(sessionID: "chat-1")
        XCTAssertEqual(recorded.map(\.name), ["scan.txt"])
        XCTAssertEqual(recorded.first?.sessionID, "chat-1")
        XCTAssertEqual(recorded.first?.path, file.standardizedFileURL.path)
        XCTAssertEqual(recorded.first?.source, .muse)
        let sharedURL = try XCTUnwrap(registry.museWorkspaceURL(forSession: MuseSandboxTools.workspaceSession))
        XCTAssertEqual(sharedURL.deletingLastPathComponent().lastPathComponent, MuseSandboxTools.workspaceSession)
        XCTAssertEqual(sharedURL.lastPathComponent, "workspace")
    }

    // MARK: - Shared workspace change attribution (P1-2 regression)

    func testWorkspaceChangesDiffAttributesOnlyChangedFilesAndKeepsSingleOwner() throws {
        let workspace = sessionsRoot.appendingPathComponent("\(MuseSandboxTools.workspaceSession)/workspace", isDirectory: true)
        let old = try write("old", to: workspace.appendingPathComponent("old.txt"), modified: Date(timeIntervalSince1970: 100))
        let before = registry.museWorkspaceSnapshot()
        // Session A creates a.txt; only a.txt is attributed to A.
        let aFile = try write("a", to: workspace.appendingPathComponent("a.txt"), modified: Date(timeIntervalSince1970: 200))
        let aRecorded = registry.recordMuseWorkspaceChanges(sessionID: "chat-a", since: before)
        XCTAssertEqual(Set(aRecorded.map(\.name)), ["a.txt"])
        XCTAssertEqual(registry.entries(forSession: "chat-a").map(\.path), [aFile.standardizedFileURL.path])
        XCTAssertFalse(registry.entries(forSession: "chat-a").contains { $0.path == old.standardizedFileURL.path })

        // Session B changes only b.txt; it does not claim old.txt or a.txt from the shared tree.
        let snapshotB = registry.museWorkspaceSnapshot()
        let bFile = try write("b", to: workspace.appendingPathComponent("b.txt"), modified: Date(timeIntervalSince1970: 300))
        let bRecorded = registry.recordMuseWorkspaceChanges(sessionID: "chat-b", since: snapshotB)
        XCTAssertEqual(bRecorded.map(\.name), ["b.txt"])
        XCTAssertEqual(registry.entries(forSession: "chat-b").map(\.path), [bFile.standardizedFileURL.path])
        XCTAssertEqual(registry.entries(forSession: "chat-a").map(\.path), [aFile.standardizedFileURL.path])

        // When B later edits a.txt, that path has one owner (B) and leaves A's group.
        let snapshotB2 = registry.museWorkspaceSnapshot()
        try write("a2", to: aFile, modified: Date(timeIntervalSince1970: 400))
        _ = registry.recordMuseWorkspaceChanges(sessionID: "chat-b", since: snapshotB2)
        XCTAssertTrue(registry.entries(forSession: "chat-a").isEmpty)
        XCTAssertEqual(Set(registry.entries(forSession: "chat-b").map(\.name)), ["a.txt", "b.txt"])
    }

    // MARK: - Presentation helpers

    func testPresentationTitlesSourcesFilteringAndOrdering() {
        let entryA = SessionFileEntry(sessionID: "s1", path: "/tmp/a.txt", name: "alpha.txt", source: .muse,
                                      size: 1, modifiedAt: Date(timeIntervalSince1970: 200), addedAt: Date(timeIntervalSince1970: 200))
        let entryB = SessionFileEntry(sessionID: "s2", path: "/tmp/b.txt", name: "beta.txt", source: .attachment,
                                      size: 1, modifiedAt: Date(timeIntervalSince1970: 100), addedAt: Date(timeIntervalSince1970: 100))
        let unassigned = SessionFileEntry(sessionID: SessionFileRegistry.unassignedSessionID, path: "/tmp/c.txt", name: "gamma.txt", source: .poki,
                                          size: 1, modifiedAt: Date(timeIntervalSince1970: 300), addedAt: Date(timeIntervalSince1970: 300))
        let groups = [
            SessionFileGroup(sessionID: SessionFileRegistry.unassignedSessionID, entries: [unassigned]),
            SessionFileGroup(sessionID: "s2", entries: [entryB]),
            SessionFileGroup(sessionID: "s1", entries: [entryA]),
        ]

        XCTAssertEqual(SessionFilePresentation.sessionTitle(customName: "  Mine  ", autoName: "Auto", title: "Title", sessionID: "s1"), "Mine")
        XCTAssertEqual(SessionFilePresentation.sessionTitle(customName: nil, autoName: "Auto", title: "Title", sessionID: "s1"), "Auto")
        XCTAssertEqual(SessionFilePresentation.sessionTitle(customName: nil, autoName: nil, title: "Title", sessionID: "s1"), "Title")
        XCTAssertEqual(SessionFilePresentation.sessionTitle(customName: nil, autoName: nil, title: nil, sessionID: "0f8fad5b-d9cb"), "0f8fad5b")
        XCTAssertEqual(SessionFilePresentation.shortSessionID("short"), "short")
        for source in SessionFileSource.allCases {
            XCTAssertFalse(SessionFilePresentation.sourceLabel(source).isEmpty)
        }
        XCTAssertFalse(SessionFilePresentation.unassignedTitle().isEmpty)
        XCTAssertEqual(SessionFilePresentation.sourceLabel(.attachment), ModeCopy.text(en: "Attachment", zhHans: "附件", zhHant: "附件"))

        // Ordering follows SessionStore's list first and keeps unassigned last.
        let ordered = SessionFilePresentation.orderedGroups(groups, sessionOrder: ["s1", "s2"])
        XCTAssertEqual(ordered.map(\.sessionID), ["s1", "s2", SessionFileRegistry.unassignedSessionID])

        // Filtering: query matching a session title keeps the whole group.
        let byTitle = SessionFilePresentation.filteredGroups(ordered, query: "Alpha Session") { $0 == "s1" ? "Alpha Session" : $0 }
        XCTAssertEqual(byTitle.map(\.sessionID), ["s1"])
        XCTAssertEqual(byTitle.first?.entries.map(\.name), ["alpha.txt"])

        // Query matching a file name or a source keeps only the matching entries.
        let byName = SessionFilePresentation.filteredGroups(ordered, query: "beta") { $0 }
        XCTAssertEqual(byName.map(\.sessionID), ["s2"])
        XCTAssertEqual(byName.first?.entries.map(\.name), ["beta.txt"])
        let bySource = SessionFilePresentation.filteredGroups(ordered, query: "attachment") { $0 }
        XCTAssertEqual(bySource.map(\.sessionID), ["s2"])
        XCTAssertTrue(SessionFilePresentation.filteredGroups(ordered, query: "no-such-file") { $0 }.isEmpty)
        XCTAssertEqual(SessionFilePresentation.filteredGroups(ordered, query: "   ") { $0 }.count, 3)
        XCTAssertTrue(SessionFilePresentation.matches(query: "", name: "a", sessionTitle: "b"))
        XCTAssertTrue(SessionFilePresentation.matches(query: "ALP", name: "alpha.txt", sessionTitle: "b"))
        XCTAssertFalse(SessionFilePresentation.matches(query: "zzz", name: "alpha.txt", sessionTitle: "b"))
    }
}
