//
//  LinuxSandbox.swift
//  Poki
//
//  Actor that owns the Linux (iSH-ARM64) sandbox lifecycle and the `shell` tool
//  entry point: idempotent prepare (rootfs install -> kernel boot -> fs hooks
//  -> guest provisioning -> guest health probe), unrestricted concurrency with
//  no app-level process cap, per-command cancellation, automatic recovery from
//  guest spawn failures, and 64 KB output truncation (32 KB head + 32 KB tail).
//

import Foundation

/// Errors thrown by `LinuxSandbox.prepare()`.
enum LinuxSandboxError: Error, LocalizedError, Sendable {
    /// ISHKernel.boot(withRootPath:) returned a non-zero status.
    case bootFailed(Int)
    /// The rootfs was reset while the kernel was already booted; the process
    /// has to be relaunched before the kernel can boot a fresh rootfs.
    case needsRelaunch
    /// Extracting or validating the bundled rootfs failed.
    case rootfsInstallFailed(String)
    /// Rootfs is installed, but guest provisioning failed. Retryable.
    case guestUnavailable(String)
    /// Recovery could not restore the guest in-process; the app must be relaunched.
    case unhealthy(String)

    var errorDescription: String? {
        switch self {
        case .bootFailed(let code):
            return "Linux kernel boot failed (code: \(code))"
        case .needsRelaunch:
            return "Linux environment was reset while running; relaunch the app first"
        case .rootfsInstallFailed(let reason):
            return "Linux rootfs install failed: \(reason)"
        case .guestUnavailable(let reason):
            return "Linux guest is unavailable: \(reason)"
        case .unhealthy(let reason):
            return "Muse sandbox is unhealthy; reopen the app to recover the Linux environment. (\(reason))"
        }
    }
}

/// Result of one guest command.
struct LinuxCommandResult: Sendable {
    /// Captured stdout + stderr, exit-code note for non-zero exits, truncated
    /// to at most 64 KB by `LinuxSandbox.run`.
    let output: String
    /// Guest process exit code; -1 on spawn failure, timeout or cancellation.
    let exitCode: Int32
    /// True when the command was killed at its deadline.
    let timedOut: Bool
    /// Why the command could not run (nil for a normal guest exit, including
    /// non-zero exit codes).
    let failure: LinuxShellFailureKind?

    init(output: String, exitCode: Int32, timedOut: Bool, failure: LinuxShellFailureKind? = nil) {
        self.output = output
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.failure = failure
    }

    var isRetryableSpawnFailure: Bool {
        !timedOut && LinuxSandboxRecoveryPolicy.isRetryableFailure(failure)
    }
}

actor LinuxSandbox {
    static let shared = LinuxSandbox()
    /// NotificationCenter name for health changes (same as
    /// LinuxSandboxHealthStore.didChangeNotification).
    nonisolated static let healthDidChangeNotification = LinuxSandboxHealthStore.didChangeNotification

    /// No app-level limit on concurrent guest commands. nil means unlimited;
    /// the guest kernel and the device's real memory remain the only bounds.
    static let concurrentCommandLimit: Int? = nil
    /// Alpine release mirrored in the bundled rootfs (alpine-3.21.0-1).
    static let alpineRelease = "v3.21"
    /// Repository entries ensured by guest provisioning (main + community).
    static let repositoryURLs = [
        "https://dl-cdn.alpinelinux.org/alpine/\(LinuxSandbox.alpineRelease)/main",
        "https://dl-cdn.alpinelinux.org/alpine/\(LinuxSandbox.alpineRelease)/community"
    ]
    /// Build tooling installed on demand by `ensureBuildTools()`.
    static let buildToolPackages = "build-base git"
    /// Session token used by internal provisioning commands.
    static let provisioningSession = "poki-provisioning"
    /// Output budget: 32 KB head + 32 KB tail.
    static let maxOutputBytes = 64 * 1024
    static let headBytes = 32 * 1024
    static let tailBytes = 32 * 1024

    // MARK: - State

    /// Thread-safe observable health store. `health` is a nonisolated snapshot
    /// so UI/status code can read it synchronously.
    nonisolated let healthStore = LinuxSandboxHealthStore()
    nonisolated var health: LinuxSandboxHealth { healthStore.health }

    /// True while one caller is inside prepare(); concurrent callers wait on
    /// prepareWaiters so boot and provisioning run exactly once.
    private var preparing = false
    private var prepareWaiters: [CheckedContinuation<Void, Error>] = []
    /// At most one automatic recovery runs at a time; concurrent failures
    /// await its outcome instead of repairing the guest twice.
    private var recoveryState: (id: UUID, task: Task<LinuxSandboxRecoveryOutcome, Never>)?
    /// session -> (command id -> guest pid; 0 until the spawn reports one)
    private var inflight: [String: [UUID: Int32]] = [:]
    /// Bumped by `cancel(session:)`. A command that had not yet spawned when its session was
    /// cancelled sees the change after it gets its slot and returns at once, instead of starting
    /// after the Stop.
    private var cancelEpoch: [String: Int] = [:]
    /// Command ids cancelled before their spawn reported a pid: `recordPid` kills them as soon as
    /// it hears the pid (`cancel` could only kill pids it already knew).
    private var cancelledIDs: Set<UUID> = []

    private init() {}

    /// Read-only readiness snapshot for the Muse status bar/terminal (never boots anything).
    func isSandboxPrepared() -> Bool { healthStore.health.status == .ready }

    // MARK: - Prepare

    /// Installs the rootfs if needed, boots the kernel once, installs the
    /// path-translate hooks, provisions the guest and verifies it with a
    /// minimal /bin/sh probe. Only a successful probe marks the sandbox ready;
    /// provisioning or probe failure leaves it retryable (unhealthy) or
    /// requires an app relaunch when the guest cannot be repaired in-process.
    ///
    /// Throws `.needsRelaunch` when the rootfs was reset after boot,
    /// `.unhealthy(reason)` when recovery requires relaunching the app,
    /// `.rootfsInstallFailed` when extraction/validation fails,
    /// `.bootFailed(code)` when `ISHKernel.boot(withRootPath:)` returns non-zero,
    /// `.guestUnavailable(reason)` when guest provisioning fails (retryable).
    func prepare() async throws {
        // The kernel's fakefs mount cannot be replaced in-process. Once the
        // rootfs was reset while booted, only a relaunch can recover.
        if LinuxRootfsManager.shared.didResetWhileBooted {
            markNeedsRelaunch(detail: "rootfs was reset while the guest kernel was booted")
            throw LinuxSandboxError.needsRelaunch
        }
        switch LinuxSandboxRecoveryPolicy.prepareDisposition(for: healthStore.health.status) {
        case .alreadyReady:
            return
        case .refuseNeedsRelaunch:
            throw LinuxSandboxError.unhealthy(healthStore.health.detail ?? "environment needs an app relaunch")
        case .proceed:
            break
        }
        if preparing {
            // Another caller is preparing or recovering; wait for its outcome
            // instead of booting or provisioning twice.
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                prepareWaiters.append(continuation)
            }
            return
        }
        preparing = true
        healthStore.update {
            $0.status = .preparing
            $0.detail = nil
        }
        do {
            try await prepareLocked()
            if LinuxRootfsManager.shared.didResetWhileBooted {
                // The rootfs changed while the kernel was booted: the guest in memory still belongs
                // to the old tree, so it must not be reported ready.
                markNeedsRelaunch(detail: "rootfs was replaced while the guest kernel was booted")
                throw LinuxSandboxError.needsRelaunch
            }
            healthStore.update {
                $0.status = .ready
                $0.detail = nil
            }
            preparing = false
            let waiters = prepareWaiters
            prepareWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            NSLog("[PokiLinux] sandbox ready")
        } catch {
            preparing = false
            if healthStore.health.status == .preparing {
                let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                healthStore.update {
                    $0.status = .unhealthy
                    $0.detail = message
                }
            }
            let waiters = prepareWaiters
            prepareWaiters.removeAll()
            for waiter in waiters { waiter.resume(throwing: error) }
            throw error
        }
    }

    /// Performs install/validate -> boot -> hooks -> provision -> probe while
    /// the caller holds `preparing`.
    private func prepareLocked() async throws {
        try installAndValidateRootfsForBoot()

        let kernel = ISHKernel.shared
        if !kernel.isBooted {
            let status = kernel.boot(withRootPath: LinuxRootfsManager.shared.rootfsPath.path)
            guard status == 0 else {
                NSLog("[PokiLinux] kernel boot failed: code=%d root=%@",
                      status, LinuxRootfsManager.shared.rootfsPath.path)
                healthStore.update {
                    $0.status = .unhealthy
                    $0.detail = "kernel boot failed (code: \(status))"
                }
                throw LinuxSandboxError.bootFailed(Int(status))
            }
            NSLog("[PokiLinux] kernel booted (root=%@)", LinuxRootfsManager.shared.rootfsPath.path)
        }

        // Hooks must be installed before the first command is spawned so every
        // guest process sees the /var/poki/<bucket> routing.
        PokiFsRouter.shared.install()

        // Guest provisioning runs on the kernel without a session token, so
        // every write lands in the fakefs rootfs, never in a routed host dir.
        let provision = await provisionGuest()
        guard Self.didProvision(provision) else {
            let detail = "guest provisioning failed (exit=\(provision.exitCode)\(provision.timedOut ? ", timed out" : ""))"
            if LinuxSandboxRecoveryPolicy.isRetryableFailure(provision.failure) {
                let outcome = await recoverFromFailure(
                    provision.failure ?? .execFailed,
                    trigger: "prepare-provision",
                    allowProbeRecovery: true)
                switch outcome {
                case .recovered:
                    return
                case .needsRelaunch(_, let reason):
                    throw LinuxSandboxError.unhealthy(reason)
                }
            }
            healthStore.update {
                $0.status = .unhealthy
                $0.detail = detail
            }
            throw LinuxSandboxError.guestUnavailable(detail)
        }

        // A spawned shell is not enough: run a minimal command through
        // /bin/sh and require its marker before declaring the guest ready.
        if await probeGuest() {
            return
        }
        let outcome = await recoverFromFailure(.execFailed, trigger: "prepare-probe", allowProbeRecovery: true)
        switch outcome {
        case .recovered:
            return
        case .needsRelaunch(_, let reason):
            throw LinuxSandboxError.unhealthy(reason)
        }
    }

    /// Installs the rootfs when missing and validates the key guest files
    /// before boot. A corrupt rootfs is replaced with the bundled archive
    /// while the kernel is still unbooted (no relaunch required).
    private func installAndValidateRootfsForBoot() throws {
        do {
            try LinuxRootfsManager.shared.installIfNeeded()
        } catch {
            NSLog("[PokiLinux] rootfs install failed: %@", String(describing: error))
            healthStore.update {
                $0.status = .unhealthy
                $0.detail = "rootfs install failed: \(error.localizedDescription)"
            }
            throw LinuxSandboxError.rootfsInstallFailed(error.localizedDescription)
        }

        var validation = LinuxRootfsValidator.validate(rootfsPath: LinuxRootfsManager.shared.rootfsPath)
        if validation.isCorrupt {
            if ISHKernel.shared.isBooted {
                // Never replace the rootfs under a running guest kernel: the old kernel would keep
                // writing into the deleted tree while the host path points at the new one.
                let detail = "rootfs validation failed while the guest kernel is booted (\(validation.reason)); reopen the app to recover"
                NSLog("[PokiLinux] %@", detail)
                markNeedsRelaunch(detail: detail)
                throw LinuxSandboxError.needsRelaunch
            }
            NSLog("[PokiLinux] rootfs validation failed before boot (%@); reinstalling", validation.reason)
            do {
                try LinuxRootfsManager.shared.reinstall(keepUserData: true)
            } catch {
                let detail = "rootfs reinstall failed: \(error.localizedDescription)"
                healthStore.update {
                    $0.status = .unhealthy
                    $0.detail = detail
                }
                throw LinuxSandboxError.rootfsInstallFailed(detail)
            }
            validation = LinuxRootfsValidator.validate(rootfsPath: LinuxRootfsManager.shared.rootfsPath)
            guard validation.isHealthy else {
                let detail = "rootfs validation failed after reinstall: \(validation.reason)"
                healthStore.update {
                    $0.status = .unhealthy
                    $0.detail = detail
                }
                throw LinuxSandboxError.rootfsInstallFailed(detail)
            }
        } else if case .unavailable(let reason) = validation {
            NSLog("[PokiLinux] rootfs validation unavailable before boot: %@", reason)
        }
    }

    // MARK: - Provisioning and health probe

    /// Shell script run once after boot to guarantee the basic profile:
    /// root-owned guest directories, a valid /etc/apk/repositories with Alpine
    /// main + community, writable apk cache/db, and /tmp. Only writes missing
    /// entries and fixes permissions; it never touches the host filesystem.
    nonisolated static func provisioningScript() -> String {
        let urls = repositoryURLs.map { "'\($0)'" }.joined(separator: " ")
        return """
        export HOME=/root
        export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/bin
        mkdir -p /var/poki /etc/apk /var/cache/apk /lib/apk/db /root /tmp 2>/dev/null
        if [ ! -s /etc/apk/repositories ]; then
          printf '%s\n' \(urls) > /etc/apk/repositories
        else
          for url in \(urls); do
            grep -qx "$url" /etc/apk/repositories || printf '%s\n' "$url" >> /etc/apk/repositories
          done
        fi
        chmod 0755 /etc/apk /var/cache/apk /lib/apk/db /root 2>/dev/null
        chmod 1777 /tmp 2>/dev/null
        echo "poki-provisioning: uid=$(id -u) apk=$(command -v apk || echo missing) repos=$(grep -c . /etc/apk/repositories 2>/dev/null || echo 0)"
        """
    }

    /// Runs the provisioning script through the shell executor with no fs
    /// context and returns the raw result. Callers decide whether failure is
    /// retryable; provisioning is never silently treated as success.
    @discardableResult
    private func provisionGuest() async -> LinuxCommandResult {
        let result = await LinuxShellExecutor.run(
            command: Self.provisioningScript(),
            fsContext: 0,
            timeout: 20
        )
        if result.exitCode != 0 || result.timedOut {
            NSLog("[PokiLinux] guest provisioning issue (exit=%d failure=%@ timeout=%@): %@",
                  result.exitCode, result.failure?.rawValue ?? "none",
                  result.timedOut ? "yes" : "no", result.output)
        } else {
            NSLog("[PokiLinux] guest provisioning: %@", result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result
    }

    /// True when provisioning ran and exited cleanly.
    private static func didProvision(_ result: LinuxCommandResult) -> Bool {
        result.exitCode == 0 && !result.timedOut
    }

    /// Minimal guest health probe: proves /bin/sh can be spawned through
    /// do_execve and executes the marker echo. Bypasses `run()` so it never
    /// recurses into recovery.
    private func probeGuest(timeout: TimeInterval = 10) async -> Bool {
        let result = await LinuxShellExecutor.run(
            command: LinuxSandboxRecoveryPolicy.healthProbeCommand,
            fsContext: 0,
            timeout: timeout
        )
        let ok = result.exitCode == 0
            && !result.timedOut
            && result.output.contains(LinuxSandboxRecoveryPolicy.healthProbeMarker)
        if !ok {
            NSLog("[PokiLinux] guest health probe failed (exit=%d failure=%@ timeout=%@): %@",
                  result.exitCode, result.failure?.rawValue ?? "none",
                  result.timedOut ? "yes" : "no", result.output)
        }
        return ok
    }

    /// Installs the compilation toolchain on demand (build-base, git) through
    /// apk. Not run at prepare time so startup never waits on the network.
    func ensureBuildTools(timeout: TimeInterval = 600) async -> LinuxCommandResult {
        let command = "export HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/bin; apk update && apk add --no-cache \(Self.buildToolPackages)"
        return await run(session: Self.provisioningSession, command: command, timeout: timeout)
    }

    // MARK: - Recovery

    /// Runs at most one recovery at a time; concurrent callers await the same
    /// outcome. Recovery never retries a command itself.
    private func recoverFromFailure(
        _ failure: LinuxShellFailureKind,
        trigger: String,
        allowProbeRecovery: Bool
    ) async -> LinuxSandboxRecoveryOutcome {
        if let active = recoveryState {
            return await active.task.value
        }
        let id = UUID()
        let task = Task {
            await self.performRecovery(
                failure: failure,
                trigger: trigger,
                allowProbeRecovery: allowProbeRecovery)
        }
        recoveryState = (id: id, task: task)
        let outcome = await task.value
        if recoveryState?.id == id {
            recoveryState = nil
        }
        return outcome
    }

    /// Recovery steps:
    ///  - kernel not booted: install/validate rootfs, boot, provision, probe;
    ///  - kernel booted, rootfs corrupt: reinstall bundled rootfs preserving
    ///    guest /root (host LinuxSessions workspace is outside the rootfs) and
    ///    mark needsRelaunch;
    ///  - kernel booted, rootfs intact/unreadable: probe once, re-provision
    ///    once, probe again; still failing marks needsRelaunch. The fakefs
    ///    mount cannot be restarted in-process, so no boot loop is attempted.
    private func performRecovery(
        failure: LinuxShellFailureKind,
        trigger: String,
        allowProbeRecovery: Bool
    ) async -> LinuxSandboxRecoveryOutcome {
        NSLog("[PokiLinux] recovery started (trigger=%@ failure=%@)", trigger, failure.rawValue)
        healthStore.update {
            $0.isRecovering = true
            $0.recoveryCount += 1
            if $0.status == .ready { $0.detail = "recovering after \(trigger)" }
        }

        let kernel = ISHKernel.shared
        let rootfsPath = LinuxRootfsManager.shared.rootfsPath

        if !kernel.isBooted {
            do {
                try installAndValidateRootfsForBoot()
            } catch {
                return finishRecoveryNeedsRelaunch(
                    repaired: false,
                    detail: "rootfs unavailable during recovery: \(error.localizedDescription)")
            }
            let status = kernel.boot(withRootPath: rootfsPath.path)
            guard status == 0 else {
                return finishRecoveryNeedsRelaunch(
                    repaired: false,
                    detail: "kernel boot failed during recovery (code: \(status))")
            }
            PokiFsRouter.shared.install()
            let provision = await provisionGuest()
            guard Self.didProvision(provision) else {
                let validation = LinuxRootfsValidator.validate(rootfsPath: rootfsPath)
                if validation.isCorrupt {
                    return reinstallRootfs(reason: validation.reason)
                }
                return finishRecoveryNeedsRelaunch(
                    repaired: false,
                    detail: "guest provisioning failed after boot (exit=\(provision.exitCode))")
            }
            let probeOK = await probeGuest()
            if LinuxSandboxRecoveryPolicy.probeDecision(probeSucceeded: probeOK, allowProbeRecovery: allowProbeRecovery) == .markReady {
                return finishRecoveryReady()
            }
            if probeOK {
                return finishRecoveryNeedsRelaunch(
                    repaired: false,
                    detail: "guest probe succeeds but the command still failed after recovery")
            }
            let validation = LinuxRootfsValidator.validate(rootfsPath: rootfsPath)
            if validation.isCorrupt {
                return reinstallRootfs(reason: validation.reason)
            }
            return finishRecoveryNeedsRelaunch(
                repaired: false,
                detail: "guest probe failed after boot (\(validation.reason))")
        }

        // Kernel already booted: inspect rootfs read-only before touching it.
        var validation = LinuxRootfsValidator.validate(rootfsPath: rootfsPath)
        switch LinuxSandboxRecoveryPolicy.recoveryAction(kernelBooted: true, rootfs: validation) {
        case .reinstallRootfs:
            return reinstallRootfs(reason: validation.reason)
        case .bootFresh, .reprovisionGuest, .markReady, .markNeedsRelaunch:
            break
        }

        // Rootfs looks intact (or could not be inspected): verify live guest.
        let firstProbe = await probeGuest()
        if LinuxSandboxRecoveryPolicy.probeDecision(probeSucceeded: firstProbe, allowProbeRecovery: allowProbeRecovery) == .markReady {
            return finishRecoveryReady()
        }
        if firstProbe {
            return finishRecoveryNeedsRelaunch(
                repaired: false,
                detail: "guest probe succeeds but the command still failed after recovery")
        }

        // One re-provision pass and probe before giving up on this session.
        let provision = await provisionGuest()
        if Self.didProvision(provision) {
            let secondProbe = await probeGuest()
            switch LinuxSandboxRecoveryPolicy.reprovisionProbeDecision(probeSucceeded: secondProbe) {
            case .markReady:
                if allowProbeRecovery { return finishRecoveryReady() }
                return finishRecoveryNeedsRelaunch(
                    repaired: false,
                    detail: "guest probe succeeds but the command still failed after recovery")
            case .reprovisionGuest, .reinstallRootfs, .bootFresh, .markNeedsRelaunch:
                break
            }
        }

        // Rootfs may have become corrupt while the guest was running.
        validation = LinuxRootfsValidator.validate(rootfsPath: rootfsPath)
        if validation.isCorrupt {
            return reinstallRootfs(reason: validation.reason)
        }
        return finishRecoveryNeedsRelaunch(
            repaired: false,
            detail: "guest shell cannot start (failure=\(failure.rawValue), rootfs=\(validation.reason))")
    }

    /// Reinstalls the bundled rootfs after proven corruption. Host session
    /// workspace directories are outside the rootfs; guest /root is preserved
    /// through LinuxRootfsManager's kept-data staging.
    private func reinstallRootfs(reason: String) -> LinuxSandboxRecoveryOutcome {
        NSLog("[PokiLinux] rootfs corruption detected (%@); reinstalling bundled rootfs (keep /root)", reason)
        do {
            try LinuxRootfsManager.shared.reinstall(keepUserData: true)
        } catch {
            return finishRecoveryNeedsRelaunch(
                repaired: false,
                detail: "rootfs corrupt (\(reason)); reinstall failed: \(error.localizedDescription)")
        }
        return finishRecoveryNeedsRelaunch(
            repaired: true,
            detail: "rootfs corrupt (\(reason)); bundled rootfs reinstalled; reopen the app to relaunch the Linux kernel")
    }

    private func finishRecoveryReady() -> LinuxSandboxRecoveryOutcome {
        healthStore.update {
            $0.status = .ready
            $0.detail = nil
            $0.isRecovering = false
        }
        NSLog("[PokiLinux] recovery succeeded; guest shell is healthy")
        return .recovered
    }

    private func finishRecoveryNeedsRelaunch(repaired: Bool, detail: String) -> LinuxSandboxRecoveryOutcome {
        healthStore.update {
            $0.status = .needsRelaunch
            $0.detail = detail
            $0.isRecovering = false
        }
        NSLog("[PokiLinux] recovery requires app relaunch (repaired=%@): %@", repaired ? "yes" : "no", detail)
        return .needsRelaunch(repaired: repaired, detail: detail)
    }

    private func markNeedsRelaunch(detail: String) {
        healthStore.update {
            $0.status = .needsRelaunch
            $0.detail = detail
            $0.isRecovering = false
        }
    }

    // MARK: - Run

    /// Runs a shell command for `session`.
    ///
    /// Prepares the sandbox on demand; a prepare failure is returned as an
    /// error-text result instead of throwing. A guest spawn failure
    /// (execFailed / processCreationFailed) triggers one automatic recovery
    /// and at most one transparent retry of the same command. If recovery
    /// cannot restore the guest in-process, the model receives a clear
    /// unhealthy/relaunch message instead of a bare spawn error. Commands run
    /// concurrently with no app-level cap; output is truncated to 64 KB
    /// (head 32 KB + tail 32 KB) unless `outputLimit` names a different
    /// byte budget.
    func run(
        session: String,
        command: String,
        timeout: TimeInterval = 300,
        outputLimit: Int = LinuxSandbox.maxOutputBytes,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async -> LinuxCommandResult {
        if Task.isCancelled {
            return LinuxCommandResult(output: "Error: Command cancelled", exitCode: -1, timedOut: false, failure: .cancelled)
        }
        let epoch = cancelEpoch[session, default: 0]
        do {
            try await prepare()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return LinuxCommandResult(output: "Error: \(message)", exitCode: -1, timedOut: false)
        }

        if Task.isCancelled {
            return LinuxCommandResult(output: "Error: Command cancelled", exitCode: -1, timedOut: false, failure: .cancelled)
        }
        // The owner stopped the task while this command waited for prepare: do not start it.
        guard cancelEpoch[session, default: 0] == epoch else {
            return LinuxCommandResult(output: "Error: Command cancelled", exitCode: -1, timedOut: false, failure: .cancelled)
        }

        let commandID = UUID()
        inflight[session, default: [:]][commandID] = 0

        let router = PokiFsRouter.shared
        let fsContext = router.context(for: session)
        router.prepareDirectories(for: session)

        var result = await executeAttempt(
            session: session,
            command: command,
            fsContext: fsContext,
            timeout: timeout,
            onLine: onLine,
            commandID: commandID)
        var retriesUsed = 0

        if LinuxSandboxRecoveryPolicy.shouldRecoverAndRetry(
            result: result,
            retriesUsed: retriesUsed,
            healthStatus: healthStore.health.status,
            taskCancelled: Task.isCancelled),
           cancelEpoch[session, default: 0] == epoch,
           let failure = result.failure {
            let outcome = await recoverFromFailure(failure, trigger: "command", allowProbeRecovery: true)
            switch outcome {
            case .recovered:
                retriesUsed += 1
                if Task.isCancelled || cancelEpoch[session, default: 0] != epoch {
                    return finishCommandResult(
                        LinuxCommandResult(output: "Error: Command cancelled", exitCode: -1, timedOut: false, failure: .cancelled),
                        session: session, commandID: commandID, outputLimit: outputLimit)
                }
                result = await executeAttempt(
                    session: session,
                    command: command,
                    fsContext: fsContext,
                    timeout: timeout,
                    onLine: onLine,
                    commandID: commandID)
                if LinuxSandboxRecoveryPolicy.isRetryableFailure(result.failure), !result.timedOut {
                    // The guest probe succeeded during recovery and the one allowed retry already
                    // ran. Keep the sandbox ready and surface the original failure instead of
                    // forcing an app relaunch for a command-specific problem.
                    NSLog("[PokiLinux] command still failed after one retry although the guest probe succeeded")
                }
            case .needsRelaunch(let repaired, let detail):
                NSLog("[PokiLinux] recovery requires relaunch: %@", detail)
                result = LinuxCommandResult(
                    output: LinuxSandboxRecoveryPolicy.unhealthyMessage(original: result.output, repaired: repaired),
                    exitCode: -1,
                    timedOut: false,
                    failure: result.failure)
            }
        }

        return finishCommandResult(result, session: session, commandID: commandID, outputLimit: outputLimit)
    }

    /// Executes one command attempt with the shared cancellation handler.
    private func executeAttempt(
        session: String,
        command: String,
        fsContext: UInt64,
        timeout: TimeInterval,
        onLine: (@Sendable (String) -> Void)?,
        commandID: UUID
    ) async -> LinuxCommandResult {
        await withTaskCancellationHandler(operation: {
            await LinuxShellExecutor.run(
                command: command,
                fsContext: fsContext,
                timeout: timeout,
                onLine: onLine,
                onSpawn: { pid in
                    Task { await self.recordPid(pid, session: session, id: commandID) }
                }
            )
        }, onCancel: {
            Task { await self.cancel(session: session) }
        })
    }

    private func finishCommandResult(
        _ result: LinuxCommandResult,
        session: String,
        commandID: UUID,
        outputLimit: Int
    ) -> LinuxCommandResult {
        cancelledIDs.remove(commandID)
        if inflight[session]?.removeValue(forKey: commandID) != nil,
           inflight[session]?.isEmpty == true {
            inflight[session] = nil
        }
        let output = Self.truncate(result.output, maxBytes: outputLimit)
        return LinuxCommandResult(output: output, exitCode: result.exitCode, timedOut: result.timedOut, failure: result.failure)
    }

    private func recordPid(_ pid: Int32, session: String, id: UUID) {
        guard inflight[session]?[id] != nil else { return }
        inflight[session]?[id] = pid
        // Cancelled while the process was being created: `cancel` saw pid 0, so kill it here.
        if cancelledIDs.contains(id) {
            ISHShellExecutor.killProcessGroup(pid)
        }
    }

    // MARK: - Cancellation

    /// Kills every in-flight command process group for `session`, and keeps any command of the
    /// session that is still starting (no pid yet) from running once it reports one.
    func cancel(session: String) {
        cancelEpoch[session, default: 0] += 1
        guard let entries = inflight[session] else { return }
        for (id, pid) in entries {
            cancelledIDs.insert(id)
            if pid > 0 {
                ISHShellExecutor.killProcessGroup(pid)
            }
        }
    }

    /// Kills every in-flight command process group across all sessions.
    func stopAll() {
        for (_, entries) in inflight {
            for (_, pid) in entries where pid > 0 {
                ISHShellExecutor.killProcessGroup(pid)
            }
        }
    }

    // MARK: - Output truncation

    /// Caps `output` at `maxBytes` UTF-8 bytes: keeps the first `headBytes` and
    /// the last `tailBytes`, with a marker naming the omitted byte count in
    /// between. Cuts only at UTF-8 scalar boundaries.
    nonisolated static func truncate(
        _ output: String,
        maxBytes: Int = LinuxSandbox.maxOutputBytes,
        headBytes: Int = LinuxSandbox.headBytes,
        tailBytes: Int = LinuxSandbox.tailBytes
    ) -> String {
        let utf8 = output.utf8
        let total = utf8.count
        guard total > maxBytes, headBytes >= 0, tailBytes >= 0 else { return output }

        // Head: advance headBytes, then back off to a scalar boundary (the byte
        // at the cut must not be a continuation byte 10xxxxxx).
        var headEnd = utf8.index(utf8.startIndex, offsetBy: min(headBytes, total))
        while headEnd > utf8.startIndex && headEnd < utf8.endIndex
                && (utf8[headEnd] & 0xC0) == 0x80 {
            headEnd = utf8.index(before: headEnd)
        }

        // Tail: start tailBytes before the end, then skip continuation bytes so
        // the suffix starts at a scalar boundary.
        var tailStart = utf8.index(utf8.endIndex, offsetBy: -min(tailBytes, total))
        while tailStart < utf8.endIndex && (utf8[tailStart] & 0xC0) == 0x80 {
            tailStart = utf8.index(after: tailStart)
        }

        let headLength = utf8.distance(from: utf8.startIndex, to: headEnd)
        let tailLength = utf8.distance(from: tailStart, to: utf8.endIndex)
        let omitted = max(0, total - headLength - tailLength)

        let head = String(decoding: utf8[utf8.startIndex..<headEnd], as: UTF8.self)
        let tail = String(decoding: utf8[tailStart..<utf8.endIndex], as: UTF8.self)
        return head + "\n...[truncated \(omitted) bytes]...\n" + tail
    }
}
