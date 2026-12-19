// SandboxFileSystem.swift — pokimuse
// The on-device sandbox: a fixed root at Application Support/PokiMuse/Sandbox. Callers use
// virtual paths ("/" is the root); this type canonicalizes every path through PathConfinement
// before touching the disk, refuses paths that leave the root, never writes through symbolic
// links that point outside, and never writes through hard links.
import Foundation

struct SandboxEntry: Identifiable, Hashable {
    let name: String
    let virtualPath: String
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let size: Int64
    let modified: Date?
    var id: String { virtualPath }
}

final class SandboxFileSystem {
    static let folderName = "PokiMuse"
    static let sandboxName = "Sandbox"

    /// The configured root URL (as given, before symlink resolution).
    let rootURL: URL
    /// The canonical root URL every containment decision is made against.
    let resolvedRootURL: URL
    private let fm: FileManager

    static func defaultRootURL(fileManager: FileManager = .default) -> URL {
        let support: URL
        if let url = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            support = url
        } else {
            support = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        }
        return support
            .appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent(sandboxName, isDirectory: true)
    }

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        let fm = fileManager
        let root = (rootURL ?? Self.defaultRootURL(fileManager: fm)).standardizedFileURL
        self.fm = fm
        self.rootURL = root
        // Create the root before resolving it so the canonical path exists on disk.
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        self.resolvedRootURL = (try? PathConfinement.canonicalURL(for: root, fileManager: fm)) ?? root
    }

    // MARK: - Paths

    /// Normalizes a virtual path against the sandbox root. Throws for NUL bytes and for ".." above "/".
    func normalize(_ path: String) throws -> String {
        if path.contains("\0") { throw SandboxError.invalidPath(path) }
        guard let normalized = SandboxPath.normalize(path, cwd: "/") else {
            throw SandboxError.escapesRoot(path)
        }
        return normalized
    }

    /// The raw on-disk location for a normalized virtual path, before following any symlink.
    private func candidateURL(for normalizedPath: String) -> URL {
        if normalizedPath == "/" { return rootURL }
        return rootURL.appendingPathComponent(String(normalizedPath.dropFirst()), isDirectory: false)
    }

    /// Resolves a virtual path to a canonical URL inside the root.
    ///
    /// - With `followFinalLink` (the default) every symlink is followed; if the final target is
    ///   outside the root the call throws `escapesRoot`, so reads and writes never go through a
    ///   link to the outside.
    /// - With `followFinalLink: false` the final component is kept as an entry name and only the
    ///   parent is canonicalized (and confined). Deletion and move use this so they act on the
    ///   link itself instead of its target; nothing outside the root is ever touched.
    func resolve(_ path: String, followFinalLink: Bool = true) throws -> URL {
        let normalized = try normalize(path)
        if !followFinalLink {
            guard normalized != "/" else { return resolvedRootURL }
            let parent = SandboxPath.parent(of: normalized) ?? "/"
            let canonicalParent = try resolve(parent)
            return canonicalParent.appendingPathComponent(SandboxPath.lastComponent(of: normalized), isDirectory: false)
        }
        let canonical = try PathConfinement.canonicalURL(for: candidateURL(for: normalized), fileManager: fm)
        guard PathConfinement.isContained(canonical, in: resolvedRootURL) else {
            throw SandboxError.escapesRoot(path)
        }
        return canonical
    }

    /// Whether a canonical (or raw) URL sits at or below the canonical root.
    func isInsideRoot(_ url: URL) -> Bool {
        guard let canonical = try? PathConfinement.canonicalURL(for: url, fileManager: fm) else { return false }
        return PathConfinement.isContained(canonical, in: resolvedRootURL)
    }

    /// "a/b" -> "/a/b"; "../x" at "/a" -> "/x"; ".." at "/" -> nil.
    static func resolveVirtual(_ path: String, cwd: String) -> String? {
        SandboxPath.normalize(path, cwd: cwd)
    }

    // MARK: - Queries

    func exists(_ path: String) -> Bool {
        guard let normalized = try? normalize(path), let url = try? resolve(normalized) else { return false }
        return fm.fileExists(atPath: url.path)
    }

    func isDirectory(_ path: String) throws -> Bool {
        let normalized = try normalize(path)
        let url = try resolve(normalized)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { throw SandboxError.notFound(normalized) }
        return isDir.boolValue
    }

    /// Metadata for one entry (following an internal final symlink).
    func stat(_ path: String) throws -> SandboxEntry {
        let normalized = try normalize(path)
        let url = try resolve(normalized)
        let attrs = try attributes(at: url, original: normalized)
        let type = attrs[.type] as? FileAttributeType
        return SandboxEntry(
            name: normalized == "/" ? "/" : SandboxPath.lastComponent(of: normalized),
            virtualPath: normalized,
            isDirectory: type == .typeDirectory,
            isSymbolicLink: false,
            size: (attrs[.size] as? NSNumber)?.int64Value ?? 0,
            modified: attrs[.modificationDate] as? Date
        )
    }

    /// Lists one directory. Entries are metadata-only; a symlink entry is reported as a link and
    /// is never followed here.
    func list(_ path: String = "/", includeHidden: Bool = false) throws -> [SandboxEntry] {
        let normalized = try normalize(path)
        let url = try resolve(normalized)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { throw SandboxError.notFound(normalized) }
        guard isDir.boolValue else { throw SandboxError.notADirectory(normalized) }
        let children: [URL]
        do {
            children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: includeHidden ? [] : [.skipsHiddenFiles])
        } catch {
            throw SandboxError.wrap(error, path: normalized)
        }
        var entries: [SandboxEntry] = []
        for child in children {
            let name = child.lastPathComponent
            guard !name.isEmpty, !name.contains("/") else { continue }
            let attrs = try? fm.attributesOfItem(atPath: child.path)
            let type = attrs?[.type] as? FileAttributeType
            entries.append(SandboxEntry(
                name: name,
                virtualPath: SandboxPath.appending(normalized, name),
                isDirectory: type == .typeDirectory,
                isSymbolicLink: type == .typeSymbolicLink,
                size: (attrs?[.size] as? NSNumber)?.int64Value ?? 0,
                modified: attrs?[.modificationDate] as? Date
            ))
        }
        entries.sort { Self.compareNames($0.name, $1.name) }
        return entries
    }

    static func compareNames(_ lhs: String, _ rhs: String) -> Bool {
        let ordered = lhs.compare(rhs, options: [.caseInsensitive, .numeric])
        if ordered != .orderedSame { return ordered == .orderedAscending }
        return lhs < rhs
    }

    // MARK: - Reading and writing

    func readData(_ path: String, maxBytes: Int? = nil) throws -> Data {
        let normalized = try normalize(path)
        let url = try resolve(normalized)
        let attrs = try attributes(at: url, original: normalized)
        if (attrs[.type] as? FileAttributeType) == .typeDirectory { throw SandboxError.isADirectory(normalized) }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        do {
            if let maxBytes, size > Int64(maxBytes) {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                return try handle.read(upToCount: maxBytes) ?? Data()
            }
            return try Data(contentsOf: url)
        } catch {
            throw SandboxError.wrap(error, path: normalized)
        }
    }

    func readText(_ path: String) throws -> String {
        let normalized = try normalize(path)
        let data = try readData(normalized)
        // NUL bytes mark binary data; cat and grep must not print or search it as text.
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw SandboxError.binaryFile(normalized) }
        return text
    }

    /// Writes UTF-8 text to a file, replacing it or appending. A destination that is a symlink is
    /// resolved first and rejected if it leaves the root; a destination that is a hard link is
    /// refused because the same inode may be named outside the root.
    func writeText(_ path: String, text: String, append: Bool) throws {
        let normalized = try normalize(path)
        guard normalized != "/" else { throw SandboxError.isADirectory("/") }
        guard let data = text.data(using: .utf8) else { throw SandboxError.invalidOperation("cannot encode text as UTF-8") }
        let url = try resolve(normalized)
        if let missing = missingParent(of: normalized) { throw SandboxError.notFound(missing) }
        if fm.fileExists(atPath: url.path) {
            let attrs = try attributes(at: url, original: normalized)
            if (attrs[.type] as? FileAttributeType) == .typeDirectory { throw SandboxError.isADirectory(normalized) }
            if try linkCount(of: url, original: normalized) > 1 { throw SandboxError.hardLinkProtected(normalized) }
            do {
                if append {
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } else {
                    try data.write(to: url, options: .atomic)
                }
            } catch {
                throw SandboxError.wrap(error, path: normalized)
            }
        } else {
            do { try data.write(to: url, options: .atomic) }
            catch { throw SandboxError.wrap(error, path: normalized) }
        }
    }

    // MARK: - Mutations

    func createDirectory(_ path: String, intermediates: Bool = false) throws {
        let normalized = try normalize(path)
        let url = try resolve(normalized)
        let existsAsEntry = fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
        if existsAsEntry {
            if intermediates, (try? isDirectory(normalized)) == true { return }
            throw SandboxError.alreadyExists(normalized)
        }
        if !intermediates, let missing = missingParent(of: normalized) { throw SandboxError.notFound(missing) }
        do { try fm.createDirectory(at: url, withIntermediateDirectories: intermediates) }
        catch { throw SandboxError.wrap(error, path: normalized) }
    }

    func touch(_ path: String) throws {
        let normalized = try normalize(path)
        let url = try resolve(normalized)
        if let missing = missingParent(of: normalized) { throw SandboxError.notFound(missing) }
        if fm.fileExists(atPath: url.path) {
            let attrs = try attributes(at: url, original: normalized)
            if (attrs[.type] as? FileAttributeType) == .typeDirectory { throw SandboxError.isADirectory(normalized) }
            if try linkCount(of: url, original: normalized) > 1 { throw SandboxError.hardLinkProtected(normalized) }
            do { try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path) }
            catch { throw SandboxError.wrap(error, path: normalized) }
        } else {
            do { try Data().write(to: url, options: .atomic) }
            catch { throw SandboxError.wrap(error, path: normalized) }
        }
    }

    /// Removes a file, a symlink (the link itself), or a directory tree with `recursive`.
    /// The final component is never followed, so `rm -r /link-to-outside` unlinks the link and
    /// leaves the outside directory untouched; `/link-to-outside/file` is rejected by `resolve`.
    func remove(_ path: String, recursive: Bool = false, force: Bool = false) throws {
        let normalized = try normalize(path)
        guard normalized != "/" else { throw SandboxError.rootProtected }
        let url = try resolve(normalized, followFinalLink: false)
        let attrs: [FileAttributeKey: Any]
        do { attrs = try fm.attributesOfItem(atPath: url.path) }
        catch {
            if force { return }
            throw SandboxError.notFound(normalized)
        }
        if (attrs[.type] as? FileAttributeType) == .typeDirectory, !recursive {
            throw SandboxError.directoryRequiresRecursive(normalized)
        }
        do { try fm.removeItem(at: url) }
        catch { throw SandboxError.wrap(error, path: normalized) }
    }

    /// Copies a file or directory. Both endpoints are canonicalized and confined first; an
    /// existing destination is replaced by removing its entry, never by writing through it.
    func copy(from source: String, to destination: String, recursive: Bool = false) throws {
        let srcPath = try normalize(source)
        let dstPath = try normalize(destination)
        guard srcPath != "/", dstPath != "/" else { throw SandboxError.rootProtected }
        let src = try resolve(srcPath)
        let dst = try resolve(dstPath)
        let srcAttrs = try attributes(at: src, original: srcPath)
        let srcIsDirectory = (srcAttrs[.type] as? FileAttributeType) == .typeDirectory
        if srcIsDirectory, !recursive { throw SandboxError.directoryRequiresRecursive(srcPath) }
        if srcIsDirectory, PathConfinement.isContained(dst, in: src) {
            throw SandboxError.invalidOperation("cannot copy a directory into itself")
        }
        if PathConfinement.isSamePath(src, dst) {
            throw SandboxError.invalidOperation("\(srcPath) and \(dstPath) are the same file")
        }
        if let missing = missingParent(of: dstPath) { throw SandboxError.notFound(missing) }
        if entryExists(at: dst) {
            let dstAttrs = try? fm.attributesOfItem(atPath: dst.path)
            if (dstAttrs?[.type] as? FileAttributeType) == .typeDirectory { throw SandboxError.alreadyExists(dstPath) }
            do { try fm.removeItem(at: dst) } catch { throw SandboxError.wrap(error, path: dstPath) }
        }
        do { try fm.copyItem(at: src, to: dst) }
        catch { throw SandboxError.wrap(error, path: dstPath) }
    }

    /// Moves a file, directory, or symlink (the link itself). Both endpoints are confined and
    /// the destination is never written through.
    func move(from source: String, to destination: String) throws {
        let srcPath = try normalize(source)
        let dstPath = try normalize(destination)
        guard srcPath != "/", dstPath != "/" else { throw SandboxError.rootProtected }
        if srcPath == dstPath { return }
        let src = try resolve(srcPath, followFinalLink: false)
        let dst = try resolve(dstPath)
        if PathConfinement.isSamePath(src, dst) { return }
        let srcAttrs = try attributes(at: src, original: srcPath)
        let srcIsDirectory = (srcAttrs[.type] as? FileAttributeType) == .typeDirectory
        if srcIsDirectory, PathConfinement.isContained(dst, in: src) {
            throw SandboxError.invalidOperation("cannot move a directory into itself")
        }
        if let missing = missingParent(of: dstPath) { throw SandboxError.notFound(missing) }
        if entryExists(at: dst) {
            let dstAttrs = try? fm.attributesOfItem(atPath: dst.path)
            if (dstAttrs?[.type] as? FileAttributeType) == .typeDirectory { throw SandboxError.alreadyExists(dstPath) }
            do { try fm.removeItem(at: dst) } catch { throw SandboxError.wrap(error, path: dstPath) }
        }
        do { try fm.moveItem(at: src, to: dst) }
        catch { throw SandboxError.wrap(error, path: dstPath) }
    }

    // MARK: - Find

    /// Depth-first list of virtual paths below `path`. Symbolic links are listed but never
    /// descended into, so the walk cannot escape the root or cycle.
    func find(from path: String = "/", namePattern: String? = nil) throws -> [String] {
        let normalized = try normalize(path)
        let start = try resolve(normalized)
        let startAttrs = try attributes(at: start, original: normalized)
        let startName = normalized == "/" ? "/" : SandboxPath.lastComponent(of: normalized)
        func matches(_ name: String) -> Bool {
            guard let namePattern else { return true }
            return SandboxPath.globMatch(pattern: namePattern, name: name)
        }
        guard (startAttrs[.type] as? FileAttributeType) == .typeDirectory else {
            return matches(startName) ? [normalized] : []
        }
        var results: [String] = []
        if matches(startName) { results.append(normalized) }
        var stack: [(virtual: String, url: URL)] = [(normalized, start)]
        while let current = stack.popLast() {
            let children: [URL]
            do { children = try fm.contentsOfDirectory(at: current.url, includingPropertiesForKeys: nil, options: []) }
            catch { throw SandboxError.wrap(error, path: current.virtual) }
            let sorted = children.sorted { Self.compareNames($0.lastPathComponent, $1.lastPathComponent) }
            for child in sorted.reversed() {
                let name = child.lastPathComponent
                guard !name.isEmpty, !name.contains("/") else { continue }
                let virtual = SandboxPath.appending(current.virtual, name)
                let attrs = try? fm.attributesOfItem(atPath: child.path)
                let type = attrs?[.type] as? FileAttributeType
                if matches(name) { results.append(virtual) }
                // Only real directories are descended into; a symlink is never followed.
                if type == .typeDirectory { stack.append((virtual, child)) }
            }
        }
        return results
    }

    // MARK: - Preview

    func preview(_ path: String) throws -> FilePreviewContent {
        let normalized = try normalize(path)
        let url = try resolve(normalized)
        let attrs = try attributes(at: url, original: normalized)
        if (attrs[.type] as? FileAttributeType) == .typeDirectory { throw SandboxError.isADirectory(normalized) }
        return try FilePreviewReader.read(url: url, fileManager: fm)
    }

    // MARK: - Private helpers

    private func attributes(at url: URL, original: String) throws -> [FileAttributeKey: Any] {
        do { return try fm.attributesOfItem(atPath: url.path) }
        catch { throw SandboxError.wrap(error, path: original) }
    }

    private func linkCount(of url: URL, original: String) throws -> Int {
        let attrs = try attributes(at: url, original: original)
        return (attrs[.referenceCount] as? NSNumber)?.intValue ?? 1
    }

    private func entryExists(at url: URL) -> Bool {
        fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// The first parent directory that is missing, if any (the root always exists).
    private func missingParent(of normalizedPath: String) -> String? {
        guard let parent = SandboxPath.parent(of: normalizedPath), parent != "/" else { return nil }
        guard let parentURL = try? resolve(parent) else { return parent }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: parentURL.path, isDirectory: &isDir), isDir.boolValue { return nil }
        return parent
    }
}
