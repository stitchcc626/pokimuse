//
//  LinuxSandbox.swift
//  Poki
//
//  Actor that owns the Linux (iSH-ARM64) sandbox lifecycle and the `shell` tool
//  entry point: idempotent prepare (rootfs install -> kernel boot -> fs hooks
//  -> guest provisioning), unrestricted concurrency with no app-level process
//  cap, per-session cancellation, and 64 KB output truncation (32 KB head +
//  32 KB tail).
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

    var errorDescription: String? {
        switch self {
        case .bootFailed(let code):
            return "Linux kernel boot failed (code: \(code))"
        case .needsRelaunch:
            return "Linux environment was reset while running; relaunch the app first"
        case .rootfsInstallFailed(let reason):
            return "Linux rootfs install failed: \(reason)"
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
}

actor LinuxSandbox {
    static let shared = LinuxSandbox()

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

    private var isPrepared = false
    /// True while one caller is inside prepare(); concurrent callers wait on
    /// prepareWaiters so boot and provisioning run exactly once.
    private var preparing = false
    private var prepareWaiters: [CheckedContinuation<Void, Error>] = []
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
    func isSandboxPrepared() -> Bool { isPrepared }

    // MARK: - Prepare

    /// Installs the rootfs if needed, boots the kernel once, installs the
    /// path-translate hooks and provisions the guest (root environment, apk
    /// repositories, writable package directories). Idempotent; subsequent
    /// calls return immediately.
    ///
    /// Throws `.needsRelaunch` when the rootfs was reset after boot,
    /// `.rootfsInstallFailed` when extraction fails, `.bootFailed(code)` when
    /// `ISHKernel.boot(withRootPath:)` returns non-zero.
    func prepare() async throws {
        // The kernel's fakefs mount cannot be replaced in-process. Once the
        // rootfs was reset while booted, only a relaunch can recover.
        guard !LinuxRootfsManager.shared.didResetWhileBooted else {
            throw LinuxSandboxError.needsRelaunch
        }
        if isPrepared { return }
        if preparing {
            // Another caller is booting/provisioning; wait for its outcome
            // instead of booting or provisioning twice.
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                prepareWaiters.append(continuation)
            }
            return
        }
        preparing = true
        do {
            do {
                try LinuxRootfsManager.shared.installIfNeeded()
            } catch {
                NSLog("[PokiLinux] rootfs install failed: %@", String(describing: error))
                throw LinuxSandboxError.rootfsInstallFailed(error.localizedDescription)
            }

            let kernel = ISHKernel.shared
            if !kernel.isBooted {
                let status = kernel.boot(withRootPath: LinuxRootfsManager.shared.rootfsPath.path)
                guard status == 0 else {
                    NSLog("[PokiLinux] kernel boot failed: code=%d root=%@",
                          status, LinuxRootfsManager.shared.rootfsPath.path)
                    throw LinuxSandboxError.bootFailed(Int(status))
                }
                NSLog("[PokiLinux] kernel booted (root=%@)", LinuxRootfsManager.shared.rootfsPath.path)
            }

            // Hooks must be installed before the first command is spawned so every
            // guest process sees the /var/poki/<bucket> routing.
            PokiFsRouter.shared.install()

            // Guest provisioning runs on the kernel without a session token, so
            // every write lands in the fakefs rootfs, never in a routed host dir.
            await provisionGuest()

            isPrepared = true
            preparing = false
            let waiters = prepareWaiters
            prepareWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            NSLog("[PokiLinux] sandbox ready")
        } catch {
            preparing = false
            let waiters = prepareWaiters
            prepareWaiters.removeAll()
            for waiter in waiters { waiter.resume(throwing: error) }
            throw error
        }
    }

    // MARK: - Provisioning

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
    /// context. Failures are logged and never fail prepare(); the guest still
    /// runs unprivileged if provisioning fails.
    private func provisionGuest() async {
        let result = await LinuxShellExecutor.run(
            command: Self.provisioningScript(),
            fsContext: 0,
            timeout: 20
        )
        if result.exitCode != 0 || result.timedOut {
            NSLog("[PokiLinux] guest provisioning issue (exit=%d timeout=%@): %@",
                  result.exitCode, result.timedOut ? "yes" : "no", result.output)
        } else {
            NSLog("[PokiLinux] guest provisioning: %@", result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Installs the compilation toolchain on demand (build-base, git) through
    /// apk. Not run at prepare time so startup never waits on the network.
    func ensureBuildTools(timeout: TimeInterval = 600) async -> LinuxCommandResult {
        let command = "export HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/bin; apk update && apk add --no-cache \(Self.buildToolPackages)"
        return await run(session: Self.provisioningSession, command: command, timeout: timeout)
    }

    // MARK: - Run

    /// Runs a shell command for `session`.
    ///
    /// Prepares the sandbox on demand; a prepare failure is returned as an
    /// error-text result instead of throwing. Commands run concurrently with
    /// no app-level cap (the guest kernel and real device memory are the only
    /// bounds). Output is truncated to 64 KB (head 32 KB + tail 32 KB) unless
    /// `outputLimit` names a different byte budget; the Muse file tools pass a
    /// larger budget when they read a guest text file through cat.
    func run(
        session: String,
        command: String,
        timeout: TimeInterval = 300,
        outputLimit: Int = LinuxSandbox.maxOutputBytes,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async -> LinuxCommandResult {
        if Task.isCancelled {
            return LinuxCommandResult(output: "Error: Command cancelled", exitCode: -1, timedOut: false)
        }
        let epoch = cancelEpoch[session, default: 0]
        do {
            try await prepare()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return LinuxCommandResult(output: "Error: \(message)", exitCode: -1, timedOut: false)
        }

        if Task.isCancelled {
            return LinuxCommandResult(output: "Error: Command cancelled", exitCode: -1, timedOut: false)
        }
        // The owner stopped the task while this command waited for prepare: do not start it.
        guard cancelEpoch[session, default: 0] == epoch else {
            return LinuxCommandResult(output: "Error: Command cancelled", exitCode: -1, timedOut: false)
        }

        let commandID = UUID()
        inflight[session, default: [:]][commandID] = 0

        let router = PokiFsRouter.shared
        let fsContext = router.context(for: session)
        router.prepareDirectories(for: session)

        let result = await withTaskCancellationHandler(operation: {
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

        cancelledIDs.remove(commandID)
        if inflight[session]?.removeValue(forKey: commandID) != nil,
           inflight[session]?.isEmpty == true {
            inflight[session] = nil
        }

        let output = Self.truncate(result.output, maxBytes: outputLimit)
        return LinuxCommandResult(output: output, exitCode: result.exitCode, timedOut: result.timedOut)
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
