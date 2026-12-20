import Foundation
import XCTest
@testable import Poki

/// GA-007: Voice Off and a Go Voice pick turn live voice off. The Mac voice bridge saved in
/// Settings › Advanced must not run a talk for them (it would send the microphone there), while
/// its address stays saved so a live pick brings it back.
@MainActor
final class B0DTests: XCTestCase {
    private let bridgeAddress = "http://192.168.1.10:47830/voice/abcdef0123456789"

    private func makeVoice(storage: PokiStorage) -> VoiceModel {
        VoiceModel(
            clearTap: { _, _, _ in .clear },
            phoneTool: { _, _, _ in ("", false, nil) },
            recentAppAudio: { nil },
            phoneActionsAllowed: { true },
            storage: storage
        )
    }

    private func saveBridge(_ storage: PokiStorage) throws -> VoiceBridge {
        let bridge = try XCTUnwrap(VoiceBridge(bridgeAddress))
        VoiceBridge.setSaved(bridge, in: storage)
        return bridge
    }

    func testVoiceOffKeepsTheSavedBridgeButDoesNotRunIt() async throws {
        let fixture = try IsolatedTestStorage(prefix: "b0d-voice-off")
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let bridge = try saveBridge(storage)
        let voice = makeVoice(storage: storage)
        XCTAssertEqual(voice.bridge, bridge)
        XCTAssertTrue(voice.canTalk, "the saved bridge alone can talk while live voice is on")
        XCTAssertTrue(voice.canTalkLive)

        ModelPicks.pick(.off, for: .voice, storage: storage)

        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)
        XCTAssertEqual(VoiceBridge.saved(in: storage), bridge, "the address is kept; Settings › Advanced removes it")
        XCTAssertEqual(voice.bridge, bridge)
        XCTAssertFalse(voice.canTalk, "Voice Off must not count the saved bridge as available")
        XCTAssertFalse(voice.canTalkLive)
        XCTAssertFalse(voice.route.contains("192.168.1.10"), "the route must not name the bridge while Voice is off: \(voice.route)")

        await voice.start()
        XCTAssertEqual(voice.talkState, .failed(VoiceError.noBridge.words),
                       "Voice Off with a saved bridge must not open the bridge: \(String(describing: voice.talkState))")
    }

    func testGoVoicePickKeepsTheBridgeOffAndNamesTheGoModel() throws {
        let fixture = try IsolatedTestStorage(prefix: "b0d-voice-go")
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let go = CustomProviders.upsert(OpenCodeGo.provider(), storage: storage)
        try CustomProviders.saveKey("oc_sk_test_fixture", for: go.id, storage: storage)
        let bridge = try saveBridge(storage)
        let voice = makeVoice(storage: storage)

        ModelPicks.pick(.go(go.id, "hy4-flash"), for: .voice, storage: storage)

        XCTAssertEqual(VoiceDirect.routePreference(in: storage), .off)
        XCTAssertEqual(VoiceBridge.saved(in: storage), bridge)
        XCTAssertTrue(voice.canTalk, "the Go pick's key can dictate")
        let name = OpenCodeGoModels.displayName("hy4-flash", providerID: go.id, storage: storage)
        XCTAssertTrue(voice.route.contains(name), "the route names the Go model, not the bridge: \(voice.route)")
        XCTAssertFalse(voice.route.contains("192.168.1.10"))
    }

    func testALiveRouteBringsTheSavedBridgeBack() throws {
        let fixture = try IsolatedTestStorage(prefix: "b0d-voice-back")
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        _ = try saveBridge(storage)
        let voice = makeVoice(storage: storage)

        ModelPicks.pick(.off, for: .voice, storage: storage)
        XCTAssertFalse(VoiceDirect.bridgeRuns(in: storage))
        XCTAssertFalse(voice.canTalkLive)

        VoiceDirect.setRoutePreference(.automatic, in: storage)
        XCTAssertTrue(VoiceDirect.bridgeRuns(in: storage))
        XCTAssertTrue(voice.canTalkLive, "the bridge comes back with a live route; nothing was deleted")
        XCTAssertTrue(voice.canTalk)
    }
}
