import CryptoKit
import XCTest
@testable import Poki

/// The relay removal: what it clears, what it keeps, and that it can run twice.
final class R2RelayCoreTests: XCTestCase {
    func testTheRelaySettingsAndIdentityAreClearedWhileChatsAndSettingsStay() throws {
        let isolated = try IsolatedTestStorage(prefix: "poki-r2relay")
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let defaults = storage.defaults

        defaults.set("https://relay.example.com", forKey: "relayAddress")
        defaults.set(true, forKey: "relayEnabled")
        defaults.set("https://hub.example.com", forKey: "pokimuse.muse.relayURL")
        defaults.set("chat kept", forKey: "chat.provider")
        defaults.set("sessions kept", forKey: "chat.installationID")
        let key = Curve25519.Signing.PrivateKey()
        try Keychain.write(key.rawRepresentation, account: "relay.ed25519", storage: storage)
        try Keychain.write(Data("connector secrets".utf8), account: "relay.secrets", storage: storage)

        XCTAssertTrue(RelayRemoval.clean(storage: storage))

        for name in RelayRemoval.defaultsKeys {
            XCTAssertNil(defaults.object(forKey: name), name)
        }
        XCTAssertEqual(defaults.string(forKey: "chat.provider"), "chat kept")
        XCTAssertEqual(defaults.string(forKey: "chat.installationID"), "sessions kept")
        XCTAssertNil(try Keychain.read("relay.secrets", storage: storage))
        XCTAssertNil(try Keychain.read("relay.ed25519", storage: storage))
        // The phone's identity is kept: a computer that knew it still does.
        XCTAssertEqual(try LocalLinkKey.load(storage: storage).publicKey.rawRepresentation, key.publicKey.rawRepresentation)
        XCTAssertTrue(defaults.bool(forKey: RelayRemoval.doneKey))
    }

    func testTheCleanupCanRunAgainWithoutLosingTheKeptKey() throws {
        let isolated = try IsolatedTestStorage(prefix: "poki-r2again")
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let key = Curve25519.Signing.PrivateKey()
        try Keychain.write(key.rawRepresentation, account: "relay.ed25519", storage: storage)

        XCTAssertTrue(RelayRemoval.clean(storage: storage))
        let kept = try LocalLinkKey.load(storage: storage).publicKey.rawRepresentation
        XCTAssertTrue(RelayRemoval.clean(storage: storage))
        XCTAssertEqual(try LocalLinkKey.load(storage: storage).publicKey.rawRepresentation, kept)
    }

    func testRunClearsInTheBackgroundAndMarksItDone() async throws {
        let isolated = try IsolatedTestStorage(prefix: "poki-r2run")
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let defaults = storage.defaults
        defaults.set("https://relay.example.com", forKey: "relayAddress")

        RelayRemoval.run(storage: storage)
        let until = Date().addingTimeInterval(5)
        while !defaults.bool(forKey: RelayRemoval.doneKey), Date() < until {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(defaults.object(forKey: "relayAddress"))
        XCTAssertTrue(defaults.bool(forKey: RelayRemoval.doneKey))
    }

    func testTheSettingsVaultNoLongerKeepsOrRestoresTheRelaySettings() throws {
        let isolated = try IsolatedTestStorage(prefix: "poki-r2vault")
        defer { try? isolated.tearDown() }
        let defaults = isolated.storage.defaults
        defaults.set("https://relay.example.com", forKey: "relayAddress")
        defaults.set(true, forKey: "relayEnabled")
        defaults.set("kept", forKey: "chat.provider")

        var backup: Data?
        SettingsVault.save(defaults: defaults, read: { nil }, write: { backup = $0 })
        let saved = try PropertyListSerialization.propertyList(from: XCTUnwrap(backup), format: nil) as? [String: Any]
        XCTAssertNil(saved?["relayAddress"])
        XCTAssertNil(saved?["relayEnabled"])
        XCTAssertEqual(saved?["chat.provider"] as? String, "kept")

        // A backup written before the removal still has them: they are not put back.
        defaults.removeObject(forKey: "relayAddress")
        defaults.removeObject(forKey: "relayEnabled")
        defaults.removeObject(forKey: "chat.provider")
        let old = try PropertyListSerialization.data(fromPropertyList: ["relayAddress": "https://relay.example.com", "relayEnabled": true, "chat.provider": "kept"], format: .binary, options: 0)
        SettingsVault.restore(defaults: defaults, read: { old })
        XCTAssertNil(defaults.object(forKey: "relayAddress"))
        XCTAssertNil(defaults.object(forKey: "relayEnabled"))
        XCTAssertEqual(defaults.string(forKey: "chat.provider"), "kept")
    }
}
