import Foundation
import XCTest
@testable import Poki

final class SandboxCapabilityAccessTests: XCTestCase {
    private func makeRouter() throws -> (router: PokiFsRouter, root: URL, base: URL, app: URL, files: URL, shared: URL, rootfs: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("poki-router-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("app", isDirectory: true)
        // Mirror the production layout: the app container holds Documents, the
        // per-session store and the fakefs rootfs under Library/Application Support/Poki.
        let support = app.appendingPathComponent("Library/Application Support/Poki", isDirectory: true)
        let base = support.appendingPathComponent("LinuxSessions", isDirectory: true)
        let rootfs = support.appendingPathComponent("LinuxRootfs", isDirectory: true)
        let files = app.appendingPathComponent("Documents", isDirectory: true)
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        for url in [base, app, files, shared, rootfs.appendingPathComponent("data/bin", isDirectory: true)] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try "meta".write(to: rootfs.appendingPathComponent("meta.db"), atomically: true, encoding: .utf8)
        try "busybox".write(to: rootfs.appendingPathComponent("data/bin/busybox"), atomically: true, encoding: .utf8)
        try "/bin/busybox".write(to: rootfs.appendingPathComponent("data/bin/sh"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? fm.removeItem(at: root) }
        let router = PokiFsRouter(baseURL: base, appContainerURL: app, filesURL: files, sharedURL: shared,
                                  backingStoreRoots: [rootfs])
        return (router, root, base, app, files, shared, rootfs)
    }

    private func samePath(_ lhs: String, _ rhs: String) -> Bool {
        URL(fileURLWithPath: lhs).resolvingSymlinksInPath().path == URL(fileURLWithPath: rhs).resolvingSymlinksInPath().path
    }

    // MARK: - Bucket routing

    func testSessionBucketsStayPerSessionAndReversible() async throws {
        let env = try makeRouter()
        let router = env.router
        let contextA = router.context(for: "session-a")
        let contextB = router.context(for: "session-b")
        XCTAssertNotEqual(contextA, contextB)
        XCTAssertEqual(router.context(for: "session-a"), contextA)

        router.prepareDirectories(for: "session-a")
        let hostA = try XCTUnwrap(router.hostPath(forGuest: "/var/poki/workspace/note.txt", session: "session-a"))
        let hostB = try XCTUnwrap(router.hostPath(forGuest: "/var/poki/workspace/note.txt", session: "session-b"))
        XCTAssertNotEqual(hostA, hostB)
        XCTAssertTrue(hostA.contains("/session-a/workspace/note.txt"), hostA)
        XCTAssertTrue(hostB.contains("/session-b/workspace/note.txt"), hostB)
        XCTAssertEqual(router.bucketName(forGuest: "/var/poki/workspace/note.txt"), "workspace")
        XCTAssertEqual(router.guestPath(forHost: hostA), "/var/poki/workspace/note.txt")
        XCTAssertNil(router.guestPath(forHost: env.base.appendingPathComponent("unknown/workspace/x").path))
    }

    func testAppFilesAndSharedBucketsMapToRealStorage() async throws {
        let env = try makeRouter()
        let router = env.router
        let appHost = try XCTUnwrap(router.hostPath(forGuest: "/var/poki/app/Library/prefs.plist", session: "s"))
        XCTAssertTrue(samePath(appHost, env.app.appendingPathComponent("Library/prefs.plist").path))
        XCTAssertEqual(router.bucketName(forGuest: "/var/poki/app"), "app")
        XCTAssertEqual(router.guestPath(forHost: env.app.appendingPathComponent("Library/prefs.plist").path), "/var/poki/app/Library/prefs.plist")

        let filesHost = try XCTUnwrap(router.hostPath(forGuest: "/var/poki/files/hello.txt", session: "s"))
        XCTAssertTrue(samePath(filesHost, env.files.appendingPathComponent("hello.txt").path))
        XCTAssertEqual(router.bucketName(forGuest: "/var/poki/files/hello.txt"), "files")
        XCTAssertEqual(router.guestPath(forHost: env.files.appendingPathComponent("hello.txt").path), "/var/poki/files/hello.txt")

        let sharedHost = try XCTUnwrap(router.hostPath(forGuest: "/var/poki/shared/db.sqlite", session: "s"))
        XCTAssertTrue(samePath(sharedHost, env.shared.appendingPathComponent("db.sqlite").path))
        XCTAssertEqual(router.bucketName(forGuest: "/var/poki/shared"), "shared")
        XCTAssertEqual(router.guestPath(forHost: env.shared.appendingPathComponent("db.sqlite").path), "/var/poki/shared/db.sqlite")

        // Documents is nested inside the app container; the longer prefix wins.
        XCTAssertEqual(router.guestPath(forHost: env.files.appendingPathComponent("hello.txt").path), "/var/poki/files/hello.txt")
        // Boundary and traversal checks.
        XCTAssertNil(router.hostPath(forGuest: "/var/poki/apple/x", session: "s"))
        XCTAssertNil(router.hostPath(forGuest: "/var/poki/files/../../etc/passwd", session: "s"))
        XCTAssertNil(router.hostPath(forGuest: "/etc/hosts", session: "s"))
        XCTAssertEqual(router.hostPath(forGuest: "/var/poki/apple/x", session: "s"), nil)
    }

    func testFakefsBackingStoreIsNeverTranslatedThroughAppBucket() throws {
        let env = try makeRouter()
        let router = env.router

        // iSH's generic_getpath("/") calls F_GETPATH on the fakefs root fd, which
        // returns <rootfs>/data. Reverse translation must decline it so
        // realfs_getpath strips mount->source instead of returning
        // /var/poki/app/Library/.../LinuxRootfs/data (which made every absolute
        // guest path resolve onto that bogus base and broke do_execve("/bin/sh")).
        XCTAssertNil(router.guestPath(forHost: env.rootfs.appendingPathComponent("data").path))
        XCTAssertNil(router.guestPath(forHost: env.rootfs.appendingPathComponent("data/bin/sh").path))
        XCTAssertNil(router.guestPath(forHost: env.rootfs.appendingPathComponent("data/etc").path))
        XCTAssertNil(router.guestPath(forHost: env.rootfs.appendingPathComponent("meta.db").path))

        // Host paths in the app container outside the backing store still map back.
        let prefsHost = env.app.appendingPathComponent("Library/prefs.plist").path
        XCTAssertEqual(router.guestPath(forHost: prefsHost), "/var/poki/app/Library/prefs.plist")

        // The guest cannot reach the fakefs backing store (or the session store)
        // through the app container bucket either.
        let supportTail = "Library/Application Support/Poki"
        XCTAssertNil(router.hostPath(forGuest: "/var/poki/app/\(supportTail)/LinuxRootfs/data/bin/busybox", session: "s"))
        XCTAssertNil(router.hostPath(forGuest: "/var/poki/app/\(supportTail)/LinuxRootfs/meta.db", session: "s"))
        XCTAssertNil(router.hostPath(forGuest: "/var/poki/app/\(supportTail)/LinuxSessions/s/workspace/x", session: "s"))
        let prefsGuest = try XCTUnwrap(router.hostPath(forGuest: "/var/poki/app/Library/prefs.plist", session: "s"))
        XCTAssertTrue(samePath(prefsGuest, prefsHost))
    }

    func testSessionStoreFallbackDoesNotLeakIntoAppBucket() throws {
        let env = try makeRouter()
        let router = env.router
        // Known session buckets reverse to /var/poki/workspace, not the app bucket.
        router.prepareDirectories(for: "session-a")
        let known = env.base.appendingPathComponent("session-a/workspace/note.txt").path
        XCTAssertEqual(router.guestPath(forHost: known), "/var/poki/workspace/note.txt")
        // An unknown directory under the session store must not fall through to
        // the app container bucket (which would give /var/poki/app/...).
        let unknown = env.base.appendingPathComponent("unknown-session/workspace/note.txt").path
        XCTAssertNil(router.guestPath(forHost: unknown))
    }

    func testProductionRouterProtectsBundledFakefsRootfs() {
        // The app's default router must protect the real rootfs location
        // (Application Support/Poki/LinuxRootfs), not only an injected fixture.
        let router = PokiFsRouter()
        let rootfs = LinuxRootfsManager.shared.rootfsPath
        XCTAssertNil(router.guestPath(forHost: rootfs.appendingPathComponent("data").path))
        XCTAssertNil(router.guestPath(forHost: rootfs.appendingPathComponent("data/bin/sh").path))
        let appHost = router.appContainerURL.appendingPathComponent("Library/prefs.plist").path
        XCTAssertEqual(router.guestPath(forHost: appHost), "/var/poki/app/Library/prefs.plist")
    }

    func testSystemBucketOnlyWhileElevatedAndClearedOnFallback() async throws {
        let env = try makeRouter()
        let router = env.router
        router.setSystemRoot("/opt/poki-system")
        let host = try XCTUnwrap(router.hostPath(forGuest: "/var/poki/system/etc/hosts", session: "s"))
        XCTAssertEqual(host, "/opt/poki-system/etc/hosts")
        XCTAssertEqual(router.bucketName(forGuest: "/var/poki/system/etc/hosts"), "system")
        XCTAssertEqual(router.guestPath(forHost: "/opt/poki-system/etc/hosts"), "/var/poki/system/etc/hosts")
        // Basic buckets stay available while elevated.
        XCTAssertNotNil(router.hostPath(forGuest: "/var/poki/workspace/a.txt", session: "s"))
        XCTAssertNotNil(router.hostPath(forGuest: "/var/poki/files/a.txt", session: "s"))
        XCTAssertNotNil(router.hostPath(forGuest: "/var/poki/app/a.txt", session: "s"))

        router.setSystemRoot(nil)
        XCTAssertNil(router.currentSystemRoot)
        XCTAssertNil(router.hostPath(forGuest: "/var/poki/system/etc/hosts", session: "s"))
        XCTAssertNil(router.bucketName(forGuest: "/var/poki/system/etc/hosts"))
        XCTAssertNotNil(router.hostPath(forGuest: "/var/poki/workspace/a.txt", session: "s"))
    }

    func testPrepareDirectoriesDoesNotDestroyRealBucketContents() async throws {
        let env = try makeRouter()
        let fm = FileManager.default
        let sentinelURL = env.files.appendingPathComponent("sentinel.txt")
        try "keep-me".write(to: sentinelURL, atomically: true, encoding: .utf8)
        let extraURL = env.files.appendingPathComponent("extra.txt")
        try "extra".write(to: extraURL, atomically: true, encoding: .utf8)

        let sessionDir = try XCTUnwrap(env.router.prepareDirectories(for: "muse-mode"))
        XCTAssertEqual(try String(contentsOf: sentinelURL, encoding: .utf8), "keep-me")
        XCTAssertEqual(try String(contentsOf: extraURL, encoding: .utf8), "extra")
        for bucket in ["workspace", "attachments", "offloads", "browser"] {
            var isDir: ObjCBool = false
            XCTAssertTrue(fm.fileExists(atPath: sessionDir.appendingPathComponent(bucket).path, isDirectory: &isDir))
            XCTAssertTrue(isDir.boolValue)
        }
    }

    // MARK: - File tool root guards

    func testMuseFileRootsIncludeBasicBucketsAndRejectEscapes() async {
        XCTAssertEqual(MuseSandboxTools.basicFileRoots, [
            "/var/poki/workspace", "/var/poki/app", "/var/poki/files", "/var/poki/shared"
        ])
        let allowed = Set(MuseSandboxTools.allowedFileRoots)
        for root in MuseSandboxTools.basicFileRoots {
            XCTAssertTrue(allowed.contains(root))
        }
        let rejected = [
            "/var/poki/app/../files/secret",
            "/var/poki/files/../../etc/passwd",
            "/var/poki/workspace/../attachments/secret"
        ]
        for path in rejected {
            let answer = await MuseSandboxTools.perform(
                name: "file_read",
                arguments: ["path": path],
                session: "sandbox-access-tests"
            )
            XCTAssertEqual(answer?.isError, true, "\(path) must be rejected before touching disk")
        }
        // Guest paths outside the host-mapped buckets are served by the guest shell, not by a
        // host mapping: the host roots above never widen to cover them.
        for path in ["/etc/hosts", "/var/poki/shared-other/file.txt"] {
            XCTAssertEqual(MuseSandboxTools.fileRoute(for: path), .guest, "\(path) stays a guest path")
        }
        XCTAssertEqual(MuseSandboxTools.fileRoute(for: "/var/poki/workspace/a.txt"), .host)
    }

    // MARK: - No artificial limits / provisioning

    func testNoArtificialConcurrencyMemoryOrForkGuardLimits() {
        XCTAssertNil(LinuxSandbox.concurrentCommandLimit, "no app-level command concurrency cap")
        XCTAssertFalse(ISHKernel.forkMemoryGuardEnabled, "fork memory guard is off by default")
        XCTAssertEqual(LinuxSandbox.alpineRelease, "v3.21")
        XCTAssertTrue(LinuxSandbox.repositoryURLs.contains("https://dl-cdn.alpinelinux.org/alpine/v3.21/main"))
        XCTAssertTrue(LinuxSandbox.repositoryURLs.contains("https://dl-cdn.alpinelinux.org/alpine/v3.21/community"))
        XCTAssertTrue(LinuxSandbox.buildToolPackages.contains("build-base"))
        XCTAssertTrue(LinuxSandbox.buildToolPackages.contains("git"))
    }

    func testGuestProvisioningAndRootEnvironment() {
        let script = LinuxSandbox.provisioningScript()
        for expected in ["/etc/apk/repositories", "v3.21/main", "v3.21/community", "/var/cache/apk", "/lib/apk/db", "id -u", "chmod 1777 /tmp", "HOME=/root"] {
            XCTAssertTrue(script.contains(expected), "provisioning script missing \(expected)")
        }
        let command = LinuxShellExecutor.script(for: "id -u")
        XCTAssertTrue(command.contains("HOME=/root"))
        XCTAssertTrue(command.contains("USER=root"))
        XCTAssertTrue(command.contains("PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/bin"))
        XCTAssertTrue(command.contains("cd /var/poki/workspace"))
        XCTAssertTrue(command.contains("cd /root"))
    }
}

extension SandboxCapabilityAccessTests {
    func testShellPreludeGuardsProtectedBucketRoots() throws {
        XCTAssertEqual(LinuxShellExecutor.protectedBucketRoots, [
            "/var/poki", "/var/poki/workspace", "/var/poki/app", "/var/poki/files", "/var/poki/shared", "/var/poki/system"
        ])
        let prelude = LinuxShellExecutor.bucketRootGuardPrelude()
        XCTAssertTrue(prelude.contains("__poki_protected_root"))
        XCTAssertTrue(prelude.contains("mv() {"))
        XCTAssertTrue(prelude.contains("rm() {"))
        XCTAssertTrue(prelude.contains("rmdir() {"))
        let script = [
            prelude,
            "rm -rf /var/poki/workspace; echo rm_rc=$?",
            "rmdir /var/poki/app/; echo rmdir_rc=$?",
            "mv /var/poki/files /tmp/poki-should-not-move; echo mv_rc=$?",
            "mv /var/poki/shared/ /tmp/poki-should-not-move; echo mvslash_rc=$?",
            "mv /var/poki/workspace/. /tmp/poki-should-not-move; echo mvdot_rc=$?",
            "rm -rf /var/poki; echo rmroot_rc=$?",
            "rm -rf /var/poki/system/; echo rmsys_rc=$?",
            "rm -f /var/poki/workspace/sub/nonexistent-poki-file; echo sub_rc=$?",
            "rm -f /var/poki/files/../files/nonexistent-poki-file; echo innerdot_rc=$?",
            "mv /tmp/nonexistent-poki-src /var/poki/workspace; echo mvdest_rc=$?",
            "echo done"
        ].joined(separator: "\n")
        let result = try XCTUnwrap(DevicePrivilege.spawnAndWait(argv: ["/bin/sh", "-c", script], timeout: 5))
        XCTAssertTrue(result.output.contains("refusing to rm protected sandbox root"), result.output)
        XCTAssertTrue(result.output.contains("refusing to rmdir protected sandbox root"), result.output)
        XCTAssertTrue(result.output.contains("refusing to mv protected sandbox root"), result.output)
        XCTAssertTrue(result.output.contains("rm_rc=1"), result.output)
        XCTAssertTrue(result.output.contains("rmdir_rc=1"), result.output)
        XCTAssertTrue(result.output.contains("mv_rc=1"), result.output)
        XCTAssertTrue(result.output.contains("mvslash_rc=1"), result.output)
        XCTAssertTrue(result.output.contains("mvdot_rc=1"), result.output)
        XCTAssertTrue(result.output.contains("rmroot_rc=1"), result.output)
        XCTAssertTrue(result.output.contains("rmsys_rc=1"), result.output)
        XCTAssertTrue(result.output.contains("sub_rc=0"), result.output)
        XCTAssertTrue(result.output.contains("innerdot_rc=0"), result.output)
        XCTAssertFalse(result.output.contains("refusing to mv protected sandbox root \"/var/poki/workspace\""), result.output)
        XCTAssertTrue(result.output.contains("done"), result.output)
    }

    func testShellPreludeGuardIsInstalledForEveryCommand() throws {
        let script = LinuxShellExecutor.script(for: "echo ok")
        XCTAssertTrue(script.contains("__poki_protected_root"))
        XCTAssertTrue(script.contains("mv() {"))
        XCTAssertTrue(script.contains("echo ok"))
    }
}
