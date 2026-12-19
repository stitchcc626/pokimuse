import Foundation

/// Bounds for untrusted plugin input. Every manifest, archive, field and prompt the plugin center
/// reads is held to these limits before it is decoded, stored or injected.
enum PluginLimits {
    /// Largest single JSON manifest (raw file, or manifest entry inside a ZIP).
    static let manifestBytes = 256 * 1024
    /// Largest imported ZIP file.
    static let archiveBytes = 4 * 1024 * 1024
    /// Most entries a ZIP may hold. Only the manifest and prompt are ever read.
    static let archiveEntries = 64
    /// Most uncompressed bytes a ZIP's entries may add up to.
    static let archiveUncompressedBytes = 8 * 1024 * 1024
    /// Longest entry name in bytes.
    static let archiveEntryNameBytes = 256
    /// Largest prompt.md entry inside a ZIP.
    static let promptFileBytes = 32 * 1024
    static let idLength = 64
    static let nameLength = 120
    static let versionLength = 32
    static let descriptionLength = 1000
    static let promptLength = 16_000
    static let skillNameLength = 120
    static let skillsCount = 64
}

/// Why a plugin package was rejected. Messages are shown to the owner, so they name the limit or
/// the field without echoing untrusted content beyond the entry or ID that failed.
enum PluginPackageError: Error, LocalizedError, Equatable {
    case unsupportedFileType(String)
    case fileTooLarge(limit: Int)
    case fieldTooLong(field: String, limit: Int)
    case invalidManifest(String)
    case invalidID(String)
    case notInstalled(String)
    case archiveCorrupt(String)
    case archiveTooManyEntries(limit: Int)
    case archiveTooLarge(limit: Int)
    case archiveUnsupported(String)
    case archiveUnsafePath(String)
    case archiveSymbolicLink(String)
    case archiveDuplicateEntry(String)
    case archiveUnsupportedCompression(Int)
    case archiveManifestMissing
    case archiveManifestAmbiguous

    var errorDescription: String? {
        switch self {
        case .unsupportedFileType(let name):
            return "“\(name)” is not a plugin manifest (.json) or package (.zip)."
        case .fileTooLarge(let limit):
            return "The file is larger than the \(limit / 1024) KB limit."
        case .fieldTooLong(let field, let limit):
            return "“\(field)” is longer than the \(limit)-character limit."
        case .invalidManifest(let reason):
            return "The plugin manifest is invalid: \(reason)"
        case .invalidID(let id):
            return "The plugin ID “\(id)” is not allowed. Use 1–\(PluginLimits.idLength) letters, digits, dots, underscores or hyphens, not starting with a dot."
        case .notInstalled(let id):
            return "The plugin “\(id)” is not installed."
        case .archiveCorrupt(let reason):
            return "The plugin package is damaged: \(reason)"
        case .archiveTooManyEntries(let limit):
            return "The package has more than \(limit) entries."
        case .archiveTooLarge(let limit):
            return "The package is larger than the \(limit / 1024) KB limit when unpacked."
        case .archiveUnsupported(let reason):
            return "The package is not supported: \(reason)"
        case .archiveUnsafePath(let path):
            return "The package contains an unsafe path: “\(path)”."
        case .archiveSymbolicLink(let path):
            return "The package contains a symbolic link: “\(path)”."
        case .archiveDuplicateEntry(let path):
            return "The package contains the entry “\(path)” more than once."
        case .archiveUnsupportedCompression(let method):
            return "The package uses an unsupported compression method (\(method))."
        case .archiveManifestMissing:
            return "The package has no plugin.json or manifest.json at its root or in one top-level folder."
        case .archiveManifestAmbiguous:
            return "The package has more than one manifest. Keep a single plugin.json or manifest.json."
        }
    }
}

/// UTF-8 text with an optional byte-order mark, the only text decoding plugin input uses.
enum PluginText {
    static func utf8(_ data: Data) -> String? {
        var body = data
        if body.count >= 3, body[body.startIndex] == 0xEF, body[body.startIndex + 1] == 0xBB, body[body.startIndex + 2] == 0xBF {
            body = body.dropFirst(3)
        }
        return String(data: body, encoding: .utf8)
    }
}

/// A local plugin manifest: the only thing an imported package can contribute is this text and a
/// list of names of existing Poki skills. Imported code is never run and imported skills are never
/// created here; SkillStore stays the one owner of skills.
struct PluginManifest: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var version: String
    var description: String
    var prompt: String
    /// Names of existing skills in SkillStore that this plugin offers while enabled.
    var skills: [String]
    var enabled: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, prompt, skills, enabled
    }

    init(id: String, name: String, version: String, description: String, prompt: String, skills: [String], enabled: Bool) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.prompt = prompt
        self.skills = skills
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let container: KeyedDecodingContainer<CodingKeys>
        do {
            container = try decoder.container(keyedBy: CodingKeys.self)
        } catch {
            throw PluginPackageError.invalidManifest("the top level must be a JSON object.")
        }
        let rawID = try Self.string(container, .id, required: true) ?? ""
        let rawName = try Self.string(container, .name) ?? ""
        let rawVersion = try Self.string(container, .version) ?? ""
        let rawDescription = try Self.string(container, .description) ?? ""
        let rawPrompt = try Self.string(container, .prompt) ?? ""
        let rawSkills = try Self.skillNames(container)
        let rawEnabled: Bool
        if container.contains(.enabled), try !container.decodeNil(forKey: .enabled) {
            do {
                rawEnabled = try container.decode(Bool.self, forKey: .enabled)
            } catch {
                throw PluginPackageError.invalidManifest("“enabled” must be true or false.")
            }
        } else {
            rawEnabled = true
        }
        self = try Self.normalized(id: rawID, name: rawName, version: rawVersion, description: rawDescription,
                                   prompt: rawPrompt, skills: rawSkills, enabled: rawEnabled)
    }

    private static func string(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, required: Bool = false) throws -> String? {
        guard container.contains(key) else {
            if required { throw PluginPackageError.invalidManifest("“\(key.stringValue)” is required.") }
            return nil
        }
        do {
            if try container.decodeNil(forKey: key) {
                if required { throw PluginPackageError.invalidManifest("“\(key.stringValue)” is required.") }
                return nil
            }
            return try container.decode(String.self, forKey: key)
        } catch let error as PluginPackageError {
            throw error
        } catch {
            throw PluginPackageError.invalidManifest("“\(key.stringValue)” must be a string.")
        }
    }

    /// One entry of `skills`: a name, or `{"name": ...}` with any other fields ignored.
    private struct SkillReference: Decodable {
        struct Named: Decodable { let name: String }
        let name: String

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let text = try? single.decode(String.self) {
                name = text
                return
            }
            do {
                name = try single.decode(Named.self).name
            } catch {
                throw PluginPackageError.invalidManifest("“skills” must be a list of skill names.")
            }
        }
    }

    /// `skills` accepts a list of names, or a list of `{"name": ...}` objects, in any mix.
    /// Anything else is rejected rather than silently dropped.
    private static func skillNames(_ container: KeyedDecodingContainer<CodingKeys>) throws -> [String] {
        guard container.contains(.skills) else { return [] }
        do { if try container.decodeNil(forKey: .skills) { return [] } } catch { throw PluginPackageError.invalidManifest("“skills” must be a list of skill names.") }
        do {
            return try container.decode([SkillReference].self, forKey: .skills).map(\.name)
        } catch let error as PluginPackageError {
            throw error
        } catch {
            throw PluginPackageError.invalidManifest("“skills” must be a list of skill names.")
        }
    }

    /// The one place manifest values become trusted enough to store. Trims, applies defaults,
    /// validates the ID whitelist and enforces every field limit.
    static func normalized(id: String, name: String, version: String, description: String,
                           prompt: String, skills: [String], enabled: Bool) throws -> PluginManifest {
        let id = try validatedID(id)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = normalizePrompt(prompt)

        let finalName = cleanName.isEmpty ? id : cleanName
        let finalVersion = cleanVersion.isEmpty ? "1.0.0" : cleanVersion
        try checkLength(finalName, field: "name", limit: PluginLimits.nameLength)
        try checkLength(finalVersion, field: "version", limit: PluginLimits.versionLength)
        try checkLength(cleanDescription, field: "description", limit: PluginLimits.descriptionLength)
        try checkLength(cleanPrompt, field: "prompt", limit: PluginLimits.promptLength)

        var seen = Set<String>()
        var cleanSkills: [String] = []
        for raw in skills {
            let skill = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if skill.isEmpty { continue }
            try checkLength(skill, field: "skills", limit: PluginLimits.skillNameLength)
            guard seen.insert(skill.lowercased()).inserted else { continue }
            cleanSkills.append(skill)
            guard cleanSkills.count <= PluginLimits.skillsCount else {
                throw PluginPackageError.fieldTooLong(field: "skills", limit: PluginLimits.skillsCount)
            }
        }
        return PluginManifest(id: id, name: finalName, version: finalVersion, description: cleanDescription,
                              prompt: cleanPrompt, skills: cleanSkills, enabled: enabled)
    }

    /// Only [A-Za-z0-9._-], 1–64 characters, never a dot-leading or double-dot name, so an ID can
    /// always be used as a single file name inside the plugin folder.
    static func validatedID(_ raw: String) throws -> String {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.utf8.count <= PluginLimits.idLength else { throw PluginPackageError.invalidID(id) }
        guard !id.hasPrefix("."), !id.contains("..") else { throw PluginPackageError.invalidID(id) }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        guard id.allSatisfy({ allowed.contains($0) }) else { throw PluginPackageError.invalidID(id) }
        return id
    }

    static func normalizePrompt(_ prompt: String) -> String {
        prompt.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func checkLength(_ value: String, field: String, limit: Int) throws {
        guard value.count <= limit else { throw PluginPackageError.fieldTooLong(field: field, limit: limit) }
    }

    /// Decodes untrusted manifest bytes. Unknown JSON fields are ignored; a sibling prompt.md may
    /// stand in when the manifest carries no prompt of its own.
    static func decoded(from data: Data, fallbackPrompt: String? = nil) throws -> PluginManifest {
        guard data.count <= PluginLimits.manifestBytes else { throw PluginPackageError.fileTooLarge(limit: PluginLimits.manifestBytes) }
        // A UTF-8 byte-order mark is not JSON; drop it before decoding.
        var body = data
        if body.count >= 3, body[body.startIndex] == 0xEF, body[body.startIndex + 1] == 0xBB, body[body.startIndex + 2] == 0xBF {
            body = Data(body.dropFirst(3))
        }
        let manifest: PluginManifest
        do {
            manifest = try JSONDecoder().decode(PluginManifest.self, from: body)
        } catch let error as PluginPackageError {
            throw error
        } catch {
            throw PluginPackageError.invalidManifest("it is not valid JSON with the expected fields.")
        }
        if manifest.prompt.isEmpty, let fallbackPrompt, !normalizePrompt(fallbackPrompt).isEmpty {
            return try normalized(id: manifest.id, name: manifest.name, version: manifest.version,
                                  description: manifest.description, prompt: fallbackPrompt,
                                  skills: manifest.skills, enabled: manifest.enabled)
        }
        return manifest
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
