// SandboxPath.swift — pokimuse
// Path rules shared by the on-device sandbox and the app file browser. Virtual paths are
// lexical ("/" is the sandbox root); real URLs are canonicalized through symlinks before any
// boundary check, and boundaries are compared component by component, never by bare prefix.
import Foundation

enum SandboxError: LocalizedError, Equatable {
    /// A lexical or canonical path left its allowed root.
    case escapesRoot(String)
    /// A path contained a NUL byte or another unusable component.
    case invalidPath(String)
    case notFound(String)
    case notADirectory(String)
    case isADirectory(String)
    case alreadyExists(String)
    case invalidName(String)
    case directoryRequiresRecursive(String)
    case rootProtected
    case invalidOperation(String)
    case symlinkLoop(String)
    /// A write would go through a file with more than one hard link; the other name may sit outside the sandbox.
    case hardLinkProtected(String)
    case binaryFile(String)
    case fileTooLarge(String, Int)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .escapesRoot(let path): return "\(Self.display(path)): path escapes the sandbox root"
        case .invalidPath(let path): return "\(Self.display(path)): invalid path"
        case .notFound(let path): return "\(Self.display(path)): No such file or directory"
        case .notADirectory(let path): return "\(Self.display(path)): Not a directory"
        case .isADirectory(let path): return "\(Self.display(path)): Is a directory"
        case .alreadyExists(let path): return "\(Self.display(path)): File exists"
        case .invalidName(let name): return "\(Self.display(name)): invalid name"
        case .directoryRequiresRecursive(let path): return "\(Self.display(path)): is a directory (use -r)"
        case .rootProtected: return "refusing to modify the sandbox root"
        case .invalidOperation(let message): return message
        case .symlinkLoop(let path): return "\(Self.display(path)): Too many levels of symbolic links"
        case .hardLinkProtected(let path): return "\(Self.display(path)): refusing to write through a hard link"
        case .binaryFile(let path): return "\(Self.display(path)): binary or non-UTF-8 file"
        case .fileTooLarge(let path, let limit): return "\(Self.display(path)): file is larger than \(limit) bytes"
        case .io(let message): return message
        }
    }

    /// NUL bytes would truncate a C path; render them visibly in messages instead.
    static func display(_ path: String) -> String {
        path.replacingOccurrences(of: "\0", with: "\\0")
    }

    /// Turns Cocoa file errors into the small set of messages the shell and the browser show.
    static func wrap(_ error: Error, path: String) -> Error {
        if let sandbox = error as? SandboxError { return sandbox }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return SandboxError.notFound(path)
            case NSFileWriteFileExistsError: return SandboxError.alreadyExists(path)
            default: break
            }
        }
        return SandboxError.io(ns.localizedDescription)
    }
}

/// Lexical virtual paths inside a jail whose root is "/".
enum SandboxPath {
    static let root = "/"

    /// Resolves `input` against `cwd` into an absolute virtual path. Leading "/" and "~" both
    /// mean the sandbox root, never the host file system. Returns nil when the path climbs above
    /// the root (".." escape) or contains a NUL byte.
    static func normalize(_ input: String, cwd: String = "/") -> String? {
        guard !input.contains("\0"), !cwd.contains("\0") else { return nil }
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = "." }
        if text == "~" {
            text = "/"
        } else if text.hasPrefix("~/") {
            text = "/" + String(text.dropFirst(2))
        }
        var parts = text.hasPrefix("/") ? [] : components(of: cwd)
        for component in components(of: text) {
            switch component {
            case ".", "":
                continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default:
                parts.append(component)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    static func components(of path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// "/a/b" -> "/a"; "/a" -> "/"; "/" -> nil.
    static func parent(of path: String) -> String? {
        let parts = components(of: path)
        guard !parts.isEmpty else { return nil }
        if parts.count == 1 { return "/" }
        return "/" + parts.dropLast().joined(separator: "/")
    }

    static func lastComponent(of path: String) -> String {
        components(of: path).last ?? "/"
    }

    /// Adds one directory-entry name to a normalized virtual directory path.
    static func appending(_ directory: String, _ name: String) -> String {
        let base = directory == "/" ? "" : directory
        return base + "/" + name
    }

    /// A name typed in the UI: one non-empty component, no separators, no NUL, not "." or "..".
    static func isValidName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == name else { return false }
        guard name != ".", name != ".." else { return false }
        guard !name.contains("/"), !name.contains("\0") else { return false }
        return true
    }

    /// Case-sensitive glob for find -name: "*" and "?".
    static func globMatch(pattern: String, name: String) -> Bool {
        let p = Array(pattern), s = Array(name)
        var pi = 0, si = 0, star = -1, mark = 0
        while si < s.count {
            if pi < p.count, p[pi] == "?" || p[pi] == s[si] {
                pi += 1
                si += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi
                mark = si
                pi += 1
            } else if star != -1 {
                pi = star + 1
                mark += 1
                si = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}

/// Canonical URLs and component-wise root confinement. Every boundary decision goes through
/// `canonicalURL` (which follows symbolic links, including dangling ones) and `isContained`
/// (which compares path components). String prefix checks alone would let a sibling such as
/// "Sandbox2" pass as "Sandbox".
enum PathConfinement {
    static let maxSymlinkHops = 64
    static let maxWalkSteps = 4096

    /// Canonical absolute URL for `url`: walks from "/" one component at a time, expands every
    /// symbolic link (also when its target does not exist yet), collapses "." and ".." as the
    /// operating system would, and keeps missing trailing components so a destination that is
    /// about to be created can be checked before any write.
    static func canonicalURL(for url: URL, fileManager: FileManager = .default) throws -> URL {
        var path = url.standardizedFileURL.path
        if !path.hasPrefix("/") {
            path = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent(path).standardizedFileURL.path
        }
        var pending = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var resolved: [String] = []
        // The resolved path is kept as one string and extended per component; rebuilding it with
        // a join on every step made a deep path cost O(depth²) in string concatenation.
        var resolvedPath = ""
        var hops = 0
        var steps = 0
        while !pending.isEmpty {
            steps += 1
            if steps > maxWalkSteps { throw SandboxError.symlinkLoop(url.path) }
            let component = pending.removeFirst()
            if component.isEmpty || component == "." { continue }
            if component == ".." {
                if !resolved.isEmpty {
                    resolved.removeLast()
                    resolvedPath = resolved.isEmpty ? "" : "/" + resolved.joined(separator: "/")
                }
                continue
            }
            let candidate = resolvedPath + "/" + component
            if let target = try? fileManager.destinationOfSymbolicLink(atPath: candidate) {
                hops += 1
                if hops > maxSymlinkHops { throw SandboxError.symlinkLoop(url.path) }
                let targetComponents = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                if target.hasPrefix("/") {
                    resolved.removeAll()
                    resolvedPath = ""
                }
                // Keep the link's remaining path in front of the parent's remaining components.
                pending.insert(contentsOf: targetComponents, at: 0)
            } else {
                resolved.append(component)
                resolvedPath += "/" + component
            }
        }
        return URL(fileURLWithPath: resolvedPath.isEmpty ? "/" : resolvedPath, isDirectory: false).standardizedFileURL
    }

    /// Component-wise containment: `url` is equal to or below `boundary`.
    static func isContained(_ url: URL, in boundary: URL) -> Bool {
        let target = url.standardizedFileURL.pathComponents
        let base = boundary.standardizedFileURL.pathComponents
        guard !base.isEmpty, target.count >= base.count else { return false }
        for index in base.indices where base[index] != target[index] { return false }
        return true
    }

    static func isSamePath(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.path == rhs.standardizedFileURL.path
    }
}
