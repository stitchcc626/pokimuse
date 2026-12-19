@testable import Poki
import XCTest
import SwiftUI
import UIKit

/// The Models page's pickers and the providers' tick lists.
@MainActor
final class ModelUsesTests: XCTestCase {
    private var defaultsSnapshot: DefaultsSnapshot?
    private let keys = [
        "custom.providers", "chat.customProvider", "chat.provider", "chat.model.custom", "models.enabled.custom",
        "models.enabled.openai", "models.listed.openai", "decisions.offered.openai", "decisions.offered.custom",
        "senses.model", "local.offered.senses", "local.offered.decision", "quickFixes.choice",
        "quickFixes.account.provider", "quickFixes.account.model",
        "models.localProvider.removed", "local.useWhenReady",
    ]

    override func setUp() {
        super.setUp()
        defaultsSnapshot = DefaultsSnapshot(keys: keys, clear: true)
    }

    override func tearDown() {
        for provider in CustomProviders.all { CustomProviders.remove(provider.id) }
        defaultsSnapshot?.restore()
        defaultsSnapshot = nil
        super.tearDown()
    }

    func testRecommendedModelsAreTheEverydayOnes() {
        XCTAssertTrue(ModelCatalog.recommended("gpt-6.1-terra"))
        XCTAssertTrue(ModelCatalog.recommended("anthropic/claude-sonnet-5.5"))
        XCTAssertTrue(ModelCatalog.recommended(CustomProviders.choiceID(UUID(), "google/gemini-3.8-flash")))
        XCTAssertFalse(ModelCatalog.recommended("gpt-6.1-sol"))
        XCTAssertFalse(ModelCatalog.recommended("gemini-3.8-flash-preview"))
        XCTAssertFalse(ModelCatalog.recommended("claude-haiku-5-5-20261101"))
    }

    func testListedRecommendedModelsStartTicked() {
        UserDefaults.standard.set(["gpt-6.1-terra-mini", "gpt-6.1-sol"], forKey: "models.listed.openai")
        let on = ModelCatalog.enabled(.openai)
        XCTAssertTrue(on.contains("gpt-6.1-terra"))
        XCTAssertTrue(on.contains("gpt-6.1-terra-mini"))
        XCTAssertFalse(on.contains("gpt-6.1-sol"))
    }

    func testChatPickerHasOneSectionPerCustomProvider() throws {
        let first = CustomProviders.upsert(CustomProvider(name: "One", endpoints: [CustomEndpoint(url: "https://one.test/v1")], model: "a"))
        let second = CustomProviders.upsert(CustomProvider(name: "Two", endpoints: [CustomEndpoint(url: "https://two.test/v1")], model: "b"))
        let groups = ModelPicks.groups(.chat).filter { $0.id.hasPrefix("custom.") }
        XCTAssertEqual(groups.map(\.name), ["One", "Two"])
        XCTAssertEqual(groups.map { $0.items.map(\.name) }, [["a"], ["b"]])

        ModelPicks.pick(.account(.custom, CustomProviders.choiceID(second.id, "b")), for: .chat)
        XCTAssertEqual(ModelKeys.selectedProvider, .custom)
        XCTAssertEqual(CustomProviders.current?.id, second.id)
        XCTAssertEqual(ModelPicks.current(.chat), .account(.custom, CustomProviders.choiceID(second.id, "b")))
        XCTAssertNotEqual(first.id, second.id)
    }

    func testLocalProviderIsGoneAndLegacyLocalPicksMigrateSafely() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let defaults = fixture.defaults
        defaults.set("apple", forKey: "quickFixes.choice")
        defaults.set("apple", forKey: "senses.model")
        defaults.set(["apple"], forKey: "local.offered.senses")
        defaults.set(["apple"], forKey: "local.offered.decision")
        defaults.set(true, forKey: "local.useWhenReady")

        XCTAssertFalse(ProviderRef.all(storage: fixture.storage).contains { $0.id == "local" })
        XCTAssertFalse(ProviderRef.account(.openai).uses.contains(.senses))
        XCTAssertFalse(ModelPicks.groups(.decision, storage: fixture.storage).contains { $0.id == "local" })
        XCTAssertFalse(ModelPicks.groups(.senses, storage: fixture.storage).contains { $0.id == "local" })
        // A legacy Apple Intelligence decision and local Senses choice fall back to Off, never local.
        XCTAssertEqual(ModelPicks.current(.decision, storage: fixture.storage), .off)
        XCTAssertEqual(ModelPicks.current(.senses, storage: fixture.storage), .off)
        XCTAssertEqual(defaults.string(forKey: "quickFixes.choice"), "none")
        XCTAssertNil(defaults.string(forKey: "senses.model"))
        XCTAssertNil(defaults.string(forKey: "local.offered.senses"))
        XCTAssertNil(defaults.string(forKey: "local.offered.decision"))
        XCTAssertNil(defaults.object(forKey: "local.useWhenReady"))

        // A legacy downloaded decision choice migrates the same way.
        defaults.removeObject(forKey: "models.localProvider.removed")
        defaults.set("downloaded", forKey: "quickFixes.choice")
        XCTAssertEqual(QuickFixes.choice(in: fixture.storage), .none)
        XCTAssertEqual(ModelPicks.current(.decision, storage: fixture.storage), .off)
        XCTAssertEqual(defaults.string(forKey: "quickFixes.choice"), "none")
    }

    func testChatGPTLiveVoiceFollowsTheSignedInChatAccountWithoutAVoicePicker() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        fixture.defaults.set(ModelProvider.chatgpt.rawValue, forKey: "chat.provider")
        XCTAssertEqual(ModelAccounts.chatGPTVoiceStatus(storage: storage), .signInAgain)

        try fixture.seedCodexCredential()
        XCTAssertEqual(ModelAccounts.chatGPTVoiceStatus(storage: storage), .active)

        fixture.defaults.set(ModelProvider.openai.rawValue, forKey: "chat.provider")
        XCTAssertEqual(ModelAccounts.chatGPTVoiceStatus(storage: storage), .off)
        XCTAssertFalse(ProviderRef.account(.chatgpt).uses.contains(.voice))
    }

    /// Custom decisions were retired when custom providers gained their own pages.
    /// A persisted selection must agree with the executor, which cannot run it.
    func testRetiredCustomDecisionSelectionReadsAsOff() {
        let custom = CustomProviders.upsert(CustomProvider(name: "One", endpoints: [CustomEndpoint(url: "https://one.test/v1")], model: "fast-flash"))
        let id = CustomProviders.choiceID(custom.id, "fast-flash")
        QuickFixes.pickAccount(.custom, model: id)
        XCTAssertNil(QuickFixes.decider)
        XCTAssertEqual(ModelPicks.current(.decision), .off)
        XCTAssertNil(ModelPicks.name(.decision))
        XCTAssertFalse(ModelPicks.groups(.decision).contains { $0.id == ProviderRef.custom(custom.id).id })
    }
    func testSupportedDecisionSelectionAndOff() {
        ModelPicks.pick(.account(.openai, AccountDecisions.luna), for: .decision)
        XCTAssertEqual(ModelPicks.current(.decision), .account(.openai, AccountDecisions.luna))
        XCTAssertTrue(AccountDecisions.canDecide(.openai))
        DecisionOffers.set(AccountDecisions.luna, on: false, for: .openai)
        XCTAssertEqual(ModelPicks.current(.decision), .off)
    }

    /// Native Settings row with a persisted selection from before custom decisions were retired.
    func testRetiredDecisionPickerScreenshots() async throws {
        let custom = CustomProviders.upsert(CustomProvider(name: "Example Service", endpoints: [CustomEndpoint(url: "https://example.test/v1")], model: "example-model"))
        QuickFixes.pickAccount(.custom, model: CustomProviders.choiceID(custom.id, "example-model"))
        try await attachLightAndDarkScreenshots(prefix: "retired-decision") {
            NavigationStack {
                Form { ModelUsePicker(use: .decision, version: ModelKeys.saved) }
                    .navigationTitle("Models")
            }
        }
    }

    func testProviderCapabilitiesMatchSupportedDecisions() {
        XCTAssertEqual(AddAccount.capabilities(.custom), AppLocalization.text(LocalizedStringResource("Chat and voice")))
        XCTAssertEqual(AddAccount.capabilities(.openai), AppLocalization.text(LocalizedStringResource("Chat, voice and decisions")))
        XCTAssertEqual(AddAccount.capabilities(.anthropic), AppLocalization.text(LocalizedStringResource("Chat and decisions")))
    }

    func testAddProviderScreenshots() async throws {
        try await attachLightAndDarkScreenshots(prefix: "provider-capabilities") {
            AddAccount()
        }
    }

    private func attachLightAndDarkScreenshots<V: View>(prefix: String, @ViewBuilder content: () -> V) async throws {
        let host = TestWindowHost()
        defer { host.hide() }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = try host.show(content(), style: style, accessibilityEnabled: false)
            try await Task.sleep(for: .milliseconds(300))
            let attachment = XCTAttachment(image: TestWindowHost.renderImage(of: window))
            attachment.name = "\(prefix)-" + (style == .dark ? "dark" : "light")
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
