import Foundation
import XCTest
import PokiCore
@testable import Poki

@MainActor
final class VoiceModeGateTests: XCTestCase {
    private func makeGo(_ fixture: IsolatedTestStorage) throws -> CustomProvider {
        let saved = CustomProviders.upsert(OpenCodeGo.provider(), storage: fixture.storage)
        try CustomProviders.saveKey("oc_sk_test_fixture", for: saved.id, storage: fixture.storage)
        return saved
    }

    func testPhoneVoiceGateBlocksOnlyMuse() {
        XCTAssertTrue(PhoneVoiceModeGate.blocks(.muse))
        XCTAssertFalse(PhoneVoiceModeGate.blocks(.poki))
        XCTAssertFalse(PhoneVoiceModeGate.blocks(.auto))
        XCTAssertFalse(PhoneVoiceModeGate.blockedNotice.isEmpty)
    }

    func testAutoPreferenceKeepsPhoneVoiceAllowedEvenWhenActiveIsMuse() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let app = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: FakeAutomation(), storage: fixture.storage)
        app.modes.select(.auto)
        app.modes.applyActive(.muse)
        XCTAssertEqual(app.modes.active, .muse)
        XCTAssertEqual(app.modes.preference, .auto)
        XCTAssertNil(app.voice.phoneVoiceBlockedNotice, "Auto keeps automatic phone voice even with Muse as initial active route")
        app.modes.select(.muse)
        XCTAssertNotNil(app.voice.phoneVoiceBlockedNotice)
    }

    func testFastVoiceGoOnlyCanTalkLive() async throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = try makeGo(fixture)
        ModelPicks.pick(.go(go.id, "hy4-flash"), for: .voice, storage: storage)
        FastVoiceSettings.setEnabled(true, in: storage)
        XCTAssertFalse(ModelKeys.hasUsableKey(in: storage))
        let voice = VoiceModel(clearTap: { _, _, _ in .clear }, phoneTool: { _, _, _ in ("", false, nil) },
                               phoneActionsAllowed: { true }, storage: storage)
        XCTAssertTrue(voice.canTalkLive, "Fast Voice can use a Go Voice pick without a Chat key")
    }

    func testFastVoiceActionsMuseNeverCallsPhoneTool() async throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        var toolCalls = 0
        let opened = OpenedBox()
        let actions = FastVoiceActions(
            storage: fixture.storage,
            tool: { _, _ in
                toolCalls += 1
                return PokiCore.ToolAnswer(text: "should not run", jpeg: nil, isError: false)
            },
            openLink: { _ in opened.flag = true; return true },
            phoneActionsAllowed: { false }
        )

        let outcome = await actions.run("打开微信") { _ in }
        XCTAssertEqual(outcome, .failed(PhoneVoiceModeGate.blockedNotice))
        XCTAssertEqual(toolCalls, 0)
        XCTAssertFalse(opened.flag)

        await actions.prewarm("打开微信")
        XCTAssertEqual(toolCalls, 0)
        XCTAssertFalse(opened.flag)
    }

    func testVoiceModelGoOnlyCanTalkLiveAndMuseBlocksStart() async throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = try makeGo(fixture)
        ModelPicks.pick(.go(go.id, "hy4-flash"), for: .voice, storage: storage)
        XCTAssertFalse(ModelKeys.hasUsableKey(in: storage))

        let allowed = VoiceModel(clearTap: { _, _, _ in .clear },
                                 phoneTool: { _, _, _ in ("", false, nil) },
                                 phoneActionsAllowed: { true },
                                 storage: storage)
        XCTAssertTrue(allowed.canTalkLive, "Go-only dictation fallback can enter Standard Voice")
        XCTAssertTrue(allowed.canTalk)
        XCTAssertNil(allowed.phoneVoiceBlockedNotice)

        let blocked = VoiceModel(clearTap: { _, _, _ in .clear },
                                 phoneTool: { _, _, _ in ("", false, nil) },
                                 phoneActionsAllowed: { false },
                                 storage: storage)
        XCTAssertFalse(blocked.canTalkLive)
        XCTAssertFalse(blocked.canTalk)
        XCTAssertEqual(blocked.phoneVoiceBlockedNotice, PhoneVoiceModeGate.blockedNotice)
        let session = await blocked.start()
        XCTAssertNil(session)
        XCTAssertEqual(blocked.modeBlockedNotice, PhoneVoiceModeGate.blockedNotice)
    }

    func testAppModelPhoneVoiceToolRefusesInMuse() async throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let app = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: FakeAutomation(), storage: fixture.storage)
        app.modes.select(.muse)
        let result = await app.phoneVoiceTool("do", "{\"actions\":[{\"tap\":\"1\"}]}")
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.text, PhoneVoiceModeGate.blockedNotice)
        let fast = await app.fastPhoneVoiceTool("open_app", "{\"name\":\"微信\"}")
        XCTAssertTrue(fast.failed)
        XCTAssertEqual(fast.text, PhoneVoiceModeGate.blockedNotice)
        XCTAssertFalse(app.voice.canTalkLive)
        XCTAssertFalse(app.voice.canTalk)
    }
}

@MainActor
private final class OpenedBox {
    var flag = false
}
