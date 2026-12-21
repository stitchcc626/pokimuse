// PokimuseModesTests.swift — pokimuse
// Unit tests for the three home modes and the one-shot Auto decision (with sanitized reasons
// and heuristic fallback). No test touches the network.
import XCTest
@testable import Poki

@MainActor
final class PokimuseModesTests: XCTestCase {
    // MARK: Helpers

    private func makeStorage(_ prefix: String) throws -> IsolatedTestStorage {
        try IsolatedTestStorage(prefix: prefix)
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return true
    }

    // MARK: Preference and persistence

    func testDefaultPreferenceIsPokiAndMuseChoiceSurvivesRelaunch() throws {
        let storage = try makeStorage("modes-default")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki)

        controller.select(.muse)
        XCTAssertEqual(controller.preference, .muse)
        XCTAssertEqual(controller.active, .muse)
        XCTAssertEqual(storage.defaults.string(forKey: ModeController.Keys.preference), "muse")

        let relaunched = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        XCTAssertEqual(relaunched.preference, .muse)
        XCTAssertEqual(relaunched.active, .muse)
    }

    func testSelectingModesPersistsAndUpdatesActiveWithoutStartingAuto() throws {
        let storage = try makeStorage("modes-select")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        controller.select(.muse)
        XCTAssertEqual(controller.preference, .muse)
        XCTAssertEqual(controller.active, .muse)
        XCTAssertEqual(storage.defaults.string(forKey: ModeController.Keys.preference), "muse")
        XCTAssertFalse(controller.isDeciding, "Selecting Muse must not trigger an auto decision")
        XCTAssertNil(controller.decision)

        controller.select(.poki)
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertEqual(storage.defaults.string(forKey: ModeController.Keys.preference), "poki")

        controller.select(.muse)
        XCTAssertEqual(controller.preference, .muse)
        XCTAssertEqual(controller.active, .muse)
        XCTAssertEqual(storage.defaults.string(forKey: ModeController.Keys.preference), "muse")
    }

    // MARK: Auto decision

    func testModelDecisionIsAppliedPersistedAndLogged() async throws {
        let storage = try makeStorage("modes-auto-model")
        defer { try? storage.reset() }
        let reason = "先预览内置沙箱界面"
        let controller = ModeController(
            defaults: storage.defaults,
            modelAsk: { _ in "{\"mode\":\"muse\",\"reason\":\"\(reason)\"}" })
        controller.select(.auto)
        XCTAssertTrue(controller.isDeciding)
        let settled = await waitUntil { !controller.isDeciding }
        XCTAssertTrue(settled, "The stubbed model answer should settle the decision")
        XCTAssertEqual(controller.preference, .auto)
        XCTAssertEqual(controller.decision?.mode, .muse)
        XCTAssertEqual(controller.decision?.source, .model)
        XCTAssertEqual(controller.decision?.reason, reason)
        XCTAssertEqual(controller.active, .muse)
        XCTAssertNotNil(storage.defaults.data(forKey: ModeController.Keys.decision))
        XCTAssertTrue(AppLog.shared.lines.contains { $0.contains("auto decision: mode=muse") && $0.contains(reason) })

        // The stored decision is the starting mode on the next launch, before any model call.
        let relaunched = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        XCTAssertEqual(relaunched.preference, .auto)
        XCTAssertEqual(relaunched.active, .muse)
        XCTAssertEqual(relaunched.decision?.mode, .muse)
    }

    func testUnparseableModelReplyFallsBackToHeuristic() async throws {
        let storage = try makeStorage("modes-auto-fallback")
        defer { try? storage.reset() }
        let controller = ModeController(
            defaults: storage.defaults,
            modelAsk: { _ in "I am not sure what to pick." })
        controller.select(.auto)
        XCTAssertTrue(await waitUntil { !controller.isDeciding })
        XCTAssertEqual(controller.decision?.mode, .poki)
        XCTAssertEqual(controller.decision?.source, .heuristic)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertFalse(controller.decision?.reason.isEmpty ?? true)
        XCTAssertFalse(controller.decision?.reason.lowercased().contains("relay") ?? true)
        XCTAssertTrue(AppLog.shared.lines.contains { $0.contains("source=heuristic") })
    }

    func testHeuristicChoosesPokiWithoutAModel() {
        let decision = ModeDecision.heuristic()
        XCTAssertEqual(decision.mode, .poki)
        XCTAssertEqual(decision.source, .heuristic)
        XCTAssertFalse(decision.reason.isEmpty)
        XCTAssertFalse(decision.reason.lowercased().contains("relay"))
    }

    func testStartRunsTheAutoDecisionOncePerLaunch() async throws {
        let storage = try makeStorage("modes-auto-once")
        defer { try? storage.reset() }
        storage.defaults.set("auto", forKey: ModeController.Keys.preference)
        let counter = CallCounter()
        let controller = ModeController(
            defaults: storage.defaults,
            modelAsk: { _ in
                _ = counter.bump()
                return "{\"mode\":\"poki\",\"reason\":\"ok\"}"
            })
        controller.start()
        controller.start()
        XCTAssertTrue(await waitUntil { !controller.isDeciding })
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertEqual(controller.preference, .auto)
    }

    func testSelectingAnotherModeCancelsAnInFlightAutoDecision() async throws {
        let storage = try makeStorage("modes-auto-cancel")
        defer { try? storage.reset() }
        let gate = AsyncGate()
        let controller = ModeController(
            defaults: storage.defaults,
            modelAsk: { _ in
                await gate.wait()
                return "{\"mode\":\"muse\",\"reason\":\"late\"}"
            })
        controller.select(.auto)
        XCTAssertTrue(controller.isDeciding)
        controller.select(.poki)
        XCTAssertFalse(controller.isDeciding)
        gate.open()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertNil(storage.defaults.data(forKey: ModeController.Keys.decision))
    }

    // MARK: Parsing, privacy

    func testParseReadsModelJSONFromFencesAndProse() {
        let fenced = ModeDecision.parse("```json\n{\"mode\":\"muse\",\"reason\":\"先预览 Muse\"}\n```")
        XCTAssertEqual(fenced?.mode, .muse)
        XCTAssertEqual(fenced?.reason, "先预览 Muse")

        let prose = ModeDecision.parse("好的：{\"mode\":\"Poki\",\"reason\":\"\"}")
        XCTAssertEqual(prose?.mode, .poki)
        XCTAssertEqual(prose?.reason, "")

        XCTAssertEqual(ModeDecision.parse("muse")?.mode, .muse)
        XCTAssertNil(ModeDecision.parse("I cannot decide"))
        XCTAssertNil(ModeDecision.parse("{\"mode\":\"other\",\"reason\":\"x\"}"))
        XCTAssertNil(ModeDecision.parse(""))
        XCTAssertNil(ModeDecision.parse("{}"))
    }

    func testReasonSanitizerRedactsSecretsAndBoundsLength() {
        let raw = "用 sk-abc123456789 调模型，联系 me@example.com 或 13800138000，访问 http://192.168.1.2/x，token=abcd1234，" + String(repeating: "长", count: 100)
        let clean = ModeDecision.sanitizeReason(raw)
        XCTAssertFalse(clean.contains("sk-abc"))
        XCTAssertFalse(clean.contains("example.com"))
        XCTAssertFalse(clean.contains("13800138000"))
        XCTAssertFalse(clean.contains("192.168"))
        XCTAssertFalse(clean.contains("abcd1234"))
        XCTAssertFalse(clean.contains("\n"))
        XCTAssertLessThanOrEqual(clean.count, 61, "60 characters plus one ellipsis")
        XCTAssertFalse(clean.isEmpty)
        XCTAssertEqual(ModeDecision.sanitizeReason("   \n  "), "")
        XCTAssertEqual(ModeDecision.sanitizeReason("沙箱已就绪"), "沙箱已就绪")
    }

    func testDecisionPromptCarriesNoKeysOrPrivateContext() {
        let prompt = ModeDecision.prompt()
        XCTAssertTrue(prompt.contains("poki"))
        XCTAssertTrue(prompt.contains("muse"))
        XCTAssertTrue(prompt.contains("JSON"))
        XCTAssertFalse(prompt.lowercased().contains("relay"))
        XCTAssertFalse(prompt.contains("http://"))
        XCTAssertFalse(prompt.contains("https://"))
        XCTAssertFalse(prompt.contains("sk-"))
        XCTAssertTrue(ModeDecision.instructions.contains("must not contain any API key"))
    }
}

/// A lock-protected counter for async closures in tests.
private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func bump() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

/// One-shot gate so a test can hold an auto decision in flight and then release it.
private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters = []
        lock.unlock()
        for continuation in pending { continuation.resume() }
    }
}
