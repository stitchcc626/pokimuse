//
//  LinuxSandboxHealth.swift
//  Poki
//
//  Observable health state, read-only rootfs validation and the pure recovery
//  policy for the iSH-ARM64 Linux sandbox. Keeping the decisions here (rather
//  than inside the LinuxSandbox actor) makes the state machine testable
//  without booting the guest kernel.
//

import Foundation
import SQLite3

// MARK: - Failure classification

/// Why a guest command could not run. Mirrors the negative return values of
/// ISHShellExecutor.executeExecutable (ISHShellExecutorError).
enum LinuxShellFailureKind: String, Sendable, Equatable {
    /// ISHShellExecutorErrorProcessCreationFailed (-1): kernel not booted,
    /// pipe/fd setup failed or become_new_init_child failed.
    case processCreationFailed
    /// ISHShellExecutorErrorExecFailed (-2): do_execve("/bin/sh") returned < 0.
    case execFailed
    /// ISHShellExecutorErrorTimeout (-3).
    case timeout
    /// ISHShellExecutorErrorCancelled (-4).
    case cancelled
    /// Any other negative return code.
    case unknown
}

// MARK: - Health snapshot

/// Explicit lifecycle state of the Linux sandbox.
enum LinuxSandboxHealthStatus: String, Sendable, Equatable {
    /// First launch, or the sandbox has not been prepared yet.
    case notPrepared
    /// Rootfs installation, kernel boot, provisioning or the health probe is
    /// in progress.
    case preparing
    /// Kernel booted, guest provisioned and the /bin/sh health probe passed.
    /// Only this state marks the sandbox prepared.
    case ready
    /// Preparing failed in a way that may succeed on retry (for example
    /// rootfs install or guest provisioning failure).
    case unhealthy
    /// The in-process guest cannot be repaired any more in this session (or
    /// the rootfs was replaced while the kernel was booted). The only recovery
    /// is relaunching the app.
    case needsRelaunch
}

/// Value snapshot of sandbox health. Published through NotificationCenter on
/// every change and readable synchronously via `LinuxSandbox.shared.health`.
struct LinuxSandboxHealth: Equatable, Sendable {
    var status: LinuxSandboxHealthStatus = .notPrepared
    /// Human-readable diagnostic for the current state (never shown raw to
    /// the model; the command error text stays stable).
    var detail: String?
    /// True while automatic recovery is running.
    var isRecovering: Bool = false
    /// Number of automatic recovery attempts in this app session.
    var recoveryCount: Int = 0
    var updatedAt: Date = Date.distantPast

    static let initial = LinuxSandboxHealth()

    var isReady: Bool { status == .ready }
    var needsAppRelaunch: Bool { status == .needsRelaunch }

    /// Equality ignores timestamps so the health store only publishes when the
    /// observable state actually changed.
    static func == (lhs: LinuxSandboxHealth, rhs: LinuxSandboxHealth) -> Bool {
        lhs.status == rhs.status
            && lhs.detail == rhs.detail
            && lhs.isRecovering == rhs.isRecovering
            && lhs.recoveryCount == rhs.recoveryCount
    }
}

/// Thread-safe health holder shared by the actor and UI observers.
final class LinuxSandboxHealthStore: @unchecked Sendable {
    /// Posted on every health change. userInfo contains:
    /// status (String), detail (String), isRecovering (Bool),
    /// recoveryCount (Int), needsRelaunch (Bool).
    static let didChangeNotification = Notification.Name("PokiLinuxSandboxHealthDidChange")

    private let lock = NSLock()
    private var current = LinuxSandboxHealth.initial

    var health: LinuxSandboxHealth {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    @discardableResult
    func update(_ mutate: (inout LinuxSandboxHealth) -> Void) -> LinuxSandboxHealth {
        lock.lock()
        var next = current
        mutate(&next)
        next.updatedAt = Date()
        let changed = next != current
        current = next
        lock.unlock()
        if changed {
            NotificationCenter.default.post(
                name: Self.didChangeNotification,
                object: nil,
                userInfo: [
                    "status": next.status.rawValue,
                    "detail": next.detail ?? "",
                    "isRecovering": next.isRecovering,
                    "recoveryCount": next.recoveryCount,
                    "needsRelaunch": next.status == .needsRelaunch
                ]
            )
        }
        return next
    }
}

// MARK: - Rootfs validation

/// Result of the read-only rootfs integrity check. Only `.corrupt` justifies
/// replacing the rootfs; `.unavailable` means the database could not be read
/// without blocking (for example a transient SQLite lock) and must never cause
/// a destructive reinstall.
enum LinuxRootfsValidation: Equatable, Sendable {
    case healthy
    case corrupt(String)
    case unavailable(String)

    var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }

    var isCorrupt: Bool {
        if case .corrupt = self { return true }
        return false
    }

    var reason: String {
        switch self {
        case .healthy:
            return "healthy"
        case .corrupt(let reason):
            return reason
        case .unavailable(let reason):
            return reason
        }
    }
}

/// Read-only checks for the files required to spawn a guest shell:
/// meta.db rows and stat types for /bin, /bin/sh and /bin/busybox, plus a
/// non-empty host `data/bin/busybox`. Opens meta.db read-only and never
/// mutates metadata.
enum LinuxRootfsValidator {
    enum ExpectedKind {
        case directory
        case symlinkOrRegular
        case executableRegular
    }

    struct Requirement {
        let path: String
        let kind: ExpectedKind
    }

    static let checkedPaths: [Requirement] = [
        Requirement(path: "/bin", kind: .directory),
        Requirement(path: "/bin/sh", kind: .symlinkOrRegular),
        Requirement(path: "/bin/busybox", kind: .executableRegular)
    ]

    private static let statSize = 16
    private static let fileTypeMask: UInt32 = 0o170000
    private static let directoryType: UInt32 = 0o040000
    private static let regularType: UInt32 = 0o100000
    private static let symlinkType: UInt32 = 0o120000

    private struct ValidationError: Error {
        let code: Int32
        let message: String
    }

    static func validate(rootfsPath: URL) -> LinuxRootfsValidation {
        let fm = FileManager.default
        let dataURL = rootfsPath.appendingPathComponent("data", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: dataURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .corrupt("rootfs data directory missing")
        }

        let busyboxURL = dataURL.appendingPathComponent("bin/busybox")
        guard let attributes = try? fm.attributesOfItem(atPath: busyboxURL.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              size.intValue > 0 else {
            return .corrupt("host data/bin/busybox missing or empty")
        }

        // /bin/sh is a symlink to busybox stored as a small regular file in the host data tree
        // (or as a real symlink after some extractions). It must exist and be non-empty too.
        let shURL = dataURL.appendingPathComponent("bin/sh")
        guard let shAttributes = try? fm.attributesOfItem(atPath: shURL.path),
              let shType = shAttributes[.type] as? FileAttributeType,
              shType == .typeRegular || shType == .typeSymbolicLink else {
            return .corrupt("host data/bin/sh missing")
        }
        if shType == .typeRegular,
           ((shAttributes[.size] as? NSNumber)?.intValue ?? 0) <= 0 {
            return .corrupt("host data/bin/sh empty")
        }

        let metaURL = rootfsPath.appendingPathComponent("meta.db")
        guard fm.fileExists(atPath: metaURL.path) else {
            return .corrupt("meta.db missing")
        }

        var handle: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(metaURL.path, &handle, openFlags, nil)
        guard rc == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            if isTransientSQLiteError(rc) {
                return .unavailable("meta.db unavailable (code=\(rc))")
            }
            return .corrupt("meta.db unreadable (code=\(rc))")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1500)

        do {
            for requirement in checkedPaths {
                guard let row = try lookup(db, path: requirement.path) else {
                    return .corrupt("meta.db missing \(requirement.path)")
                }
                guard let stat = row.stat, stat.count >= statSize else {
                    return .corrupt("meta.db stat missing or short for \(requirement.path)")
                }
                let mode = modeFromStat(stat)
                let type = mode & fileTypeMask
                switch requirement.kind {
                case .directory:
                    guard type == directoryType else {
                        return .corrupt("\(requirement.path) is not a directory (mode=\(String(mode, radix: 8)))")
                    }
                case .symlinkOrRegular:
                    guard type == symlinkType || type == regularType else {
                        return .corrupt("\(requirement.path) has wrong type (mode=\(String(mode, radix: 8)))")
                    }
                case .executableRegular:
                    guard type == regularType else {
                        return .corrupt("\(requirement.path) is not a regular file (mode=\(String(mode, radix: 8)))")
                    }
                    guard (mode & 0o111) != 0 else {
                        return .corrupt("\(requirement.path) is not executable (mode=\(String(mode, radix: 8)))")
                    }
                }
            }
            let tables = try scalarInt(
                db,
                sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN ('paths', 'stats')")
            guard tables == 2 else {
                return .corrupt("meta.db schema missing paths/stats")
            }
        } catch let error as ValidationError {
            if isTransientSQLiteError(error.code) {
                return .unavailable(error.message)
            }
            return .corrupt(error.message)
        } catch {
            return .unavailable("meta.db check failed: \(error)")
        }

        return .healthy
    }

    /// Errors that only mean the database could not be read right now: busy/locked, a hot journal
    /// a read-only handle cannot roll back (READONLY), a missing/permission/IO/NOMEM condition.
    /// They must never trigger the destructive rootfs reinstall; only hard corruption does.
    private static func isTransientSQLiteError(_ code: Int32) -> Bool {
        switch code & 0xFF {
        case SQLITE_BUSY, SQLITE_LOCKED, SQLITE_READONLY, SQLITE_CANTOPEN, SQLITE_IOERR,
             SQLITE_PERM, SQLITE_NOMEM, SQLITE_PROTOCOL, SQLITE_FULL:
            return true
        default:
            return false
        }
    }

    private struct PathRow {
        let inode: Int64
        let stat: Data?
    }

    private static func lookup(_ db: OpaquePointer, path: String) throws -> PathRow? {
        let sql = "SELECT p.inode, s.stat FROM paths p LEFT JOIN stats s ON s.inode = p.inode WHERE p.path = ?1 LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ValidationError(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        let blob = Data(path.utf8)
        blob.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(
                stmt, 1, raw.baseAddress, Int32(raw.count),
                unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        let step = sqlite3_step(stmt)
        if step == SQLITE_ROW {
            let inode = sqlite3_column_int64(stmt, 0)
            var stat: Data?
            if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                let count = Int(sqlite3_column_bytes(stmt, 1))
                if count > 0, let bytes = sqlite3_column_blob(stmt, 1) {
                    stat = Data(bytes: bytes, count: count)
                } else {
                    stat = Data()
                }
            }
            return PathRow(inode: inode, stat: stat)
        }
        if step == SQLITE_DONE { return nil }
        throw ValidationError(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)))
    }

    private static func scalarInt(_ db: OpaquePointer, sql: String) throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ValidationError(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        let step = sqlite3_step(stmt)
        guard step == SQLITE_ROW else {
            throw ValidationError(code: step == SQLITE_DONE ? sqlite3_errcode(db) : step,
                                  message: String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private static func modeFromStat(_ data: Data) -> UInt32 {
        let bytes = [UInt8](data.prefix(4))
        guard bytes.count == 4 else { return 0 }
        return UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
    }
}

// MARK: - Recovery policy

/// What recovery should do next.
enum LinuxSandboxRecoveryAction: Equatable, Sendable {
    case bootFresh
    case reinstallRootfs
    case reprovisionGuest
    case markReady
    case markNeedsRelaunch
}

/// Result of one recovery run.
enum LinuxSandboxRecoveryOutcome: Equatable, Sendable {
    /// Guest shell verified healthy; the command may be retried once.
    case recovered
    /// Only relaunching the app can restore the environment.
    case needsRelaunch(repaired: Bool, detail: String)
}

/// What prepare() should do for a given health state.
enum LinuxSandboxPrepareDisposition: Equatable, Sendable {
    case alreadyReady
    case proceed
    case refuseNeedsRelaunch
}

/// Pure decisions for command failure classification, rootfs repair and
/// retry budgeting. No actor or kernel state is touched here.
struct LinuxSandboxRecoveryPolicy: Sendable {
    /// A single user/model command is retried at most once after recovery.
    static let maxRetriesPerCommand = 1

    /// Minimal guest probe: proves /bin/sh can be spawned through do_execve
    /// and actually executes a command.
    static let healthProbeCommand = "echo poki-guest-ok"
    static let healthProbeMarker = "poki-guest-ok"

    /// Only spawn failures (do_execve failed / process creation failed) are
    /// repairable. Timeouts, cancellation and ordinary non-zero exits are not.
    static func isRetryableFailure(_ failure: LinuxShellFailureKind?) -> Bool {
        guard let failure else { return false }
        return failure == .execFailed || failure == .processCreationFailed
    }

    /// True when a failed result should trigger recovery and one retry.
    static func shouldRecoverAndRetry(
        result: LinuxCommandResult,
        retriesUsed: Int,
        healthStatus: LinuxSandboxHealthStatus = .ready,
        taskCancelled: Bool = false
    ) -> Bool {
        guard !taskCancelled, !result.timedOut else { return false }
        guard result.exitCode == -1 else { return false }
        guard retriesUsed < maxRetriesPerCommand else { return false }
        guard healthStatus == .ready else { return false }
        return isRetryableFailure(result.failure)
    }

    /// Chooses the repair step from whether the kernel is booted and what the
    /// read-only rootfs check found. A healthy or merely unreadable rootfs is
    /// never replaced; only a proven corruption triggers a reinstall.
    static func recoveryAction(
        kernelBooted: Bool,
        rootfs: LinuxRootfsValidation
    ) -> LinuxSandboxRecoveryAction {
        if !kernelBooted { return .bootFresh }
        if rootfs.isCorrupt { return .reinstallRootfs }
        return .reprovisionGuest
    }

    /// After a fresh boot + provisioning + probe, or after a live probe.
    static func probeDecision(probeSucceeded: Bool, allowProbeRecovery: Bool = true) -> LinuxSandboxRecoveryAction {
        if probeSucceeded {
            return allowProbeRecovery ? .markReady : .markNeedsRelaunch
        }
        return .reprovisionGuest
    }

    /// After one re-provision attempt and another probe.
    static func reprovisionProbeDecision(probeSucceeded: Bool) -> LinuxSandboxRecoveryAction {
        probeSucceeded ? .markReady : .markNeedsRelaunch
    }

    /// prepare() refuses to boot or provision again once the session has been
    /// marked needsRelaunch; ready is a no-op; everything else may proceed.
    static func prepareDisposition(for status: LinuxSandboxHealthStatus) -> LinuxSandboxPrepareDisposition {
        switch status {
        case .ready:
            return .alreadyReady
        case .needsRelaunch:
            return .refuseNeedsRelaunch
        case .notPrepared, .preparing, .unhealthy:
            return .proceed
        }
    }

    /// Clear model-facing error text for an unrecoverable command failure.
    /// Keeps the original failure message (for example
    /// "Failed to execute command") inside parentheses.
    static func unhealthyMessage(original: String, repaired: Bool) -> String {
        let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutPrefix: String
        if trimmed.hasPrefix("Error: ") {
            withoutPrefix = String(trimmed.dropFirst("Error: ".count))
        } else {
            withoutPrefix = trimmed
        }
        let detail = withoutPrefix.isEmpty ? "Failed to execute command" : withoutPrefix
        if repaired {
            return "Error: Muse sandbox is unhealthy; the environment was repaired and will recover after reopening the app. (\(detail))"
        }
        return "Error: Muse sandbox is unhealthy; the environment could not be recovered in this app session. Reopen the app to recover the Linux environment. (\(detail))"
    }
}
