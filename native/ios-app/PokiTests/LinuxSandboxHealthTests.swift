//
//  LinuxSandboxHealthTests.swift
//  PokiTests
//
//  Regression tests for Muse sandbox health state, failure classification,
//  recovery decisions, retry budget and the read-only rootfs validator.
//

import XCTest
import SQLite3
@testable import Poki

private enum LinuxSandboxHealthFixtureError: Error {
    case prepareFailed(String)
}

final class LinuxSandboxHealthTests: XCTestCase {
    private var rootfsURL: URL!

    private var metaURL: URL { rootfsURL.appendingPathComponent("meta.db") }
    private var dataURL: URL { rootfsURL.appendingPathComponent("data", isDirectory: true) }
    private var busyboxURL: URL { dataURL.appendingPathComponent("bin/busybox") }

    private let dirMode: UInt32 = 0o040755
    private let symlinkMode: UInt32 = 0o120777
    private let executableMode: UInt32 = 0o100755
    private let regularMode: UInt32 = 0o100644

    private let inodeBin: Int64 = 2
    private let inodeSh: Int64 = 3
    private let inodeBusybox: Int64 = 4

    override func setUpWithError() throws {
        rootfsURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinuxSandboxHealthTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dataURL.appendingPathComponent("bin", isDirectory: true),
            withIntermediateDirectories: true)
        try Data(repeating: 0x7F, count: 4096).write(to: busyboxURL)
        try Data("busybox".utf8).write(to: dataURL.appendingPathComponent("bin/sh"))
        try createSchema()
        let db = try openDB()
        defer { sqlite3_close(db) }
        try insertStat(db, inode: 1, mode: dirMode)
        try insertPath(db, "/", inode: 1)
        try insertStat(db, inode: inodeBin, mode: dirMode)
        try insertPath(db, "/bin", inode: inodeBin)
        try insertStat(db, inode: inodeSh, mode: symlinkMode)
        try insertPath(db, "/bin/sh", inode: inodeSh)
        try insertStat(db, inode: inodeBusybox, mode: executableMode)
        try insertPath(db, "/bin/busybox", inode: inodeBusybox)
    }

    override func tearDownWithError() throws {
        if let rootfsURL {
            try? FileManager.default.removeItem(at: rootfsURL)
        }
        rootfsURL = nil
    }

    // MARK: - Failure classification and retry budget

    func testRetryClassificationOnlySpawnFailuresAndAtMostOneRetry() {
        let execFailed = LinuxCommandResult(
            output: "Error: Failed to execute command",
            exitCode: -1, timedOut: false, failure: .execFailed)
        XCTAssertTrue(execFailed.isRetryableSpawnFailure)
        XCTAssertTrue(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: execFailed, retriesUsed: 0, healthStatus: .ready))
        XCTAssertFalse(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: execFailed, retriesUsed: 1, healthStatus: .ready),
            "a single command is retried at most once")
        XCTAssertFalse(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: execFailed, retriesUsed: 0, healthStatus: .ready, taskCancelled: true))
        XCTAssertFalse(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: execFailed, retriesUsed: 0, healthStatus: .needsRelaunch),
            "needsRelaunch must not trigger further pointless recovery or retries")
        XCTAssertFalse(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: execFailed, retriesUsed: 0, healthStatus: .unhealthy))

        let creationFailed = LinuxCommandResult(
            output: "Error: Failed to create process",
            exitCode: -1, timedOut: false, failure: .processCreationFailed)
        XCTAssertTrue(creationFailed.isRetryableSpawnFailure)
        XCTAssertTrue(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: creationFailed, retriesUsed: 0, healthStatus: .ready))

        let timedOut = LinuxCommandResult(
            output: "(command timed out after 30s)",
            exitCode: -1, timedOut: true, failure: .timeout)
        XCTAssertFalse(timedOut.isRetryableSpawnFailure)
        XCTAssertFalse(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: timedOut, retriesUsed: 0, healthStatus: .ready))

        let cancelled = LinuxCommandResult(
            output: "Error: Command cancelled",
            exitCode: -1, timedOut: false, failure: .cancelled)
        XCTAssertFalse(cancelled.isRetryableSpawnFailure)
        XCTAssertFalse(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: cancelled, retriesUsed: 0, healthStatus: .ready))

        let ordinaryFailure = LinuxCommandResult(
            output: "boom\n(exit code: 1)", exitCode: 1, timedOut: false, failure: nil)
        XCTAssertFalse(ordinaryFailure.isRetryableSpawnFailure)
        XCTAssertFalse(LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: ordinaryFailure, retriesUsed: 0, healthStatus: .ready))
    }

    // MARK: - Recovery decisions

    func testRecoveryActionSelection() {
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.recoveryAction(kernelBooted: false, rootfs: .healthy),
            .bootFresh)
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.recoveryAction(kernelBooted: false, rootfs: .corrupt("missing /bin/sh")),
            .bootFresh)
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.recoveryAction(kernelBooted: true, rootfs: .corrupt("missing /bin/sh")),
            .reinstallRootfs)
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.recoveryAction(kernelBooted: true, rootfs: .healthy),
            .reprovisionGuest)
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.recoveryAction(kernelBooted: true, rootfs: .unavailable("meta.db busy")),
            .reprovisionGuest,
            "an unreadable database must never justify replacing the rootfs")

        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.probeDecision(probeSucceeded: true),
            .markReady)
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.probeDecision(probeSucceeded: false),
            .reprovisionGuest)
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.probeDecision(probeSucceeded: true, allowProbeRecovery: false),
            .markNeedsRelaunch)
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.reprovisionProbeDecision(probeSucceeded: true),
            .markReady)
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.reprovisionProbeDecision(probeSucceeded: false),
            .markNeedsRelaunch)
    }

    func testPrepareRefusesNeedsRelaunchUntilAppRestart() {
        XCTAssertEqual(LinuxSandboxRecoveryPolicy.prepareDisposition(for: .ready), .alreadyReady)
        XCTAssertEqual(LinuxSandboxRecoveryPolicy.prepareDisposition(for: .needsRelaunch), .refuseNeedsRelaunch)
        XCTAssertEqual(LinuxSandboxRecoveryPolicy.prepareDisposition(for: .notPrepared), .proceed)
        XCTAssertEqual(LinuxSandboxRecoveryPolicy.prepareDisposition(for: .preparing), .proceed)
        XCTAssertEqual(LinuxSandboxRecoveryPolicy.prepareDisposition(for: .unhealthy), .proceed)
    }

    func testUnhealthyMessageKeepsOriginalFailure() {
        XCTAssertEqual(
            LinuxSandboxRecoveryPolicy.unhealthyMessage(
                original: "Error: Failed to execute command", repaired: true),
            "Error: Muse sandbox is unhealthy; the environment was repaired and will recover after reopening the app. (Failed to execute command)")
        let unrepaired = LinuxSandboxRecoveryPolicy.unhealthyMessage(
            original: "Error: Failed to create process", repaired: false)
        XCTAssertTrue(unrepaired.hasPrefix("Error: Muse sandbox is unhealthy;"))
        XCTAssertTrue(unrepaired.contains("could not be recovered"))
        XCTAssertTrue(unrepaired.contains("(Failed to create process)"))
    }

    // MARK: - Health state

    func testHealthStoreTracksStateAndPublishesChanges() {
        let store = LinuxSandboxHealthStore()
        XCTAssertEqual(store.health.status, .notPrepared)
        XCTAssertFalse(store.health.isReady)

        let notification = expectation(
            forNotification: LinuxSandboxHealthStore.didChangeNotification,
            object: nil) { note in
                (note.userInfo?["status"] as? String) == "needsRelaunch"
                    && (note.userInfo?["needsRelaunch"] as? Bool) == true
                    && (note.userInfo?["detail"] as? String) == "rootfs reinstalled"
            }

        store.update {
            $0.status = .needsRelaunch
            $0.detail = "rootfs reinstalled"
            $0.isRecovering = false
            $0.recoveryCount = 1
        }
        wait(for: [notification], timeout: 1)

        XCTAssertEqual(store.health.status, .needsRelaunch)
        XCTAssertTrue(store.health.needsAppRelaunch)
        XCTAssertFalse(store.health.isReady)
        XCTAssertEqual(store.health.recoveryCount, 1)

        store.update {
            $0.status = .ready
            $0.detail = nil
        }
        XCTAssertTrue(store.health.isReady)
        XCTAssertNil(store.health.detail)
    }

    // MARK: - Rootfs validation

    func testValidatorAcceptsBundledRootfsShape() {
        XCTAssertEqual(LinuxRootfsValidator.validate(rootfsPath: rootfsURL), .healthy)
    }

    func testValidatorReadOnlyDoesNotMutateMetadata() throws {
        let before = try Data(contentsOf: metaURL)
        XCTAssertEqual(LinuxRootfsValidator.validate(rootfsPath: rootfsURL), .healthy)
        let after = try Data(contentsOf: metaURL)
        XCTAssertEqual(before, after)
    }

    func testValidatorDetectsMissingShRecord() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try deletePath(db, "/bin/sh")

        let validation = LinuxRootfsValidator.validate(rootfsPath: rootfsURL)
        XCTAssertTrue(validation.isCorrupt)
        XCTAssertFalse(validation.isHealthy)
        XCTAssertTrue(validation.reason.contains("/bin/sh"))
    }

    func testValidatorDetectsWrongStatTypes() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }

        try updateStat(db, inode: inodeSh, mode: dirMode)
        var validation = LinuxRootfsValidator.validate(rootfsPath: rootfsURL)
        XCTAssertTrue(validation.isCorrupt)
        XCTAssertTrue(validation.reason.contains("/bin/sh"))

        try updateStat(db, inode: inodeSh, mode: symlinkMode)
        try updateStat(db, inode: inodeBusybox, mode: regularMode)
        validation = LinuxRootfsValidator.validate(rootfsPath: rootfsURL)
        XCTAssertTrue(validation.isCorrupt)
        XCTAssertTrue(validation.reason.contains("/bin/busybox"))

        try updateStat(db, inode: inodeBusybox, mode: executableMode)
        XCTAssertEqual(LinuxRootfsValidator.validate(rootfsPath: rootfsURL), .healthy)
    }

    func testValidatorDetectsMissingOrEmptyHostSh() throws {
        let shURL = dataURL.appendingPathComponent("bin/sh")
        try FileManager.default.removeItem(at: shURL)
        XCTAssertTrue(LinuxRootfsValidator.validate(rootfsPath: rootfsURL).reason.contains("data/bin/sh"))
        try Data().write(to: shURL)
        XCTAssertTrue(LinuxRootfsValidator.validate(rootfsPath: rootfsURL).reason.contains("data/bin/sh"))
        try Data("busybox".utf8).write(to: shURL)
        XCTAssertEqual(LinuxRootfsValidator.validate(rootfsPath: rootfsURL), .healthy)
    }

    func testValidatorDetectsMissingOrEmptyHostBusybox() throws {
        try FileManager.default.removeItem(at: busyboxURL)
        var validation = LinuxRootfsValidator.validate(rootfsPath: rootfsURL)
        XCTAssertTrue(validation.isCorrupt)
        XCTAssertTrue(validation.reason.contains("busybox"))

        try Data().write(to: busyboxURL)
        validation = LinuxRootfsValidator.validate(rootfsPath: rootfsURL)
        XCTAssertTrue(validation.isCorrupt)
        XCTAssertTrue(validation.reason.contains("busybox"))

        try Data(repeating: 0x7F, count: 64).write(to: busyboxURL)
        XCTAssertEqual(LinuxRootfsValidator.validate(rootfsPath: rootfsURL), .healthy)
    }

    func testValidatorDetectsCorruptMetaDatabase() throws {
        try Data("not a sqlite database".utf8).write(to: metaURL)
        let validation = LinuxRootfsValidator.validate(rootfsPath: rootfsURL)
        XCTAssertTrue(validation.isCorrupt)
        XCTAssertTrue(validation.reason.contains("meta.db"))
    }

    func testValidatorDetectsMissingRootfsData() throws {
        try FileManager.default.removeItem(at: dataURL)
        let validation = LinuxRootfsValidator.validate(rootfsPath: rootfsURL)
        XCTAssertTrue(validation.isCorrupt)
        XCTAssertTrue(validation.reason.contains("data"))
    }

    // MARK: - SQLite fixture helpers

    private func openDB() throws -> OpaquePointer {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(metaURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        XCTAssertEqual(rc, SQLITE_OK)
        return try XCTUnwrap(db)
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        let rc = sqlite3_exec(db, sql, nil, nil, nil)
        if rc != SQLITE_OK {
            throw LinuxSandboxHealthFixtureError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LinuxSandboxHealthFixtureError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    private func createSchema() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try exec(db, """
            CREATE TABLE meta (id integer unique default 0, db_inode integer);
            CREATE TABLE stats (inode integer primary key, stat blob);
            CREATE TABLE paths (path blob primary key, inode integer references stats(inode));
            CREATE INDEX inode_to_path on paths (inode, path);
            INSERT INTO meta (id, db_inode) VALUES (0, 0);
            """)
    }

    private func statBlob(mode: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        var le = mode.littleEndian
        withUnsafeBytes(of: &le) { raw in
            for index in 0..<4 { bytes[index] = raw[index] }
        }
        return Data(bytes)
    }

    private func pathBlob(_ path: String) -> Data {
        path == "/" ? Data() : Data(path.utf8)
    }

    private func bindBlob(_ stmt: OpaquePointer, _ index: Int32, _ blob: Data) {
        if blob.isEmpty {
            sqlite3_bind_zeroblob(stmt, index, 0)
        } else {
            blob.withUnsafeBytes { raw in
                _ = sqlite3_bind_blob(
                    stmt, index, raw.baseAddress, Int32(raw.count),
                    unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
        }
    }

    private func insertStat(_ db: OpaquePointer, inode: Int64, mode: UInt32) throws {
        let stmt = try prepare(db, "INSERT INTO stats (inode, stat) VALUES (?1, ?2)")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, inode)
        bindBlob(stmt, 2, statBlob(mode: mode))
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    private func updateStat(_ db: OpaquePointer, inode: Int64, mode: UInt32) throws {
        let stmt = try prepare(db, "UPDATE stats SET stat = ?1 WHERE inode = ?2")
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, statBlob(mode: mode))
        sqlite3_bind_int64(stmt, 2, inode)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    private func insertPath(_ db: OpaquePointer, _ path: String, inode: Int64) throws {
        let stmt = try prepare(db, "INSERT INTO paths (path, inode) VALUES (?1, ?2)")
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, pathBlob(path))
        sqlite3_bind_int64(stmt, 2, inode)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    private func deletePath(_ db: OpaquePointer, _ path: String) throws {
        let stmt = try prepare(db, "DELETE FROM paths WHERE path = ?1")
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, pathBlob(path))
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }
}
