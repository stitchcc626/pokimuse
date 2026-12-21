// r3muserelayTests.swift — Muse relay removal regressions.
// Mode state, logs, Auto decisions, and prompts no longer use a relay address.
import XCTest
@testable import Poki

@MainActor
final class R3MuseRelayTests: XCTestCase {
    func testAStoredMuseRelayAddressIsIgnored() throws {
        let storage = try IsolatedTestStorage(prefix: "r3-stored-relay")
        defer { try? storage.reset() }
        storage.defaults.set("https://relay.example.com", forKey: "pokimuse.muse.relayURL")
        let logStart = AppLog.shared.lines.count
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        controller.start()
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki)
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
}
