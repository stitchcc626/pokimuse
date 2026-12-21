import Foundation

/// Sidecar written beside each downloaded IPA in `Documents/Updates`.
struct PokimuseStoredUpdateMetadata: Codable, Equatable, Sendable {
    var version: String?
    var build: String?
    var tag: String?
    var releaseName: String?
    var notes: String?
    var source: String?
    var assetName: String?
    var byteCount: Int64?
    var sha256: String?
    var downloadedAt: Date
}

/// One historical installer in the Updates folder.
struct PokimuseStoredUpdate: Identifiable, Equatable, Sendable {
    let fileURL: URL
    let fileName: String
    let byteCount: Int64
    let downloadedAt: Date
    let metadata: PokimuseStoredUpdateMetadata

    var id: String { fileName }
    var version: String { metadata.version ?? "" }
    var build: String { metadata.build ?? "" }
    var tag: String { metadata.tag ?? "" }

    /// `0.1.0-alpha (3)` when a build is known, otherwise the version or tag, then the file name.
    var displayTitle: String {
        var title = version.isEmpty ? tag : version
        if title.isEmpty { title = fileName }
        let trimmedBuild = build.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedBuild.isEmpty ? title : "\(title) (\(trimmedBuild))"
    }

    var sourceLabel: String? {
        guard let raw = metadata.source?.lowercased(), !raw.isEmpty else { return nil }
        switch raw {
        case "atomgit": return "AtomGit"
        case "gitee": return "Gitee"
        case "github": return "GitHub"
        default: return raw.capitalized
        }
    }

    var noteBlocks: [PokimuseNotesBlock] { PokimuseNotesParser.parse(metadata.notes ?? "") }
}

enum PokimuseUpdateLibraryError: Error, Equatable, LocalizedError {
    case invalidFileName(String)
    case destinationOutsideLibrary
    case sourceMissing

    var errorDescription: String? {
        switch self {
        case .invalidFileName(let name): return "安装包文件名不安全：\(name)"
        case .destinationOutsideLibrary: return "目标路径超出了 Updates 目录"
        case .sourceMissing: return "下载的临时文件不存在"
        }
    }
}

/// File naming for downloaded installers: a strict whitelist, so a release tag or version can
/// never escape `Documents/Updates` or produce a hidden/ambiguous name.
enum PokimuseUpdateFileNaming {
    static let directoryName = "Updates"

    /// Keeps only `[A-Za-z0-9._-]`, collapses repeated separators, drops leading/trailing dots and
    /// dashes, limits the length, and falls back when nothing safe is left.
    static func sanitized(_ raw: String, fallback: String = "update") -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        var text = String(String.UnicodeScalarView(raw.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? scalar : Unicode.Scalar(45)!
        }))
        while text.contains("--") { text = text.replacingOccurrences(of: "--", with: "-") }
        while text.contains("..") { text = text.replacingOccurrences(of: "..", with: ".") }
        while let first = text.first, first == "-" || first == "." { text.removeFirst() }
        while let last = text.last, last == "-" || last == "." { text.removeLast() }
        if text.count > 80 { text = String(text.prefix(80)) }
        while let last = text.last, last == "-" || last == "." { text.removeLast() }
        guard !text.isEmpty, text != ".", text != "..", isSafeComponent(text) else { return fallback }
        return text
    }

    /// A single path component without separators, control characters or dot-only segments.
    static func isSafeComponent(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard !name.contains("/"), !name.contains("\\"), !name.contains(":") else { return false }
        guard !name.hasPrefix(".") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// `PokiMuse-<version>[-build<N>].ipa`, using the sanitized tag when no version is known.
    static func fileName(version: String?, build: String?, tag: String?) -> String {
        let versionPart: String
        if let version = version?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty {
            versionPart = sanitized(version)
        } else if let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            versionPart = sanitized(tag)
        } else {
            versionPart = "update"
        }
        var stem = "PokiMuse-\(versionPart)"
        if let build = build?.trimmingCharacters(in: .whitespacesAndNewlines), !build.isEmpty {
            let clean = sanitized(build, fallback: "")
            let lowerVersion = versionPart.lowercased()
            if !clean.isEmpty, clean.lowercased() != lowerVersion, !lowerVersion.hasSuffix(".\(clean.lowercased())") {
                stem += "-build\(clean)"
            }
        }
        let name = stem + ".ipa"
        return isSafeComponent(name) ? name : "PokiMuse-update.ipa"
    }

    /// Adds `-2`, `-3`, … when the same version is downloaded again, never overwriting a stored package.
    static func uniqueFileName(base: String, existing: Set<String>) -> String {
        let lowered = Set(existing.map { $0.lowercased() })
        guard lowered.contains(base.lowercased()) else { return base }
        let stem = base.lowercased().hasSuffix(".ipa") ? String(base.dropLast(4)) : base
        var index = 2
        while true {
            let candidate = "\(stem)-\(index).ipa"
            if !lowered.contains(candidate.lowercased()) { return candidate }
            index += 1
        }
    }

    /// Recovers a version and build from a stored file name when the sidecar is missing.
    static func parse(fileName: String) -> (version: String, build: String?)? {
        var stem = fileName
        if stem.lowercased().hasSuffix(".ipa") { stem = String(stem.dropLast(4)) }
        guard stem.lowercased().hasPrefix("pokimuse-") else { return nil }
        stem = String(stem.dropFirst("pokimuse-".count))
        var build: String?
        if let range = stem.range(of: "-build", options: .backwards), range.upperBound < stem.endIndex {
            let candidate = String(stem[range.upperBound...])
            if !candidate.isEmpty, candidate.allSatisfy(\.isNumber) {
                build = candidate
                stem = String(stem[..<range.lowerBound])
            }
        }
        guard !stem.isEmpty else { return nil }
        return (stem, build)
    }
}

/// The history of downloaded installers, kept in `Documents/Updates`.
final class PokimuseUpdateLibrary: @unchecked Sendable {
    let rootURL: URL
    private let fileManager: FileManager

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.rootURL = documents.appendingPathComponent(PokimuseUpdateFileNaming.directoryName, isDirectory: true)
        }
    }

    /// Hidden staging area for partial downloads, resume data and verification temp files.
    var partialDirectoryURL: URL { rootURL.appendingPathComponent(".partial", isDirectory: true) }

    func ensureDirectory() throws {
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    func ensurePartialDirectory() throws {
        try fileManager.createDirectory(at: partialDirectoryURL, withIntermediateDirectories: true)
    }

    static func sidecarURL(for ipaURL: URL) -> URL {
        ipaURL.deletingPathExtension().appendingPathExtension("ipa.json")
    }

    /// True only for a direct child path inside the Updates folder.
    func isWithinLibrary(_ url: URL) -> Bool {
        let rootPath = rootURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { return false }
        let relative = String(path.dropFirst(rootPath.count + 1))
        return !relative.isEmpty && !relative.contains("/") && !relative.contains("..")
    }

    /// Resolves a stored update to a regular `.ipa` that still lives directly inside Updates.
    func validatedURL(for update: PokimuseStoredUpdate) -> URL? {
        let url = update.fileURL.standardizedFileURL
        guard isWithinLibrary(url), url.pathExtension.lowercased() == "ipa" else { return nil }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return url
    }

    /// Lists downloaded installers, newest first. Hidden staging, symlinks and non-IPA files are ignored.
    func storedUpdates() -> [PokimuseStoredUpdate] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var updates: [PokimuseStoredUpdate] = []
        for url in urls {
            guard url.pathExtension.lowercased() == "ipa", isWithinLibrary(url) else { continue }
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let byteCount = Int64(values.fileSize ?? 0)
            let fileDate = values.contentModificationDate ?? Date.distantPast
            var metadata: PokimuseStoredUpdateMetadata?
            if let data = try? Data(contentsOf: Self.sidecarURL(for: url)) {
                metadata = try? decoder.decode(PokimuseStoredUpdateMetadata.self, from: data)
            }
            let parsed = PokimuseUpdateFileNaming.parse(fileName: url.lastPathComponent)
            let resolved = metadata ?? PokimuseStoredUpdateMetadata(
                version: parsed?.version, build: parsed?.build, tag: nil, releaseName: nil, notes: nil,
                source: nil, assetName: nil, byteCount: byteCount, sha256: nil, downloadedAt: fileDate
            )
            updates.append(PokimuseStoredUpdate(fileURL: url, fileName: url.lastPathComponent,
                                                byteCount: byteCount, downloadedAt: resolved.downloadedAt, metadata: resolved))
        }
        return updates.sorted { lhs, rhs in
            if lhs.downloadedAt != rhs.downloadedAt { return lhs.downloadedAt > rhs.downloadedAt }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }
    }

    /// Verifies the downloaded temp file (size and SHA-256 when known), then atomically moves it
    /// into the Updates folder under a whitelisted name and writes its metadata sidecar.
    @discardableResult
    func store(
        downloadedFileAt sourceURL: URL,
        release: PokimuseRelease,
        asset: PokimuseReleaseAsset,
        buildInfo: PokimuseBuildInfo? = nil,
        expectation: PokimuseDownloadExpectation? = nil,
        now: Date = Date()
    ) throws -> PokimuseStoredUpdate {
        let source = sourceURL.standardizedFileURL
        guard fileManager.fileExists(atPath: source.path),
              let sourceValues = try? source.resourceValues(forKeys: [.isRegularFileKey]),
              sourceValues.isRegularFile == true else { throw PokimuseUpdateLibraryError.sourceMissing }

        // Verify before anything enters the history folder. Expectation is built from this same
        // release+source only; verification data from another source is never passed in.
        let resolvedExpectation = expectation ?? PokimuseDownloadExpectation.make(asset: asset, buildInfo: buildInfo)
        let actualSHA256 = try PokimuseFileVerifier.verify(fileURL: source, expecting: resolvedExpectation)
        let actualSize = Int64((try fileManager.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0)

        try ensureDirectory()
        let version = buildInfo?.version ?? release.version?.description
        let build = buildInfo?.build
        let baseName = PokimuseUpdateFileNaming.fileName(version: version, build: build, tag: release.tag)
        guard PokimuseUpdateFileNaming.isSafeComponent(baseName) else {
            throw PokimuseUpdateLibraryError.invalidFileName(baseName)
        }
        let existing = Set((try? fileManager.contentsOfDirectory(atPath: rootURL.path)) ?? [])
        let uniqueName = PokimuseUpdateFileNaming.uniqueFileName(base: baseName, existing: existing)
        guard PokimuseUpdateFileNaming.isSafeComponent(uniqueName) else {
            throw PokimuseUpdateLibraryError.invalidFileName(uniqueName)
        }
        let destination = rootURL.appendingPathComponent(uniqueName, isDirectory: false)
        guard destination.deletingLastPathComponent().standardizedFileURL.path == rootURL.standardizedFileURL.path else {
            throw PokimuseUpdateLibraryError.destinationOutsideLibrary
        }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw PokimuseUpdateLibraryError.invalidFileName(uniqueName)
        }

        // Same-volume move is an atomic rename. If the staging file lives elsewhere, copy it to a
        // temporary name inside Updates first and rename that into place.
        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            let incoming = rootURL.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: false)
            do {
                try fileManager.copyItem(at: source, to: incoming)
                try fileManager.moveItem(at: incoming, to: destination)
                try? fileManager.removeItem(at: source)
            } catch {
                try? fileManager.removeItem(at: incoming)
                throw error
            }
        }

        let metadata = PokimuseStoredUpdateMetadata(
            version: version, build: build, tag: release.tag, releaseName: release.displayName, notes: release.body,
            source: release.source.rawValue, assetName: asset.name, byteCount: actualSize, sha256: actualSHA256,
            downloadedAt: now
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(metadata) {
            try? data.write(to: Self.sidecarURL(for: destination), options: .atomic)
        }
        return PokimuseStoredUpdate(fileURL: destination, fileName: uniqueName, byteCount: actualSize,
                                    downloadedAt: now, metadata: metadata)
    }

    /// Removes one stored installer and its sidecar. Refuses paths outside the Updates folder.
    func delete(_ update: PokimuseStoredUpdate) throws {
        let url = update.fileURL.standardizedFileURL
        guard isWithinLibrary(url) else { throw PokimuseUpdateLibraryError.destinationOutsideLibrary }
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
        let sidecar = Self.sidecarURL(for: url)
        if fileManager.fileExists(atPath: sidecar.path) { try? fileManager.removeItem(at: sidecar) }
    }
}
