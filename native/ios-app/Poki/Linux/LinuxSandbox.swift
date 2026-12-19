//
//  LinuxSandbox.swift
//  Poki
//
//  Actor that owns the Linux (iSH-ARM64) sandbox lifecycle and the `shell` tool
//  entry point: idempotent prepare (rootfs install -> kernel boot -> fs hooks),
//  bounded concurrency (at most 3 running commands), per-session cancellation,
//  and 64 KB output truncation (32 KB head + 32 KB tail).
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

    /// Maximum number of commands running at the same time.
    static let maxConcurrentCommands = 3
    /// Output budget: 32 KB head + 32 KB tail.
    static let maxOutputBytes = 64 * 1024
    static let headBytes = 32 * 1024
    static let tailBytes = 32 * 1024

    // MARK: - State

    private var isPrepared = false
    private var activeCommands = 0
    private var slotWaiters: [CheckedContinuation<Void, Never>] = []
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

    /// Installs the rootfs if needed, boots the kernel once and installs the
    /// path-translate hooks. Idempotent; subsequent calls return immediately.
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

        isPrepared = true
        NSLog("[PokiLinux] sandbox ready")
    }

    // MARK: - Run

    /// Runs a shell command for `session`.
    ///
    /// Prepares the sandbox on demand; a prepare failure is returned as an
    /// error-text result instead of throwing. At most
    /// `maxConcurrentCommands` commands execute at once; further callers wait
    /// for a slot. Output is truncated to 64 KB (head 32 KB + tail 32 KB).
    func run(
        session: String,
        command: String,
        timeout: TimeInterval = 300,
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

        await acquireSlot()
        defer { releaseSlot() }
        if Task.isCancelled {
            return LinuxCommandResult(output: "Error: Command cancelled", exitCode: -1, timedOut: false)
        }
        // The owner stopped the task while this command waited for prepare or a slot: do not start it.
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

        let output = Self.truncate(result.output)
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

    // MARK: - Concurrency gate

    private func acquireSlot() async {
        if activeCommands < Self.maxConcurrentCommands {
            activeCommands += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            slotWaiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if slotWaiters.isEmpty {
            activeCommands -= 1
        } else {
            // Hand the slot straight to the next waiter; activeCommands stays put.
            let next = slotWaiters.removeFirst()
            next.resume()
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
