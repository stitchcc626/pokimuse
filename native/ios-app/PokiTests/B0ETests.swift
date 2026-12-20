//
//  B0ETests.swift
//  PokiTests
//
//  Regression tests for the Batch 0 fixes GA-008 (rootfs mutation vs a booted
//  kernel), GA-009 (kept guest /root lifecycle) and GA-012 (owner-scoped
//  cancellation in the shared muse-mode session).
//

import XCTest
@testable import Poki

final class B0ETests: XCTestCase {
    private var supportURL: URL!

    private var keptParentURL: URL {
        supportURL.appendingPathComponent("LinuxRootfsKeptData", isDirectory: true)
    }

    override func setUpWithError() throws {
        supportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("B0ETests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let supportURL {
            try? FileManager.default.removeItem(at: supportURL)
        }
        supportURL = nil
    }

    // MARK: - Fixtures

    private func makeRootfs(_ manager: LinuxRootfsManager, guestRootFile: String? = nil) throws {
        try FileManager.default.createDirectory(at: manager.dataPath, withIntermediateDirectories: true)
        guard let guestRootFile else { return }
        let rootURL = manager.dataPath.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try guestRootFile.write(
            to: rootURL.appendingPathComponent("kept.txt"), atomically: true, encoding: .utf8)
    }

    private func stageKeptData(_ text: String) throws {
        let rootURL = keptParentURL.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try text.write(to: rootURL.appendingPathComponent("stale.txt"), atomically: true, encoding: .utf8)
    }

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - GA-009: kept /root lifecycle

    func testResetWithoutKeepingUserDataDropsStagedRoot() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL)
        try makeRootfs(manager, guestRootFile: "old")
        try stageKeptData("stale")

        try manager.reset(keepUserData: false)

        XCTAssertFalse(FileManager.default.fileExists(atPath: keptParentURL.path),
                       "cleared user data must not be restorable by the next install")
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.rootfsPath.path))
    }

    func testResetKeepingUserDataStagesRootAndRestoresItIntoFreshRootfs() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL)
        try makeRootfs(manager, guestRootFile: "kept")

        try manager.reset(keepUserData: true)
        XCTAssertEqual(try read(keptParentURL.appendingPathComponent("root/kept.txt")), "kept")

        // A fresh rootfs, as installIfNeeded would create it, gets the staged /root back.
        try makeRootfs(manager)
        manager.restoreKeptUserDataIfNeeded()

        XCTAssertEqual(try read(manager.dataPath.appendingPathComponent("root/kept.txt")), "kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: keptParentURL.path))
    }

    func testPreserveReplacesStaleStagingWithCurrentGuestRoot() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL)
        try makeRootfs(manager, guestRootFile: "fresh")
        try stageKeptData("stale")

        try manager.preserveGuestRootForReset()

        XCTAssertEqual(try read(keptParentURL.appendingPathComponent("root/kept.txt")), "fresh")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: keptParentURL.appendingPathComponent("root/stale.txt").path))
    }

    func testPreserveWithoutGuestRootKeepsOnlyRemainingCopy() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL)
        try makeRootfs(manager) // no guest /root
        try stageKeptData("only-copy")

        try manager.preserveGuestRootForReset()

        XCTAssertEqual(try read(keptParentURL.appendingPathComponent("root/stale.txt")), "only-copy")
    }

    // MARK: - GA-008: rootfs mutation vs booted kernel

    func testResetWhileKernelBootedMarksRelaunchBeforeRemovingTree() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL, isKernelBooted: { true })
        try makeRootfs(manager, guestRootFile: "x")

        try manager.reset(keepUserData: false)

        XCTAssertTrue(manager.didResetWhileBooted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.rootfsPath.path))
    }

    func testInstallRefusesToReplaceRootfsUnderBootedKernel() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL, isKernelBooted: { true })
        try FileManager.default.createDirectory(at: manager.rootfsPath, withIntermediateDirectories: true)

        XCTAssertThrowsError(try manager.installIfNeeded()) { error in
            guard let rootfsError = error as? LinuxRootfsError,
                  case .kernelBusy = rootfsError else {
                return XCTFail("expected kernelBusy, got \(error)")
            }
        }
        XCTAssertTrue(manager.didResetWhileBooted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.rootfsPath.path),
                      "a running kernel's tree must never be deleted")
    }

    func testResetWithoutBootedKernelLeavesRelaunchFlagClear() throws {
        let manager = LinuxRootfsManager(supportDirectory: supportURL)
        try makeRootfs(manager, guestRootFile: "x")

        try manager.reset(keepUserData: true)

        XCTAssertFalse(manager.didResetWhileBooted)
    }

    // MARK: - GA-012: owner-scoped cancellation

    func testChatStopDoesNotMatchTerminalOwnedCommands() {
        XCTAssertTrue(LinuxSandbox.cancels(owner: nil, command: nil))
        XCTAssertFalse(LinuxSandbox.cancels(owner: nil, command: LinuxSandbox.terminalOwner),
                       "a chat Stop must spare the terminal's long command")
        XCTAssertTrue(LinuxSandbox.cancels(owner: LinuxSandbox.terminalOwner,
                                           command: LinuxSandbox.terminalOwner))
    }

    func testCommandStartsOnlyWhenScopeIsLiveAndRootfsIsStable() {
        XCTAssertTrue(LinuxSandbox.mayStartCommand(
            epochMatches: true, commandCancelled: false, rootfsMutating: false))
        XCTAssertFalse(LinuxSandbox.mayStartCommand(
            epochMatches: false, commandCancelled: false, rootfsMutating: false))
        XCTAssertFalse(LinuxSandbox.mayStartCommand(
            epochMatches: true, commandCancelled: true, rootfsMutating: false))
        XCTAssertFalse(LinuxSandbox.mayStartCommand(
            epochMatches: true, commandCancelled: false, rootfsMutating: true))
    }
}