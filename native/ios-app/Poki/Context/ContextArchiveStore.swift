import Foundation

public enum ContextArchiveStoreError: Error, LocalizedError, Equatable {
    case invalidIdentifier
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidIdentifier: return "The archive identifier is invalid."
        case .notFound(let id): return "Context archive \(id) was not found."
        }
    }
}

/// Stores full pre-compaction transcripts as JSON files in the app's private Application Support
/// directory (never Documents, so they do not appear in File Sharing or the Files app). On iOS the
/// directory and files use complete file protection and are excluded from backup.
public struct ContextArchiveStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory.standardizedFileURL
    }

    /// Private app storage: Application Support/PokiMuse/ContextArchives.
    public static var applicationSupport: ContextArchiveStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support", isDirectory: true)
        return ContextArchiveStore(directory: base.appendingPathComponent("PokiMuse/ContextArchives", isDirectory: true))
    }

    private static func sanitized(_ id: String) -> String? {
        let clean = String(id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(80))
        return clean.isEmpty || clean != id ? nil : clean
    }

    public func fileURL(for id: String) throws -> URL {
        guard let clean = Self.sanitized(id) else { throw ContextArchiveStoreError.invalidIdentifier }
        return directory.appendingPathComponent("archive-\(clean).json", isDirectory: false)
    }

    public func exists(id: String) -> Bool {
        guard let url = try? fileURL(for: id) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func save(_ archive: ContextArchive) throws {
        let url = try fileURL(for: archive.id)
        try ensureDirectory()
        let data = try Self.encoder.encode(archive)
        try data.write(to: url, options: [.atomic])
        Self.protect(url)
    }

    public func load(id: String) throws -> ContextArchive {
        let url = try fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ContextArchiveStoreError.notFound(id) }
        let data = try Data(contentsOf: url)
        return try Self.decoder.decode(ContextArchive.self, from: data)
    }

    public func delete(id: String) throws {
        let url = try fileURL(for: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        Self.protect(directory)
    }

    private static func protect(_ url: URL) {
        #if os(iOS)
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        #endif
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        JSONDecoder()
    }
}
