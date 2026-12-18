import XCTest
@testable import Poki

final class OpenCodeGoTests: XCTestCase {
    func testPresetUsesOfficialGoGatewayAndDefaultModel() {
        let provider = OpenCodeGo.provider()
        XCTAssertEqual(provider.name, "OpenCode Go")
        XCTAssertEqual(provider.primary?.url, "https://opencode.ai/inference/go/openai/v1")
        XCTAssertEqual(provider.primary?.api, .chatCompletions)
        XCTAssertEqual(provider.model, "deepseek-v4.1-flash")
        XCTAssertTrue(OpenCodeGo.isGo(provider))
    }

    func testOldZenGatewayIsNotTreatedAsGoPreset() {
        var provider = CustomProvider()
        provider.endpoints = [CustomEndpoint(url: "https://opencode.ai/zen/go/v1", api: .chatCompletions)]
        XCTAssertFalse(OpenCodeGo.isGo(provider))
    }
}
