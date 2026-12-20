import Foundation

// The backup file format. One pretty-printed JSON document carries a version, the export time, the
// app version, the payload and a SHA-256 checksum over everything else in the file. The checksum is
// computed on a canonical (sorted-key, compact) encoding, so it does not depend on formatting.
//
// What is never in a backup: Keychain items (model keys, connector tokens, SettingsVault copies),
// relay identity, pairing and signing material, logs, diagnostic bundles, temporary files and
// downloads. The payload only carries explicitly allowlisted settings, the three stores' own data,
// installed plugin manifests, and files from the one allowlisted sandbox folder.

enum PokimuseBackupError: Error, LocalizedError, Equatable {
    case notABackup
    case unsupportedVersion(Int)
    case invalidContents(String)
    case checksumMismatch
    case tooLarge(bytes: Int, limit: Int)
    case snapshotFailed(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .notABackup:
            return "This file is not a pokimuse backup."
        case .unsupportedVersion(let version):
            return "This backup uses format version \(version); this version of pokimuse reads version \(PokimuseBackupCodec.currentVersion). Update pokimuse and try again."
        case .invalidContents(let detail):
            return "The backup could not be read: \(detail)"
        case .checksumMismatch:
            return "The backup is damaged or was changed after it was exported (SHA-256 checksum mismatch)."
        case .tooLarge(let bytes, let limit):
            return "The backup is too large (\(bytes) bytes; the limit is \(limit) bytes)."
        case .snapshotFailed(let detail):
            return "A local safety snapshot could not be saved, so nothing was replaced: \(detail)"
        case .io(let detail):
            return "The backup file could not be written: \(detail)"
        }
    }
}

enum BackupRestoreMode: String, Codable, Sendable {
    /// Adds what the backup has and keeps what is already on the phone.
    case merge
    /// Puts the phone back to the backup's state. UI must confirm again; a local snapshot is made first.
    case replace
}

/// One locally installed plugin (Poki/Plugins): its manifest fields and, when readable, the
/// manifest JSON itself so it can be offered back to PluginCenter on restore. Plugin manifests
/// hold text and existing skill names only; no credentials or sign-ins live in them.
struct BackupPluginEntry: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var version: String
    var enabled: Bool
    var skills: [String]
    /// Base64 of the UTF-8 manifest JSON (`id`, `name`, `version`, `description`, `prompt`, `skills`,
    /// `enabled`), or nil when the manifest could not be read.
    var manifestBase64: String? = nil

    /// The ID rule PluginCenter validates: [A-Za-z0-9._-], 1...64 bytes, not dot-leading, no "..".
    /// Checked before a backup-supplied ID is used to build a manifest file name.
    static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 64, !id.hasPrefix("."), !id.contains("..") else { return false }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        return id.allSatisfy { allowed.contains($0) }
    }
}

/// One sandbox file. `path` is "<root name>/<relative path>". `contentBase64` is present only when
/// the owner chose to include contents and the file fit the size budget.
struct BackupSandboxEntry: Codable, Equatable, Sendable {
    var path: String
    var size: Int
    var modifiedAt: String
    var sha256: String
    var contentBase64: String?

    var hasContent: Bool { contentBase64 != nil }
}

struct PokimuseBackupPayload: Codable, Equatable, Sendable {
    var settings: [String: BackupValue] = [:]
    var memory: BackupValue? = nil
    var museGoals: BackupValue? = nil
    var sessions: [BackupValue] = []
    var plugins: [BackupPluginEntry] = []
    var sandbox: [BackupSandboxEntry] = []
}

struct PokimuseBackupFile: Codable, Equatable, Sendable {
    var format: String
    var schemaVersion: Int
    var exportedAt: String
    var appVersion: String
    var checksum: String
    var payload: PokimuseBackupPayload

    var summary: PokimuseBackupSummary {
        payload.summary(schemaVersion: schemaVersion, exportedAt: exportedAt, appVersion: appVersion)
    }
}

struct PokimuseBackupSummary: Equatable, Sendable {
    var schemaVersion: Int = PokimuseBackupCodec.currentVersion
    var exportedAt: String = ""
    var appVersion: String = ""
    var settings: Int = 0
    var memoryNotes: Int = 0
    var memorySkills: Int = 0
    var hasMemory: Bool = false
    var museGoals: Int = 0
    var sessions: Int = 0
    var plugins: Int = 0
    var sandboxFiles: Int = 0
    var sandboxFilesWithContent: Int = 0
}

extension PokimuseBackupPayload {
    func summary(schemaVersion: Int, exportedAt: String, appVersion: String) -> PokimuseBackupSummary {
        var out = PokimuseBackupSummary()
        out.schemaVersion = schemaVersion
        out.exportedAt = exportedAt
        out.appVersion = appVersion
        out.settings = settings.count
        if let memory, memory != .null {
            out.hasMemory = true
            out.memoryNotes = memory["notes"]?.arrayValue?.count ?? 0
            out.memorySkills = memory["skills"]?.arrayValue?.count ?? 0
        }
        out.museGoals = museGoals?.arrayValue?.count ?? 0
        out.sessions = sessions.count
        out.plugins = plugins.count
        out.sandboxFiles = sandbox.count
        out.sandboxFilesWithContent = sandbox.filter { $0.contentBase64 != nil }.count
        return out
    }
}

enum PokimuseBackupCodec {
    static let format = "pokimuse.backup"
    static let currentVersion = 1
    static let minimumVersion = 1
    /// A backup larger than this is refused before it is parsed.
    static let maxFileBytes = 64 * 1024 * 1024

    // A fresh encoder per use: JSONEncoder is not safe to share once encoding can run off the
    // main actor while a decode on it checks a checksum.
    static var prettyEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static var canonicalEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func date(fromISO8601 string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    static func filenameDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// SHA-256 over the canonical encoding of the file with its checksum left empty.
    static func checksum(of file: PokimuseBackupFile) -> String {
        var body = file
        body.checksum = ""
        guard let data = try? canonicalEncoder.encode(body) else { return "" }
        return "sha256:" + BackupSHA256.hex(data)
    }

    static func encode(_ payload: PokimuseBackupPayload, exportedAt: Date, appVersion: String) throws -> Data {
        var file = PokimuseBackupFile(format: format, schemaVersion: currentVersion, exportedAt: iso8601(exportedAt), appVersion: appVersion, checksum: "", payload: payload)
        file.checksum = checksum(of: file)
        do {
            return try prettyEncoder.encode(file)
        } catch {
            throw PokimuseBackupError.io(String(describing: error))
        }
    }

    /// Reads and verifies a backup: size, JSON shape, format, version, then SHA-256. Nothing is
    /// returned unless every check passes, so callers only ever apply a whole, intact file.
    static func decode(_ data: Data) throws -> PokimuseBackupFile {
        guard data.count <= maxFileBytes else {
            throw PokimuseBackupError.tooLarge(bytes: data.count, limit: maxFileBytes)
        }
        guard !data.isEmpty else { throw PokimuseBackupError.notABackup }
        guard let raw = try? JSONDecoder().decode(BackupValue.self, from: data), let object = raw.objectValue else {
            throw PokimuseBackupError.notABackup
        }
        guard object["format"]?.stringValue == format else { throw PokimuseBackupError.notABackup }
        guard let version = object["schemaVersion"]?.intValue else {
            throw PokimuseBackupError.invalidContents("missing schemaVersion")
        }
        guard version >= minimumVersion, version <= currentVersion else {
            throw PokimuseBackupError.unsupportedVersion(version)
        }
        let file: PokimuseBackupFile
        do {
            file = try JSONDecoder().decode(PokimuseBackupFile.self, from: data)
        } catch {
            throw PokimuseBackupError.invalidContents("unexpected backup structure")
        }
        guard file.format == format, file.schemaVersion == version else { throw PokimuseBackupError.notABackup }
        guard file.checksum.hasPrefix("sha256:"), file.checksum.count == 7 + 64 else {
            throw PokimuseBackupError.checksumMismatch
        }
        let expected = checksum(of: file)
        guard constantTimeEquals(file.checksum.lowercased(), expected) else {
            throw PokimuseBackupError.checksumMismatch
        }
        return file
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<x.count { difference |= x[index] ^ y[index] }
        return difference == 0
    }
}
