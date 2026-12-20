import CryptoKit
import Foundation
import Security
import os

/// The phone's Ed25519 key for local links (USB or Wi-Fi), made once and kept in the keychain.
/// The relay it was first made for is gone; RelayRemoval clears what that left behind.
enum LocalLinkKey {
    /// The Keychain account of the key the local link handshake signs with.
    static let account = "localLink.ed25519"
    /// The relay identity's key account, from the versions before the relay was removed.
    static let legacyAccount = "relay.ed25519"
    private static let lock = NSLock()

    static func load(storage: PokiStorage = .live) throws -> Curve25519.Signing.PrivateKey {
        try lock.withLock {
            if let raw = try Keychain.read(account, storage: storage) {
                return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
            }
            // The phone's old relay key is the same Ed25519 identity: keep it, so a computer that
            // knew this phone still does.
            if let raw = try Keychain.read(legacyAccount, storage: storage) {
                try Keychain.write(raw, account: account, storage: storage)
                return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
            }
            let made = Curve25519.Signing.PrivateKey()
            try Keychain.write(made.rawRepresentation, account: account, storage: storage)
            return made
        }
    }
}

/// Clears what the removed relay left on the phone: its address and switches (MCP relay and Muse
/// hub), its signing key and the connector secrets. Chats, sessions and every other setting stay.
/// Every step is a no-op once done, so it is safe to run again; it never throws, and the Keychain
/// work runs off the main thread, so a launch is never held up or stopped by it.
enum RelayRemoval {
    static let doneKey = "relayRemoval.done"
    /// The settings the two relays kept: the MCP relay's address and switch, the Muse hub's address.
    static let defaultsKeys = ["relayAddress", "relayEnabled", "pokimuse.muse.relayURL"]
    /// The relay identity's Keychain items: its Ed25519 key and the connector secrets.
    static let keychainAccounts = ["relay.ed25519", "relay.secrets"]
    private static let queue = DispatchQueue(label: "nz.zheha.poki.relay-removal", qos: .utility)

    /// Runs in the background. Once everything is gone this is a no-op; a relay setting that an old
    /// backup put back makes it run again.
    static func run(storage: PokiStorage = .live) {
        let defaults = storage.defaults
        let hasSettings = defaultsKeys.contains { defaults.object(forKey: $0) != nil }
        guard hasSettings || !defaults.bool(forKey: doneKey) else { return }
        queue.async { _ = clean(storage: storage) }
    }

    /// Does the cleanup now. Returns false when the Keychain could not be read or written; the next
    /// launch tries again. The local-link key is kept, not the relay identity.
    @discardableResult
    static func clean(storage: PokiStorage = .live) -> Bool {
        let defaults = storage.defaults
        for key in defaultsKeys { defaults.removeObject(forKey: key) }
        var complete = true
        do { _ = try LocalLinkKey.load(storage: storage) } catch { complete = false }
        for account in keychainAccounts where complete || account != LocalLinkKey.legacyAccount {
            if !Keychain.delete(account, storage: storage) { complete = false }
        }
        if complete {
            defaults.set(true, forKey: doneKey)
            NSLog("Poki: removed the relay settings and connector identity")
        }
        return complete
    }
}

/// Immutable storage boundary binding defaults, app-group defaults, Keychain services,
/// Codex home directory, and pairing file location explicitly per instance.
struct PokiStorage: @unchecked Sendable {
    let defaults: UserDefaults
    let appGroupDefaults: UserDefaults
    let keychainService: String
    let codexService: String
    let codexHome: URL
    let pairingFileURL: URL

    var phonePairingFileURL: URL {
        pairingFileURL.deletingLastPathComponent().appendingPathComponent("pairing-phone.plist")
    }

    static let live = PokiStorage(
        defaults: .standard,
        appGroupDefaults: SharedContainer.defaults,
        keychainService: Keychain.defaultServiceName,
        codexService: CodexAccount.defaultServiceName,
        codexHome: URL.applicationSupportDirectory.appending(path: "CodexVoice", directoryHint: .isDirectory),
        pairingFileURL: AppFiles.pairingFile
    )
}

extension AppLocalization {
    convenience init(storage: PokiStorage) {
        self.init(defaults: storage.defaults, appGroupDefaults: storage.appGroupDefaults)
    }
}

enum Keychain {
    static let defaultServiceName = "nz.zheha.poki"
    static let defaultService = defaultServiceName

    static func read(_ account: String, storage: PokiStorage) throws -> Data? {
        try read(account, service: storage.keychainService)
    }

    static func write(_ data: Data, account: String, storage: PokiStorage) throws {
        try write(data, account: account, service: storage.keychainService)
    }

    @discardableResult
    static func delete(_ account: String, storage: PokiStorage) -> Bool {
        delete(account, service: storage.keychainService)
    }

    static func read(_ account: String, service name: String = defaultService) throws -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: name, kSecAttrAccount as String: account, kSecReturnData as String: true]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return result as? Data
    }

    static func readWithAttributes(
        _ account: String,
        service name: String = defaultService
    ) throws -> (data: Data, modified: Date?, accessible: String?)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: name,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data else { return nil }
        return (
            data: data,
            modified: item[kSecAttrModificationDate as String] as? Date,
            accessible: item[kSecAttrAccessible as String] as? String
        )
    }

    static func readAll(
        service name: String
    ) throws -> [(account: String, data: Data, modified: Date?, accessible: String?)] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: name,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String,
                  let data = item[kSecValueData as String] as? Data else { return nil }
            return (
                account: account,
                data: data,
                modified: item[kSecAttrModificationDate as String] as? Date,
                accessible: item[kSecAttrAccessible as String] as? String
            )
        }
    }

    private static let cachedAccessGroups = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    private static func cacheKey(service: String, account: String) -> String {
        "\(service)\u{0}\(account)"
    }

    static func write(_ data: Data, account: String, service name: String = defaultService) throws {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: name, kSecAttrAccount as String: account]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let key = cacheKey(service: name, account: account)
        if let cachedGroup = cachedAccessGroups.withLock({ $0[key] }) {
            var scoped = base
            scoped[kSecAttrAccessGroup as String] = cachedGroup
            let updateStatus = SecItemUpdate(scoped as CFDictionary, attributes as CFDictionary)
            if updateStatus == errSecSuccess { return }
            cachedAccessGroups.withLock { _ = $0.removeValue(forKey: key) }
        }
        var status = SecItemAdd(base.merging(attributes) { _, value in value } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            var match = base
            match[kSecReturnAttributes as String] = true
            match[kSecMatchLimit as String] = kSecMatchLimitAll
            var result: CFTypeRef?
            status = SecItemCopyMatching(match as CFDictionary, &result)
            guard status == errSecSuccess,
                  let items = result as? [[String: Any]], items.count == 1,
                  let group = items[0][kSecAttrAccessGroup as String] as? String else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status == errSecSuccess ? errSecMissingEntitlement : status))
            }
            var scoped = base
            scoped[kSecAttrAccessGroup as String] = group
            status = SecItemUpdate(scoped as CFDictionary, attributes as CFDictionary)
            if status == errSecSuccess {
                cachedAccessGroups.withLock { $0[key] = group }
            }
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func updateAccessibility(
        _ account: String,
        service name: String = defaultService,
        accessible: CFString
    ) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: name,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: accessible,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    @discardableResult
    static func delete(_ account: String, service name: String = defaultService) -> Bool {
        do { try remove(account, service: name); return true } catch { return false }
    }

    static func remove(_ account: String, service name: String = defaultService) throws {
        cachedAccessGroups.withLock { _ = $0.removeValue(forKey: cacheKey(service: name, account: account)) }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: name, kSecAttrAccount as String: account]
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

extension Data {
    /// base64url (RFC 4648 §5) without padding, as `base64URL` makes it.
    init?(base64URL text: String) {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}
