//
//  PokiFsRouter.swift
//  Poki
//
//  Routes guest paths under /var/poki/{workspace,attachments,offloads,browser}
//  to per-session host directories via the iSH fakefs path-translate hooks,
//  and exposes the app's own storage to the basic guest profile:
//
//    /var/poki/app     -> app container root (read/write)
//    /var/poki/files   -> Documents, shared with Files (UIFileSharingEnabled +
//                         LSSupportsOpeningDocumentsInPlace)
//    /var/poki/shared  -> app group shared container (fallback: App Support/Poki/Shared)
//
//  When DevicePrivilege reports elevated (jailbroken, root) capabilities, the
//  optional system bucket maps /var/poki/system to the configured system root
//  (default "/"). It is always cleared on fallback so the basic profile never
//  exposes system paths.
//
//  The app-container bucket never exposes the sandbox's own backing storage
//  (Application Support/Poki/LinuxRootfs, whose data/ and meta.db back the
//  iSH fakefs, and Application Support/Poki/LinuxSessions): forward
//  translation refuses those subtrees, and the reverse hook never maps a
//  host path inside them back to a guest path. The reverse rule is the iSH
//  self-containing-mount rule -- F_GETPATH on the fakefs root fd returns
//  <rootfs>/data, inside the app container, and mapping that to
//  /var/poki/app/... would make generic_getpath("/") return a bogus base and
//  break do_execve("/bin/sh").
//
//  Each session gets a stable, non-zero u64 fs_context token stamped on the
//  guest task group (see ISHShellExecutor.executeExecutable:...fsContext:...).
//  Every process forked by that command inherits the token, and the two hooks
//  installed on ISHKernel rewrite guest <-> host paths for it.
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

    /// Guest prefixes routed per session, in match order. Each session gets
    /// its own host directory under LinuxSessions/<session>/<hostSubdir>.
    static let sessionBuckets: [Bucket] = [
        Bucket(guestPrefix: "/var/poki/workspace", hostSubdir: "workspace"),
        Bucket(guestPrefix: "/var/poki/attachments", hostSubdir: "attachments"),
        Bucket(guestPrefix: "/var/poki/offloads", hostSubdir: "offloads"),
        Bucket(guestPrefix: "/var/poki/browser", hostSubdir: "browser")
    ]

    /// Basic (always available) buckets mapped to real app storage.
    static let appGuestPrefix = "/var/poki/app"
    static let filesGuestPrefix = "/var/poki/files"
    static let sharedGuestPrefix = "/var/poki/shared"
    /// Elevated-only bucket mapped to the configured system root.
    static let systemGuestPrefix = "/var/poki/system"

    private struct RealBucket {
        let guestPrefix: String
        let hostBases: [String]   // normalized (no /private), longest first
    }

    private let buckets: [Bucket] = PokiFsRouter.sessionBuckets

    private let lock = NSLock()
    private var nextContext: UInt64 = 1
    private var contextToSession: [UInt64: String] = [:]
    private var sessionToContext: [String: UInt64] = [:]
    /// Directory names under LinuxSessions that a context has been issued for.
    private var knownSessionDirs: Set<String> = []
    /// Elevated-only system root; nil means the system bucket is not routed.
    private var systemRoot: String?

    private let hookLock = NSLock()
    private var hookInstalled = false

    /// Application Support/Poki/LinuxSessions
    let baseURL: URL
    private let basePath: String

    /// Real host directories exposed to the basic guest profile.
    let appContainerURL: URL
    let filesURL: URL
    let sharedURL: URL
    private let realBuckets: [RealBucket]
    /// Host trees that must never be translated through a real bucket: the
    /// iSH fakefs rootfs (`LinuxRootfs`, whose `data/` is the fakefs mount
    /// source and whose `meta.db` holds the paths/stats metadata). The rootfs
    /// always lives inside the app container, so the `/var/poki/app` bundle
    /// contains it. Forward translation into the backing store is refused,
    /// and, more importantly, reverse translation (F_GETPATH) refuses host
    /// paths inside it.
    ///
    /// Why the reverse side is load-bearing: F_GETPATH on the fakefs root fd
    /// returns `<rootfs>/data`. If the reverse hook rewrites that to
    /// `/var/poki/app/Library/.../LinuxRootfs/data`, iSH's generic_getpath("/")
    /// returns a bogus base, every absolute guest path normalizes onto that
    /// prefix, and do_execve("/bin/sh") fails. iSH's own self-containing
    /// bind-mount guard only covers the static g_bind_mounts[] table, not this
    /// hook; returning nil lets realfs_getpath strip mount->source instead.
    private let backingStoreHostRoots: [String]

    /// Production router (app container, Documents, app group container).
    convenience init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Poki", isDirectory: true)
        let sessions = support.appendingPathComponent("LinuxSessions", isDirectory: true)
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Documents", isDirectory: true)
        let container = docs.deletingLastPathComponent()
        let shared = SharedContainer.url
            ?? support.appendingPathComponent("Shared", isDirectory: true)
        self.init(baseURL: sessions, appContainerURL: container, filesURL: docs, sharedURL: shared,
                  backingStoreRoots: [LinuxRootfsManager.shared.rootfsPath])
    }

    /// Injectable initializer for tests: every host directory can point at a
    /// temporary directory, and nothing touches real app storage.
    init(baseURL: URL, appContainerURL: URL, filesURL: URL, sharedURL: URL,
         backingStoreRoots: [URL] = []) {
        self.baseURL = baseURL
        self.basePath = Self.normalizedHostPath(baseURL.path)
        self.appContainerURL = appContainerURL
        self.filesURL = filesURL
        self.sharedURL = sharedURL
        func bases(_ url: URL) -> [String] {
            var out: [String] = []
            for path in [url.path, url.resolvingSymlinksInPath().path] {
                let normalized = PokiFsRouter.strippingTrailingSlash(PokiFsRouter.normalizedHostPath(path))
                if !normalized.isEmpty, !out.contains(normalized) { out.append(normalized) }
            }
            return out.sorted { $0.count > $1.count }
        }
        self.realBuckets = [
            RealBucket(guestPrefix: Self.appGuestPrefix, hostBases: bases(appContainerURL)),
            RealBucket(guestPrefix: Self.filesGuestPrefix, hostBases: bases(filesURL)),
            RealBucket(guestPrefix: Self.sharedGuestPrefix, hostBases: bases(sharedURL))
        ]
        var roots: [String] = []
        for root in backingStoreRoots {
            for base in bases(root) where !roots.contains(base) { roots.append(base) }
        }
        self.backingStoreHostRoots = roots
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

    // MARK: - Hook installation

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

    // MARK: - Elevated system bucket

    /// Enables the /var/poki/system bucket for the configured system root
    /// (default "/"), or clears it with nil. Called by DevicePrivilege when it
    /// enters or falls back from elevated mode; safe to call from any thread.
    func setSystemRoot(_ path: String?) {
        let normalized: String?
        if let path, !path.isEmpty {
            let stripped = Self.strippingTrailingSlash(Self.normalizedHostPath(path))
            normalized = stripped.isEmpty ? "/" : stripped
        } else {
            normalized = nil
        }
        lock.lock()
        systemRoot = normalized
        lock.unlock()
    }

    /// Current system root, or nil while the system bucket is disabled.
    var currentSystemRoot: String? {
        lock.lock()
        defer { lock.unlock() }
        return systemRoot
    }

    // MARK: - Host directories

    /// Creates the session's host directory and its four session buckets if
    /// needed, and ensures the real storage buckets exist without ever
    /// deleting or overwriting anything there. Call from the actor before
    /// spawning a command, never from a hook.
    @discardableResult
    func prepareDirectories(for session: String) -> URL? {
        // Register the session directory here as well as in context(for:), so callers that
        // prepare directories before allocating a context still get reversible session paths.
        lock.lock()
        knownSessionDirs.insert(directoryName(for: session))
        lock.unlock()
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
        } catch {
            NSLog("[PokiLinux] failed to create session directories at %@: %@",
                  sessionDir.path, String(describing: error))
            return nil
        }
        ensureRealBucketDirectories()
        return sessionDir
    }

    /// Creates a missing real bucket directory (App container, Documents, app
    /// group container). Existing directories are left untouched; failures are
    /// logged and never destructive.
    func ensureRealBucketDirectories() {
        let fm = FileManager.default
        for url in [appContainerURL, filesURL, sharedURL] where !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                NSLog("[PokiLinux] could not create bucket directory %@: %@", url.path, String(describing: error))
            }
        }
    }

    /// Host URL for a guest path under one of the routed buckets, for Swift
    /// call sites that need the host file without going through iSH.
    func hostURL(forGuest guestPath: String, session: String) -> URL? {
        guard let path = hostPath(forGuest: guestPath, session: session) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Guest path -> host path for `session`. Returns nil when `guestPath` is
    /// not under one of the routed buckets (caller falls through to the fakefs)
    /// or contains a ".." component.
    func hostPath(forGuest guestPath: String, session: String) -> String? {
        guard !Self.containsParentComponent(guestPath) else { return nil }
        if let sessionHost = sessionHostPath(forGuest: guestPath, session: session) { return sessionHost }
        if let realHost = realHostPath(forGuest: guestPath) { return realHost }
        if let systemHost = systemHostPath(forGuest: guestPath) { return systemHost }
        return nil
    }

    /// Bucket name ("workspace", "app", "files", "shared", "system", ...) for a
    /// guest path, or nil when no bucket matches. Used by diagnostics and tests.
    func bucketName(forGuest guestPath: String) -> String? {
        guard !Self.containsParentComponent(guestPath) else { return nil }
        for bucket in buckets where Self.matches(guestPath, prefix: bucket.guestPrefix) {
            return bucket.hostSubdir
        }
        for bucket in realBuckets where Self.matches(guestPath, prefix: bucket.guestPrefix) {
            return String(bucket.guestPrefix.dropFirst("/var/poki/".count))
        }
        if currentSystemRoot != nil, Self.matches(guestPath, prefix: Self.systemGuestPrefix) {
            return "system"
        }
        return nil
    }

    /// Host path -> guest path via the same reverse mapping the kernel hook
    /// uses. Exposed for diagnostics and tests.
    func guestPath(forHost hostPath: String) -> String? {
        reverse(hostPath: hostPath)
    }

    // MARK: - Path mapping helpers

    private func sessionHostPath(forGuest guestPath: String, session: String) -> String? {
        for bucket in buckets {
            guard Self.matches(guestPath, prefix: bucket.guestPrefix) else { continue }
            let tail = Self.tail(of: guestPath, after: bucket.guestPrefix)
            return basePath + "/" + directoryName(for: session) + "/" + bucket.hostSubdir + tail
        }
        return nil
    }

    private func realHostPath(forGuest guestPath: String) -> String? {
        for bucket in realBuckets {
            guard Self.matches(guestPath, prefix: bucket.guestPrefix), let hostBase = bucket.hostBases.first else { continue }
            let tail = Self.tail(of: guestPath, after: bucket.guestPrefix)
            let candidate = hostBase == "/" ? (tail.isEmpty ? "/" : tail) : hostBase + tail
            // Never expose the fakefs backing store or the session store
            // through the app-container bucket; those paths belong to iSH
            // and to the per-session (or plain fakefs) views.
            if isBackingStoreHostPath(candidate) || isSessionStoreHostPath(candidate) { continue }
            return candidate
        }
        return nil
    }

    /// True when `hostPath` lies inside the fakefs rootfs (the sandbox's own
    /// backing store).
    private func isBackingStoreHostPath(_ hostPath: String) -> Bool {
        let normalized = Self.normalizedHostPath(hostPath)
        return backingStoreHostRoots.contains { Self.matchesHost(normalized, prefix: $0) }
    }

    /// True when `hostPath` lies inside the per-session host store.
    private func isSessionStoreHostPath(_ hostPath: String) -> Bool {
        let normalized = Self.normalizedHostPath(hostPath)
        return Self.matchesHost(normalized, prefix: Self.strippingTrailingSlash(Self.normalizedHostPath(basePath)))
    }

    private func systemHostPath(forGuest guestPath: String) -> String? {
        guard let root = currentSystemRoot, Self.matches(guestPath, prefix: Self.systemGuestPrefix) else { return nil }
        let tail = Self.tail(of: guestPath, after: Self.systemGuestPrefix)
        if root == "/" { return tail.isEmpty ? "/" : tail }
        return tail.isEmpty ? root : root + tail
    }

    // MARK: - Hook bodies (hot path, lookup only)

    private func translate(guestPath: String, fsContext: UInt64) -> String? {
        guard fsContext != 0, let session = session(for: fsContext) else { return nil }
        return hostPath(forGuest: guestPath, session: session)
    }

    /// Reverse hook: host path -> guest path. Used by realfs_getpath after
    /// F_GETPATH. Session dirs are matched first, then the real storage buckets
    /// (longest base first), then the elevated system root.
    private func reverse(hostPath: String) -> String? {
        let stripped = Self.strippingTrailingSlash(Self.normalizedHostPath(hostPath))

        // Never reverse-map the fakefs backing store through any bucket.
        // F_GETPATH on the fakefs root fd returns `<rootfs>/data`, inside
        // the app container; mapping it to
        // /var/poki/app/Library/.../LinuxRootfs/data would poison
        // generic_getpath("/") and break do_execve("/bin/sh"). Returning nil
        // makes realfs_getpath strip mount->source instead.
        if isBackingStoreHostPath(stripped) { return nil }

        // Session buckets: <base>/<dir>/<bucket>[/tail]
        let sessionBase = Self.strippingTrailingSlash(basePath)
        if stripped.hasPrefix(sessionBase + "/") {
            let rest = stripped.dropFirst(sessionBase.count + 1)  // <dir>/<bucket>[/tail]
            let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count >= 2 {
                let dirName = String(parts[0])
                let bucketName = String(parts[1])
                lock.lock()
                let known = knownSessionDirs.contains(dirName)
                lock.unlock()
                if known, let bucket = buckets.first(where: { $0.hostSubdir == bucketName }) {
                    let tail = parts.count == 3 ? "/" + parts[2] : ""
                    return bucket.guestPrefix + tail
                }
            }
        }

        // A host path under the session store that is not a known session
        // bucket must not fall through to the app container bucket either.
        if isSessionStoreHostPath(stripped) { return nil }

        // Real storage buckets: longest matching host base wins, so Documents
        // wins over the containing app container.
        var best: (guestPrefix: String, base: String)?
        for bucket in realBuckets {
            for base in bucket.hostBases {
                guard Self.matchesHost(stripped, prefix: base) else { continue }
                if best == nil || base.count > best!.base.count {
                    best = (bucket.guestPrefix, base)
                }
            }
        }
        if let best {
            let tail = Self.tail(of: stripped, after: best.base)
            return best.guestPrefix + tail
        }

        // Elevated system bucket.
        if let root = currentSystemRoot {
            if root == "/" {
                if stripped.isEmpty || stripped == "/" { return Self.systemGuestPrefix }
                return Self.systemGuestPrefix + stripped
            }
            if Self.matchesHost(stripped, prefix: root) {
                return Self.systemGuestPrefix + Self.tail(of: stripped, after: root)
            }
        }
        return nil
    }

    // MARK: - Path helpers

    /// True when `path` is `prefix` itself or lies under it (boundary-aware).
    private static func matches(_ path: String, prefix: String) -> Bool {
        guard path.hasPrefix(prefix) else { return false }
        if path.count == prefix.count { return true }
        let next = path.index(path.startIndex, offsetBy: prefix.count)
        return path[next] == "/"
    }

    private static func matchesHost(_ path: String, prefix: String) -> Bool {
        guard path.hasPrefix(prefix) else { return false }
        if path.count == prefix.count { return true }
        let next = path.index(path.startIndex, offsetBy: prefix.count)
        return path[next] == "/"
    }

    private static func tail(of path: String, after prefix: String) -> String {
        guard path.count > prefix.count else { return "" }
        return String(path[path.index(path.startIndex, offsetBy: prefix.count)...])
    }

    private static func containsParentComponent(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: true).contains("..")
    }

    /// F_GETPATH may resolve /var to /private/var; strip the prefix on both
    /// sides so a single prefix compare works.
    private static func normalizedHostPath(_ path: String) -> String {
        if path == "/private" { return "/" }
        if path.hasPrefix("/private/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    private static func strippingTrailingSlash(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        var value = path
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value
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
