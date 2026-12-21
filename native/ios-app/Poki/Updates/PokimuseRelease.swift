import Foundation

/// Where a release list came from. AtomGit is the primary source; Gitee and GitHub are fallbacks.
enum PokimuseReleaseSource: String, Sendable, Equatable, CaseIterable {
    case atomgit
    case gitee
    case github

    var displayName: String {
        switch self {
        case .atomgit: return "AtomGit"
        case .gitee: return "Gitee"
        case .github: return "GitHub"
        }
    }
}

/// One downloadable file attached to a release.
struct PokimuseReleaseAsset: Equatable, Sendable, Identifiable {
    let name: String
    let downloadURL: URL
    let size: Int64?
    let contentType: String?
    /// Optional asset digest from the release API (GitHub: `sha256:<hex>`); Gitee may omit it.
    let digest: String?

    var id: String { "\(name)#\(downloadURL.absoluteString)" }

    /// The installer package: any asset whose name ends in `.ipa`, case-insensitively.
    var isIPA: Bool {
        name.lowercased().hasSuffix(".ipa")
    }

    /// The build manifest published beside an IPA: `BUILD-INFO.json` (or a renamed variant).
    var isBuildInfo: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".json") && lower.contains("build-info")
    }
}

/// A release as the update centre shows it, normalized from the AtomGit, Gitee and GitHub release APIs.
struct PokimuseRelease: Equatable, Sendable, Identifiable {
    let tag: String
    let name: String
    let body: String
    let publishedAt: Date?
    let assets: [PokimuseReleaseAsset]
    let source: PokimuseReleaseSource
    let isPrerelease: Bool
    let htmlURL: URL?

    var id: String { "\(source.rawValue)://\(tag)" }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? tag : trimmed
    }

    /// Semantic version read from the tag, or from the release name when the tag carries none.
    var version: PokimuseVersion? {
        PokimuseVersion(parsing: tag) ?? PokimuseVersion(parsing: name)
    }

    var displayVersion: String { version?.description ?? tag }

    /// The IPA chosen for download when a release carries more than one `.ipa`.
    var ipaAsset: PokimuseReleaseAsset? { PokimuseAssetSelector.ipa(in: self) }

    /// The build manifest (`BUILD-INFO.json`) attached to the release, when there is one.
    var buildInfoAsset: PokimuseReleaseAsset? { PokimuseAssetSelector.buildInfo(in: self) }

    /// Release notes split into display blocks.
    var noteBlocks: [PokimuseNotesBlock] { PokimuseNotesParser.parse(body) }
}

// MARK: - Parsing

enum PokimuseReleaseParseError: Error, Equatable, LocalizedError {
    case invalidJSON
    case unexpectedShape

    var errorDescription: String? {
        switch self {
        case .invalidJSON: return "发布信息不是有效的 JSON"
        case .unexpectedShape: return "发布信息格式无法识别"
        }
    }
}

/// Parses the release arrays of all three APIs. AtomGit and Gitee v5 mirror GitHub's field names
/// (`tag_name`, `name`, `body`, `assets[].browser_download_url`, `created_at`); GitHub adds `published_at`.
/// The parser is deliberately lenient so a missing optional field never drops a release.
enum PokimuseReleaseParser {
    static func parse(_ data: Data, source: PokimuseReleaseSource) throws -> [PokimuseRelease] {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw PokimuseReleaseParseError.invalidJSON
        }

        let rawReleases: [[String: Any]]
        if let array = json as? [[String: Any]] {
            rawReleases = array
        } else if let object = json as? [String: Any] {
            if let array = object["releases"] as? [[String: Any]] {
                rawReleases = array
            } else if object["tag_name"] != nil {
                rawReleases = [object]
            } else {
                throw PokimuseReleaseParseError.unexpectedShape
            }
        } else if let array = json as? [Any] {
            rawReleases = array.compactMap { $0 as? [String: Any] }
            if rawReleases.isEmpty && !array.isEmpty { throw PokimuseReleaseParseError.unexpectedShape }
        } else {
            throw PokimuseReleaseParseError.unexpectedShape
        }

        return rawReleases
            .compactMap { release(from: $0, source: source) }
            .sorted(by: isNewerFirst)
    }

    /// Newest first: by version when both sides carry one, then by publish date, then by tag.
    static func isNewerFirst(_ lhs: PokimuseRelease, _ rhs: PokimuseRelease) -> Bool {
        switch (lhs.version, rhs.version) {
        case let (a?, b?) where a != b:
            return a > b
        default:
            break
        }
        if let a = lhs.publishedAt, let b = rhs.publishedAt, a != b { return a > b }
        if lhs.publishedAt != nil && rhs.publishedAt == nil { return true }
        if lhs.publishedAt == nil && rhs.publishedAt != nil { return false }
        return lhs.tag > rhs.tag
    }

    private static func release(from object: [String: Any], source: PokimuseReleaseSource) -> PokimuseRelease? {
        if bool(object["draft"]) == true { return nil }
        guard let tag = trimmedString(object["tag_name"]), !tag.isEmpty else { return nil }
        let name = trimmedString(object["name"]) ?? ""
        let body = string(object["body"]) ?? string(object["release_notes"]) ?? string(object["description"]) ?? ""
        let publishedAt = date(object["published_at"]) ?? date(object["created_at"]) ?? date(object["released_at"])
        let prerelease = bool(object["prerelease"]) ?? bool(object["is_prerelease"]) ?? false
        let htmlURL = string(object["html_url"]).flatMap(URL.init(string:))
        let assets = (object["assets"] as? [[String: Any]])?.compactMap { asset(from: $0, source: source) } ?? []
        return PokimuseRelease(tag: tag, name: name, body: body, publishedAt: publishedAt, assets: assets,
                               source: source, isPrerelease: prerelease, htmlURL: htmlURL)
    }

    private static func asset(from object: [String: Any], source: PokimuseReleaseSource) -> PokimuseReleaseAsset? {
        guard let name = trimmedString(object["name"]), !name.isEmpty else { return nil }
        let rawURL = trimmedString(object["browser_download_url"])
            ?? trimmedString(object["download_url"])
            ?? trimmedString(object["url"])
        guard let rawURL, let url = resolvedURL(rawURL, source: source) else { return nil }
        let size = (object["size"] as? NSNumber)?.int64Value
        let contentType = string(object["content_type"])
        let digest = trimmedString(object["digest"]) ?? trimmedString(object["sha256"])
        return PokimuseReleaseAsset(name: name, downloadURL: url, size: size, contentType: contentType, digest: digest)
    }

    /// Gitee and AtomGit occasionally return a relative asset URL; GitHub always returns an absolute one.
    private static func resolvedURL(_ raw: String, source: PokimuseReleaseSource) -> URL? {
        if raw.hasPrefix("//") { return URL(string: "https:" + raw) }
        if raw.hasPrefix("/") {
            let base = source == .atomgit ? "https://api.atomgit.com" : "https://gitee.com"
            return URL(string: base + raw)
        }
        guard let url = URL(string: raw), url.scheme != nil else { return nil }
        return url
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func trimmedString(_ value: Any?) -> String? {
        guard let text = string(value)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return text.isEmpty ? nil : text
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String {
            switch text.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    private static func date(_ value: Any?) -> Date? {
        guard let raw = value as? String else { return nil }
        return parseDate(raw)
    }

    static func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let parsed = iso.date(from: trimmed) { return parsed }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = iso.date(from: trimmed) { return parsed }
        // Gitee, AtomGit and hand-written fixtures sometimes omit the offset or the `T`.
        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        fallback.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            fallback.dateFormat = format
            if let parsed = fallback.date(from: trimmed) { return parsed }
        }
        return nil
    }
}

// MARK: - Build manifest

/// The facts `tools/pokimuse-build/build-ipa.sh` writes to `BUILD-INFO.json` beside an IPA.
struct PokimuseBuildInfo: Equatable, Sendable {
    let name: String?
    let version: String?
    let build: String?
    let bundleID: String?
    let displayName: String?
    let minimumOS: String?
    let arch: String?
    let signed: Bool?
    let ipa: String?
    let sizeBytes: Int64?
    let sha256: String?
    let launcher: String?
    let codexVoice: String?
    let builtAt: String?

    static func parse(_ data: Data) -> PokimuseBuildInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else { return nil }
        return parse(object)
    }

    static func parse(_ object: [String: Any]) -> PokimuseBuildInfo {
        func text(_ key: String) -> String? {
            if let value = object[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if let number = object[key] as? NSNumber { return number.stringValue }
            return nil
        }
        let signed: Bool? = {
            if let flag = object["signed"] as? Bool { return flag }
            if let number = object["signed"] as? NSNumber { return number.boolValue }
            return nil
        }()
        let size = (object["size_bytes"] as? NSNumber)?.int64Value
        return PokimuseBuildInfo(
            name: text("name"), version: text("version"), build: text("build"),
            bundleID: text("bundle_id"), displayName: text("display_name"), minimumOS: text("minimum_os"),
            arch: text("arch"), signed: signed, ipa: text("ipa"), sizeBytes: size, sha256: text("sha256"),
            launcher: text("launcher"), codexVoice: text("codex_voice"), builtAt: text("built_at")
        )
    }
}

// MARK: - Asset selection

enum PokimuseAssetSelector {
    /// Picks the installer among the release's `.ipa` assets: the app's own unsigned arm64 build
    /// first, and never a simulator/source archive when a real one exists.
    static func ipa(in release: PokimuseRelease) -> PokimuseReleaseAsset? {
        var best: (asset: PokimuseReleaseAsset, score: Int)?
        for asset in release.assets where asset.isIPA {
            let score = ipaScore(asset)
            if best == nil || score > best!.score { best = (asset, score) }
        }
        return best?.asset
    }

    /// Picks `BUILD-INFO.json`, tolerating a versioned name such as `BUILD-INFO-0.1.0.json`.
    static func buildInfo(in release: PokimuseRelease) -> PokimuseReleaseAsset? {
        let candidates = release.assets.filter(\.isBuildInfo)
        return candidates.first { $0.name.lowercased() == "build-info.json" } ?? candidates.first
    }

    static func ipaScore(_ asset: PokimuseReleaseAsset) -> Int {
        let name = asset.name.lowercased()
        var score = 0
        if name.contains("pokimuse") || name.contains("poki") { score += 4 }
        if name.contains("unsigned") || name.contains("arm64") { score += 2 }
        if name.contains("release") { score += 1 }
        if name.contains("simulator") || name.contains("x86") || name.contains("source") { score -= 4 }
        if name.contains("debug") { score -= 1 }
        return score
    }
}

// MARK: - Version comparison

/// A semantic version (`0.1.0-alpha.3`) as used in release tags like `v0.1.0-alpha` or
/// `app-0.1.0-alpha.3`. Compares by numeric components, then by prerelease identifiers per SemVer.
struct PokimuseVersion: Equatable, Sendable, Comparable, CustomStringConvertible {
    let components: [Int]
    let prerelease: [String]

    init?(parsing raw: String) {
        guard let token = Self.versionToken(in: raw) else { return nil }
        self.init(token: token)
    }

    init?(token: String) {
        var core = token
        if let plus = core.firstIndex(of: "+") { core = String(core[..<plus]) }
        var identifiers: [String] = []
        if let dash = core.firstIndex(of: "-") {
            let pre = String(core[core.index(after: dash)...])
            core = String(core[..<dash])
            identifiers = pre.split(separator: ".").map(String.init).filter { !$0.isEmpty }
            if identifiers.isEmpty { return nil }
        }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        var numbers: [Int] = []
        for part in parts {
            guard let number = Int(part) else { return nil }
            numbers.append(number)
        }
        guard numbers.count >= 2, numbers.count <= 4 else { return nil }
        self.components = numbers
        self.prerelease = identifiers
    }

    /// Finds the first version-like token in a tag or release name.
    static func versionToken(in raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = "(?i)(?<![0-9A-Za-z])v?(\\d+(?:\\.\\d+){1,3}(?:-[0-9A-Za-z][0-9A-Za-z.-]*)?)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, options: [], range: range), match.numberOfRanges > 1,
              let tokenRange = Range(match.range(at: 1), in: trimmed) else { return nil }
        let token = String(trimmed[tokenRange]).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        return token.isEmpty ? nil : token
    }

    var description: String {
        let core = components.map(String.init).joined(separator: ".")
        return prerelease.isEmpty ? core : core + "-" + prerelease.joined(separator: ".")
    }

    func compare(_ other: PokimuseVersion) -> ComparisonResult {
        let count = max(components.count, other.components.count)
        for index in 0..<count {
            let lhs = index < components.count ? components[index] : 0
            let rhs = index < other.components.count ? other.components[index] : 0
            if lhs != rhs { return lhs < rhs ? .orderedAscending : .orderedDescending }
        }
        if prerelease.isEmpty && other.prerelease.isEmpty { return .orderedSame }
        // A release outranks any prerelease of the same numeric version.
        if prerelease.isEmpty { return .orderedDescending }
        if other.prerelease.isEmpty { return .orderedAscending }
        let identifiers = max(prerelease.count, other.prerelease.count)
        for index in 0..<identifiers {
            if index >= prerelease.count { return .orderedAscending }
            if index >= other.prerelease.count { return .orderedDescending }
            let lhs = prerelease[index]
            let rhs = other.prerelease[index]
            switch (Int(lhs), Int(rhs)) {
            case let (a?, b?):
                if a != b { return a < b ? .orderedAscending : .orderedDescending }
            case (_?, nil):
                // Numeric identifiers sort before alphanumeric ones.
                return .orderedAscending
            case (nil, _?):
                return .orderedDescending
            case (nil, nil):
                if lhs.lowercased() != rhs.lowercased() {
                    return lhs.lowercased() < rhs.lowercased() ? .orderedAscending : .orderedDescending
                }
            }
        }
        return .orderedSame
    }

    static func < (lhs: PokimuseVersion, rhs: PokimuseVersion) -> Bool {
        lhs.compare(rhs) == .orderedAscending
    }
}

/// How the newest published release relates to the version installed on this iPhone.
enum PokimuseUpdateRelation: Equatable, Sendable {
    case updateAvailable
    case upToDate
    case installedNewer
    case unknown
    case noRelease

    var summary: String {
        switch self {
        case .updateAvailable: return "发现新版本"
        case .upToDate: return "已是最新版本"
        case .installedNewer: return "当前版本较新"
        case .unknown: return "无法比较版本"
        case .noRelease: return "暂无发布版本"
        }
    }
}

enum PokimuseVersionCompare {
    /// Compares the installed version (and build, when both sides have one) with a release.
    /// `releaseBuild` is optional: the public release list has no build number, but
    /// `BUILD-INFO.json` does, so a detail view can pass it in.
    static func relation(
        installedVersion: String,
        installedBuild: String = "",
        release: PokimuseRelease?,
        releaseBuild: String? = nil
    ) -> PokimuseUpdateRelation {
        guard let release else { return .noRelease }
        guard let candidate = release.version, let installed = PokimuseVersion(parsing: installedVersion) else {
            return .unknown
        }
        switch candidate.compare(installed) {
        case .orderedDescending:
            return .updateAvailable
        case .orderedAscending:
            return .installedNewer
        case .orderedSame:
            if let releaseBuild, let candidateBuild = Int(releaseBuild), let currentBuild = Int(installedBuild),
               candidateBuild != currentBuild {
                return candidateBuild > currentBuild ? .updateAvailable : .installedNewer
            }
            return .upToDate
        }
    }
}

// MARK: - Release notes

enum PokimuseNotesBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullet(String)
    case numbered(text: String, marker: String)
    case quote(String)
    case code(String)
    case divider
}

/// Splits a release body (Markdown) into simple display blocks, so the view can style headings,
/// lists, quotes and code natively instead of showing raw `**`, `-` and `#` markers.
enum PokimuseNotesParser {
    static func parse(_ markdown: String) -> [PokimuseNotesBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var blocks: [PokimuseNotesBlock] = []
        var paragraph: [String] = []
        var inCode = false
        var codeLines: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraph.removeAll()
            if !text.isEmpty { blocks.append(.paragraph(text)) }
        }

        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                if inCode {
                    blocks.append(.code(codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    inCode = false
                } else {
                    flushParagraph()
                    inCode = true
                }
                continue
            }
            if inCode {
                codeLines.append(rawLine)
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            // HTML comments (release templates often carry them) are not shown.
            if trimmed.hasPrefix("<!--") && trimmed.hasSuffix("-->") { continue }
            if let heading = heading(from: trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading.level, text: heading.text))
                continue
            }
            if isDivider(trimmed) {
                flushParagraph()
                blocks.append(.divider)
                continue
            }
            if let text = bulletText(trimmed) {
                flushParagraph()
                blocks.append(.bullet(text))
                continue
            }
            if let numbered = numberedText(trimmed) {
                flushParagraph()
                blocks.append(.numbered(text: numbered.text, marker: numbered.marker))
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                let quote = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !quote.isEmpty { blocks.append(.quote(quote)) }
                continue
            }
            paragraph.append(trimmed)
        }
        if inCode && !codeLines.isEmpty { blocks.append(.code(codeLines.joined(separator: "\n"))) }
        flushParagraph()
        return blocks
    }

    private static func heading(from line: String) -> (level: Int, text: String)? {
        var level = 0
        for character in line {
            if character == "#" && level < 6 { level += 1 } else { break }
        }
        guard level > 0, level <= 6 else { return nil }
        let rest = line.dropFirst(level)
        guard rest.hasPrefix(" ") || rest.hasPrefix("\t") else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (level, text)
    }

    private static func isDivider(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        return compact.allSatisfy { $0 == "-" || $0 == "*" || $0 == "_" }
    }

    private static func bulletText(_ line: String) -> String? {
        for prefix in ["- ", "* ", "+ ", "• "] where line.hasPrefix(prefix) {
            let text = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
        return nil
    }

    private static func numberedText(_ line: String) -> (marker: String, text: String)? {
        guard let dot = line.firstIndex(of: ".") else { return nil }
        let digits = line[line.startIndex..<dot]
        guard !digits.isEmpty, digits.count <= 3, digits.allSatisfy(\.isNumber) else { return nil }
        let afterDot = line.index(after: dot)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let text = String(line[line.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (String(digits) + ".", text)
    }
}
