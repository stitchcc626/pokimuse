//
//  b1eguesttestTests.swift
//  PokiTests
//
//  GA-019: the Muse/Linux sandbox had no end-to-end guest test.
//
//  What runs here (Simulator, no guest kernel needed):
//    - FakeGuestExecutor feeds the exact /bin/sh payload
//      LinuxShellExecutor would hand to ISHShellExecutor to the host shell,
//      through the real LinuxOutputCollector and result formatting.
//    - LinuxSandbox lifecycle gates that never boot: readiness, prepare after
//      a rootfs reset while booted, and cancellation before prepare.
//    - LinuxRootfsManager against a temporary rootfs with an injected kernel
//      boot state, including the startup fakefs repair and the atomicity of
//      its workspace quarantine.
//
//  What cannot run here: ISHShellExecutor is a class-method-only Objective-C
//  entry point with no injection seam, and LinuxSandbox has no test
//  initializer. Substituting the guest executor would require changing
//  production source, so the kernel itself is covered by the smoke below.
//
//  Real-device smoke (the end-to-end half of GA-019):
//    1. Install the build on an iPhone (or Simulator) and open Muse.
//    2. Terminal: `id -u` -> expect `0`, no error line.
//    3. Terminal: `cat /etc/motd` -> expect the Alpine motd.
//    4. Terminal: `echo hi > /var/poki/workspace/smoke.txt; cat /var/poki/workspace/smoke.txt`
//       -> expect `hi`; the same file appears in
//       Files/.../LinuxSessions/<session>/workspace/smoke.txt.
//    5. Terminal: `sleep 30`; send a chat message and press Stop -> the chat
//       command ends, the terminal-owned sleep keeps running.
//
//  Expected Console log (filter `[PokiLinux]`):
//    [PokiLinux] kernel booted (root=.../LinuxRootfs)
//    [PokiLinux] guest provisioning: poki-provisioning: uid=0 apk=... repos=2
//    [PokiLinux] sandbox ready
//  Failure signatures this smoke catches (the 0.3.1 regression):
//    [PokiLinux] ISHShellExecutor failed: Failed to execute command (pid=-2)
//    [PokiLinux] guest health probe failed (exit=-1 failure=execFailed timeout=no): ...
//    [PokiLinux] Muse sandbox is unhealthy; reopen the app to recover the Linux environment.
//    do_execve("/bin/sh") in the system log, and non-zero `liveReaders` from
//    ISHShellExecutor.leakGuardStatus after the command finished.
//

import Foundation
import SQLite3
import XCTest
@testable import Poki

// MARK: - Host-side fake guest executor

/// Stands in for the iSH guest executor without touching production source.
///
/// `ISHShellExecutor` is a class-method-only Objective-C entry point, so a
/// test cannot substitute it. This fake runs the *same* payload
/// `LinuxShellExecutor.run` hands to the guest (`LinuxShellExecutor.script(for:)`)
/// on the host's `/bin/sh` -- available to Simulator tests, as
/// `SandboxCapabilityAccessTests` already relies on -- collects its output with
/// the production `LinuxOutputCollector` and formats the result exactly like
/// the real completion handler. Every part except the iSH kernel is production code.
private struct FakeGuestExecutor {
    var timeout: TimeInterval = 10

    func run(_ command: String) -> LinuxCommandResult {
        let script = LinuxShellExecutor.script(for: command)
        guard let spawned = DevicePrivilege.spawnAndWait(
            argv: ["/bin/sh", "-c", script], timeout: timeout) else {
            return LinuxCommandResult(output: "Error: Failed to create process",
                                      exitCode: -1, timedOut: false, failure: .processCreationFailed)
        }
        var collector = LinuxOutputCollector()
        collector.append(spawned.output)
        var output = collector.joined()
        if spawned.timedOut {
            if !output.isEmpty { output += "\n" }
            output += "(command timed out after \(Int(timeout))s)"
            return LinuxCommandResult(output: output, exitCode: -1, timedOut: true, failure: .timeout)
        }
        let exitCode = spawned.exitCode
        if exitCode != 0 {
            output = LinuxShellExecutor.appendingExitCode(output, code: exitCode)
        }
        if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            output = "(command completed with no output)"
        }
        return LinuxCommandResult(output: output, exitCode: exitCode, timedOut: false, failure: nil)
    }
}

/// Parks a Task at a known point so a test can cancel it while it is suspended
/// instead of racing its first statement.
private final class SuspensionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        opened = true
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume()
    }
}

final class B1EGuestIntegrationTests: XCTestCase {
    private var supportURL: URL!

    override func setUpWithError() throws {
        supportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("b1eguesttest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let supportURL {
            try? FileManager.default.removeItem(at: supportURL)
        }
        supportURL = nil
    }

    // MARK: - Guest executor boundary (fake executor, real payload)

    func testGuestWrapperRunsUnderPOSIXShellWithTheGuestEnvironment() throws {
        let result = try runOnHostShell("printf '%s|%s|%s\\n' \"$HOME\" \"$USER\" \"$PATH\"")
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertFalse(result.timedOut)
        XCTAssertNil(result.failure)
        XCTAssertTrue(result.output.contains(
            "/root|root|/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/bin"),
            result.output)
    }

    func testGuestWrapperPreservesNonZeroExitAndTheExitNote() throws {
        let result = try runOnHostShell("exit 3")
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertTrue(result.output.contains("(exit code: 3)"), result.output)
        XCTAssertFalse(result.isRetryableSpawnFailure,
                       "an ordinary non-zero guest exit is not a spawn failure")
    }

    func testGuestFloodIsBoundedByTheProductionCollector() throws {
        let pad = String(repeating: "x", count: 60)
        let command = "i=0; while [ $i -lt 2000 ]; do printf 'line-%05d %s\\n' $i \"\(pad)\"; i=$((i+1)); done"
        let result = try runOnHostShell(command, timeout: 30)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("line-00000"), "the head survives")
        XCTAssertTrue(result.output.contains("line-01999"), "the tail survives")
        XCTAssertTrue(result.output.contains("truncated"), "the omission marker survives")
        XCTAssertFalse(result.output.contains("line-01000"), "the middle is dropped")
        XCTAssertLessThanOrEqual(result.output.utf8.count, LinuxOutputCollector.defaultBudget + 64)
    }

    /// Runs the production guest wrapper on the host shell. Skips instead of
    /// failing where the platform does not let a test process spawn /bin/sh.
    private func runOnHostShell(_ command: String, timeout: TimeInterval = 10) throws -> LinuxCommandResult {
        let result = FakeGuestExecutor(timeout: timeout).run(command)
        if result.failure == .processCreationFailed {
            throw XCTSkip("the host /bin/sh is not spawnable in this environment")
        }
        return result
    }

    // MARK: - LinuxSandbox lifecycle gates (no guest boot)

    func testSandboxReadinessTracksTheHealthStore() async {
        let store = LinuxSandbox.shared.healthStore
        let saved = store.health
        defer { store.update { $0 = saved } }

        store.update { $0.status = .ready; $0.detail = nil }
        let prepared = await LinuxSandbox.shared.isSandboxPrepared()
        XCTAssertTrue(prepared)

        store.update { $0.status = .needsRelaunch; $0.detail = "rootfs reinstalled" }
        let notPrepared = await LinuxSandbox.shared.isSandboxPrepared()
        XCTAssertFalse(notPrepared)
        XCTAssertTrue(store.health.needsAppRelaunch)
    }

    func testPrepareAfterResetWhileBootedRefusesInsteadOfBootingAgain() async {
        let store = LinuxSandbox.shared.healthStore
        let saved = store.health
        defer { store.update { $0 = saved } }
        store.update {
            $0.status = .needsRelaunch
            $0.detail = "rootfs was reset while the guest kernel was booted"
        }

        do {
            try await LinuxSandbox.shared.prepare()
            XCTFail("prepare must refuse while the guest needs an app relaunch")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("reopen the app"),
                          error.localizedDescription)
        }
        XCTAssertEqual(store.health.status, .needsRelaunch,
                       "a refused prepare must not overwrite the health state")
    }

    func testCancelledRunIsRejectedBeforeTheSandboxPrepares() async {
        let gate = SuspensionGate()
        let task = Task { () -> LinuxCommandResult in
            await gate.wait()
            return await LinuxSandbox.shared.run(session: "b1e-cancelled", command: "id -u")
        }
        task.cancel()
        gate.open()

        let result = await task.value
        XCTAssertEqual(result.exitCode, -1)
        XCTAssertEqual(result.failure, .cancelled)
        XCTAssertTrue(result.output.contains("Command cancelled"), result.output)
    }

    // MARK: - Temporary rootfs lifecycle

    func testInstalledRootfsEarlyReturnRepairsGuestMetadata() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL)
        try makeInstalledRootfs(manager)
        let sentinel = hostPath(manager, "keep-me.txt")
        try "sentinel".write(to: sentinel, atomically: true, encoding: .utf8)

        try manager.installIfNeeded()

        XCTAssertTrue(manager.isInstalled)
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "sentinel",
                       "an installed rootfs must not be reinstalled")
        do {
            let db = try openMetaDB(manager.rootfsPath.appendingPathComponent("meta.db"))
            defer { sqlite3_close(db) }
            let guestPaths = ["/var", "/var/poki", "/var/poki/workspace",
                              "/var/poki/attachments", "/var/poki/offloads", "/var/poki/browser"]
            for guestPath in guestPaths {
                let storedInode = try inode(forPath: guestPath, in: db)
                XCTAssertNotNil(storedInode, guestPath)
                var isDirectory: ObjCBool = false
                let host = hostPath(manager, String(guestPath.dropFirst()))
                XCTAssertTrue(
                    FileManager.default.fileExists(atPath: host.path, isDirectory: &isDirectory),
                    guestPath)
                XCTAssertTrue(isDirectory.boolValue, guestPath)
            }
        }

        let second = LinuxFakefsMetadata.repairWorkspace(rootfsPath: manager.rootfsPath)
        XCTAssertEqual(second?.totalRepairs, 0, "the startup repair is idempotent")
    }

    func testStartupRepairQuarantinesBrokenWorkspaceBeforeRenamingRows() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL)
        try makeInstalledRootfs(manager)
        let workspaceHost = hostPath(manager, "var/poki/workspace")
        try FileManager.default.createDirectory(at: workspaceHost, withIntermediateDirectories: true)
        try "guest-file".write(to: workspaceHost.appendingPathComponent("keep.txt"),
                               atomically: true, encoding: .utf8)
        let metaURL = manager.rootfsPath.appendingPathComponent("meta.db")
        let fixture = try openMetaDB(metaURL)
        try insertPath(fixture, "/var/poki/workspace", inode: 10) // dangling: no stats row
        sqlite3_close(fixture)

        var operations: [String] = []
        let summary = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: manager.rootfsPath,
            now: Date(timeIntervalSince1970: 1_700_000_000),
            onOperation: { operations.append($0) }))

        XCTAssertTrue(summary.workspaceQuarantined)
        XCTAssertFalse(summary.workspaceQuarantineRemoved,
                       "a quarantine that holds guest content keeps its rows and host tree")
        let moveIndex = try XCTUnwrap(operations.firstIndex { $0.hasPrefix("moveHostData(") })
        let renameIndex = try XCTUnwrap(operations.firstIndex { $0.hasPrefix("renamePath(") })
        XCTAssertLessThan(moveIndex, renameIndex,
                          "the host tree moves before its metadata rows are renamed")

        let quarantine = "/var/poki/workspace.broken-1700000000000"
        let keptFile = hostPath(manager, "var/poki/workspace.broken-1700000000000/keep.txt")
        XCTAssertEqual(try String(contentsOf: keptFile, encoding: .utf8), "guest-file")

        let check = try openMetaDB(metaURL)
        defer { sqlite3_close(check) }
        let quarantinedInode = try inode(forPath: quarantine, in: check)
        XCTAssertEqual(quarantinedInode, 10, "the quarantined subtree keeps its inode")
        let liveInode = try inode(forPath: "/var/poki/workspace", in: check)
        XCTAssertNotNil(liveInode)
        XCTAssertNotEqual(liveInode, 10, "the live workspace is re-created, not the quarantined one")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: workspaceHost.appendingPathComponent("keep.txt").path))
    }

    func testStartupRepairLeavesWorkspaceIntactWhenQuarantineMoveFails() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL)
        try makeInstalledRootfs(manager)
        let workspaceHost = hostPath(manager, "var/poki/workspace")
        try FileManager.default.createDirectory(at: workspaceHost, withIntermediateDirectories: true)
        try "guest-file".write(to: workspaceHost.appendingPathComponent("keep.txt"),
                               atomically: true, encoding: .utf8)
        let metaURL = manager.rootfsPath.appendingPathComponent("meta.db")
        let fixture = try openMetaDB(metaURL)
        try insertPath(fixture, "/var/poki/workspace", inode: 10)
        sqlite3_close(fixture)

        var operations: [String] = []
        let summary = LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: manager.rootfsPath,
            now: Date(timeIntervalSince1970: 1_700_000_000),
            onOperation: { operations.append($0) },
            moveHostData: { _, _ in throw NSError(domain: "b1eguesttest", code: 1) })

        XCTAssertNil(summary, "a failed host move aborts the repair instead of renaming metadata")
        XCTAssertTrue(operations.contains { $0.hasPrefix("moveHostDataFailed(") },
                      operations.joined(separator: ","))
        let check = try openMetaDB(metaURL)
        defer { sqlite3_close(check) }
        let keptInode = try inode(forPath: "/var/poki/workspace", in: check)
        XCTAssertEqual(keptInode, 10)
        let quarantineInode = try inode(forPath: "/var/poki/workspace.broken-1700000000000", in: check)
        XCTAssertNil(quarantineInode)
        XCTAssertEqual(
            try String(contentsOf: workspaceHost.appendingPathComponent("keep.txt"), encoding: .utf8),
            "guest-file")
    }

    func testReinstallWhileKernelBootedRefusesAndMarksRelaunch() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL, isKernelBooted: { true })
        try makeInstalledRootfs(manager)

        XCTAssertThrowsError(try manager.reinstall(keepUserData: true)) { error in
            guard let rootfsError = error as? LinuxRootfsError,
                  case .kernelBusy = rootfsError else {
                return XCTFail("expected kernelBusy, got \(error)")
            }
        }
        XCTAssertTrue(manager.didResetWhileBooted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.rootfsPath.path),
                      "a running kernel's tree is never replaced")
    }

    // MARK: - Fixtures

    private func makeInstalledRootfs(_ manager: LinuxRootfsManager) throws {
        try FileManager.default.createDirectory(at: manager.dataPath, withIntermediateDirectories: true)
        try createMetaSchema(at: manager.rootfsPath.appendingPathComponent("meta.db"))
        try LinuxRootfsManager.currentArch.write(
            to: manager.rootfsPath.appendingPathComponent(".arch"), atomically: true, encoding: .utf8)
        try LinuxRootfsManager.rootfsVersion.write(
            to: manager.rootfsPath.appendingPathComponent(".rootfs-version"),
            atomically: true, encoding: .utf8)
    }

    private func createMetaSchema(at url: URL) throws {
        let db = try openMetaDB(url)
        defer { sqlite3_close(db) }
        let sql = """
            CREATE TABLE meta (id integer unique default 0, db_inode integer);
            CREATE TABLE stats (inode integer primary key, stat blob);
            CREATE TABLE paths (path blob primary key, inode integer references stats(inode));
            CREATE INDEX inode_to_path on paths (inode, path);
            INSERT INTO meta (id, db_inode) VALUES (0, 0);
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    private func openMetaDB(_ url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        XCTAssertEqual(rc, SQLITE_OK)
        return try XCTUnwrap(db)
    }

    private func insertPath(_ db: OpaquePointer, _ path: String, inode: Int64) throws {
        var stmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO paths (path, inode) VALUES (?1, ?2)", -1, &stmt, nil),
            SQLITE_OK)
        let statement = try XCTUnwrap(stmt)
        defer { sqlite3_finalize(statement) }
        bindBlob(statement, index: 1, blob: pathBlob(path))
        sqlite3_bind_int64(statement, 2, inode)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
    }

    private func inode(forPath path: String, in db: OpaquePointer) throws -> Int64? {
        var stmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "SELECT inode FROM paths WHERE path = ?1", -1, &stmt, nil),
            SQLITE_OK)
        let statement = try XCTUnwrap(stmt)
        defer { sqlite3_finalize(statement) }
        bindBlob(statement, index: 1, blob: pathBlob(path))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(statement, 0)
    }

    private func pathBlob(_ path: String) -> Data {
        path == "/" ? Data() : Data(path.utf8)
    }

    private func bindBlob(_ stmt: OpaquePointer, index: Int32, blob: Data) {
        if blob.isEmpty {
            sqlite3_bind_zeroblob(stmt, index, 0)
        } else {
            blob.withUnsafeBytes { raw in
                _ = sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(raw.count),
                                     unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
        }
    }

    private func hostPath(_ manager: LinuxRootfsManager, _ relative: String) -> URL {
        relative.split(separator: "/").reduce(manager.dataPath) { url, component in
            url.appendingPathComponent(String(component))
        }
    }
}
