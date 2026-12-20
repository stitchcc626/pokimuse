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
        // The guard prelude runs in this shell before the command; the subshell below
        // inherits the mv/rm/rmdir shell functions. Exports keep the guest root uid 0 env.
        let prelude = bucketRootGuardPrelude()
        return "export HOME=/root USER=root LOGNAME=root; export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/bin; umask 022\n"
            + prelude + "\n"
            + "mkdir -p /var/poki >/dev/null 2>&1; cd /var/poki/workspace 2>/dev/null || cd /root\n({ exec 0</dev/null; } 2>/dev/null || true; \(command)\n)\n"
    }
    /// Protected bucket roots that guest mv/rm/rmdir must not remove or move away.
    static let protectedBucketRoots = [
        "/var/poki",
        "/var/poki/workspace",
        "/var/poki/app",
        "/var/poki/files",
        "/var/poki/shared",
        "/var/poki/system"
    ]

    /// Shell prelude installed before every guest command. It wraps mv, rm and rmdir so
    /// typical shell invocations cannot remove or move away a protected bucket root
    /// (the root itself, with any number of trailing slashes or /.). Files and directories
    /// inside a bucket remain fully writable and deletable. Relative paths, direct syscalls,
    /// or programs calling unlinkat(2)/rename(2) themselves are outside what a shell function
    /// can intercept; the kernel-level boundary is the host-side bucket mapping and the
    /// symlink/traversal checks in PokiFsRouter and MuseSandboxTools.
    static func bucketRootGuardPrelude() -> String {
        """
        __poki_protected_root() {
          __poki_p="$1"
          while [ "$__poki_p" != "/" ]; do
            case "$__poki_p" in
              */) __poki_p="${__poki_p%/}" ;;
              */.) __poki_p="${__poki_p%/.}" ;;
              *) break ;;
            esac
          done
          case "$__poki_p" in
            /var/poki|/var/poki/workspace|/var/poki/app|/var/poki/files|/var/poki/shared|/var/poki/system) return 0 ;;
          esac
          return 1
        }
        __poki_guard_remove() {
          __poki_cmd="$1"; shift
          for __poki_arg in "$@"; do
            case "$__poki_arg" in
              --) continue ;;
              -*) continue ;;
            esac
            if __poki_protected_root "$__poki_arg"; then
              printf 'Error: refusing to %s protected sandbox root "%s"; operate on files inside the bucket instead.\\n' "$__poki_cmd" "$__poki_arg" >&2
              return 1
            fi
          done
          return 0
        }
        __poki_guard_mv() {
          __poki_total=$#
          __poki_idx=0
          __poki_saw_t=0
          __poki_skip=0
          for __poki_arg in "$@"; do
            __poki_idx=$((__poki_idx + 1))
            if [ "$__poki_skip" -eq 1 ]; then __poki_skip=0; continue; fi
            case "$__poki_arg" in
              -t|--target-directory) __poki_saw_t=1; __poki_skip=1; continue ;;
              --target-directory=*) __poki_saw_t=1; continue ;;
              --) continue ;;
              -*) continue ;;
            esac
            if [ "$__poki_saw_t" -eq 0 ] && [ "$__poki_idx" -eq "$__poki_total" ] && [ "$__poki_total" -ge 2 ]; then
              continue
            fi
            if __poki_protected_root "$__poki_arg"; then
              printf 'Error: refusing to mv protected sandbox root "%s"; move files inside the bucket instead.\\n' "$__poki_arg" >&2
              return 1
            fi
          done
          return 0
        }
        mv() { __poki_guard_mv "$@" || return 1; command mv "$@"; }
        rm() { __poki_guard_remove rm "$@" || return 1; command rm "$@"; }
        rmdir() { __poki_guard_remove rmdir "$@" || return 1; command rmdir "$@"; }
        """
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
                                                                     timedOut: false,
                                                                     failure: nil))
                }
            )

            if pid < 0 {
                guard claimResume() else { return }
                timeoutWork?.cancel()
                let message: String
                let failure: LinuxShellFailureKind
                switch ISHShellExecutorError(rawValue: Int(pid)) {
                case .processCreationFailed:
                    message = "Failed to create process"
                    failure = .processCreationFailed
                case .execFailed:
                    message = "Failed to execute command"
                    failure = .execFailed
                case .timeout:
                    message = "Command timed out"
                    failure = .timeout
                case .cancelled:
                    message = "Command cancelled"
                    failure = .cancelled
                default:
                    message = "Execution error (code: \(pid))"
                    failure = .unknown
                }
                NSLog("[PokiLinux] ISHShellExecutor failed: %@ (pid=%d)", message, pid)
                continuation.resume(returning: LinuxCommandResult(output: "Error: \(message)",
                                                                 exitCode: -1,
                                                                 timedOut: false,
                                                                 failure: failure))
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
                                                                 timedOut: true,
                                                                 failure: .timeout))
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
