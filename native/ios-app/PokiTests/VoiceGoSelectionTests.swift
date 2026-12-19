import Foundation
import XCTest
@testable import Poki

/// OpenCode Go as the Standard Voice model: the Go pick persists on its own, never moves Chat,
/// turns ChatGPT subscription voice and live accounts off, and is restored or cleared by live picks.
@MainActor
final class VoiceGoSelectionTests: XCTestCase {
    private func makeGo(_ fixture: IsolatedTestStorage) throws -> CustomProvider {
        let saved = CustomProviders.upsert(OpenCodeGo.provider(), storage: fixture.storage)
        try CustomProviders.saveKey("oc_sk_test_fixture", for: saved.id, storage: fixture.storage)
        return saved
    }

    func testGoVoicePickPersistsForcesRouteOffAndLeavesChatAlone() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = try makeGo(fixture)
        try ModelKeys.save("sk-test-fixture", for: .openai, storage: storage)
        ModelKeys.choose(.openai, model: "gpt-6.1-terra", in: storage)

        ModelPicks.pick(.go(go.id, "hy4-flash"), for: .voice, storage: storage)

        let stored = try XCTUnwrap(ModelUseGoStore.pick(.voice, in: storage))
        XCTAssertEqual(stored.provider, go.id)
        XCTAssertEqual(stored.model, "hy4-flash")
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .go(go.id, "hy4-flash"))
        // Chat keeps its own model and settings.
        XCTAssertEqual(ModelKeys.selectedProvider(in: storage), .openai)
        XCTAssertEqual(ModelKeys.selectedModel(in: storage), "gpt-6.1-terra")
        // The Voice picker lists every Go chat model, not only the ticked chat ones.
        let voiceGroup = ModelPicks.groups(.voice, storage: storage).first { $0.id == "custom.\(go.id.uuidString)" }
        let expected = OpenCodeGoModels.chatModels(providerID: go.id, storage: storage)
        XCTAssertEqual(voiceGroup?.items.count, expected.count)
        XCTAssertTrue(voiceGroup?.items.contains { $0.pick == .go(go.id, "gpt-6-luna") } ?? false)

        // A fresh storage over the same defaults reads the same pick.
        let reloaded = fixture.storage
        XCTAssertEqual(ModelPicks.current(.voice, storage: reloaded), .go(go.id, "hy4-flash"))
        XCTAssertEqual(VoiceDirect.routePreference(in: reloaded), .off)
    }

    func testGoVoicePickOverridesChatGPTSubscriptionVoice() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = try makeGo(fixture)
        try fixture.seedCodexCredential()
        fixture.defaults.set(ModelProvider.chatgpt.rawValue, forKey: "chat.provider")
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .chatgptVoice)
        XCTAssertEqual(ModelAccounts.chatGPTVoiceStatus(storage: storage), .active)

        ModelPicks.pick(.go(go.id, "gpt-6-luna"), for: .voice, storage: storage)

        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)
        XCTAssertEqual(ModelAccounts.chatGPTVoiceStatus(storage: storage), .off)
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .go(go.id, "gpt-6-luna"))
        XCTAssertEqual(VoiceDirect.account(in: storage), nil)
    }

    func testGoVoicePickDisablesLiveAccountsAndRestoresChatGPTOrDirectPicks() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = try makeGo(fixture)
        try fixture.seedCodexCredential()
        try ModelKeys.save("sk-test-fixture", for: .openai, storage: storage)
        ModelKeys.choose(.openai, model: "gpt-6.1-terra", in: storage)
        VoiceDirect.set(.openai, on: true, explicit: true, storage: storage)
        XCTAssertEqual(VoiceDirect.account(in: storage), .openai)

        // Picking Go turns the live account off and keeps live routing off.
        ModelPicks.pick(.go(go.id, "hy4-flash"), for: .voice, storage: storage)
        XCTAssertNil(VoiceDirect.account(in: storage))
        XCTAssertFalse(VoiceDirect.isEnabled(in: storage))
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .go(go.id, "hy4-flash"))

        // Choosing a live OpenAI voice clears the Go pick and restores direct voice.
        ModelPicks.pick(.voice(.openai, ModelCatalog.voiceDefault), for: .voice, storage: storage)
        XCTAssertNil(ModelUseGoStore.pick(.voice, in: storage))
        XCTAssertEqual(VoiceDirect.account(in: storage), .openai)
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .direct)
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .voice(.openai, ModelCatalog.voiceDefault))

        // Choosing Go again still works.
        ModelPicks.pick(.go(go.id, "glm-5.3"), for: .voice, storage: storage)
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .go(go.id, "glm-5.3"))
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)
        XCTAssertNil(VoiceDirect.account(in: storage))

        // Choosing ChatGPT subscription voice clears the Go pick and restores ChatGPT voice.
        ModelPicks.pick(.chatgptVoice, for: .voice, storage: storage)
        XCTAssertNil(ModelUseGoStore.pick(.voice, in: storage))
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .chatgpt)
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .chatgptVoice)
        XCTAssertEqual(ModelAccounts.chatGPTVoiceStatus(storage: storage), .active)
    }

    func testGoVoicePickLetsDictationRunWithoutAChatKey() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = try makeGo(fixture)
        XCTAssertFalse(ModelKeys.hasUsableKey(in: storage))
        ModelPicks.pick(.go(go.id, "hy4-flash"), for: .voice, storage: storage)
        XCTAssertTrue(VoiceDirect.canDictate(in: storage), "a Go Voice pick with its key can dictate")
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)
        XCTAssertNil(VoiceDirect.account(in: storage), "no Realtime or ChatGPT live voice runs")
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .go(go.id, "hy4-flash"))
    }

    func testEnablingOpenAIAfterGoClearsGoAndRestoresDirectRoute() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = try makeGo(fixture)
        ModelPicks.pick(.go(go.id, "hy4-flash"), for: .voice, storage: storage)
        try ModelKeys.save("sk-test-fixture", for: .openai, storage: storage)
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)

        VoiceDirect.set(.openai, on: true, explicit: false, storage: storage)

        XCTAssertNil(ModelUseGoStore.pick(.voice, in: storage))
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .direct)
        XCTAssertEqual(VoiceDirect.account(in: storage), .openai)
    }

    func testLegacyGoVoicePickWithAutomaticRouteMigratesToOff() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = try makeGo(fixture)
        try fixture.seedCodexCredential()
        fixture.defaults.set(ModelProvider.chatgpt.rawValue, forKey: "chat.provider")
        fixture.defaults.set(true, forKey: "models.localProvider.removed")
        ModelUseGoStore.set(.voice, provider: go.id, model: "hy4-flash", in: storage)
        VoiceDirect.setRoutePreference(.automatic, in: storage)
        // Before the migration the ChatGPT chat sign-in owns automatic voice.
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .chatgptVoice)

        // Removing the one-time flag stands in for the first launch after the update.
        fixture.defaults.removeObject(forKey: "models.localProvider.removed")
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .go(go.id, "hy4-flash"))
        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)
        XCTAssertEqual(ModelAccounts.chatGPTVoiceStatus(storage: storage), .off)
        XCTAssertNil(VoiceDirect.account(in: storage))
    }
}
