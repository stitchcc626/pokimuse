import XCTest
@testable import Poki

/// GA-011: a save, delete or trim that the disk refuses is kept for a retry and reported, instead
/// of disappearing inside a `try?`.
@MainActor
final class B0GTests: XCTestCase {
    private var env: IsolatedDefaultsSuite!
    private var folder: URL { env.folder! }
    private var defaults: UserDefaults { env.defaults }

    override func setUp() async throws {
        env = try IsolatedDefaultsSuite(prefix: "B0GTests", withFolder: true)
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
    }

    override func tearDown() async throws {
        if let env {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: env.folder!.path)
            env.tearDown()
        }
        env = nil
    }

    private func launch() -> SessionStore { SessionStore(folder: folder, defaults: defaults) }

    /// A conversation with two lines, so the voice save keeps it.
    private func saveVoice(_ store: SessionStore, id: String) {
        store.save(voice: id, started: Date(), lines: [
            VoiceLine(role: .you, text: "Find the lighthouse"),
            VoiceLine(role: .poki, text: "I’ll look for it."),
        ], live: false)
    }

    /// A plain file where the sessions folder should be: every write under it fails.
    private func blockTheFolder() throws {
        try FileManager.default.removeItem(at: folder)
        try Data("not a folder".utf8).write(to: folder)
    }

    private func unblockTheFolder() throws {
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func testFailedBatchSaveIsReportedAndRetriedWhenTheFolderIsWritableAgain() throws {
        try blockTheFolder()
        let store = launch()
        saveVoice(store, id: "unsaved")
        store.flush()
        XCTAssertEqual(store.unsaved, ["unsaved"], "a write that failed is kept, not swallowed")

        try unblockTheFolder()
        store.flush()
        XCTAssertEqual(store.unsaved, [], "the next flush retries it and clears the state")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("unsaved.json").path))
    }

    func testScopedFlushRetriesItsOwnFailedWrite() throws {
        try blockTheFolder()
        let store = launch()
        saveVoice(store, id: "scoped")
        store.flush(sessionID: "scoped")
        XCTAssertEqual(store.unsaved, ["scoped"])

        try unblockTheFolder()
        store.flush(sessionID: "scoped")
        XCTAssertEqual(store.unsaved, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("scoped.json").path))
    }

    func testDeleteThatCouldNotFinishIsRetriedAtTheNextLaunch() async throws {
        let store = launch()
        saveVoice(store, id: "deleted")
        store.flush()
        let url = folder.appendingPathComponent("deleted.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        // The folder refuses the removal, as a protected file does before the first unlock.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        store.delete("deleted")
        store.flush()
        XCTAssertEqual(defaults.stringArray(forKey: SessionStore.pendingDeletionsKey), ["deleted"],
                       "a failed delete is kept for the next launch")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let relaunched = launch()
        XCTAssertNil(relaunched.session("deleted"), "the deleted conversation is not listed again")
        relaunched.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "the next launch finishes the removal")
        let deadline = Date().addingTimeInterval(2)
        while defaults.stringArray(forKey: SessionStore.pendingDeletionsKey) != nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(defaults.stringArray(forKey: SessionStore.pendingDeletionsKey))
    }

    func testTrimKeepsAFailedRemovalForTheNextLaunch() throws {
        // One conversation over the limit, so the oldest is trimmed as the store loads.
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for i in 0...SessionStore.limit {
            let session = SavedSession(id: "s-\(i)", kind: .poki, client: nil, title: "s-\(i)", started: base,
                                        updated: base.addingTimeInterval(TimeInterval(i)), live: false, outcome: .done,
                                        entries: [], calls: [])
            try TestJSON.writeEncoded(session, to: folder.appendingPathComponent("s-\(i).json"))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)

        let store = launch()
        store.flush()
        XCTAssertEqual(store.sessions.count, SessionStore.limit)
        XCTAssertEqual(defaults.stringArray(forKey: SessionStore.pendingDeletionsKey), ["s-0"],
                       "the trimmed conversation whose file stayed is retried later")
    }
}
