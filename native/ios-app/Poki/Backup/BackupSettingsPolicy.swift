import Foundation

enum BackupSettingKind: String, Sendable {
    case string, bool, integer
}

/// The only UserDefaults keys a backup may read or write, by explicit allowlist. Keychain items,
/// SettingsVault's copies (its account is `settings.v1`, and its keys and `chat.`/`voice.`/`models.`
/// prefixes are left out here), model keys, relay identity, pairing and signing material, drafts,
/// Screen History contents and debug switches are never enumerated or exported.
enum BackupSettingsPolicy {
    static let allowed: [String: BackupSettingKind] = [
        "pokiGlass": .string,
        "pokiSystemIcons": .string,
        "pokiResetTips": .bool,
        "pokiMoodCycle": .string,
        "senses.learnHabits": .bool,
        "senses.suggests": .bool,
        "senses.agentAsks": .bool,
        "history.enabled": .bool,
        "history.listMode": .string,
        "history.retentionDays": .integer,
        "history.summaryDays": .integer,
        "history.storageMegabytes": .integer,
        "background.askedAlways": .bool,
        "loopback.cellularAsked": .bool,
    ]

    /// Words that may never appear in a backed-up setting key, even if a later edit adds one to `allowed`.
    static let forbiddenFragments = [
        "key", "token", "secret", "password", "passwd", "credential", "cookie", "auth",
        "pairing", "relay", "signing", "identity", "apple", "account", "settings.v1", "vault",
        "probe", "draft", "prompt", "history.included", "history.excluded",
    ]

    static let allowedKeys: Set<String> = Set(allowed.keys)

    static func kind(for key: String) -> BackupSettingKind? {
        guard let kind = allowed[key] else { return nil }
        let lower = key.lowercased()
        guard !forbiddenFragments.contains(where: { lower.contains($0) }) else { return nil }
        return kind
    }

    static func isExportable(_ key: String) -> Bool { kind(for: key) != nil }

    /// Reads only the allowlisted keys that exist. Typed accessors keep plist booleans and numbers apart.
    static func export(from defaults: UserDefaults) -> [String: BackupValue] {
        var out: [String: BackupValue] = [:]
        for key in allowed.keys.sorted() {
            guard let kind = kind(for: key), defaults.object(forKey: key) != nil else { continue }
            switch kind {
            case .string:
                if let value = defaults.string(forKey: key) { out[key] = .string(value) }
            case .bool:
                out[key] = .bool(defaults.bool(forKey: key))
            case .integer:
                out[key] = .number(Double(defaults.integer(forKey: key)))
            }
        }
        return out
    }

    /// Writes only allowlisted keys with the right value type and drops anything else in the payload.
    /// Merge keeps current settings the backup does not mention. Replace first clears the allowlisted
    /// keys that exist now, so the settings end up as the backup has them.
    @discardableResult
    static func apply(_ incoming: [String: BackupValue], to defaults: UserDefaults, mode: BackupRestoreMode) -> Int {
        var applied = 0
        if mode == .replace {
            for key in allowed.keys.sorted() where kind(for: key) != nil && defaults.object(forKey: key) != nil {
                defaults.removeObject(forKey: key)
            }
        }
        for (key, value) in incoming.sorted(by: { $0.key < $1.key }) {
            guard let kind = kind(for: key) else { continue }
            switch (kind, value) {
            case (.string, .string(let text)):
                defaults.set(text, forKey: key)
                applied += 1
            case (.bool, .bool(let flag)):
                defaults.set(flag, forKey: key)
                applied += 1
            case (.integer, .number(let number)):
                guard number.isFinite, number == number.rounded(), abs(number) <= 9_007_199_254_740_992 else { continue }
                defaults.set(Int(number), forKey: key)
                applied += 1
            default:
                continue
            }
        }
        return applied
    }
}
