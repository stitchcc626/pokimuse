import XCTest
@testable import Poki

/// Backup & restore: format/version/SHA-256 checks, the settings allowlist, sandbox path safety,
/// replace and merge semantics, the automatic pre-restore snapshot, and round trips through the
/// real memory and conversation stores.
@MainActor
final class PokimuseBackupTests: XCTestCase {
    private var temporary: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("PokimuseBackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        suiteName = "PokimuseBackupTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: temporary)
        defaults = nil
    }

    // MARK: Fixtures

    private final class FakeState {
        var memory: BackupValue?
        var goals: BackupValue?
        var sessions: [BackupValue] = []
        var plugins: [BackupPluginEntry] = []
        var refuseMemory = false
    }

    private var moment: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    private func memoryFixture(note: String = "Owner likes oolong tea") -> BackupValue {
        .object([
            "schema": .string("poki.agent-backup/2"),
            "appRule": .number(1),
            "skills": .array([.object(["name": .string("Order tea"), "steps": .array([])])]),
            "pages": .array([]),
            "notes": .array([.object(["id": .string("n1"), "text": .string(note), "by": .string("owner")])]),
            "runs": .array([]),
        ])
    }

    private func goalsFixture() -> BackupValue {
        .array([
            .object(["id": .string("g1"), "title": .string("Ship alpha"), "progress": .number(30), "done": .bool(false)]),
            .object(["id": .string("g2"), "title": .string("Learn Swift"), "progress": .number(10), "done": .bool(true)]),
        ])
    }

    private func sessionsFixture() -> [BackupValue] {
        [
            .object(["id": .string("s1"), "kind": .string("poki"), "title": .string("Tea order"), "updated": .string("2026-12-18T08:00:00Z"), "entries": .array([]), "calls": .array([])]),
            .object(["id": .string("s2"), "kind": .string("agent"), "title": .string("Backup check"), "updated": .string("2026-12-18T09:00:00Z"), "entries": .array([]), "calls": .array([])]),
        ]
    }

    private func pluginsFixture() -> [BackupPluginEntry] {
        [
            BackupPluginEntry(id: "com.example.tea", name: "Tea Helper", version: "1.0.0", enabled: true, skills: ["Order tea"], manifestBase64: Data("{\"id\":\"com.example.tea\"}".utf8).base64EncodedString()),
            BackupPluginEntry(id: "com.example.notes", name: "Notes Helper", version: "0.2.0", enabled: false, skills: [], manifestBase64: Data("{\"id\":\"com.example.notes\"}".utf8).base64EncodedString()),
        ]
    }

    private func write(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func sandboxRoot() throws -> BackupSandboxRoot {
        let url = temporary.appendingPathComponent("sandbox", isDirectory: true)
        try write(url.appendingPathComponent("notes/hello.txt"), "hello sandbox")
        try write(url.appendingPathComponent("recipes/tea.md"), "oolong 90C")
        try write(url.appendingPathComponent("agent-api-key.txt"), "SENTINEL-FILE-KEY")
        try write(url.appendingPathComponent("pairing-copy.txt"), "SENTINEL-PAIRING")
        try write(url.appendingPathComponent(".hidden"), "SENTINEL-HIDDEN")
        try write(url.appendingPathComponent("logs/run.txt"), "SENTINEL-LOG-DIR")
        try write(url.appendingPathComponent("debug.log"), "SENTINEL-LOG-FILE")
        let big = url.appendingPathComponent("big.bin")
        try FileManager.default.createDirectory(at: big.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: big.path, contents: Data(repeating: 0x62, count: BackupSandbox.maxContentFileBytes + 10))
        try? FileManager.default.createSymbolicLink(at: url.appendingPathComponent("link.txt"), withDestinationURL: url.appendingPathComponent("notes/hello.txt"))
        return try XCTUnwrap(BackupSandboxRoot(name: "sandbox", url: url))
    }

    private func makeEnvironment(state: FakeState, root: BackupSandboxRoot?, snapshots: URL) -> PokiMuseBackupEnvironment {
        var env = PokiMuseBackupEnvironment()
        env.appVersion = "0.1.0"
        env.defaults = defaults
        env.snapshotsDirectory = snapshots
        if let root { env.sandboxRoots = [root] }
        env.readMemory = { state.memory }
        env.writeMemory = { value, mode in
            if state.refuseMemory { throw PokimuseBackupError.invalidContents("memory refused") }
            if mode == .replace { state.memory = value; return "replaced" }
            var notes = state.memory?["notes"]?.arrayValue ?? []
            for note in value["notes"]?.arrayValue ?? [] where !notes.contains(where: { $0["text"] == note["text"] }) { notes.append(note) }
            if var merged = state.memory?.objectValue {
                merged["notes"] = .array(notes)
                state.memory = .object(merged)
            } else {
                state.memory = value
            }
            return "merged"
        }
        env.readMuseGoals = { state.goals }
        env.writeMuseGoals = { value, mode in
            let incoming = value.arrayValue ?? []
            if mode == .replace { state.goals = value; return incoming.count }
            var existing = state.goals?.arrayValue ?? []
            var added = 0
            for goal in incoming where !existing.contains(where: { $0["id"] == goal["id"] }) { existing.append(goal); added += 1 }
            state.goals = .array(existing)
            return added
        }
        env.readSessions = { state.sessions }
        env.writeSessions = { values, mode in
            var outcome = BackupSessionRestoreOutcome()
            if mode == .replace { state.sessions = values; outcome.restored = values.count; return outcome }
            for value in values where !state.sessions.contains(where: { $0["id"] == value["id"] }) { state.sessions.append(value); outcome.restored += 1 }
            return outcome
        }
        env.readPlugins = { state.plugins }
        env.writePlugins = { entries, mode in
            var outcome = BackupPluginRestoreOutcome()
            for entry in entries {
                if let index = state.plugins.firstIndex(where: { $0.id == entry.id }) {
                    if mode == .replace { state.plugins[index] = entry; outcome.applied += 1 }
                } else {
                    state.plugins.append(entry)
                    outcome.applied += 1
                }
            }
            return outcome
        }
        return env
    }

    private func seed(_ state: FakeState) {
        state.memory = memoryFixture()
        state.goals = goalsFixture()
        state.sessions = sessionsFixture()
        state.plugins = pluginsFixture()
        defaults.set("off", forKey: "pokiGlass")
        defaults.set(22, forKey: "history.summaryDays")
    }

    // MARK: Crypto and value layer

    func testSHA256KnownVectors() {
        XCTAssertEqual(BackupSHA256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(BackupSHA256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(BackupSHA256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(BackupSHA256.hex(String(repeating: "a", count: 1_000_000)), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testBackupValueKeepsBooleansAndNumbersApart() throws {
        let raw = "{\"b\":true,\"a\":1,\"c\":0,\"d\":1.5,\"e\":[null,false,1],\"f\":\"x\"}"
        let value = try BackupValue.decode(from: Data(raw.utf8))
        XCTAssertEqual(value["a"]?.intValue, 1)
        XCTAssertNil(value["a"]?.boolValue)
        XCTAssertEqual(value["b"]?.boolValue, true)
        XCTAssertNil(value["b"]?.intValue)
        XCTAssertEqual(value["c"]?.intValue, 0)
        XCTAssertNil(value["c"]?.boolValue)
        XCTAssertEqual(String(decoding: try value.encoded(), as: UTF8.self), raw)
    }

    // MARK: Format

    func testEnvelopeRoundTripChecksumAndTamperDetection() throws {
        let payload = PokimuseBackupPayload(settings: ["pokiGlass": .string("off"), "history.retentionDays": .number(30)], memory: memoryFixture(), museGoals: goalsFixture(), sessions: sessionsFixture(), plugins: pluginsFixture(), sandbox: [])
        let data = try PokimuseBackupCodec.encode(payload, exportedAt: moment, appVersion: "0.1.0")
        let text = String(decoding: data, as: UTF8.self)
        let decoded = try PokimuseBackupCodec.decode(data)
        XCTAssertEqual(decoded.payload, payload)
        XCTAssertEqual(decoded.format, "pokimuse.backup")
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.exportedAt, "2027-01-15T08:00:00Z")
        XCTAssertTrue(decoded.checksum.hasPrefix("sha256:"))
        XCTAssertEqual(decoded.checksum.count, 71)
        XCTAssertTrue(text.contains("\n"))
        XCTAssertEqual(decoded.summary.memoryNotes, 1)
        XCTAssertEqual(decoded.summary.memorySkills, 1)
        XCTAssertEqual(decoded.summary.museGoals, 2)
        XCTAssertEqual(decoded.summary.sessions, 2)
        XCTAssertEqual(decoded.summary.plugins, 2)
        XCTAssertEqual(decoded.summary.settings, 2)
        XCTAssertEqual(try PokimuseBackupCodec.encode(payload, exportedAt: moment, appVersion: "0.1.0"), data)

        let tampered = Data(text.replacingOccurrences(of: "Owner likes oolong tea", with: "Owner likes green tea").utf8)
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(tampered)) { XCTAssertEqual($0 as? PokimuseBackupError, .checksumMismatch) }
        let tamperedChecksum = Data(text.replacingOccurrences(of: decoded.checksum, with: "sha256:" + String(repeating: "0", count: 64)).utf8)
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(tamperedChecksum)) { XCTAssertEqual($0 as? PokimuseBackupError, .checksumMismatch) }
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(Data(data.prefix(data.count / 2))))
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(Data("not json at all".utf8))) { XCTAssertEqual($0 as? PokimuseBackupError, .notABackup) }
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(Data())) { XCTAssertEqual($0 as? PokimuseBackupError, .notABackup) }
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(Data("{\"format\":\"other\",\"schemaVersion\":1}".utf8))) { XCTAssertEqual($0 as? PokimuseBackupError, .notABackup) }
    }

    func testRejectsFutureVersionAndOversizedFiles() {
        let future = Data("{\"format\":\"pokimuse.backup\",\"schemaVersion\":2,\"payload\":{}}".utf8)
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(future)) { XCTAssertEqual($0 as? PokimuseBackupError, .unsupportedVersion(2)) }
        let zero = Data("{\"format\":\"pokimuse.backup\",\"schemaVersion\":0,\"payload\":{}}".utf8)
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(zero)) { XCTAssertEqual($0 as? PokimuseBackupError, .unsupportedVersion(0)) }
        let big = Data(count: PokimuseBackupCodec.maxFileBytes + 1)
        XCTAssertThrowsError(try PokimuseBackupCodec.decode(big)) {
            XCTAssertEqual($0 as? PokimuseBackupError, .tooLarge(bytes: PokimuseBackupCodec.maxFileBytes + 1, limit: PokimuseBackupCodec.maxFileBytes))
        }
    }

    // MARK: Allowlist

    func testSettingsAllowlistExcludesSecretsAndVaultKeys() {
        for allowed in ["pokiGlass", "pokiSystemIcons", "pokiResetTips", "pokiMoodCycle", "senses.learnHabits", "senses.suggests", "senses.agentAsks", "history.enabled", "history.listMode", "history.retentionDays", "history.summaryDays", "history.storageMegabytes", "background.askedAlways", "loopback.cellularAsked"] {
            XCTAssertTrue(BackupSettingsPolicy.isExportable(allowed), allowed)
        }
        for denied in ["pokiAppleID", "chat.customURL", "chat.model.custom", "chat.provider", "chatEngine", "relayAddress", "relayEnabled", "settings.v1", "connectors.accounts", "connectors.custom", "pokiDraft", "voice.model", "voice.gemini.enabled", "senses.insightModel", "history.included", "history.excluded", "pokiProbeModel", "some.apiKey", "auth.token", "pairing.plist"] {
            XCTAssertFalse(BackupSettingsPolicy.isExportable(denied), denied)
        }

        defaults.set("off", forKey: "pokiGlass")
        defaults.set(false, forKey: "senses.agentAsks")
        defaults.set(30, forKey: "history.retentionDays")
        defaults.set("SENTINEL-APPLE-ID", forKey: "pokiAppleID")
        defaults.set("https://example.invalid/?key=SENTINEL-CHAT-URL", forKey: "chat.customURL")
        defaults.set("SENTINEL-RELAY", forKey: "relayAddress")
        defaults.set("SENTINEL-DRAFT", forKey: "pokiDraft")
        defaults.set("SENTINEL-VAULT", forKey: "settings.v1")
        defaults.set(Data("SENTINEL-ACCOUNTS".utf8), forKey: "connectors.accounts")
        let exported = BackupSettingsPolicy.export(from: defaults)
        XCTAssertEqual(Set(exported.keys), ["pokiGlass", "senses.agentAsks", "history.retentionDays"])
        XCTAssertEqual(exported["history.retentionDays"], .number(30))
        XCTAssertEqual(exported["senses.agentAsks"], .bool(false))

        let applied = BackupSettingsPolicy.apply(["pokiAppleID": .string("evil"), "relayAddress": .string("evil"), "pokiGlass": .number(3), "pokiMoodCycle": .string("calm")], to: defaults, mode: .merge)
        XCTAssertEqual(applied, 1)
        XCTAssertEqual(defaults.string(forKey: "pokiAppleID"), "SENTINEL-APPLE-ID")
        XCTAssertEqual(defaults.string(forKey: "pokiMoodCycle"), "calm")
        XCTAssertEqual(defaults.string(forKey: "pokiGlass"), "off")

        XCTAssertEqual(BackupSettingsPolicy.apply(["pokiGlass": .string("still")], to: defaults, mode: .replace), 1)
        XCTAssertNil(defaults.object(forKey: "senses.agentAsks"))
        XCTAssertNil(defaults.object(forKey: "history.retentionDays"))
        XCTAssertNil(defaults.object(forKey: "pokiMoodCycle"))
        XCTAssertEqual(defaults.string(forKey: "pokiAppleID"), "SENTINEL-APPLE-ID")
        XCTAssertEqual(defaults.string(forKey: "relayAddress"), "SENTINEL-RELAY")
    }

    // MARK: Service round trips

    func testExportOmitsSentinelsAndRoundTripsThroughReplace() throws {
        let state = FakeState()
        seed(state)
        let root = try sandboxRoot()
        let snapshots = temporary.appendingPathComponent("snapshots", isDirectory: true)
        let service = PokiMuseBackupService(environment: makeEnvironment(state: state, root: root, snapshots: snapshots))
        defaults.set("SENTINEL-APPLE-ID", forKey: "pokiAppleID")
        defaults.set("https://example.invalid/?key=SENTINEL-CHAT-URL", forKey: "chat.customURL")
        defaults.set("SENTINEL-RELAY", forKey: "relayAddress")
        defaults.set("SENTINEL-DRAFT", forKey: "pokiDraft")
        defaults.set("SENTINEL-VAULT", forKey: "settings.v1")
        defaults.set(Data("SENTINEL-ACCOUNTS".utf8), forKey: "connectors.accounts")

        let exported = try service.export(includeSandboxContents: true, now: moment)
        XCTAssertEqual(exported.filename, "pokimuse-backup-20270115-080000.json")
        let text = String(decoding: exported.data, as: UTF8.self)
        for sentinel in ["SENTINEL-APPLE-ID", "SENTINEL-CHAT-URL", "SENTINEL-RELAY", "SENTINEL-DRAFT", "SENTINEL-VAULT", "SENTINEL-ACCOUNTS", "SENTINEL-FILE-KEY", "SENTINEL-PAIRING", "SENTINEL-HIDDEN", "SENTINEL-LOG"] {
            XCTAssertFalse(text.contains(sentinel), sentinel)
        }
        for key in ["pokiAppleID", "relayAddress", "connectors.accounts", "settings.v1", "pokiDraft", "chat.customURL"] {
            XCTAssertFalse(text.contains(key), key)
        }
        XCTAssertEqual(try service.inspect(exported.data), exported.summary)
        let manifestOnly = try service.export(includeSandboxContents: false, now: moment)
        XCTAssertEqual(manifestOnly.summary, service.currentSummary(now: moment))
        XCTAssertEqual(manifestOnly.summary.sandboxFilesWithContent, 0)
        XCTAssertEqual(exported.summary.sandboxFilesWithContent, 2)

        let originalMemory = state.memory, originalGoals = state.goals, originalSessions = state.sessions, originalPlugins = state.plugins
        state.memory = memoryFixture(note: "WIPED")
        state.goals = .array([])
        state.sessions = []
        state.plugins = []
        defaults.removeObject(forKey: "pokiGlass")
        defaults.set("changed", forKey: "pokiMoodCycle")
        try FileManager.default.removeItem(at: root.url.appendingPathComponent("notes/hello.txt"))
        try write(root.url.appendingPathComponent("recipes/tea.md"), "CHANGED")

        let report = try service.restore(exported.data, mode: .replace, now: moment)
        XCTAssertEqual(report.snapshotFilename, "pre-restore-20270115-080000.json")
        let snapshotURL = snapshots.appendingPathComponent(try XCTUnwrap(report.snapshotFilename))
        let snapshot = try PokimuseBackupCodec.decode(try Data(contentsOf: snapshotURL))
        XCTAssertEqual(snapshot.payload.settings["pokiMoodCycle"], .string("changed"))
        XCTAssertTrue(snapshot.payload.sandbox.contains { $0.path == "sandbox/recipes/tea.md" && $0.contentBase64 == Data("CHANGED".utf8).base64EncodedString() })
        XCTAssertEqual(state.memory, originalMemory)
        XCTAssertEqual(state.goals, originalGoals)
        XCTAssertEqual(state.sessions, originalSessions)
        XCTAssertEqual(state.plugins, originalPlugins)
        XCTAssertEqual(defaults.string(forKey: "pokiGlass"), "off")
        XCTAssertEqual(defaults.integer(forKey: "history.summaryDays"), 22)
        XCTAssertNil(defaults.object(forKey: "pokiMoodCycle"))
        XCTAssertEqual(defaults.string(forKey: "pokiAppleID"), "SENTINEL-APPLE-ID")
        XCTAssertEqual(defaults.string(forKey: "relayAddress"), "SENTINEL-RELAY")
        XCTAssertEqual(try String(contentsOf: root.url.appendingPathComponent("notes/hello.txt"), encoding: .utf8), "hello sandbox")
        XCTAssertEqual(try String(contentsOf: root.url.appendingPathComponent("recipes/tea.md"), encoding: .utf8), "oolong 90C")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.url.appendingPathComponent("agent-api-key.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.url.appendingPathComponent("pairing-copy.txt").path))
        XCTAssertEqual(report.settingsRestored, 2)
        XCTAssertEqual(report.museGoalsRestored, 2)
        XCTAssertEqual(report.sessionsRestored, 2)
        XCTAssertEqual(report.pluginsRestored, 2)
        XCTAssertEqual(report.sandboxFilesWritten, 2)
        XCTAssertEqual(report.sandboxFilesSkipped, 0)
    }

    func testMergeKeepsLocalDataAndAddsMissing() throws {
        let state = FakeState()
        seed(state)
        let root = try sandboxRoot()
        let snapshots = temporary.appendingPathComponent("snapshots", isDirectory: true)
        let service = PokiMuseBackupService(environment: makeEnvironment(state: state, root: root, snapshots: snapshots))
        let exported = try service.export(includeSandboxContents: true, now: moment)

        state.memory = memoryFixture(note: "Local note")
        state.goals = .array([.object(["id": .string("g-local"), "title": .string("Local goal"), "progress": .number(5), "done": .bool(false)])])
        state.sessions = [.object(["id": .string("s-local"), "kind": .string("poki"), "title": .string("Local chat"), "updated": .string("2026-12-18T10:00:00Z"), "entries": .array([]), "calls": .array([])])]
        state.plugins = [pluginsFixture()[0]]
        defaults.set("on", forKey: "pokiGlass")
        try write(root.url.appendingPathComponent("notes/hello.txt"), "LOCAL EDIT")

        let report = try service.restore(exported.data, mode: .merge, now: moment)
        XCTAssertNil(report.snapshotFilename)
        let notes = state.memory?["notes"]?.arrayValue ?? []
        XCTAssertTrue(notes.contains { $0["text"] == .string("Local note") })
        XCTAssertTrue(notes.contains { $0["text"] == .string("Owner likes oolong tea") })
        XCTAssertEqual(state.goals?.arrayValue?.count, 3)
        XCTAssertTrue(state.goals?.arrayValue?.contains { $0["id"] == .string("g-local") } == true)
        XCTAssertEqual(state.sessions.count, 3)
        XCTAssertTrue(state.sessions.contains { $0["id"] == .string("s-local") })
        XCTAssertTrue(state.sessions.contains { $0["id"] == .string("s2") })
        XCTAssertEqual(state.plugins.count, 2)
        XCTAssertTrue(state.plugins.contains { $0.id == "com.example.notes" })
        XCTAssertEqual(try String(contentsOf: root.url.appendingPathComponent("notes/hello.txt"), encoding: .utf8), "LOCAL EDIT")
        XCTAssertEqual(defaults.string(forKey: "pokiGlass"), "off")
        XCTAssertEqual(report.sandboxFilesSkipped, 2)
        XCTAssertEqual(report.sandboxFilesWritten, 0)
    }

    func testCorruptFileOrFailedSnapshotNeverChangesData() throws {
        let state = FakeState()
        seed(state)
        let root = try sandboxRoot()
        let snapshots = temporary.appendingPathComponent("snapshots", isDirectory: true)
        let env = makeEnvironment(state: state, root: root, snapshots: snapshots)
        let service = PokiMuseBackupService(environment: env)
        let exported = try service.export(includeSandboxContents: true, now: moment)
        let text = String(decoding: exported.data, as: UTF8.self)
        let before = (state.memory, state.goals, state.sessions, state.plugins, defaults.string(forKey: "pokiGlass"))

        let tampered = Data(text.replacingOccurrences(of: "Owner likes oolong tea", with: "TAMPERED").utf8)
        XCTAssertThrowsError(try service.restore(tampered, mode: .replace, now: moment)) { XCTAssertEqual($0 as? PokimuseBackupError, .checksumMismatch) }
        XCTAssertEqual(state.memory, before.0)
        XCTAssertEqual(state.goals, before.1)
        XCTAssertEqual(state.sessions, before.2)
        XCTAssertEqual(state.plugins, before.3)
        XCTAssertEqual(defaults.string(forKey: "pokiGlass"), before.4)

        XCTAssertThrowsError(try service.restore(Data(exported.data.prefix(exported.data.count / 3)), mode: .replace, now: moment))
        XCTAssertEqual(state.memory, before.0)
        XCTAssertEqual(state.goals, before.1)
        XCTAssertEqual(state.sessions, before.2)
        XCTAssertEqual(defaults.string(forKey: "pokiGlass"), before.4)

        let blocker = temporary.appendingPathComponent("snapshot-blocker")
        try write(blocker, "a file, not a directory")
        var brokenEnv = env
        brokenEnv.snapshotsDirectory = blocker
        let broken = PokiMuseBackupService(environment: brokenEnv)
        XCTAssertThrowsError(try broken.restore(exported.data, mode: .replace, now: moment)) { error in
            guard case .snapshotFailed = error as? PokimuseBackupError else { return XCTFail("expected snapshotFailed, got \(error)") }
        }
        XCTAssertEqual(state.memory, before.0)
        XCTAssertEqual(state.goals, before.1)
        XCTAssertEqual(state.sessions, before.2)
        XCTAssertEqual(defaults.string(forKey: "pokiGlass"), before.4)

        let refusingState = FakeState()
        refusingState.memory = before.0
        refusingState.goals = before.1
        refusingState.sessions = before.2
        refusingState.plugins = before.3
        refusingState.refuseMemory = true
        let refusing = PokiMuseBackupService(environment: makeEnvironment(state: refusingState, root: root, snapshots: snapshots))
        XCTAssertThrowsError(try refusing.restore(exported.data, mode: .replace, now: moment))
        XCTAssertEqual(refusingState.goals, before.1)
        XCTAssertEqual(refusingState.sessions, before.2)
        XCTAssertEqual(refusingState.plugins, before.3)
    }

    // MARK: Sandbox safety

    func testSandboxRejectsTraversalSymlinksAndOversizedContent() throws {
        let root = try sandboxRoot()
        let scanned = BackupSandbox.scan(root: root, includeContents: true)
        XCTAssertEqual(scanned.map(\.path), ["sandbox/big.bin", "sandbox/notes/hello.txt", "sandbox/recipes/tea.md"])
        XCTAssertEqual(scanned.first { $0.path == "sandbox/notes/hello.txt" }?.contentBase64, Data("hello sandbox".utf8).base64EncodedString())
        XCTAssertNil(scanned.first { $0.path == "sandbox/big.bin" }?.contentBase64)
        XCTAssertEqual(scanned.first { $0.path == "sandbox/notes/hello.txt" }?.sha256, BackupSHA256.hex("hello sandbox"))
        XCTAssertTrue(BackupSandbox.scan(root: root, includeContents: false).allSatisfy { $0.contentBase64 == nil })
        XCTAssertNil(BackupSandboxRoot(name: "../evil", url: root.url))
        XCTAssertNil(BackupSandboxRoot(name: "a/b", url: root.url))

        let outside = temporary.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.url.appendingPathComponent("escape"), withDestinationURL: outside)
        let content = Data("pwn".utf8).base64EncodedString()
        func entry(_ path: String, _ base64: String? = nil) -> BackupSandboxEntry {
            BackupSandboxEntry(path: path, size: 3, modifiedAt: "", sha256: "", contentBase64: base64 ?? content)
        }
        let hostile: [BackupSandboxEntry] = [
            entry("sandbox/../escape.txt"),
            entry("sandbox/notes/../../escape2.txt"),
            entry("/tmp/escape3.txt"),
            entry("other/escape4.txt"),
            entry("sandbox\\..\\escape5.txt"),
            entry("sandbox/escape/escape6.txt"),
            entry("sandbox/notes/hello.txt", Data(repeating: 1, count: BackupSandbox.maxContentFileBytes + 1).base64EncodedString()),
        ]
        let result = BackupSandbox.restore(entries: hostile, roots: [root], mode: .replace)
        XCTAssertEqual(result.written, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.appendingPathComponent("escape.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.appendingPathComponent("escape2.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("escape6.txt").path))
        XCTAssertTrue(result.warnings.contains { $0.contains("unsafe path") })
        XCTAssertTrue(result.warnings.contains { $0.contains("symbolic link") })
        XCTAssertTrue(result.warnings.contains { $0.contains("oversized") })
        XCTAssertFalse(BackupSandbox.isSafeRelativePath("sandbox//x"))
        XCTAssertFalse(BackupSandbox.isSafeRelativePath("sandbox/./x"))
        XCTAssertTrue(BackupSandbox.isSafeRelativePath("sandbox/notes/hello.txt"))
    }

    func testManifestOnlyBackupWritesNoSandboxFiles() throws {
        let state = FakeState()
        seed(state)
        let root = try sandboxRoot()
        let snapshots = temporary.appendingPathComponent("snapshots", isDirectory: true)
        let service = PokiMuseBackupService(environment: makeEnvironment(state: state, root: root, snapshots: snapshots))
        let exported = try service.export(includeSandboxContents: false, now: moment)
        var payload = try PokimuseBackupCodec.decode(exported.data).payload
        payload.sandbox = payload.sandbox.map { var entry = $0; entry.contentBase64 = nil; return entry }
        let data = try PokimuseBackupCodec.encode(payload, exportedAt: moment, appVersion: "0.1.0")
        let before = try String(contentsOf: root.url.appendingPathComponent("notes/hello.txt"), encoding: .utf8)
        let report = try service.restore(data, mode: .replace, now: moment)
        XCTAssertEqual(report.sandboxFilesWritten, 0)
        XCTAssertTrue(report.warnings.contains { $0.contains("without their contents") })
        XCTAssertEqual(try String(contentsOf: root.url.appendingPathComponent("notes/hello.txt"), encoding: .utf8), before)
        let reportMerge = try service.restore(data, mode: .merge, now: moment)
        XCTAssertEqual(reportMerge.sandboxFilesWritten, 0)
    }

    // MARK: Live store adapters (no shared singletons touched)

    func testMemoryAdapterRoundTripsThroughSkillStoreAndRefusesBadDataBeforeClearing() throws {
        let source = RoutineStore(url: nil)
        XCTAssertNotNil(source.remember("Owner likes oolong tea", by: RoutineStore.owner))
        XCTAssertNotNil(source.remember("Mom is Mama", by: RoutineStore.owner))
        let value = try PokiMuseBackupLive.memoryValue(from: source)
        XCTAssertEqual(value["notes"]?.arrayValue?.count, 2)

        let payload = PokimuseBackupPayload(settings: [:], memory: value, museGoals: nil, sessions: [], plugins: [], sandbox: [])
        let data = try PokimuseBackupCodec.encode(payload, exportedAt: moment, appVersion: "0.1.0")
        let restored = try XCTUnwrap(try PokimuseBackupCodec.decode(data).payload.memory)

        let target = RoutineStore(url: nil)
        XCTAssertNotNil(target.remember("Old local note", by: RoutineStore.owner))
        _ = try PokiMuseBackupLive.restoreMemoryValue(restored, into: target, mode: .replace)
        XCTAssertEqual(Set(target.notes.map(\.text)), ["Owner likes oolong tea", "Mom is Mama"])

        let mergeTarget = RoutineStore(url: nil)
        XCTAssertNotNil(mergeTarget.remember("Old local note", by: RoutineStore.owner))
        _ = try PokiMuseBackupLive.restoreMemoryValue(restored, into: mergeTarget, mode: .merge)
        XCTAssertEqual(Set(mergeTarget.notes.map(\.text)), ["Old local note", "Owner likes oolong tea", "Mom is Mama"])

        let bad = BackupValue.object(["schema": .string("poki.agent-backup/999"), "skills": .array([]), "notes": .array([])])
        XCTAssertThrowsError(try PokiMuseBackupLive.restoreMemoryValue(bad, into: mergeTarget, mode: .replace))
        XCTAssertEqual(Set(mergeTarget.notes.map(\.text)), ["Old local note", "Owner likes oolong tea", "Mom is Mama"])
    }

    func testSessionAdapterRoundTripsAndReplaceValidatesFirst() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_100)
        let session = SavedSession(
            id: "session-round-trip",
            kind: .poki,
            client: nil,
            title: "Tea order",
            started: start,
            updated: start,
            live: false,
            outcome: .done,
            entries: [ChatEntry(.you("Order tea", delivered: true)), ChatEntry(.poki("Ordered"))],
            calls: []
        )
        let folderA = temporary.appendingPathComponent("sessions-a", isDirectory: true)
        let folderB = temporary.appendingPathComponent("sessions-b", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(session).write(to: folderA.appendingPathComponent("\(session.id).json"))

        let defaultsA = try XCTUnwrap(UserDefaults(suiteName: "\(suiteName!).sessions.a"))
        let defaultsB = try XCTUnwrap(UserDefaults(suiteName: "\(suiteName!).sessions.b"))
        defer {
            defaultsA.removePersistentDomain(forName: "\(suiteName!).sessions.a")
            defaultsB.removePersistentDomain(forName: "\(suiteName!).sessions.b")
        }
        let storeA = SessionStore(folder: folderA, defaults: defaultsA)
        let storeB = SessionStore(folder: folderB, defaults: defaultsB)
        let values = PokiMuseBackupLive.sessionValues(from: storeA)
        XCTAssertEqual(values.count, 1)

        let outcome = try PokiMuseBackupLive.restoreSessionValues(values, into: storeB, mode: .replace)
        XCTAssertEqual(outcome.restored, 1)
        XCTAssertEqual(outcome.failed, 0)
        XCTAssertEqual(storeB.sessions.map(\.id), ["session-round-trip"])
        XCTAssertEqual(storeB.sessions.first?.title, "Tea order")
        XCTAssertEqual(storeB.sessions.first?.entries.count, 2)
        XCTAssertEqual(storeB.sessions.first?.live, false)

        let bad = BackupValue.object(["id": .string("broken"), "kind": .string("poki"), "title": .string("Broken"), "updated": .string("not-a-date")])
        XCTAssertThrowsError(try PokiMuseBackupLive.restoreSessionValues([bad], into: storeB, mode: .replace))
        XCTAssertEqual(storeB.sessions.map(\.id), ["session-round-trip"])
    }

    func testMuseGoalAdapterRoundTripsAndPluginEntryCarriesNoIdentity() throws {
        let goal = MuseGoal(id: UUID(), title: "Ship alpha", detail: "Backup & restore", progress: 40, done: false, due: nil, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let value = try PokiMuseBackupLive.museGoalValue([goal])
        XCTAssertEqual(try PokiMuseBackupLive.museGoals(from: value), [goal])
        XCTAssertEqual(try PokiMuseBackupLive.museGoals(from: .array([])), [])

        let entry = BackupPluginEntry(id: "com.example.tea", name: "Tea Helper", version: "1.0.0", enabled: true, skills: ["Order tea"], manifestBase64: Data("{\"id\":\"com.example.tea\"}".utf8).base64EncodedString())
        let text = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        for secretKey in ["identity", "\"token\":", "accessToken", "refreshToken", "clientSecret", "password", "apiKey"] {
            XCTAssertFalse(text.contains(secretKey), secretKey)
        }
        XCTAssertTrue(BackupPluginEntry.isValidID("com.example.tea"))
        XCTAssertTrue(BackupPluginEntry.isValidID("a_b-c.d"))
        for unsafe in ["../../escape", "a/b", ".hidden", "a..b", "a b", "", String(repeating: "a", count: 65)] {
            XCTAssertFalse(BackupPluginEntry.isValidID(unsafe), unsafe)
        }
    }
}
