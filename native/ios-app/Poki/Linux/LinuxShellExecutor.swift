//
//  LinuxShellExecutor.swift
//  Poki
//
//  async/await wrapper around the ObjC ISHShellExecutor. Runs one command as a
//  script fed to /bin/sh over stdin, stamps the task group with the session's
//  fs_context, and returns a LinuxCommandResult.
//
//  Wrapping and teardown rules follow nanoMuse
//  android/src/ios/Agent/ISH/ISHExecutionCoordinator.swift (runCommand):
//    - script wrapper: cd /root\n({ exec 0</dev/null; } 2>/dev/null || true; <cmd>\n)\n
//    - single-resume guard (claimResume) across completion / pid<0 / timeout
//    - timeout: killProcessGroup(pid) followed by finalizeTimedOutPid(pid)
//      so the execution context and its reader threads are always released
//    - stderr merged into output, non-zero exit appended as (exit code: N)
//

import Foundation

enum LinuxShellExecutor {

    /// Default command timeout in seconds.
    static let defaultTimeout: TimeInterval = 300

    /// Builds the script fed to `/bin/sh` via stdin. The command is wrapped in
    /// a subshell whose stdin is redirected to /dev/null (so background children
    /// do not inherit the spent script pipe and hang), and the closing paren
    /// sits on its own line (busybox ash needs the newline after a heredoc
    /// terminator). The trailing newline is mandatory.
    static func script(for command: String) -> String {
        "mkdir -p /var/poki >/dev/null 2>&1; cd /var/poki/workspace 2>/dev/null || cd /root\n({ exec 0</dev/null; } 2>/dev/null || true; \(command)\n)\n"
    }

    /// Runs `command` in the guest and awaits its completion.
    /// - Parameters:
    ///   - command: Shell text passed to the guest /bin/sh.
    ///   - fsContext: Per-session routing token stamped on the guest task group.
    ///   - timeout: Seconds before the process group is killed. <= 0 means no deadline.
    ///   - onLine: Called for every output line (stdout and stderr) as it arrives.
    ///   - onSpawn: Called once with the guest PID when the process was created.
    /// - Returns: Output (stderr merged, exit code noted), exit code, timedOut flag.
    static func run(
        command: String,
        fsContext: UInt64,
        timeout: TimeInterval = LinuxShellExecutor.defaultTimeout,
        onLine: (@Sendable (String) -> Void)? = nil,
        onSpawn: (@Sendable (Int32) -> Void)? = nil
    ) async -> LinuxCommandResult {
        let effectiveTimeout = timeout > 0 ? timeout : 0
        let stdinData = script(for: command).data(using: .utf8)

        return await withCheckedContinuation { (continuation: CheckedContinuation<LinuxCommandResult, Never>) in
            // `resumed` is touched from up to four paths: the completion callback
            // (main queue, or synchronously from finalizeTimedOutPid), the pid < 0
            // path (calling thread), and the timeout work item (utility queue).
            // The lock covers only the test-and-set; resume is called outside it.
            let resumeLock = NSLock()
            var resumed = false
            func claimResume() -> Bool {
                resumeLock.lock()
                defer { resumeLock.unlock() }
                if resumed { return false }
                resumed = true
                return true
            }

            // Lines are also kept here so a timed-out command can still report
            // the output it produced before the deadline.
            let lineLock = NSLock()
            var collectedLines: [String] = []
            var timeoutWork: DispatchWorkItem?

            let pid = ISHShellExecutor.executeExecutable(
                "/bin/sh",
                arguments: nil,
                environment: nil,
                stdinData: stdinData,
                fsContext: fsContext,
                lineCallback: { line, _ in
                    lineLock.lock()
                    collectedLines.append(line)
                    lineLock.unlock()
                    onLine?(line)
                },
                completion: { result in
                    guard claimResume() else { return }
                    timeoutWork?.cancel()

                    var output = result.output
                    let errOutput = result.errorOutput
                    if !errOutput.isEmpty {
                        output += (output.isEmpty ? "" : "\n") + errOutput
                    }
                    let exitCode = Int32(result.exitCode)
                    if exitCode != 0 {
                        output = LinuxShellExecutor.appendingExitCode(output, code: exitCode)
                    }
                    if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        output = "(command completed with no output)"
                    }
                    continuation.resume(returning: LinuxCommandResult(output: output,
                                                                     exitCode: exitCode,
                                                                     timedOut: false))
                }
            )

            if pid < 0 {
                guard claimResume() else { return }
                timeoutWork?.cancel()
                let message: String
                switch ISHShellExecutorError(rawValue: Int(pid)) {
                case .processCreationFailed:
                    message = "Failed to create process"
                case .execFailed:
                    message = "Failed to execute command"
                case .timeout:
                    message = "Command timed out"
                case .cancelled:
                    message = "Command cancelled"
                default:
                    message = "Execution error (code: \(pid))"
                }
                NSLog("[PokiLinux] ISHShellExecutor failed: %@ (pid=%d)", message, pid)
                continuation.resume(returning: LinuxCommandResult(output: "Error: \(message)",
                                                                 exitCode: -1,
                                                                 timedOut: false))
                return
            }

            onSpawn?(Int32(pid))

            guard effectiveTimeout > 0 else { return }

            // Timeout safety net: reap the whole process group, then release the
            // execution context ourselves. finalizeTimedOutPid is safe to call
            // after the kill and is a no-op if the command already finalised.
            let work = DispatchWorkItem {
                guard claimResume() else { return }
                ISHShellExecutor.killProcessGroup(pid)
                ISHShellExecutor.finalizeTimedOutPid(pid)

                lineLock.lock()
                let partial = collectedLines.joined(separator: "\n")
                lineLock.unlock()
                var output = partial
                if !output.isEmpty { output += "\n" }
                output += "(command timed out after \(LinuxShellExecutor.formatSeconds(effectiveTimeout))s)"

                NSLog("[PokiLinux] command timed out after %.0fs — killed process group pid=%d",
                      effectiveTimeout, pid)
                continuation.resume(returning: LinuxCommandResult(output: output,
                                                                 exitCode: -1,
                                                                 timedOut: true))
            }
            timeoutWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + effectiveTimeout, execute: work)
        }
    }

    // MARK: - Helpers

    /// Appends `(exit code: N)` on its own line.
    static func appendingExitCode(_ output: String, code: Int32) -> String {
        let note = "(exit code: \(code))"
        if output.isEmpty { return note }
        return output + "\n" + note
    }

    private static func formatSeconds(_ seconds: TimeInterval) -> String {
        if seconds == seconds.rounded() { return String(Int(seconds)) }
        return String(format: "%.1f", seconds)
    }
}
