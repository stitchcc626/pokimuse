// AppFileStore.swift — pokimuse
// The app file browser's model. It exposes only two roots: Documents and the dedicated user folder
// Application Support/PokiMuse/Files. Everything else in the app container (the rest of Application
// Support, Caches, temporary files, the Sandbox, backups, context archives, logs, updates, pairing
// records, keys, tokens, credentials and other sensitive items) is hidden and refused by
// canView / canModify. The Sandbox tab manages the sandbox folder separately.
import Foundation

struct AppFileRoot: Identifiable, Hashable {
    let id: String
    let title: String
    let systemImage: String
    let url: URL
}

struct AppFileItem: Identifiable, Hashable {
    let name: String
    let url: URL
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let size: Int64
    let modified: Date?
    var id: String { url.path }
}

final class AppFileStore {
    enum RootID {
        static let documents = "documents"
        static let userFiles = "user-files"
    }

    /// The dedicated user-visible folder under Application Support/PokiMuse. It never includes Sandbox.
    static let userFilesFolderName = "Files"

    // Whole directories that are hidden wherever they appear inside a visible root.
    private static let hiddenDirectoryNames: Set<String> = [
        "log", "logs", "update", "updates", "backups", "backup", "contextarchives", "contextarchive",
        "settingsvault", "keychain", "agentbackup", "caches", "cache",
    ]
    private static let hiddenDirectoryFragments: [String] = ["backup", "contextarchive", "settingsvault", "keychain"]
    /// Conservative name filter: an entry whose lowercase name contains one of these is hidden.
    static let sensitiveNameFragments: [String] = [
        "key", "token", "password", "secret", "pairing", "identity", "credential", "vault", "auth", "cookie",
        "config", "settings",
    ]
    /// Package, profile and installer files that are hidden wherever they appear.
    static let sensitiveExtensions: Set<String> = [
        "ipa", "ipsw", "mobileprovision", "p12", "pfx", "mobileconfig", "cer", "xcarchive", "app",
    ]

    let homeURL: URL
    /// Documents: the visible user root.
    let documentsRootURL: URL
    /// Application Support/PokiMuse/Files: the dedicated visible user folder.
    let userFilesRootURL: URL
    /// The two roots the App file browser may list: Documents and PokiMuse Files.
    let roots: [AppFileRoot]
    /// Application Support/PokiMuse/Sandbox: managed by the Sandbox tab, never visible here.
    let sandboxRootURL: URL

    private let canonicalHome: URL
    private let containerBoundaries: [URL]
    private let allowedRoots: [URL]
    private let protectedPaths: [String]
    private let fm: FileManager

    /// Whether an entry name may be shown (and created) anywhere inside a visible root.
    /// Matching is deliberately conservative: over-hiding is preferred to exposing app secrets.
    static func isSafeEntryName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.isEmpty || lower == "." || lower == ".." { return false }
        if hiddenDirectoryNames.contains(lower) { return false }
        if hiddenDirectoryFragments.contains(where: { lower.contains($0) }) { return false }
        if sensitiveNameFragments.contains(where: { lower.contains($0) }) { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty, sensitiveExtensions.contains(ext) { return false }
        return true
    }

    /// - Parameter homeURL: injects a container for tests; nil uses the app's real folders.
    init(homeURL: URL? = nil, fileManager: FileManager = .default) {
        let fm = fileManager
        self.fm = fm
        let home: URL
        let documents: URL
        let support: URL
        if let homeURL {
            home = homeURL.standardizedFileURL
            documents = home.appendingPathComponent("Documents", isDirectory: true)
            support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        } else {
            home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
            documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Documents", isDirectory: true)
            support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)
        }
        let pokiMuse = support.appendingPathComponent(SandboxFileSystem.folderName, isDirectory: true)
        let userFiles = pokiMuse.appendingPathComponent(Self.userFilesFolderName, isDirectory: true)
        self.homeURL = home
        self.documentsRootURL = documents
        self.userFilesRootURL = userFiles
        self.sandboxRootURL = pokiMuse.appendingPathComponent(SandboxFileSystem.sandboxName, isDirectory: true)
        self.roots = [
            AppFileRoot(id: RootID.documents, title: "Documents", systemImage: "doc.on.doc", url: documents),
            AppFileRoot(id: RootID.userFiles, title: "PokiMuse Files", systemImage: "folder.fill", url: userFiles),
        ]
        // Create the visible roots on first run so the browser can open them.
        for directory in [documents, userFiles] {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        func canonical(_ url: URL) -> URL {
            (try? PathConfinement.canonicalURL(for: url, fileManager: fm)) ?? url.standardizedFileURL
        }
        let canonicalHome = canonical(home)
        let canonicalDocuments = canonical(documents)
        let canonicalFiles = canonical(userFiles)
        let canonicalSandbox = canonical(self.sandboxRootURL)
        let canonicalPokiMuse = canonical(pokiMuse)
        let canonicalPoki = canonical(support.appendingPathComponent("Poki", isDirectory: true))
        self.canonicalHome = canonicalHome
        self.allowedRoots = [canonicalDocuments, canonicalFiles]
        var boundaries: [URL] = [canonicalHome]
        for candidate in [canonicalDocuments, canonicalFiles] where !boundaries.contains(where: { PathConfinement.isSamePath($0, candidate) }) {
            boundaries.append(candidate)
        }
        self.containerBoundaries = boundaries
        self.protectedPaths = Array(Set([
            canonicalHome.path,
            canonicalDocuments.path,
            canonicalFiles.path,
            canonicalPokiMuse.path,
            canonicalSandbox.path,
            canonicalPoki.path,
            support.standardizedFileURL.path,
        ])).sorted()
    }

    // MARK: - Containment

    /// Canonicalizes url and refuses anything outside the app container and its visible roots.
    func resolve(_ url: URL) throws -> URL {
        let canonical = try PathConfinement.canonicalURL(for: url, fileManager: fm)
        guard containerBoundaries.contains(where: { PathConfinement.isContained(canonical, in: $0) }) else {
            throw SandboxError.escapesRoot(url.path)
        }
        return canonical
    }

    /// Keeps the final entry as-is (the parent is canonicalized and confined). Renaming and
    /// deleting use this so they act on a symlink itself; a link that leaves the container is
    /// still rejected.
    private func resolveEntry(_ url: URL) throws -> URL {
        let parent = try resolve(url.deletingLastPathComponent())
        let candidate = parent.appendingPathComponent(url.lastPathComponent)
        if let target = try? PathConfinement.canonicalURL(for: candidate, fileManager: fm), !isContained(target) {
            throw SandboxError.escapesRoot(url.path)
        }
        return candidate
    }

    /// Whether url (canonically) stays inside the app container. Browsing is narrower: see canView.
    func isContained(_ url: URL) -> Bool {
        let canonical = (try? PathConfinement.canonicalURL(for: url, fileManager: fm)) ?? url.standardizedFileURL
        return containerBoundaries.contains { PathConfinement.isContained(canonical, in: $0) }
    }

    // MARK: - Visibility and modification rules

    /// The single visibility rule used by listing, preview, sharing, rename and delete:
    /// the canonical URL must sit inside Documents or PokiMuse/Files, and every component below
    /// that root must pass isSafeEntryName (sensitive names, backup/context/log/update folders,
    /// and update packages are hidden). Links are judged by both their own name and their target.
    func canView(_ url: URL) -> Bool {
        guard let canonical = try? PathConfinement.canonicalURL(for: url, fileManager: fm) else { return false }
        return canViewCanonical(canonical)
    }

    private func canViewCanonical(_ canonical: URL) -> Bool {
        guard let root = allowedRoots.first(where: { PathConfinement.isContained(canonical, in: $0) }) else { return false }
        let rootComponents = root.standardizedFileURL.pathComponents
        let components = canonical.standardizedFileURL.pathComponents
        guard components.count >= rootComponents.count else { return false }
        guard !components.contains(where: { $0 == ".." }) else { return false }
        for index in rootComponents.count..<components.count where !Self.isSafeEntryName(components[index]) {
            return false
        }
        return true
    }

    /// Whether url may be renamed or deleted: it must be viewable, must not be a root or a
    /// protected app folder, and a folder must not contain any hidden item (so hidden data cannot
    /// be removed or renamed indirectly through its parent).
    func canModify(_ url: URL) -> Bool {
        guard let canonical = try? PathConfinement.canonicalURL(for: url, fileManager: fm) else { return false }
        guard canViewCanonical(canonical) else { return false }
        if allowedRoots.contains(where: { PathConfinement.isSamePath($0, canonical) }) { return false }
        if isProtected(canonical) { return false }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: canonical.path, isDirectory: &isDir), isDir.boolValue, containsHiddenDescendant(of: canonical) {
            return false
        }
        return true
    }

    /// Creating a folder inside any visible folder (including a root) is allowed.
    func canCreate(in directory: URL) -> Bool {
        guard let canonical = try? PathConfinement.canonicalURL(for: directory, fileManager: fm) else { return false }
        guard canViewCanonical(canonical) else { return false }
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: canonical.path, isDirectory: &isDir) && isDir.boolValue
    }

    private func containsHiddenDescendant(of directory: URL) -> Bool {
        guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) else {
            // If the folder cannot be inspected, treat it as holding hidden items and refuse.
            return true
        }
        for case let url as URL in enumerator {
            if !canView(url) { return true }
        }
        return false
    }

    // MARK: - Listing

    func items(in directory: URL) throws -> [AppFileItem] {
        let dir = try resolve(directory)
        guard canViewCanonical(dir) else { throw SandboxError.invalidOperation("This folder is not available in the file browser.") }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir) else { throw SandboxError.notFound(dir.lastPathComponent) }
        guard isDir.boolValue else { throw SandboxError.notADirectory(dir.lastPathComponent) }
        let children: [URL]
        do { children = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) }
        catch { throw SandboxError.wrap(error, path: dir.path) }
        var result: [AppFileItem] = []
        for child in children {
            let name = child.lastPathComponent
            guard !name.isEmpty, !name.contains("/") else { continue }
            // The entry's own name and its canonical target must both pass the visibility rule.
            guard Self.isSafeEntryName(name) else { continue }
            guard let canonicalChild = try? PathConfinement.canonicalURL(for: child, fileManager: fm), canViewCanonical(canonicalChild) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: child.path)
            let type = attrs?[.type] as? FileAttributeType
            let isLink = type == .typeSymbolicLink
            var isDirEntry = type == .typeDirectory
            if isLink {
                var targetIsDir: ObjCBool = false
                if fm.fileExists(atPath: canonicalChild.path, isDirectory: &targetIsDir) { isDirEntry = targetIsDir.boolValue }
            }
            result.append(AppFileItem(
                name: name,
                url: child,
                isDirectory: isDirEntry,
                isSymbolicLink: isLink,
                size: (attrs?[.size] as? NSNumber)?.int64Value ?? 0,
                modified: attrs?[.modificationDate] as? Date
            ))
        }
        result.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let ordered = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric])
            if ordered != .orderedSame { return ordered == .orderedAscending }
            return lhs.name < rhs.name
        }
        return result
    }

    func isDirectory(_ url: URL) -> Bool {
        guard canView(url), let resolved = try? resolve(url) else { return false }
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: resolved.path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: - Mutations

    @discardableResult
    func createFolder(named name: String, in directory: URL) throws -> URL {
        // Hidden-style names (keys, tokens, pairing, backups, logs, updates, packages) are refused
        // so a new folder can never be created into a filtered state.
        guard SandboxPath.isValidName(name), Self.isSafeEntryName(name) else { throw SandboxError.invalidName(name) }
        let dir = try resolve(directory)
        guard canViewCanonical(dir) else { throw SandboxError.invalidOperation("This folder is not available in the file browser.") }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir) else { throw SandboxError.notFound(dir.lastPathComponent) }
        guard isDir.boolValue else { throw SandboxError.notADirectory(dir.lastPathComponent) }
        let target = dir.appendingPathComponent(name, isDirectory: true)
        if entryExists(at: target) { throw SandboxError.alreadyExists(name) }
        do { try fm.createDirectory(at: target, withIntermediateDirectories: false) }
        catch { throw SandboxError.wrap(error, path: name) }
        return target
    }

    @discardableResult
    func rename(_ url: URL, to newName: String) throws -> URL {
        guard SandboxPath.isValidName(newName), Self.isSafeEntryName(newName) else { throw SandboxError.invalidName(newName) }
        guard canModify(url) else { throw SandboxError.invalidOperation("This item cannot be renamed.") }
        let source = try resolveEntry(url)
        guard entryExists(at: source) else { throw SandboxError.notFound(url.lastPathComponent) }
        if isProtected(source) { throw SandboxError.invalidOperation("This folder is managed by PokiMuse and cannot be renamed.") }
        let parent = source.deletingLastPathComponent()
        let target = parent.appendingPathComponent(newName)
        if target.standardizedFileURL.path == source.path { return source }
        if entryExists(at: target) { throw SandboxError.alreadyExists(newName) }
        do { try fm.moveItem(at: source, to: target) }
        catch { throw SandboxError.wrap(error, path: newName) }
        return target
    }

    func delete(_ url: URL) throws {
        guard canModify(url) else { throw SandboxError.invalidOperation("This item cannot be deleted.") }
        let target = try resolveEntry(url)
        guard entryExists(at: target) else { throw SandboxError.notFound(url.lastPathComponent) }
        if isProtected(target) { throw SandboxError.invalidOperation("This folder is managed by PokiMuse and cannot be deleted.") }
        do { try fm.removeItem(at: target) }
        catch { throw SandboxError.wrap(error, path: url.lastPathComponent) }
    }

    // MARK: - Preview

    func preview(_ url: URL) throws -> FilePreviewContent {
        guard canView(url) else { throw SandboxError.invalidOperation("This item is hidden and cannot be previewed or shared.") }
        let target = try resolve(url)
        guard entryExists(at: target) else { throw SandboxError.notFound(url.lastPathComponent) }
        return try FilePreviewReader.read(url: target, fileManager: fm)
    }

    // MARK: - Protection

    /// A root, the home folder, the sandbox folder and the sibling app-internal folders cannot
    /// be renamed or deleted, and neither can any folder that contains one of them.
    private func isProtected(_ canonicalURL: URL) -> Bool {
        let path = canonicalURL.standardizedFileURL.path
        for protected in protectedPaths {
            if path == protected { return true }
            if PathConfinement.isContained(URL(fileURLWithPath: protected), in: canonicalURL) { return true }
        }
        return false
    }

    private func entryExists(at url: URL) -> Bool {
        fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}
