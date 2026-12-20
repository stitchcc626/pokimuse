@testable import Poki
import XCTest

/// Batch 0 fixes owned by B0-C: which provider's key a model gets, and the failure text the chat keeps.
@MainActor
final class B0CTests: XCTestCase {
    private var defaultsSnapshot: DefaultsSnapshot?

    override func setUp() {
        super.setUp()
        defaultsSnapshot = DefaultsSnapshot(
            keys: ["custom.providers", "chat.customProvider", "chat.provider", "chat.model.custom"],
            clear: true
        )
    }

    override func tearDown() {
        for provider in CustomProviders.all { CustomProviders.remove(provider.id) }
        defaultsSnapshot?.restore()
        defaultsSnapshot = nil
        super.tearDown()
    }

    /// GA-005: after the provider a model names is deleted, another provider's key is never handed
    /// out for it (it used to come from CustomProviders.current).
    func testTheKeyOfADeletedCustomProviderIsNotAnotherProviders() async throws {
        let first = CustomProviders.upsert(CustomProvider(name: "First", endpoints: [CustomEndpoint(url: "https://first.example/v1")], model: "m"))
        let second = CustomProviders.upsert(CustomProvider(name: "Second", endpoints: [CustomEndpoint(url: "https://second.example/v1")], model: "m"))
        try CustomProviders.saveKey("first-key-fixture", for: first.id)
        try CustomProviders.saveKey("second-key-fixture", for: second.id)

        let before = await ModelCredential.apiKey(for: .custom, piProvider: first.piProvider)
        XCTAssertEqual(before, "first-key-fixture")

        CustomProviders.remove(first.id)

        let after = await ModelCredential.apiKey(for: .custom, piProvider: first.piProvider)
        XCTAssertNotEqual(after, "second-key-fixture")
        XCTAssertNil(after)
    }

    /// GA-006: the failure text shown in the chat and saved with the session carries no key or
    /// header echo from the provider's error body.
    func testFailureTextDoesNotEchoTheKey() {
        let key = "sk-live-0123456789abcdef"
        let words = PiLoop.failureWords(
            "HTTP 401: Authorization: Bearer \(key) rejected by the gateway",
            provider: .custom,
            key: key
        )
        XCTAssertFalse(words.contains(key))
        XCTAssertFalse(words.contains("0123456789abcdef"))
        XCTAssertTrue(words.contains("401"))
    }
}
