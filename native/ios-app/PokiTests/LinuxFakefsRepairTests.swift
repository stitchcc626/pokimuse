//
//  LinuxFakefsRepairTests.swift
//  PokiTests
//
//  Regression tests for LinuxFakefsMetadata against a temporary fakefs rootfs
//  with the same SQLite schema as the bundled alpine-rootfs meta.db.
//

import XCTest
import SQLite3
@testable import Poki

private enum FixtureError: Error {
    case prepareFailed(String)
}

final class LinuxFakefsRepairTests: XCTestCase {
    private var rootfsURL: URL!

    private var metaURL: URL { rootfsURL.appendingPathComponent("meta.db") }
    private var dataURL: URL { rootfsURL.appendingPathComponent("data", isDirectory: true) }

    private let dirMode: UInt32 = 0o040755
    private let fileMode: UInt32 = 0o100644

    override func setUpWithError() throws {
        rootfsURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinuxFakefsRepairTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)
        try createSchema()
    }

    override func tearDownWithError() throws {
        if let rootfsURL {
            try? FileManager.default.removeItem(at: rootfsURL)
        }
        rootfsURL = nil
    }

    // MARK: - Repair

    func testRepairWorkspaceRebuildsMissingParentsAndWorkspaceAndCleansOrphans() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        try insertStat(db, inode: 2, mode: dirMode)
        try insertPath(db, "/var", inode: 2)

        // Orphan stats: no paths row references inode 30.
        try insertStat(db, inode: 30, mode: dirMode)
        // Dangling paths: points to an inode that has no stats row.
        try insertPath(db, "/var/poki/zombie", inode: 999)
        // Existing workspace content whose /var/poki and workspace rows are missing.
        try insertStat(db, inode: 40, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/notes.txt", inode: 40)
        let oldFile = dataURL.appendingPathComponent("var/poki/workspace/notes.txt")
        try FileManager.default.createDirectory(
            at: oldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: oldFile)

        let summary = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL, workspacePath: "/var/poki/workspace"))

        XCTAssertEqual(summary.orphanStatsRemoved, 1)
        XCTAssertEqual(summary.orphanPathsRemoved, 1)
        // /var/poki, workspace, attachments, offloads and browser are created.
        XCTAssertEqual(summary.statsCreated, 5)
        XCTAssertEqual(summary.pathsRegistered, 5)
        XCTAssertGreaterThan(summary.totalRepairs, 0)

        // Parent chain is visible and typed as directories.
        for path in ["/", "/var", "/var/poki", "/var/poki/workspace"] {
            let inode = try XCTUnwrap(inodeForPath(db, path), "\(path) missing")
            let stat = try XCTUnwrap(statForInode(db, inode), "\(path) stat missing")
            XCTAssertEqual(stat.count, 16)
            XCTAssertEqual(mode(from: stat) & 0o170000, 0o040000)
            XCTAssertEqual(mode(from: stat), dirMode, "\(path) mode")
        }
        let workspaceInode = try XCTUnwrap(inodeForPath(db, "/var/poki/workspace"))
        XCTAssertNotNil(try statForInode(db, inode: workspaceInode))

        // Old content path keeps its inode and the host file keeps its bytes.
        XCTAssertEqual(try inodeForPath(db, "/var/poki/workspace/notes.txt"), 40)
        XCTAssertNotNil(try statForInode(db, inode: 40))
        XCTAssertEqual(try String(contentsOf: oldFile, encoding: .utf8), "keep me")
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dataURL.appendingPathComponent("var/poki/workspace").path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        // Orphan stats and dangling paths are gone.
        XCTAssertNil(try statForInode(db, inode: 30))
        XCTAssertNil(try inodeForPath(db, "/var/poki/zombie"))

        // Repeated repair is a no-op and keeps the same inode.
        let pathsBefore = try allPaths(db)
        let statsBefore = try allStatInodes(db)
        let second = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL, workspacePath: "/var/poki/workspace"))
        XCTAssertEqual(second.totalRepairs, 0)
        XCTAssertEqual(second, LinuxFakefsRepairSummary())
        XCTAssertEqual(try inodeForPath(db, "/var/poki/workspace"), workspaceInode)
        XCTAssertEqual(try allPaths(db), pathsBefore)
        XCTAssertEqual(try allStatInodes(db), statsBefore)
    }

    func testRepairQuarantinesWrongTypeWorkspaceViaRenamePathAndCleansEmptyQuarantine() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        try insertStat(db, inode: 2, mode: dirMode)
        try insertPath(db, "/var", inode: 2)
        try insertStat(db, inode: 3, mode: dirMode)
        try insertPath(db, "/var/poki", inode: 3)
        // Workspace was registered with a regular-file stat.
        try insertStat(db, inode: 4, mode: fileMode)
        try insertPath(db, "/var/poki/workspace", inode: 4)
        // An existing bucket placeholder that is already a directory.
        try insertStat(db, inode: 5, mode: dirMode)
        try insertPath(db, "/var/poki/attachments", inode: 5)
        // Orphan stat and dangling path.
        try insertStat(db, inode: 70, mode: dirMode)
        try insertPath(db, "/var/poki/ghost", inode: 88)

        // An empty host workspace tree still has to be moved into quarantine
        // before the DB rename, then removed with the empty quarantine.
        let emptyWorkspaceDir = dataURL.appendingPathComponent("var/poki/workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyWorkspaceDir, withIntermediateDirectories: true)

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let quarantine = "/var/poki/workspace.broken-1700000000000"
        let quarantineData = dataURL.appendingPathComponent(
            "var/poki/workspace.broken-1700000000000", isDirectory: true)
        var operations: [String] = []
        let summary = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL,
            workspacePath: "/var/poki/workspace",
            now: fixedNow,
            onOperation: { operations.append($0) }))

        XCTAssertEqual(summary.orphanStatsRemoved, 1)
        XCTAssertEqual(summary.orphanPathsRemoved, 1)
        XCTAssertEqual(summary.statsRepaired, 0)
        // Fresh workspace plus missing offloads/browser buckets (attachments already existed).
        XCTAssertEqual(summary.statsCreated, 3)
        XCTAssertEqual(summary.pathsRegistered, 3)
        XCTAssertTrue(summary.workspaceQuarantined)
        XCTAssertTrue(summary.workspaceQuarantineRemoved)

        // Production repair moved the host tree first, then went through the
        // public renamePath / ensureDirectory / removePath APIs.
        let moveTrace = "moveHostData(/var/poki/workspace -> \(quarantine))"
        let renameTrace = "renamePath(/var/poki/workspace -> \(quarantine))"
        XCTAssertTrue(operations.contains(moveTrace), "\(operations)")
        XCTAssertTrue(operations.contains(renameTrace), "\(operations)")
        XCTAssertTrue(operations.contains("ensureDirectory(/var)"), "\(operations)")
        XCTAssertTrue(operations.contains("ensureDirectory(/var/poki)"), "\(operations)")
        XCTAssertTrue(operations.contains("ensureDirectory(/var/poki/workspace)"), "\(operations)")
        XCTAssertTrue(operations.contains("ensureDirectory(/var/poki/attachments)"), "\(operations)")
        XCTAssertTrue(operations.contains("ensureDirectory(/var/poki/offloads)"), "\(operations)")
        XCTAssertTrue(operations.contains("ensureDirectory(/var/poki/browser)"), "\(operations)")
        XCTAssertTrue(operations.contains("removePath(\(quarantine))"), "\(operations)")
        let moveIndex = try XCTUnwrap(operations.firstIndex(of: moveTrace))
        let renameIndex = try XCTUnwrap(operations.firstIndex(of: renameTrace))
        let ensureIndex = try XCTUnwrap(operations.firstIndex(of: "ensureDirectory(/var/poki/workspace)"))
        let removeIndex = try XCTUnwrap(operations.firstIndex(of: "removePath(\(quarantine))"))
        XCTAssertLessThan(moveIndex, renameIndex)
        XCTAssertLessThan(renameIndex, ensureIndex)
        XCTAssertLessThan(ensureIndex, removeIndex)

        // The old record moved to quarantine, then empty quarantine metadata was
        // removed with removePath; the new workspace is a fresh directory record.
        XCTAssertNil(try inodeForPath(db, quarantine))
        XCTAssertNil(try statForInode(db, inode: 4))
        let workspaceInode = try XCTUnwrap(inodeForPath(db, "/var/poki/workspace"))
        XCTAssertNotEqual(workspaceInode, 4)
        let workspaceStat = try XCTUnwrap(statForInode(db, inode: workspaceInode))
        XCTAssertEqual(mode(from: workspaceStat), dirMode)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/attachments"), 5)
        var isDir: ObjCBool = false
        let workspaceData = dataURL.appendingPathComponent("var/poki/workspace", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspaceData.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        // The moved empty quarantine directory was removed with its metadata.
        XCTAssertFalse(FileManager.default.fileExists(atPath: quarantineData.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: workspaceData.path), [])
        XCTAssertNil(try statForInode(db, inode: 70))
        XCTAssertNil(try inodeForPath(db, "/var/poki/ghost"))

        var secondOperations: [String] = []
        let second = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL,
            workspacePath: "/var/poki/workspace",
            now: fixedNow,
            onOperation: { secondOperations.append($0) }))
        XCTAssertEqual(second.totalRepairs, 0)
        XCTAssertEqual(second, LinuxFakefsRepairSummary())
        XCTAssertTrue(secondOperations.contains("ensureDirectory(/var/poki/workspace)"))
        XCTAssertFalse(secondOperations.contains { $0.hasPrefix("renamePath(") || $0.hasPrefix("removePath(") })
        XCTAssertEqual(try inodeForPath(db, "/var/poki/workspace"), workspaceInode)
    }

    func testRepairQuarantineMovesHostDataAndKeepsChildRowsAndInodes() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        try insertStat(db, inode: 2, mode: dirMode)
        try insertPath(db, "/var", inode: 2)
        try insertStat(db, inode: 3, mode: dirMode)
        try insertPath(db, "/var/poki", inode: 3)
        // Broken workspace record with existing child paths.
        try insertStat(db, inode: 4, mode: fileMode)
        try insertPath(db, "/var/poki/workspace", inode: 4)
        try insertStat(db, inode: 5, mode: dirMode)
        try insertPath(db, "/var/poki/workspace/docs", inode: 5)
        try insertStat(db, inode: 6, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/docs/note.txt", inode: 6)
        let originalWorkspaceStat = try XCTUnwrap(statForInode(db, inode: 4))
        let originalChildStat = try XCTUnwrap(statForInode(db, inode: 6))

        // Real old host files under data/var/poki/workspace.
        let oldNote = dataURL.appendingPathComponent("var/poki/workspace/docs/note.txt")
        let oldTop = dataURL.appendingPathComponent("var/poki/workspace/top.txt")
        try FileManager.default.createDirectory(
            at: oldNote.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("important old content".utf8).write(to: oldNote)
        try Data("top content".utf8).write(to: oldTop)

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let quarantine = "/var/poki/workspace.broken-1700000000000"
        let movedNote = dataURL.appendingPathComponent(
            "var/poki/workspace.broken-1700000000000/docs/note.txt")
        let movedTop = dataURL.appendingPathComponent(
            "var/poki/workspace.broken-1700000000000/top.txt")
        var operations: [String] = []
        let summary = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL,
            workspacePath: "/var/poki/workspace",
            now: fixedNow,
            onOperation: { operations.append($0) }))

        XCTAssertTrue(summary.workspaceQuarantined)
        XCTAssertFalse(summary.workspaceQuarantineRemoved)

        // Move host data before DB rename, then ensure the new workspace; never
        // run removePath on a non-empty quarantine.
        let moveTrace = "moveHostData(/var/poki/workspace -> \(quarantine))"
        let renameTrace = "renamePath(/var/poki/workspace -> \(quarantine))"
        XCTAssertTrue(operations.contains(moveTrace), "\(operations)")
        XCTAssertTrue(operations.contains(renameTrace), "\(operations)")
        XCTAssertTrue(operations.contains("ensureDirectory(/var/poki/workspace)"), "\(operations)")
        XCTAssertFalse(operations.contains("removePath(\(quarantine))"), "\(operations)")
        let moveIndex = try XCTUnwrap(operations.firstIndex(of: moveTrace))
        let renameIndex = try XCTUnwrap(operations.firstIndex(of: renameTrace))
        let ensureIndex = try XCTUnwrap(operations.firstIndex(of: "ensureDirectory(/var/poki/workspace)"))
        XCTAssertLessThan(moveIndex, renameIndex)
        XCTAssertLessThan(renameIndex, ensureIndex)

        // Files moved with the host tree and kept their exact content.
        XCTAssertEqual(try String(contentsOf: movedNote, encoding: .utf8), "important old content")
        XCTAssertEqual(try String(contentsOf: movedTop, encoding: .utf8), "top content")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldNote.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldTop.path))

        // Quarantine retains the original inode/stat and every child row.
        XCTAssertEqual(try inodeForPath(db, quarantine), 4)
        XCTAssertEqual(try statForInode(db, inode: 4), originalWorkspaceStat)
        XCTAssertEqual(try inodeForPath(db, quarantine + "/docs"), 5)
        XCTAssertEqual(try inodeForPath(db, quarantine + "/docs/note.txt"), 6)
        XCTAssertEqual(try statForInode(db, inode: 6), originalChildStat)

        // The new workspace is a fresh directory with its own inode and an empty
        // host directory; old children are not under the new workspace path.
        let workspaceInode = try XCTUnwrap(inodeForPath(db, "/var/poki/workspace"))
        XCTAssertNotEqual(workspaceInode, 4)
        XCTAssertEqual(mode(from: try XCTUnwrap(statForInode(db, inode: workspaceInode))), dirMode)
        XCTAssertNil(try inodeForPath(db, "/var/poki/workspace/docs"))
        let newWorkspaceData = dataURL.appendingPathComponent("var/poki/workspace", isDirectory: true)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: newWorkspaceData.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: newWorkspaceData.path), [])

        // Repeated repair is idempotent and leaves quarantine + new workspace alone.
        var secondOperations: [String] = []
        let second = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL,
            workspacePath: "/var/poki/workspace",
            now: fixedNow,
            onOperation: { secondOperations.append($0) }))
        XCTAssertEqual(second.totalRepairs, 0)
        XCTAssertEqual(second, LinuxFakefsRepairSummary())
        XCTAssertTrue(secondOperations.contains("ensureDirectory(/var/poki/workspace)"))
        XCTAssertFalse(secondOperations.contains { $0.hasPrefix("renamePath(") || $0.hasPrefix("removePath(") })
        XCTAssertEqual(try inodeForPath(db, quarantine), 4)
        XCTAssertEqual(try inodeForPath(db, quarantine + "/docs/note.txt"), 6)
        XCTAssertEqual(try statForInode(db, inode: 4), originalWorkspaceStat)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/workspace"), workspaceInode)
        XCTAssertEqual(try String(contentsOf: movedNote, encoding: .utf8), "important old content")
    }

    func testRepairMoveHostDataFailureLeavesEverythingUntouched() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        try insertStat(db, inode: 2, mode: dirMode)
        try insertPath(db, "/var", inode: 2)
        try insertStat(db, inode: 3, mode: dirMode)
        try insertPath(db, "/var/poki", inode: 3)
        try insertStat(db, inode: 4, mode: fileMode)
        try insertPath(db, "/var/poki/workspace", inode: 4)
        try insertStat(db, inode: 5, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/a.txt", inode: 5)

        let oldFile = dataURL.appendingPathComponent("var/poki/workspace/a.txt")
        try FileManager.default.createDirectory(
            at: oldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: oldFile)
        let pathsBefore = try allPaths(db)
        let statsBefore = try allStatInodes(db)

        struct InjectedMoveFailure: Error {}
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let quarantine = "/var/poki/workspace.broken-1700000000000"
        var operations: [String] = []
        let result = LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL,
            workspacePath: "/var/poki/workspace",
            now: fixedNow,
            onOperation: { operations.append($0) },
            moveHostData: { _, _ in throw InjectedMoveFailure() })

        XCTAssertNil(result)
        XCTAssertEqual(try allPaths(db), pathsBefore)
        XCTAssertEqual(try allStatInodes(db), statsBefore)
        XCTAssertEqual(try String(contentsOf: oldFile, encoding: .utf8), "keep me")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dataURL.appendingPathComponent("var/poki/workspace.broken-1700000000000").path))
        XCTAssertTrue(operations.contains("moveHostDataFailed(/var/poki/workspace -> \(quarantine))"), "\(operations)")
        XCTAssertFalse(operations.contains { $0.hasPrefix("renamePath(") || $0.hasPrefix("ensureDirectory(") || $0.hasPrefix("removePath(") })
    }

    func testRepairRenameFailureRollsBackMovedHostData() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        try insertStat(db, inode: 2, mode: dirMode)
        try insertPath(db, "/var", inode: 2)
        try insertStat(db, inode: 3, mode: dirMode)
        try insertPath(db, "/var/poki", inode: 3)
        try insertStat(db, inode: 4, mode: fileMode)
        try insertPath(db, "/var/poki/workspace", inode: 4)
        try insertStat(db, inode: 5, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/a.txt", inode: 5)

        let oldFile = dataURL.appendingPathComponent("var/poki/workspace/a.txt")
        try FileManager.default.createDirectory(
            at: oldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: oldFile)
        // Force the UPDATE inside renamePath to fail after the host tree moved.
        try exec(db, """
            CREATE TRIGGER fail_quarantine_rename
            BEFORE UPDATE ON paths
            WHEN CAST(NEW.path AS TEXT) LIKE '%workspace.broken-%'
            BEGIN
                SELECT RAISE(ABORT, 'injected rename failure');
            END;
            """)
        let pathsBefore = try allPaths(db)
        let statsBefore = try allStatInodes(db)

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let quarantine = "/var/poki/workspace.broken-1700000000000"
        var operations: [String] = []
        let result = LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL,
            workspacePath: "/var/poki/workspace",
            now: fixedNow,
            onOperation: { operations.append($0) })

        XCTAssertNil(result)
        XCTAssertEqual(try allPaths(db), pathsBefore)
        XCTAssertEqual(try allStatInodes(db), statsBefore)
        // Host tree was moved back to its original path with content intact.
        XCTAssertEqual(try String(contentsOf: oldFile, encoding: .utf8), "keep me")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dataURL.appendingPathComponent("var/poki/workspace.broken-1700000000000").path))
        let moveTrace = "moveHostData(/var/poki/workspace -> \(quarantine))"
        let rollbackTrace = "rollbackMoveHostData(\(quarantine) -> /var/poki/workspace)"
        XCTAssertTrue(operations.contains(moveTrace), "\(operations)")
        XCTAssertTrue(operations.contains(rollbackTrace), "\(operations)")
        XCTAssertLessThan(try XCTUnwrap(operations.firstIndex(of: moveTrace)),
                          try XCTUnwrap(operations.firstIndex(of: rollbackTrace)))
        XCTAssertFalse(operations.contains { $0.hasPrefix("renamePath(") || $0.hasPrefix("ensureDirectory(") || $0.hasPrefix("removePath(") })
    }

    func testRepairBootstrapsCanonicalDirsAndBaseBucketsViaEnsureDirectory() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        try insertStat(db, inode: 2, mode: dirMode)
        try insertPath(db, "/var", inode: 2)
        try insertStat(db, inode: 3, mode: dirMode)
        try insertPath(db, "/var/poki", inode: 3)
        try insertStat(db, inode: 4, mode: dirMode)
        try insertPath(db, "/var/poki/workspace", inode: 4)

        var operations: [String] = []
        let summary = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL,
            workspacePath: "/var/poki/workspace",
            onOperation: { operations.append($0) }))

        XCTAssertEqual(summary.statsCreated, 3)
        XCTAssertEqual(summary.pathsRegistered, 3)
        XCTAssertFalse(summary.workspaceQuarantined)
        for path in ["/var", "/var/poki", "/var/poki/workspace",
                     "/var/poki/attachments", "/var/poki/offloads", "/var/poki/browser"] {
            XCTAssertTrue(operations.contains("ensureDirectory(\(path))"), "\(path) in \(operations)")
            let inode = try XCTUnwrap(inodeForPath(db, path), "\(path) missing")
            let stat = try XCTUnwrap(statForInode(db, inode), "\(path) stat missing")
            XCTAssertEqual(mode(from: stat), dirMode)
        }
        XCTAssertEqual(try inodeForPath(db, "/var/poki/workspace"), 4)
        XCTAssertFalse(operations.contains { $0.hasPrefix("renamePath(") || $0.hasPrefix("removePath(") })

        var secondOperations: [String] = []
        let second = try XCTUnwrap(LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsURL,
            workspacePath: "/var/poki/workspace",
            onOperation: { secondOperations.append($0) }))
        XCTAssertEqual(second.totalRepairs, 0)
        XCTAssertTrue(secondOperations.contains("ensureDirectory(/var/poki/workspace)"))
        XCTAssertTrue(secondOperations.contains("ensureDirectory(/var/poki/attachments)"))
        XCTAssertFalse(secondOperations.contains { $0.hasPrefix("renamePath(") || $0.hasPrefix("removePath(") })
    }

    // MARK: - ensureDirectory

    func testEnsureDirectoryFixesWrongTypeFillsStatsReusesOrphanAndCreatesDataDirs() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        try insertStat(db, inode: 2, mode: dirMode)
        try insertPath(db, "/var", inode: 2)
        try insertStat(db, inode: 3, mode: dirMode)
        try insertPath(db, "/var/poki", inode: 3)
        // Wrong type: workspace has a regular-file stat.
        try insertStat(db, inode: 4, mode: fileMode)
        try insertPath(db, "/var/poki/workspace", inode: 4)
        // Existing paths row with no stats row.
        try insertPath(db, "/var/poki/dangling", inode: 77)
        // Orphan directory stat available for reuse.
        try insertStat(db, inode: 90, mode: 0o040700)

        let oldFile = dataURL.appendingPathComponent("var/poki/workspace/old.txt")
        try FileManager.default.createDirectory(
            at: oldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old content".utf8).write(to: oldFile)

        let metadata = LinuxFakefsMetadata(rootfsPath: rootfsURL)
        try metadata.ensureDirectory(linuxPath: "/var/poki/workspace")

        XCTAssertEqual(try inodeForPath(db, "/var/poki/workspace"), 4)
        let fixed = try XCTUnwrap(statForInode(db, inode: 4))
        XCTAssertEqual(mode(from: fixed), dirMode)
        XCTAssertEqual(try String(contentsOf: oldFile, encoding: .utf8), "old content")

        // Existing path with a missing stats row keeps its inode and gains a dir stat.
        try metadata.ensureDirectory(linuxPath: "/var/poki/dangling")
        XCTAssertEqual(try inodeForPath(db, "/var/poki/dangling"), 77)
        XCTAssertEqual(mode(from: try XCTUnwrap(statForInode(db, inode: 77))), dirMode)

        // Missing path reuses the orphan directory stat.
        let statsBefore = try allStatInodes(db)
        try metadata.ensureDirectory(linuxPath: "/var/poki/attachments")
        XCTAssertEqual(try inodeForPath(db, "/var/poki/attachments"), 90)
        XCTAssertEqual(mode(from: try XCTUnwrap(statForInode(db, inode: 90))), dirMode)
        XCTAssertEqual(try allStatInodes(db), statsBefore)

        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dataURL.appendingPathComponent("var/poki/attachments").path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        // Calling again is idempotent.
        try metadata.ensureDirectory(linuxPath: "/var/poki/workspace")
        XCTAssertEqual(try inodeForPath(db, "/var/poki/workspace"), 4)
        XCTAssertEqual(try allStatInodes(db), statsBefore)
    }

    // MARK: - renamePath

    func testRenamePathRewritesSubtreePreservingInodesAndNeverCreatesShell() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        let metadata = LinuxFakefsMetadata(rootfsPath: rootfsURL)
        try metadata.ensureDirectory(linuxPath: "/var/poki/workspace")

        try insertStat(db, inode: 10, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/a.txt", inode: 10)
        try insertStat(db, inode: 11, mode: dirMode)
        try insertPath(db, "/var/poki/workspace/sub", inode: 11)
        try insertStat(db, inode: 12, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/sub/b.txt", inode: 12)

        let workspaceInode = try XCTUnwrap(inodeForPath(db, "/var/poki/workspace"))
        let workspaceStat = try XCTUnwrap(statForInode(db, inode: workspaceInode))
        let statsBefore = try allStatInodes(db)
        let pathsBefore = try allPaths(db)

        let changed = try metadata.renamePath(
            from: "/var/poki/workspace", to: "/var/poki/renamed")

        XCTAssertEqual(changed, 4)
        XCTAssertNil(try inodeForPath(db, "/var/poki/workspace"))
        XCTAssertNil(try inodeForPath(db, "/var/poki/workspace/a.txt"))
        XCTAssertNil(try inodeForPath(db, "/var/poki/workspace/sub/b.txt"))
        XCTAssertEqual(try inodeForPath(db, "/var/poki/renamed"), workspaceInode)
        XCTAssertEqual(try statForInode(db, inode: workspaceInode), workspaceStat)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/renamed/a.txt"), 10)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/renamed/sub"), 11)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/renamed/sub/b.txt"), 12)
        // No new stats rows / inodes were allocated for the destination.
        XCTAssertEqual(try allStatInodes(db), statsBefore)
        XCTAssertEqual(try inodeForPath(db, "/"), 1)
        XCTAssertEqual(pathsBefore.count, try allPaths(db).count)
        XCTAssertFalse(try allPaths(db).keys.contains { $0.hasPrefix("/var/poki/workspace") })
        // The destination host data directory was not created as an empty shell.
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dataURL.appendingPathComponent("var/poki/renamed").path))

        // Single-file rename keeps its inode and leaves the rest alone.
        let fileChanged = try metadata.renamePath(
            from: "/var/poki/renamed/a.txt", to: "/var/poki/renamed/c.txt")
        XCTAssertEqual(fileChanged, 1)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/renamed/c.txt"), 10)
        XCTAssertNil(try inodeForPath(db, "/var/poki/renamed/a.txt"))
        XCTAssertEqual(try inodeForPath(db, "/var/poki/renamed/sub/b.txt"), 12)
    }

    func testRenamePathConflictAndInvalidTargetsLeaveStateUntouched() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        let metadata = LinuxFakefsMetadata(rootfsPath: rootfsURL)
        try metadata.ensureDirectory(linuxPath: "/var/poki/workspace")

        try insertStat(db, inode: 10, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/a.txt", inode: 10)
        try insertStat(db, inode: 20, mode: dirMode)
        try insertPath(db, "/var/poki/occupied", inode: 20)
        try insertStat(db, inode: 21, mode: fileMode)
        try insertPath(db, "/var/poki/occupied/child.txt", inode: 21)

        let pathsBefore = try allPaths(db)
        let statsBefore = try allStatInodes(db)

        XCTAssertThrowsError(try metadata.renamePath(
            from: "/var/poki/workspace", to: "/var/poki/occupied"))
        XCTAssertEqual(try allPaths(db), pathsBefore)
        XCTAssertEqual(try allStatInodes(db), statsBefore)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/workspace/a.txt"), 10)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/occupied"), 20)

        XCTAssertThrowsError(try metadata.renamePath(
            from: "/var/poki/workspace", to: "/"))
        XCTAssertThrowsError(try metadata.renamePath(
            from: "/var/poki/missing", to: "/var/poki/other"))
        XCTAssertThrowsError(try metadata.renamePath(
            from: "/var/poki/workspace", to: "/var/poki/workspace/inner"))
        XCTAssertThrowsError(try metadata.renamePath(
            from: "relative/path", to: "/var/poki/x"))
        XCTAssertEqual(try allPaths(db), pathsBefore)
        XCTAssertEqual(try allStatInodes(db), statsBefore)
        XCTAssertEqual(try inodeForPath(db, "/"), 1)
    }

    // MARK: - removePath

    func testRemovePathDeletesSubtreeAndOnlyUnreferencedStats() throws {
        let db = try openDB()
        defer { sqlite3_close(db) }
        try seedRoot(db)
        let metadata = LinuxFakefsMetadata(rootfsPath: rootfsURL)
        try metadata.ensureDirectory(linuxPath: "/var/poki/workspace")

        try insertStat(db, inode: 10, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/a.txt", inode: 10)
        try insertStat(db, inode: 11, mode: dirMode)
        try insertPath(db, "/var/poki/workspace/sub", inode: 11)
        try insertStat(db, inode: 12, mode: fileMode)
        try insertPath(db, "/var/poki/workspace/sub/b.txt", inode: 12)
        // Hard link to inode 10 outside the removed subtree.
        try insertPath(db, "/var/poki/shared-link", inode: 10)
        try insertStat(db, inode: 13, mode: fileMode)
        try insertPath(db, "/var/poki/other.txt", inode: 13)

        let workspaceInode = try XCTUnwrap(inodeForPath(db, "/var/poki/workspace"))
        let removed = try metadata.removePath("/var/poki/workspace")

        XCTAssertEqual(removed, 4)
        XCTAssertNil(try inodeForPath(db, "/var/poki/workspace"))
        XCTAssertNil(try inodeForPath(db, "/var/poki/workspace/a.txt"))
        XCTAssertNil(try inodeForPath(db, "/var/poki/workspace/sub"))
        XCTAssertNil(try inodeForPath(db, "/var/poki/workspace/sub/b.txt"))
        XCTAssertNil(try statForInode(db, inode: workspaceInode))
        XCTAssertNil(try statForInode(db, inode: 11))
        XCTAssertNil(try statForInode(db, inode: 12))
        // Shared inode 10 is still referenced by /var/poki/shared-link.
        XCTAssertNotNil(try statForInode(db, inode: 10))
        XCTAssertEqual(try inodeForPath(db, "/var/poki/shared-link"), 10)
        XCTAssertEqual(try inodeForPath(db, "/var/poki/other.txt"), 13)
        XCTAssertNotNil(try statForInode(db, inode: 13))
        XCTAssertEqual(try inodeForPath(db, "/"), 1)

        // Repeating is a no-op; root cannot be removed.
        XCTAssertEqual(try metadata.removePath("/var/poki/workspace"), 0)
        XCTAssertThrowsError(try metadata.removePath("/"))
    }

    // MARK: - Missing / corrupt meta.db

    func testMissingAndCorruptMetaDBFailSafely() throws {
        try FileManager.default.removeItem(at: metaURL)
        XCTAssertNil(LinuxFakefsMetadata.repairWorkspace(rootfsPath: rootfsURL))
        let metadata = LinuxFakefsMetadata(rootfsPath: rootfsURL)
        XCTAssertThrowsError(try metadata.ensureDirectory(linuxPath: "/var/poki/workspace"))
        XCTAssertThrowsError(try metadata.renamePath(from: "/a", to: "/b"))
        XCTAssertThrowsError(try metadata.removePath("/a"))

        try Data("this is not a sqlite database".utf8).write(to: metaURL)
        XCTAssertNil(LinuxFakefsMetadata.repairWorkspace(rootfsPath: rootfsURL))
        XCTAssertThrowsError(try metadata.ensureDirectory(linuxPath: "/var/poki/workspace"))
    }

    // MARK: - Fixture SQLite helpers

    private func openDB() throws -> OpaquePointer {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(metaURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        XCTAssertEqual(rc, SQLITE_OK)
        return try XCTUnwrap(db)
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        let rc = sqlite3_exec(db, sql, nil, nil, nil)
        if rc != SQLITE_OK {
            throw FixtureError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw FixtureError.prepareFailed(String(cString: sqlite3_errmsg(db)))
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

    private func seedRoot(_ db: OpaquePointer) throws {
        try insertStat(db, inode: 1, mode: dirMode)
        try insertPath(db, "/", inode: 1)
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

    private func insertPath(_ db: OpaquePointer, _ path: String, inode: Int64) throws {
        let stmt = try prepare(db, "INSERT INTO paths (path, inode) VALUES (?1, ?2)")
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, pathBlob(path))
        sqlite3_bind_int64(stmt, 2, inode)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    private func columnBlob(_ stmt: OpaquePointer, _ column: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(stmt, column))
        guard count > 0, let pointer = sqlite3_column_blob(stmt, column) else { return Data() }
        return Data(bytes: pointer, count: count)
    }

    private func inodeForPath(_ db: OpaquePointer, _ path: String) throws -> Int64? {
        let stmt = try prepare(db, "SELECT inode FROM paths WHERE path = ?1")
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, pathBlob(path))
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return sqlite3_column_int64(stmt, 0) }
        XCTAssertEqual(rc, SQLITE_DONE, String(cString: sqlite3_errmsg(db)))
        return nil
    }

    private func statForInode(_ db: OpaquePointer, inode: Int64) throws -> Data? {
        let stmt = try prepare(db, "SELECT stat FROM stats WHERE inode = ?1")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, inode)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return columnBlob(stmt, 0) }
        XCTAssertEqual(rc, SQLITE_DONE, String(cString: sqlite3_errmsg(db)))
        return nil
    }

    private func allPaths(_ db: OpaquePointer) throws -> [String: Int64] {
        let stmt = try prepare(db, "SELECT path, inode FROM paths ORDER BY path")
        defer { sqlite3_finalize(stmt) }
        var result: [String: Int64] = [:]
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let data = columnBlob(stmt, 0)
                let path = data.isEmpty ? "/" : (String(data: data, encoding: .utf8) ?? "")
                result[path] = sqlite3_column_int64(stmt, 1)
            } else if rc == SQLITE_DONE {
                break
            } else {
                XCTFail(String(cString: sqlite3_errmsg(db)))
                break
            }
        }
        return result
    }

    private func allStatInodes(_ db: OpaquePointer) throws -> [Int64] {
        let stmt = try prepare(db, "SELECT inode FROM stats ORDER BY inode")
        defer { sqlite3_finalize(stmt) }
        var result: [Int64] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                result.append(sqlite3_column_int64(stmt, 0))
            } else if rc == SQLITE_DONE {
                break
            } else {
                XCTFail(String(cString: sqlite3_errmsg(db)))
                break
            }
        }
        return result
    }

    private func mode(from stat: Data) -> UInt32 {
        let bytes = [UInt8](stat.prefix(4))
        guard bytes.count == 4 else { return 0 }
        return UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
    }
}
