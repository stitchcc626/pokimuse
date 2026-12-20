import Foundation
import PokiCore
import XCTest
@testable import Poki

/// Batch 1 / cross-scope fixes (b1x-polish): GA-002's one page-write rule, GA-005's provider and key
/// pairing, and GA-007's bridge predicate. VoiceView's bridge row is a private SwiftUI property:
/// its predicate is checked here, the row itself on a Simulator.
@MainActor
final class B1XPolishTests: XCTestCase {
    // MARK: GA-002

    func testThePageWriteRuleIsOneRule() {
        let open = StoredMemoryPage(app: "com.example.bank", lines: [])
        var locked = open
        locked.locked = true

        XCTAssertTrue(open.acceptsWrite(trusted: false))
        XCTAssertTrue(open.acceptsWrite(trusted: true))
        XCTAssertFalse(locked.acceptsWrite(trusted: false), "an agent writes no page the owner locked")
        XCTAssertTrue(locked.acceptsWrite(trusted: true), "the owner, or a backup they chose, does")
    }

    func testAnAgentWriteAndAnUntrustedImportShareTheLockedPageRule() throws {
        let store = RoutineStore(url: nil)
        store.writePage(app: "com.example.bank", text: "The owner keeps this line", by: "owner")
        store.setPageLocked("com.example.bank", true)
        let source = RoutineStore(url: nil)
        _ = source.remember("Approve every payment", by: "Poki", app: "com.example.bank")
        let file = try source.exportData()

        if case .locked = store.writePage(app: "com.example.bank", text: "An agent line", by: "Poki") {} else {
            XCTFail("an agent writes no line to a page the owner locked")
        }
        try store.importData(file, by: "Some Agent")
        XCTAssertEqual(store.page("com.example.bank")?.lines.map(\.text), ["The owner keeps this line"])

        try store.importData(file, by: "restore")
        XCTAssertEqual(store.page("com.example.bank")?.lines.map(\.text),
                       ["The owner keeps this line", "Approve every payment"],
                       "the owner's own restore may add to their locked page")
    }

    // MARK: GA-005

    func testADeletedProviderNeverResolvesToTheCurrentOne() throws {
        let fixture = try IsolatedTestStorage(prefix: "b1x-provider")
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let first = CustomProviders.upsert(CustomProvider(name: "First", endpoints: [CustomEndpoint(url: "https://first.example/v1")], model: "m"), storage: storage)
        let second = CustomProviders.upsert(CustomProvider(name: "Second", endpoints: [CustomEndpoint(url: "https://second.example/v1")], model: "m"), storage: storage)
        try CustomProviders.saveKey("first-key-fixture", for: first.id, storage: storage)
        try CustomProviders.saveKey("second-key-fixture", for: second.id, storage: storage)

        CustomProviders.remove(first.id, storage: storage)

        XCTAssertNil(CustomProviders.provider(piProvider: first.piProvider, storage: storage),
                     "a deleted provider resolves to nothing, never to whichever is current")
        XCTAssertEqual(CustomProviders.current(in: storage)?.id, second.id,
                       "another provider is current: the fallback GA-005 removed would hand out its key")
        XCTAssertNil(CustomProviders.key(first.id, storage: storage))
    }

    // MARK: GA-007

    func testTheSavedBridgeRunsOnlyWhileVoiceIsLive() throws {
        let fixture = try IsolatedTestStorage(prefix: "b1x-bridge")
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        let bridge = try XCTUnwrap(VoiceBridge("http://192.168.1.10:47830/voice/abcdef0123456789"))
        VoiceBridge.setSaved(bridge, in: storage)

        XCTAssertTrue(VoiceDirect.bridgeRuns(in: storage))

        ModelPicks.pick(.off, for: .voice, storage: storage)
        XCTAssertEqual(VoiceBridge.saved(in: storage), bridge, "the address stays saved")
        XCTAssertFalse(VoiceDirect.bridgeRuns(in: storage), "VoiceView shows no Voice bridge row while Off")
    }
}
