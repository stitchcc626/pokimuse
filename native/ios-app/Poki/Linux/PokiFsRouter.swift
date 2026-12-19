//
//  PokiFsRouter.swift
//  Poki
//
//  Routes guest paths under /var/poki/{workspace,attachments,offloads,browser}
//  to per-session host directories via the iSH fakefs path-translate hooks.
//
//  Each session gets a stable, non-zero u64 fs_context token stamped on the
//  guest task group (see ISHShellExecutor.executeExecutable:...fsContext:...).
//  Every process forked by that command inherits the token, and the two hooks
//  installed on ISHKernel rewrite guest <-> host paths for it:
//
//    guest /var/poki/<bucket>[/tail]
//      <->  Application Support/Poki/LinuxSessions/<dir>/<bucket>[/tail]
//
//  The hooks run on iSH worker threads on the hot filesystem path: they only
//  do dictionary lookups and string operations, no I/O and no dispatch.
//

import Foundation

final class PokiFsRouter: @unchecked Sendable {
    static let shared = PokiFsRouter()

    struct Bucket {
        let guestPrefix: String
        let hostSubdir: String
    }

    /// Guest prefixes routed per session, in match order.
    private let buckets: [Bucket] = [
        Bucket(guestPrefix: "/var/poki/workspace", hostSubdir: "workspace"),
        Bucket(guestPrefix: "/var/poki/attachments", hostSubdir: "attachments"),
        Bucket(guestPrefix: "/var/poki/offloads", hostSubdir: "offloads"),
        Bucket(guestPrefix: "/var/poki/browser", hostSubdir: "browser")
    ]

    private let lock = NSLock()
    private var nextContext: UInt64 = 1
    private var contextToSession: [UInt64: String] = [:]
    private var sessionToContext: [String: UInt64] = [:]
    /// Directory names under LinuxSessions that a context has been issued for.
    private var knownSessionDirs: Set<String> = []

    private let hookLock = NSLock()
    private var hookInstalled = false

    /// Application Support/Poki/LinuxSessions
    let baseURL: URL
    private let basePath: String

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = support
            .appendingPathComponent("Poki", isDirectory: true)
            .appendingPathComponent("LinuxSessions", isDirectory: true)
        self.baseURL = url
        self.basePath = url.path
    }

    // MARK: - Session tokens

    /// Allocates a stable fs_context token for `session`. Repeated calls for the
    /// same session return the same token. 0 is never handed out (it means "no
    /// override" to the kernel).
    func context(for session: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        if let existing = sessionToContext[session] { return existing }
        let ctx = nextContext
        nextContext &+= 1
        if nextContext == 0 { nextContext = 1 }
        contextToSession[ctx] = session
        sessionToContext[session] = ctx
        knownSessionDirs.insert(directoryName(for: session))
        return ctx
    }

    /// Reverse lookup: token -> session. Returns nil for 0 or unknown tokens.
    /// Hot path: called from the forward hook.
    func session(for context: UInt64) -> String? {
        guard context != 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return contextToSession[context]
    }

    // MARK: - Hooks

    /// Installs the forward and reverse path-translate hooks on ISHKernel.
    /// Idempotent; call once after boot and before any command is spawned.
    func install() {
        hookLock.lock()
        let alreadyInstalled = hookInstalled
        hookLock.unlock()
        if alreadyInstalled { return }

        let kernel = ISHKernel.shared
        kernel.installPathTranslateHandler { [weak self] guestPath, fsContext in
            return self?.translate(guestPath: guestPath, fsContext: fsContext)
        }
        kernel.installPathReverseHandler { [weak self] hostPath in
            return self?.reverse(hostPath: hostPath)
        }

        hookLock.lock()
        hookInstalled = true
        hookLock.unlock()
        NSLog("[PokiLinux] path-translate hooks installed (sessions base=%@)", basePath)
    }

    // MARK: - Host directories

    /// Creates the session's host directory and its four buckets if needed.
    /// Call from the actor before spawning a command, never from a hook.
    @discardableResult
    func prepareDirectories(for session: String) -> URL? {
        let fm = FileManager.default
        let sessionDir = baseURL.appendingPathComponent(directoryName(for: session), isDirectory: true)
        do {
            try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
            for bucket in buckets {
                try fm.createDirectory(
                    at: sessionDir.appendingPathComponent(bucket.hostSubdir, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            return sessionDir
        } catch {
            NSLog("[PokiLinux] failed to create session directories at %@: %@",
                  sessionDir.path, String(describing: error))
            return nil
        }
    }

    /// Host URL for a guest path under one of the routed buckets, for Swift
    /// call sites that need the host file without going through iSH.
    func hostURL(forGuest guestPath: String, session: String) -> URL? {
        guard let path = hostPath(forGuest: guestPath, session: session) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Guest path -> host path for `session`. Returns nil when `guestPath` is not
    /// under one of the per-session buckets (caller falls through to the fakefs).
    func hostPath(forGuest guestPath: String, session: String) -> String? {
        for bucket in buckets {
            let prefix = bucket.guestPrefix
            guard guestPath.hasPrefix(prefix) else { continue }
            let prefixEnd = guestPath.index(guestPath.startIndex, offsetBy: prefix.count)
            if prefixEnd != guestPath.endIndex && guestPath[prefixEnd] != "/" { continue }
            let tail = String(guestPath[prefixEnd...])
            return basePath + "/" + directoryName(for: session) + "/" + bucket.hostSubdir + tail
        }
        return nil
    }

    // MARK: - Hook bodies (hot path, lookup only)

    private func translate(guestPath: String, fsContext: UInt64) -> String? {
        guard fsContext != 0, let session = session(for: fsContext) else { return nil }
        return hostPath(forGuest: guestPath, session: session)
    }

    /// Reverse hook: host path under <base>/<dir>/<bucket>[/tail] -> guest
    /// /var/poki/<bucket>[/tail]. Used by realfs_getpath after F_GETPATH.
    private func reverse(hostPath: String) -> String? {
        let stripped = Self.normalizedHostPath(hostPath)
        let base = Self.normalizedHostPath(basePath)
        guard stripped.hasPrefix(base + "/") else { return nil }
        let rest = stripped.dropFirst(base.count + 1)  // <dir>/<bucket>[/tail]
        let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let dirName = String(parts[0])
        let bucketName = String(parts[1])

        lock.lock()
        let known = knownSessionDirs.contains(dirName)
        lock.unlock()
        guard known else { return nil }
        guard let bucket = buckets.first(where: { $0.hostSubdir == bucketName }) else { return nil }

        let tail = parts.count == 3 ? "/" + parts[2] : ""
        return bucket.guestPrefix + tail
    }

    /// F_GETPATH may resolve /var to /private/var; strip the prefix on both
    /// sides so a single prefix compare works.
    private static func normalizedHostPath(_ path: String) -> String {
        if path.hasPrefix("/private/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    // MARK: - Session directory names

    /// Maps a session ID to a single safe path component. Plain IDs made only of
    /// [A-Za-z0-9._-] (and not "."/"..") are used verbatim; anything else is
    /// percent-style hex encoded behind a "%" prefix, which no plain ID can
    /// contain, so the mapping is injective and cannot escape LinuxSessions.
    private func directoryName(for session: String) -> String {
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        if !session.isEmpty, session != ".", session != "..",
           session.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
            return session
        }
        let hex = session.utf8.map { String(format: "%02x", $0) }.joined()
        return "%" + hex
    }
}
