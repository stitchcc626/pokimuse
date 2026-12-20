import XCTest
@testable import Poki

/// Batch 0 fixes for Backup (B0-F):
/// - GA-014: hashing and sandbox scanning stay bounded, never loading a whole file.
/// - GA-010: a restore that fails halfway puts back the sections it already wrote.
@MainActor
final class B0FTests: XCTestCase {
    private var temporary: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("B0FTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        suiteName = "B0FTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: temporary)
        defaults = nil
        temporary = nil
        suiteName = nil
    }

    private var moment: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    // MARK: GA-014 · bounded hashing and scanning

    /// The incremental hasher must agree with the one-shot digest for every chunk boundary,
    /// including the padding edges at 55/56/63/64/65 bytes.
    func testStreamingHasherMatchesOneShotDigestForEveryChunkSize() {
        var data = Data()
        for index in 0..<10_000 { data.append(UInt8(truncatingIfNeeded: index &* 31 &+ 7)) }
        let expected = BackupSHA256.hex(data)
        for size in [1, 2, 3, 7, 55, 56, 63, 64, 65, 127, 128, 1000, 4096, 20_000] {
            var hasher = BackupSHA256.Hasher()
            var offset = 0
            while offset < data.count {
                let end = min(offset + size, data.count)
                hasher.update(data.subdata(in: offset..<end))
                offset = end
            }
            XCTAssertEqual(hasher.finalizeHex(), expected, "chunk size \(size)")
        }
        var empty = BackupSHA256.Hasher()
        XCTAssertEqual(empty.finalizeHex(), BackupSHA256.hex(""))
    }

    func testFileHashMatchesWholeFileHash() throws {
        let url = temporary.appendingPathComponent("payload.bin")
        var data = Data()
        for index in 0..<300_000 { data.append(UInt8(truncatingIfNeeded: index &* 17 &+ 3)) }
        try data.write(to: url)
        XCTAssertEqual(try BackupSandbox.hash(fileAt: url), BackupSHA256.hex(data))
        XCTAssertEqual(try BackupSandbox.hash(fileAt: url, chunkSize: 7), BackupSHA256.hex(data))
    }

    /// A sandbox file can be far larger than anything a backup would list. The scan decides from
    /// the file size, so a huge file is skipped without ever being read into memory.
    func testScanSkipsAFileOverTheListingCap() throws {
        let rootURL = temporary.appendingPathComponent("sandbox", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try Data("small".utf8).write(to: rootURL.appendingPathComponent("small.txt"))
        let huge = rootURL.appendingPathComponent("huge.bin")
        _ = FileManager.default.createFile(atPath: huge.path, contents: nil)
        let handle = try FileHandle(forWritingTo: huge)
        // Sparse: the size is real to the scanner while the disk holds almost nothing.
        try handle.truncate(atOffset: UInt64(BackupSandbox.maxListedFileBytes) * 4 + 1)
        try handle.close()
        let root = try XCTUnwrap(BackupSandboxRoot(name: "sandbox", url: rootURL))
        let entries = BackupSandbox.scan(root: root, includeContents: true)
        XCTAssertEqual(entries.map(\.path), ["sandbox/small.txt"])
        XCTAssertEqual(entries.first?.sha256, BackupSHA256.hex("small"))
    }

    // MARK: GA-010 · a failed restore rolls back

    private final class FakeState {
        var memory: BackupValue?
        var goals: BackupValue?
        var sessions: [BackupValue] = []
        var plugins: [BackupPluginEntry] = []
        var failSessions = false
    }

    private func memoryFixture(note: String) -> BackupValue {
        .object([
            "schema": .string("poki.agent-backup/2"),
            "skills": .array([]),
            "notes": .array([.object(["id": .string("n1"), "text": .string(note), "by": .string("owner")])]),
        ])
    }

    private func goalsFixture() -> BackupValue {
        .array([.object(["id": .string("g1"), "title": .string("Ship alpha"), "progress": .number(30), "done": .bool(false)])])
    }

    private func sessionsFixture() -> [BackupValue] {
        [.object(["id": .string("s1"), "kind": .string("poki"), "title": .string("Tea order"), "updated": .string("2026-12-18T08:00:00Z"), "entries": .array([]), "calls": .array([])])]
    }

    private func makeEnvironment(_ state: FakeState, snapshots: URL) -> PokiMuseBackupEnvironment {
        var env = PokiMuseBackupEnvironment()
        env.appVersion = "0.1.0"
        env.defaults = defaults
        env.snapshotsDirectory = snapshots
        env.readMemory = { state.memory }
        env.writeMemory = { value, mode in
            if mode == .replace { state.memory = value; return "replaced" }
            var notes = state.memory?["notes"]?.arrayValue ?? []
            for note in value["notes"]?.arrayValue ?? [] where !notes.contains(where: { $0["text"] == note["text"] }) { notes.append(note) }
            if var merged = state.memory?.objectValue { merged["notes"] = .array(notes); state.memory = .object(merged) } else { state.memory = value }
            return "merged"
        }
        env.readMuseGoals = { state.goals }
        env.writeMuseGoals = { value, mode in
            if mode == .replace { state.goals = value; return value.arrayValue?.count ?? 0 }
            var existing = state.goals?.arrayValue ?? []
            let added = (value.arrayValue ?? []).filter { goal in !existing.contains { $0["id"] == goal["id"] } }
            existing.append(contentsOf: added)
            state.goals = .array(existing)
            return added.count
        }
        env.readSessions = { state.sessions }
        env.writeSessions = { values, _ in
            if state.failSessions { throw PokimuseBackupError.invalidContents("conversations refused") }
            state.sessions = values
            return BackupSessionRestoreOutcome(restored: values.count, failed: 0)
        }
        env.readPlugins = { state.plugins }
        env.writePlugins = { entries, _ in
            state.plugins = entries
            return BackupPluginRestoreOutcome(applied: entries.count, failed: 0, warnings: [])
        }
        return env
    }

    /// Replace writes Memory and Muse Goals first. When Conversations then fails, both must be
    /// back to what the phone had, not left as the backup had them.
    func testReplaceRestoreRollsBackMemoryAndGoalsWhenConversationsFail() throws {
        let state = FakeState()
        state.memory = memoryFixture(note: "current memory")
        state.goals = goalsFixture()
        state.sessions = sessionsFixture()
        let snapshots = temporary.appendingPathComponent("snapshots", isDirectory: true)
        let service = PokiMuseBackupService(environment: makeEnvironment(state, snapshots: snapshots))
        let exported = try service.export(includeSandboxContents: false, now: moment)

        state.memory = memoryFixture(note: "different memory")
        state.goals = .array([.object(["id": .string("g9"), "title": .string("Local goal")])])
        state.sessions = []
        let before = (state.memory, state.goals)
        state.failSessions = true

        XCTAssertThrowsError(try service.restore(exported.data, mode: .replace, now: moment)) { error in
            guard let backup = error as? PokimuseBackupError, case .invalidContents(let detail) = backup else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertTrue(detail.contains("conversations refused"), detail)
        }
        XCTAssertEqual(state.memory, before.0)
        XCTAssertEqual(state.goals, before.1)
    }

    /// Merge only adds, but a half-applied merge is still a half-applied change: the checkpoint
    /// puts Memory and Goals back exactly.
    func testMergeRestoreRollsBackWhenConversationsFail() throws {
        let state = FakeState()
        state.memory = memoryFixture(note: "current memory")
        state.goals = goalsFixture()
        state.sessions = sessionsFixture()
        let snapshots = temporary.appendingPathComponent("snapshots", isDirectory: true)
        let service = PokiMuseBackupService(environment: makeEnvironment(state, snapshots: snapshots))
        let exported = try service.export(includeSandboxContents: false, now: moment)

        state.memory = memoryFixture(note: "local memory")
        state.goals = .array([.object(["id": .string("g-local")])])
        let before = (state.memory, state.goals)
        state.failSessions = true

        XCTAssertThrowsError(try service.restore(exported.data, mode: .merge, now: moment))
        XCTAssertEqual(state.memory, before.0)
        XCTAssertEqual(state.goals, before.1)
    }

    // MARK: GA-010 · the conversation adapter restores before it removes

    /// Replace used to delete every conversation and then put the backup's copies back. It now
    /// restores first, so a newer local copy survives and the list is only pruned once every
    /// incoming conversation is in.
    func testReplaceRestoresBeforeRemovingAndKeepsANewerLocalCopy() throws {
        let folder = temporary.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let storeDefaults = try XCTUnwrap(UserDefaults(suiteName: "\(suiteName!).sessions"))
        defer { storeDefaults.removePersistentDomain(forName: "\(suiteName!).sessions") }
        let store = SessionStore(folder: folder, defaults: storeDefaults)

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func session(_ id: String, _ title: String, updated: Date) -> SavedSession {
            SavedSession(id: id, kind: .poki, client: nil, title: title, started: start, updated: updated, live: false, outcome: .done, entries: [], calls: [])
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try store.restore(try encoder.encode(session("shared", "Newer local", updated: start.addingTimeInterval(60))))

        func value(_ saved: SavedSession) throws -> BackupValue {
            try JSONDecoder().decode(BackupValue.self, from: encoder.encode(saved))
        }
        let values = [
            try value(session("shared", "Older backup", updated: start)),
            try value(session("from-backup", "Only in backup", updated: start)),
        ]
        let outcome = try PokiMuseBackupLive.restoreSessionValues(values, into: store, mode: .replace)
        XCTAssertEqual(outcome.restored, 2)
        XCTAssertEqual(outcome.failed, 0)
        XCTAssertEqual(store.sessions.first { $0.id == "shared" }?.title, "Newer local")
        XCTAssertEqual(store.sessions.first { $0.id == "from-backup" }?.title, "Only in backup")
    }

    // MARK: GA-014 · the background path is the same backup

    func testBackgroundExportMatchesTheSynchronousExport() async throws {
        let state = FakeState()
        state.memory = memoryFixture(note: "current memory")
        state.goals = goalsFixture()
        state.sessions = sessionsFixture()
        defaults.set("off", forKey: "pokiGlass")
        let snapshots = temporary.appendingPathComponent("snapshots", isDirectory: true)
        let service = PokiMuseBackupService(environment: makeEnvironment(state, snapshots: snapshots))
        let synchronous = try service.export(includeSandboxContents: true, now: moment)
        let background = try await service.exportInBackground(includeSandboxContents: true, now: moment)
        XCTAssertEqual(background, synchronous)
        let inspected = try await service.inspectInBackground(background.data)
        XCTAssertEqual(inspected, synchronous.summary)
    }
}