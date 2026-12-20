// r3muserelayTests.swift — Muse relay removal regressions.
// The Muse web preview is local-only: no relay address is stored, probed, logged, or exposed
// to the page, and the bundled preview no longer mentions a relay bridge.
import XCTest
@testable import Poki

@MainActor
final class R3MuseRelayTests: XCTestCase {
    func testBridgeConfigExposesNoRelayFields() throws {
        let storage = try IsolatedTestStorage(prefix: "r3-bridge")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(controller.bridgeConfigJSON.utf8)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["app", "mode", "sandbox"])
        XCTAssertEqual(object["app"] as? String, "pokimuse")
        XCTAssertEqual(object["mode"] as? String, "muse")
        XCTAssertEqual(object["sandbox"] as? String, "static-preview")
    }

    func testAStoredMuseRelayAddressIsIgnored() throws {
        let storage = try IsolatedTestStorage(prefix: "r3-stored-relay")
        defer { try? storage.reset() }
        storage.defaults.set("https://relay.example.com", forKey: "pokimuse.muse.relayURL")
        let logStart = AppLog.shared.lines.count
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        controller.start()
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertFalse(controller.bridgeConfigJSON.contains("relay.example.com"))
        let newLines = AppLog.shared.lines.dropFirst(logStart)
        XCTAssertFalse(newLines.contains { $0.contains("[modes]") && $0.lowercased().contains("relay") },
                       "ModeController must not read, probe or log the retired relay address")
    }

    func testAutoDecisionWithoutAModelFallsBackToPokiWithoutRelayReason() async throws {
        let storage = try IsolatedTestStorage(prefix: "r3-auto")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        controller.select(.auto)
        let deadline = Date().addingTimeInterval(3)
        while controller.isDeciding && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(controller.decision?.mode, .poki)
        XCTAssertEqual(controller.decision?.source, .heuristic)
        XCTAssertFalse(controller.decision?.reason.lowercased().contains("relay") ?? true)
    }

    func testDecisionPromptCarriesNoRelayContext() {
        let prompt = ModeDecision.prompt()
        XCTAssertFalse(prompt.lowercased().contains("relay"))
        XCTAssertTrue(prompt.contains("- poki:"))
        XCTAssertTrue(prompt.contains("- muse:"))
    }

    func testBundledPreviewAPIAnswerDoesNotMentionRelay() {
        let responder = MuseAssetResponder(store: MuseStaticStore())
        for path in ["/api/health", "/api/state", "/__pokimuse/config"] {
            let response = responder.response(method: "GET", path: path)
            XCTAssertEqual(response.status, 503, path)
            let body = String(decoding: response.body, as: UTF8.self)
            XCTAssertTrue(body.contains("\"ok\":false"), path)
            XCTAssertFalse(body.lowercased().contains("relay"), "\(path) must not mention the removed relay bridge: \(body)")
        }
    }
}
