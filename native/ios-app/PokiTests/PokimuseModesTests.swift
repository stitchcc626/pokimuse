// PokimuseModesTests.swift — pokimuse 0.1.0-alpha
// Unit tests for the three home modes, the one-shot Auto decision (with sanitized reasons and
// heuristic fallback), the relay address policy/health check, the bundled Muse asset server,
// and the navigation whitelist. No test touches the network or a real relay.
import XCTest
@testable import Poki

@MainActor
final class PokimuseModesTests: XCTestCase {
    // MARK: Helpers

    private func makeStorage(_ prefix: String) throws -> IsolatedTestStorage {
        try IsolatedTestStorage(prefix: prefix)
    }

    private func unreachableProbe() -> ModeRelayProbe {
        { _ in RelayProbeOutcome(reachable: false, version: nil, detail: "offline") }
    }

    private func reachableProbe(_ version: String = "9.9.9") -> ModeRelayProbe {
        { _ in RelayProbeOutcome(reachable: true, version: version, detail: "nanoMuse \(version)") }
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
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil }, relayProbe: unreachableProbe())
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertFalse(controller.showsMuse)
        XCTAssertEqual(controller.relayStatus, .notConfigured)

        controller.select(.muse)
        XCTAssertEqual(controller.preference, .muse)
        XCTAssertEqual(controller.active, .muse)
        XCTAssertTrue(controller.showsMuse)
        XCTAssertEqual(storage.defaults.string(forKey: ModeController.Keys.preference), "muse")

        let relaunched = ModeController(defaults: storage.defaults, modelAsk: { _ in nil }, relayProbe: unreachableProbe())
        XCTAssertEqual(relaunched.preference, .muse)
        XCTAssertEqual(relaunched.active, .muse)
        XCTAssertTrue(relaunched.showsMuse)
    }

    func testReturningToPokiHidesMuseForTheSessionAndTappingMuseReopensIt() throws {
        let storage = try makeStorage("modes-hide")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil }, relayProbe: unreachableProbe())
        controller.select(.muse)
        controller.hideMuseForNow()
        XCTAssertFalse(controller.showsMuse)
        XCTAssertEqual(controller.preference, .muse, "Leaving Muse for now does not change the saved preference")
        XCTAssertEqual(controller.active, .muse)
        XCTAssertFalse(controller.homeCaption.isEmpty, "The home page explains how to reopen Muse")

        controller.select(.muse)
        XCTAssertTrue(controller.showsMuse)
        controller.select(.poki)
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertFalse(controller.showsMuse)
    }

    // MARK: Auto decision

    func testModelDecisionIsAppliedPersistedAndLogged() async throws {
        let storage = try makeStorage("modes-auto-model")
        defer { try? storage.reset() }
        let reason = "先预览内置沙箱界面"
        let controller = ModeController(
            defaults: storage.defaults,
            modelAsk: { _ in "{\"mode\":\"muse\",\"reason\":\"\(reason)\"}" },
            relayProbe: unreachableProbe())
        controller.select(.auto)
        XCTAssertTrue(controller.isDeciding)
        let settled = await waitUntil { !controller.isDeciding }
        XCTAssertTrue(settled, "The stubbed model answer should settle the decision")
        XCTAssertEqual(controller.preference, .auto)
        XCTAssertEqual(controller.decision?.mode, .muse)
        XCTAssertEqual(controller.decision?.source, .model)
        XCTAssertEqual(controller.decision?.reason, reason)
        XCTAssertEqual(controller.active, .muse)
        XCTAssertTrue(controller.showsMuse, "Auto enters the chosen mode by default")
        XCTAssertNotNil(storage.defaults.data(forKey: ModeController.Keys.decision))
        XCTAssertTrue(AppLog.shared.lines.contains { $0.contains("auto decision: mode=muse") && $0.contains(reason) })

        // The stored decision is the starting mode on the next launch, before any model call.
        let relaunched = ModeController(defaults: storage.defaults, modelAsk: { _ in nil }, relayProbe: unreachableProbe())
        XCTAssertEqual(relaunched.preference, .auto)
        XCTAssertEqual(relaunched.active, .muse)
        XCTAssertEqual(relaunched.decision?.mode, .muse)
        XCTAssertTrue(relaunched.showsMuse)
    }

    func testUnparseableModelReplyFallsBackToHeuristicUsingRelayReachability() async throws {
        let storage = try makeStorage("modes-auto-fallback")
        defer { try? storage.reset() }
        let controller = ModeController(
            defaults: storage.defaults,
            modelAsk: { _ in "I am not sure what to pick." },
            relayProbe: reachableProbe())
        XCTAssertTrue(controller.setRelayURL("http://127.0.0.1:8765"))
        XCTAssertTrue(await waitUntil { controller.relayStatus == .reachable(version: "9.9.9") })

        controller.select(.auto)
        XCTAssertTrue(await waitUntil { !controller.isDeciding })
        XCTAssertEqual(controller.decision?.mode, .muse)
        XCTAssertEqual(controller.decision?.source, .heuristic)
        XCTAssertEqual(controller.active, .muse)
        XCTAssertFalse(controller.decision?.reason.isEmpty ?? true)
        XCTAssertTrue(AppLog.shared.lines.contains { $0.contains("source=heuristic") })
    }

    func testHeuristicChoosesPokiWithoutReachableRelay() async throws {
        let storage = try makeStorage("modes-auto-poki")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil }, relayProbe: unreachableProbe())
        controller.select(.auto)
        XCTAssertTrue(await waitUntil { !controller.isDeciding })
        XCTAssertEqual(controller.decision?.mode, .poki)
        XCTAssertEqual(controller.decision?.source, .heuristic)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertFalse(controller.showsMuse)

        XCTAssertEqual(ModeDecision.heuristic(relayConfigured: false, relayReachable: false).mode, .poki)
        XCTAssertEqual(ModeDecision.heuristic(relayConfigured: true, relayReachable: false).mode, .poki)
        XCTAssertEqual(ModeDecision.heuristic(relayConfigured: true, relayReachable: true).mode, .muse)
        XCTAssertEqual(ModeDecision.heuristic(relayConfigured: false, relayReachable: true).mode, .poki)
        XCTAssertEqual(ModeDecision.heuristic(relayConfigured: true, relayReachable: true).source, .heuristic)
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
            },
            relayProbe: unreachableProbe())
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
            },
            relayProbe: unreachableProbe())
        controller.select(.auto)
        XCTAssertTrue(controller.isDeciding)
        controller.select(.poki)
        XCTAssertFalse(controller.isDeciding)
        gate.open()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertFalse(controller.showsMuse, "A late model answer must not pull the user into Muse")
        XCTAssertNil(storage.defaults.data(forKey: ModeController.Keys.decision))
    }

    // MARK: Parsing, privacy

    func testParseReadsModelJSONFromFencesAndProse() {
        let fenced = ModeDecision.parse("```json\n{\"mode\":\"muse\",\"reason\":\"已配置 Relay，优先预览 Muse\"}\n```")
        XCTAssertEqual(fenced?.mode, .muse)
        XCTAssertEqual(fenced?.reason, "已配置 Relay，优先预览 Muse")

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
        XCTAssertEqual(ModeDecision.sanitizeReason("Relay 已配置"), "Relay 已配置")
    }

    func testDecisionPromptAndBridgeCarryNoKeysOrPrivateContext() throws {
        let prompt = ModeDecision.prompt(relayConfigured: true)
        XCTAssertTrue(prompt.contains("poki"))
        XCTAssertTrue(prompt.contains("muse"))
        XCTAssertTrue(prompt.contains("JSON"))
        XCTAssertFalse(prompt.contains("http://"))
        XCTAssertFalse(prompt.contains("https://"))
        XCTAssertFalse(prompt.contains("sk-"))
        XCTAssertTrue(ModeDecision.instructions.contains("must not contain any API key"))

        let storage = try makeStorage("modes-bridge")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil }, relayProbe: unreachableProbe())
        XCTAssertTrue(controller.setRelayURL("https://user:secret@muse.example.com/prefix?token=abc#frag"))
        XCTAssertEqual(controller.relayURL, "https://muse.example.com/prefix")
        XCTAssertFalse(controller.bridgeConfigJSON.contains("secret"))
        XCTAssertFalse(controller.bridgeConfigJSON.contains("abc"))
        XCTAssertFalse(controller.bridgeConfigJSON.contains("sk-"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(controller.bridgeConfigJSON.utf8)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["app", "mode", "sandbox", "relayURL", "relayStatus", "relayPlaintextLocal"])
        XCTAssertEqual(object["app"] as? String, "pokimuse")
        XCTAssertEqual(object["mode"] as? String, "muse")
        XCTAssertEqual(object["relayURL"] as? String, "https://muse.example.com/prefix")
        XCTAssertEqual(object["relayPlaintextLocal"] as? Bool, false)
    }

    // MARK: Relay address policy

    func testRelayAddressDefaultsToHTTPSAndRestrictsPlaintextToLocalHosts() {
        XCTAssertEqual(RelayAddressRules.check("muse.example.com"), .valid(normalized: "https://muse.example.com", plaintextLocal: false))
        XCTAssertEqual(RelayAddressRules.check("https://muse.example.com/"), .valid(normalized: "https://muse.example.com", plaintextLocal: false))
        XCTAssertEqual(RelayAddressRules.check("https://muse.example.com/muse/"), .valid(normalized: "https://muse.example.com/muse", plaintextLocal: false))
        XCTAssertEqual(RelayAddressRules.check("http://127.0.0.1:8765/"), .valid(normalized: "http://127.0.0.1:8765", plaintextLocal: true))
        XCTAssertEqual(RelayAddressRules.check("http://localhost:8765"), .valid(normalized: "http://localhost:8765", plaintextLocal: true))
        XCTAssertEqual(RelayAddressRules.check("http://192.168.1.20:8765/muse/"), .valid(normalized: "http://192.168.1.20:8765/muse", plaintextLocal: true))
        XCTAssertEqual(RelayAddressRules.check("http://10.0.0.5:8765"), .valid(normalized: "http://10.0.0.5:8765", plaintextLocal: true))
        XCTAssertEqual(RelayAddressRules.check("http://[::1]:8765"), .valid(normalized: "http://[::1]:8765", plaintextLocal: true))
        XCTAssertEqual(RelayAddressRules.check("http://muse.local:8765"), .valid(normalized: "http://muse.local:8765", plaintextLocal: true))

        XCTAssertEqual(RelayAddressRules.check("http://muse.example.com"), .invalid(.plaintextNotLocal))
        XCTAssertEqual(RelayAddressRules.check("http://8.8.8.8:8765"), .invalid(.plaintextNotLocal))
        XCTAssertEqual(RelayAddressRules.check("ftp://muse.example.com"), .invalid(.unsupportedScheme))
        XCTAssertEqual(RelayAddressRules.check("file:///etc/passwd"), .invalid(.unsupportedScheme))
        XCTAssertEqual(RelayAddressRules.check("   "), .invalid(.empty))
        XCTAssertEqual(RelayAddressRules.check("https://"), .invalid(.malformed))

        let stripped = RelayAddressRules.check("https://user:secret@muse.example.com/path?token=abc#frag")
        XCTAssertEqual(stripped, .valid(normalized: "https://muse.example.com/path", plaintextLocal: false))
        XCTAssertEqual(RelayAddressRules.displayLabel("https://user:secret@muse.example.com/path?token=abc#frag"), "https://muse.example.com/path")
    }

    func testRelayHealthInterpretation() {
        let ok = RelayHealth.interpret(status: 200, data: Data("{\"ok\":true,\"version\":\"1.2.3\"}".utf8))
        XCTAssertTrue(ok.reachable)
        XCTAssertEqual(ok.version, "1.2.3")

        XCTAssertFalse(RelayHealth.interpret(status: 200, data: Data("{\"ok\":false}".utf8)).reachable)
        XCTAssertFalse(RelayHealth.interpret(status: 503, data: Data()).reachable)
        XCTAssertFalse(RelayHealth.interpret(status: 200, data: Data("hello".utf8)).reachable)
        XCTAssertFalse(RelayHealth.interpret(status: 200, data: Data("[1,2,3]".utf8)).reachable)
    }

    func testRelayProbeUpdatesStatusPersistsAndRejectsInvalidWithoutOverwriting() async throws {
        let storage = try makeStorage("modes-relay")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil }, relayProbe: reachableProbe("9.9.9"))
        XCTAssertTrue(controller.setRelayURL("https://muse.example.com/"))
        XCTAssertEqual(controller.relayURL, "https://muse.example.com")
        XCTAssertEqual(storage.defaults.string(forKey: ModeController.Keys.relayURL), "https://muse.example.com")
        XCTAssertTrue(await waitUntil { controller.relayStatus == .reachable(version: "9.9.9") })
        XCTAssertFalse(controller.relayUsesPlaintextHTTP)

        XCTAssertFalse(controller.setRelayURL("http://muse.example.com"))
        XCTAssertEqual(controller.relayInputProblem, .plaintextNotLocal)
        XCTAssertEqual(controller.relayURL, "https://muse.example.com", "A rejected edit keeps the saved address")
        XCTAssertEqual(controller.relayStatus, .reachable(version: "9.9.9"))

        XCTAssertTrue(controller.setRelayURL("http://127.0.0.1:8765"))
        XCTAssertTrue(controller.relayUsesPlaintextHTTP)
        XCTAssertNil(controller.relayInputProblem)
        XCTAssertTrue(await waitUntil { controller.relayStatus == .reachable(version: "9.9.9") })

        XCTAssertTrue(controller.setRelayURL(""))
        XCTAssertEqual(controller.relayURL, "")
        XCTAssertEqual(controller.relayStatus, .notConfigured)
        XCTAssertNil(storage.defaults.string(forKey: ModeController.Keys.relayURL))
    }

    // MARK: Bundled Muse web app

    func testMuseStaticFilesAreBundledAndOnlyAllowlistedPathsResolve() throws {
        let store = MuseStaticStore()
        XCTAssertFalse(store.allowedPaths.isEmpty, "MuseStaticManifest.json must be bundled with the app")
        let index = try XCTUnwrap(store.fileURL(for: "index.html"))
        let html = try String(contentsOf: index, encoding: .utf8)
        XCTAssertTrue(html.contains("nanoMuse"))
        XCTAssertTrue(html.contains("/assets/index-"))
        let mainScript = try XCTUnwrap(store.allowedPaths.first { $0.hasPrefix("assets/index-") && $0.hasSuffix(".js") })
        let script = try XCTUnwrap(store.fileURL(for: mainScript))
        XCTAssertGreaterThan(try Data(contentsOf: script).count, 100_000)
        XCTAssertNotNil(store.fileURL(for: "manifest.webmanifest"))
        XCTAssertNotNil(store.fileURL(for: "icon-192.png"))
        XCTAssertNotNil(store.fileURL(for: "fonts/figtree-latin.woff2"))
        XCTAssertNotNil(store.fileURL(for: "avatars/dragon-idle.webp"))

        XCTAssertNil(store.fileURL(for: "../Info.plist"))
        XCTAssertNil(store.fileURL(for: "assets/../Info.plist"))
        XCTAssertNil(store.fileURL(for: "Info.plist"), "Only manifest-listed files may be served")
        XCTAssertNil(store.fileURL(for: "assets/%2e%2e/Info.plist"))
        XCTAssertNil(store.fileURL(for: "assets/does-not-exist.js"))

        XCTAssertEqual(MuseStaticStore.mimeType(for: "index.html"), "text/html; charset=utf-8")
        XCTAssertEqual(MuseStaticStore.mimeType(for: "assets/a.js"), "text/javascript; charset=utf-8")
        XCTAssertEqual(MuseStaticStore.mimeType(for: "assets/a.css"), "text/css; charset=utf-8")
        XCTAssertEqual(MuseStaticStore.mimeType(for: "avatars/a.webp"), "image/webp")
        XCTAssertEqual(MuseStaticStore.mimeType(for: "fonts/a.woff2"), "font/woff2")
        XCTAssertEqual(MuseStaticStore.mimeType(for: "x.unknown"), "application/octet-stream")
    }

    func testAssetResponderServesIndexAssetsSPAFallbackAndRefusesAPI() throws {
        let store = MuseStaticStore()
        let responder = MuseAssetResponder(store: store)
        let mainScript = try XCTUnwrap(store.allowedPaths.first { $0.hasPrefix("assets/index-") && $0.hasSuffix(".js") })
        let scriptPath = "/" + mainScript
        let root = responder.response(method: "GET", path: "/")
        XCTAssertEqual(root.status, 200)
        XCTAssertEqual(root.headers["Content-Type"], "text/html; charset=utf-8")
        XCTAssertTrue(String(decoding: root.body, as: UTF8.self).contains("nanoMuse"))

        let script = responder.response(method: "GET", path: scriptPath)
        XCTAssertEqual(script.status, 200)
        XCTAssertEqual(script.headers["Content-Type"], "text/javascript; charset=utf-8")
        XCTAssertGreaterThan(script.body.count, 100_000)
        XCTAssertEqual(script.headers["Content-Length"], "\(script.body.count)")

        let route = responder.response(method: "GET", path: "/settings")
        XCTAssertEqual(route.status, 200, "Unknown extensionless routes fall back to the app shell")
        XCTAssertEqual(route.headers["Content-Type"], "text/html; charset=utf-8")

        let api = responder.response(method: "GET", path: "/api/state")
        XCTAssertEqual(api.status, 503)
        XCTAssertEqual(api.headers["Content-Type"], "application/json; charset=utf-8")
        XCTAssertTrue(String(decoding: api.body, as: UTF8.self).contains("\"ok\":false"))

        XCTAssertEqual(responder.response(method: "GET", path: "/assets/missing.js").status, 404)
        XCTAssertEqual(responder.response(method: "GET", path: "/../../Info.plist").status, 404)
        XCTAssertEqual(responder.response(method: "GET", path: "/%2e%2e/Info.plist").status, 404)

        let post = responder.response(method: "POST", path: "/")
        XCTAssertEqual(post.status, 405)
        XCTAssertEqual(post.headers["Allow"], "GET, HEAD")

        let head = responder.response(method: "HEAD", path: "/")
        XCTAssertEqual(head.status, 200)
        XCTAssertTrue(head.body.isEmpty)
        XCTAssertNotEqual(head.headers["Content-Length"], "0")

        let ranged = responder.response(method: "GET", path: scriptPath, rangeHeader: "bytes=0-9")
        XCTAssertEqual(ranged.status, 206)
        XCTAssertEqual(ranged.body.count, 10)
        XCTAssertTrue(ranged.headers["Content-Range"]?.hasPrefix("bytes 0-9/") == true)
        XCTAssertEqual(responder.response(method: "GET", path: scriptPath, rangeHeader: "bytes=999999999-").status, 416)
        XCTAssertEqual(responder.response(method: "GET", path: scriptPath, rangeHeader: "bytes=0-1,4-5").status, 416)
    }

    func testExternalNavigationAllowsOnlyHTTPHTTPSAndMailto() {
        XCTAssertNotNil(MuseExternalLink.allowed(URL(string: "https://example.com/a")!))
        XCTAssertNotNil(MuseExternalLink.allowed(URL(string: "http://example.com")!))
        XCTAssertNotNil(MuseExternalLink.allowed(URL(string: "mailto:someone@example.com")!))
        XCTAssertNil(MuseExternalLink.allowed(URL(string: "file:///etc/passwd")!))
        XCTAssertNil(MuseExternalLink.allowed(URL(string: "javascript:alert(1)")!))
        XCTAssertNil(MuseExternalLink.allowed(URL(string: "data:text/html,hi")!))
        XCTAssertNil(MuseExternalLink.allowed(URL(string: "tel:123456")!))
        XCTAssertNil(MuseExternalLink.allowed(URL(string: "poki://chat")!))
        XCTAssertNil(MuseExternalLink.allowed(URL(string: "about:blank")!))
        XCTAssertNil(MuseExternalLink.allowed(URL(string: "pokimuse-muse://app/index.html")!), "The custom scheme is handled by the navigation policy, not opened externally")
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
