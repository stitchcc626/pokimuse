import Foundation
import XCTest
@testable import Poki

@MainActor
final class MuseSandboxRuntimeTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_000_000)

    private func makeRuntime(readiness: MuseSandboxReadiness = .ready) -> MuseSandboxRuntime {
        MuseSandboxRuntime(readiness: readiness)
    }

    // MARK: - 1. Immediate activity start

    func testStartActivitySetsActivityAndAppendsHeaderImmediately() {
        let runtime = makeRuntime()
        let start = baseDate

        let token = runtime.startActivity(title: "  Plan   next  ", toolName: "shell_execute", at: start)

        let activity = runtime.activity
        XCTAssertEqual(activity?.token, token)
        XCTAssertEqual(activity?.toolName, "shell_execute")
        XCTAssertEqual(activity?.title, "Plan   next")
        XCTAssertEqual(activity?.startedAt, start)
        XCTAssertEqual(runtime.activityTitle, "Plan   next")
        XCTAssertEqual(runtime.lines.count, 1)
        XCTAssertEqual(runtime.lines[0].kind, .info)
        XCTAssertEqual(runtime.lines[0].token, token)
        XCTAssertEqual(runtime.lines[0].text, "● Plan   next · shell_execute")
        XCTAssertEqual(runtime.lines[0].at, start)
    }

    func testStartActivityNormalizesBlankAndLongTitles() {
        let runtime = makeRuntime()

        let blankToken = runtime.startActivity(title: " \n\r\t ", toolName: "file_read", at: baseDate)
        XCTAssertEqual(runtime.activity?.token, blankToken)
        XCTAssertEqual(runtime.activity?.title, "file_read")
        XCTAssertEqual(runtime.lines.last?.text, "● file_read · file_read")
        XCTAssertEqual(runtime.lines.last?.token, blankToken)

        let longTitle = String(repeating: "a", count: 100)
        let longToken = runtime.startActivity(title: longTitle, toolName: "file_edit", at: baseDate)
        XCTAssertEqual(runtime.activity?.token, longToken)
        XCTAssertNotEqual(longToken, blankToken)
        XCTAssertEqual(runtime.activity?.title, String(repeating: "a", count: 80) + "…")
        XCTAssertEqual(runtime.lines.last?.text, "● " + String(repeating: "a", count: 80) + "… · file_edit")
    }

    // MARK: - 2. Real-time streaming and finish/exit lines

    func testStreamingAppendsCommandAndOutputInOrderThenSuccessOnFinish() {
        let runtime = makeRuntime()
        let start = baseDate
        let token = runtime.startActivity(title: "Build project", toolName: "shell_execute", at: start)

        runtime.appendCommand(token: token, command: "swift build 2>&1", at: start.addingTimeInterval(0.2))
        XCTAssertEqual(runtime.lines.count, 2)
        XCTAssertEqual(runtime.lines[1].kind, .command)
        XCTAssertEqual(runtime.lines[1].token, token)
        XCTAssertEqual(runtime.lines[1].text, "$ swift build 2>&1")

        runtime.appendOutput(token: token, line: "Compiling Poki", at: start.addingTimeInterval(0.5))
        runtime.appendOutput(token: token, line: "Build complete", at: start.addingTimeInterval(3.0))
        XCTAssertEqual(runtime.lines.count, 4)
        XCTAssertEqual(runtime.lines[2].kind, .output)
        XCTAssertEqual(runtime.lines[2].text, "Compiling Poki")
        XCTAssertEqual(runtime.lines[3].kind, .output)
        XCTAssertEqual(runtime.lines[3].text, "Build complete")
        XCTAssertEqual(runtime.lines[2].token, token)
        XCTAssertEqual(runtime.lines[3].token, token)

        runtime.finishActivity(token: token, failed: false, at: start.addingTimeInterval(3.4))
        XCTAssertNil(runtime.activity)
        XCTAssertNil(runtime.activityTitle)
        XCTAssertEqual(runtime.lines.count, 5)
        XCTAssertEqual(runtime.lines[4].kind, .success)
        XCTAssertEqual(runtime.lines[4].token, token)
        XCTAssertEqual(runtime.lines[4].text, "✓ Build project · 3s")
        XCTAssertEqual(runtime.lines.map(\.kind), [.info, .command, .output, .output, .success])
    }

    func testFinishActivityFailureProducesErrorLine() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "Write file", toolName: "file_write", at: baseDate)

        runtime.finishActivity(token: token, failed: true, at: baseDate.addingTimeInterval(1.9))

        XCTAssertNil(runtime.activity)
        XCTAssertEqual(runtime.lines.last?.kind, .error)
        XCTAssertEqual(runtime.lines.last?.text, "✗ Write file · 1s")
        XCTAssertEqual(runtime.lines.last?.token, token)
    }

    func testAppendExitDistinguishesSuccessFailureAndTimeout() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "Run", toolName: "shell_execute", at: baseDate)

        runtime.appendExit(token: token, exitCode: 0, timedOut: false, duration: 2.4, at: baseDate)
        XCTAssertEqual(runtime.lines.last?.kind, .info)
        XCTAssertEqual(runtime.lines.last?.text, "(exit 0 · 2s)")
        XCTAssertEqual(runtime.lines.last?.token, token)

        runtime.appendExit(token: token, exitCode: 1, timedOut: false, duration: 0.2, at: baseDate)
        XCTAssertEqual(runtime.lines.last?.kind, .error)
        XCTAssertEqual(runtime.lines.last?.text, "(exit 1 · 0s)")

        runtime.appendExit(token: token, exitCode: 0, timedOut: true, duration: 30.0, at: baseDate)
        XCTAssertEqual(runtime.lines.last?.kind, .error)
        XCTAssertEqual(runtime.lines.last?.text, "(timed out · 30s)")
        XCTAssertEqual(runtime.lines.last?.token, token)
        XCTAssertEqual(runtime.activity?.token, token, "Exit lines must not clear the live activity")
    }

    // MARK: - 3. UUID token isolation

    func testStaleTokenCannotClearOrFinishNewerActivity() {
        let runtime = makeRuntime()
        let tokenA = runtime.startActivity(title: "Task A", toolName: "shell_execute", at: baseDate)
        let tokenB = runtime.startActivity(title: "Task B", toolName: "file_read", at: baseDate.addingTimeInterval(1))
        XCTAssertNotEqual(tokenA, tokenB)
        XCTAssertEqual(runtime.activity?.token, tokenB)
        XCTAssertEqual(runtime.activity?.title, "Task B")
        let lineCountAfterB = runtime.lines.count

        runtime.clearActivity(token: tokenA)
        XCTAssertEqual(runtime.activity?.token, tokenB)
        XCTAssertEqual(runtime.activity?.title, "Task B")
        XCTAssertEqual(runtime.activity?.toolName, "file_read")

        runtime.finishActivity(token: tokenA, failed: false, at: baseDate.addingTimeInterval(5))
        XCTAssertEqual(runtime.activity?.token, tokenB)
        XCTAssertEqual(runtime.activity?.title, "Task B")
        XCTAssertEqual(runtime.lines.count, lineCountAfterB, "Stale finish must not append a line")

        runtime.appendOutput(token: tokenA, line: "old output", at: baseDate.addingTimeInterval(6))
        XCTAssertEqual(runtime.activity?.token, tokenB)
        XCTAssertEqual(runtime.activity?.title, "Task B")
        XCTAssertEqual(runtime.lines.last?.text, "old output")
        XCTAssertEqual(runtime.lines.last?.token, tokenA)

        runtime.finishActivity(token: tokenB, failed: false, at: baseDate.addingTimeInterval(4))
        XCTAssertNil(runtime.activity)
        XCTAssertEqual(runtime.lines.last?.kind, .success)
        XCTAssertEqual(runtime.lines.last?.text, "✓ Task B · 3s")
        XCTAssertEqual(runtime.lines.last?.token, tokenB)
    }

    func testMatchingTokenClearsActivity() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "Task C", toolName: "file_write", at: baseDate)
        let linesBefore = runtime.lines.count

        runtime.clearActivity(token: token)

        XCTAssertNil(runtime.activity)
        XCTAssertNil(runtime.activityTitle)
        XCTAssertEqual(runtime.lines.count, linesBefore)
    }

    // MARK: - 4. resetForStop

    func testResetForStopClearsActivityKeepsLinesAndAllowsRestart() {
        let runtime = makeRuntime()
        let oldToken = runtime.startActivity(title: "Long task", toolName: "shell_execute", at: baseDate)
        runtime.appendCommand(token: oldToken, command: "ls", at: baseDate)
        runtime.appendOutput(token: oldToken, line: "file.txt", at: baseDate)
        let linesBefore = runtime.lines

        runtime.resetForStop()

        XCTAssertNil(runtime.activity)
        XCTAssertNil(runtime.activityTitle)
        XCTAssertEqual(runtime.lines, linesBefore)
        XCTAssertEqual(runtime.lines.map(\.text), ["● Long task · shell_execute", "$ ls", "file.txt"])

        let newToken = runtime.startActivity(title: "Fresh task", toolName: "file_read", at: baseDate.addingTimeInterval(10))
        XCTAssertNotEqual(newToken, oldToken)
        XCTAssertEqual(runtime.activity?.token, newToken)
        XCTAssertEqual(runtime.activity?.title, "Fresh task")
        XCTAssertEqual(runtime.lines.count, linesBefore.count + 1)
        XCTAssertEqual(runtime.lines.last?.text, "● Fresh task · file_read")

        runtime.finishActivity(token: oldToken, at: baseDate.addingTimeInterval(12))
        XCTAssertEqual(runtime.activity?.token, newToken, "Pre-stop token must not finish the restarted activity")
    }

    // MARK: - 5. Terminal open requests

    func testRequestTerminalOpenInvokesClosureAndCountsEachRequest() {
        let runtime = makeRuntime()
        XCTAssertEqual(runtime.terminalOpenRequestCount, 0)
        var opens = 0

        runtime.requestTerminalOpen(via: { opens += 1 })
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(runtime.terminalOpenRequestCount, 1)

        runtime.requestTerminalOpen(via: { opens += 1 })
        XCTAssertEqual(opens, 2)
        XCTAssertEqual(runtime.terminalOpenRequestCount, 2)
    }

    func testRequestTerminalOpenAcceptsNilClosure() {
        let runtime = makeRuntime()

        runtime.requestTerminalOpen(via: nil)
        runtime.requestTerminalOpen(via: nil)

        XCTAssertEqual(runtime.terminalOpenRequestCount, 2)
        XCTAssertTrue(runtime.lines.isEmpty)
        XCTAssertNil(runtime.activity)
    }

    func testStatusBarAndTerminalButtonShareSameOpenAction() {
        let runtime = makeRuntime()
        var openedTerminal = 0
        let openTerminal: () -> Void = { openedTerminal += 1 }

        // Both the whole status pill and the terminal button route through commandAction.
        runtime.requestTerminalOpen(via: openTerminal) // status bar main button
        runtime.requestTerminalOpen(via: openTerminal) // terminal icon button

        XCTAssertEqual(openedTerminal, 2)
        XCTAssertEqual(runtime.terminalOpenRequestCount, 2)
    }

    // MARK: - 6. Line bounding and sanitization

    func testAppendOutputTruncatesLongLinesAndIgnoresBlankLines() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "Echo", toolName: "shell_execute", at: baseDate)
        let lineCountAfterStart = runtime.lines.count

        for blank in ["", "   ", "\n", "\r\n\t \n"] {
            runtime.appendOutput(token: token, line: blank, at: baseDate)
        }
        XCTAssertEqual(runtime.lines.count, lineCountAfterStart, "Blank/whitespace-only output must be ignored")

        let longRaw = String(repeating: "x", count: MuseSandboxRuntime.maxLineCharacters + 25)
        runtime.appendOutput(token: token, line: longRaw, at: baseDate)

        let output = runtime.lines.last
        XCTAssertEqual(output?.kind, .output)
        XCTAssertEqual(output?.token, token)
        XCTAssertEqual(output?.text.count, MuseSandboxRuntime.maxLineCharacters + 1)
        XCTAssertTrue(output?.text.hasSuffix("…") == true)
        XCTAssertEqual(output?.text, String(repeating: "x", count: MuseSandboxRuntime.maxLineCharacters) + "…")
    }

    func testSanitizeNormalizesLineEndingsAndTruncates() {
        XCTAssertEqual(MuseSandboxRuntime.sanitize("a\r\nb\rc\nd"), "a\nb\nc\nd")
        XCTAssertEqual(MuseSandboxRuntime.sanitize("plain"), "plain")
        XCTAssertEqual(MuseSandboxRuntime.sanitize("  padded  "), "  padded  ")

        let oversized = String(repeating: "y", count: MuseSandboxRuntime.maxLineCharacters + 10)
        let bounded = MuseSandboxRuntime.sanitize(oversized)
        XCTAssertEqual(bounded.count, MuseSandboxRuntime.maxLineCharacters + 1)
        XCTAssertEqual(bounded, String(repeating: "y", count: MuseSandboxRuntime.maxLineCharacters) + "…")

        let runtime = makeRuntime()
        runtime.appendCommand(token: nil, command: "echo a\r\nb", at: baseDate)
        XCTAssertEqual(runtime.lines.last?.text, "$ echo a\nb")
        runtime.appendOutput(token: nil, line: "row1\r\nrow2\rrow3", at: baseDate)
        XCTAssertEqual(runtime.lines.last?.text, "row1\nrow2\nrow3")
        runtime.appendInfo("note\r\nnext", at: baseDate)
        XCTAssertEqual(runtime.lines.last?.text, "note\nnext")
        runtime.appendError("boom\r\nstack", at: baseDate)
        XCTAssertEqual(runtime.lines.last?.text, "boom\nstack")
    }

    func testTerminalRetainsOnlyLastMaxLines() {
        let runtime = makeRuntime()
        let total = MuseSandboxRuntime.maxTerminalLines + 10

        for index in 0..<total {
            runtime.appendOutput(token: nil, line: "line-\(index)", at: baseDate)
        }

        XCTAssertEqual(runtime.lines.count, MuseSandboxRuntime.maxTerminalLines)
        XCTAssertEqual(runtime.lines.first?.text, "line-10")
        XCTAssertEqual(runtime.lines.last?.text, "line-\(total - 1)")
        XCTAssertEqual(runtime.lines.dropFirst().first?.text, "line-11")
    }

    // MARK: - 7. Readiness injection and terminal clear

    func testInitPreservesInjectedReadiness() {
        XCTAssertEqual(makeRuntime(readiness: .notInstalled).readiness, .notInstalled)
        XCTAssertEqual(makeRuntime(readiness: .rootfsInstalled).readiness, .rootfsInstalled)
        XCTAssertEqual(makeRuntime(readiness: .ready).readiness, .ready)
    }

    func testResolvedReadinessHonorsMissingOrResetRootfs() {
        XCTAssertEqual(MuseSandboxRuntime.resolvedReadiness(prepared: true, rootfsInstalled: true, didResetWhileBooted: false), .ready)
        XCTAssertEqual(MuseSandboxRuntime.resolvedReadiness(prepared: false, rootfsInstalled: true, didResetWhileBooted: false), .rootfsInstalled)
        XCTAssertEqual(MuseSandboxRuntime.resolvedReadiness(prepared: false, rootfsInstalled: false, didResetWhileBooted: false), .notInstalled)
        XCTAssertEqual(MuseSandboxRuntime.resolvedReadiness(prepared: true, rootfsInstalled: true, didResetWhileBooted: true), .notInstalled,
                       "A reset while booted must not report ready until the app relaunches")
        XCTAssertEqual(MuseSandboxRuntime.resolvedReadiness(prepared: true, rootfsInstalled: false, didResetWhileBooted: false), .notInstalled)
    }

    func testClearTerminalClearsLinesWithoutAffectingActivity() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "Inspect", toolName: "shell_execute", at: baseDate)
        runtime.appendCommand(token: token, command: "pwd", at: baseDate)
        runtime.appendOutput(token: token, line: "/var/poki/workspace", at: baseDate)
        XCTAssertEqual(runtime.lines.count, 3)

        runtime.clearTerminal()

        XCTAssertTrue(runtime.lines.isEmpty)
        XCTAssertEqual(runtime.activity?.token, token)
        XCTAssertEqual(runtime.activity?.title, "Inspect")
        XCTAssertEqual(runtime.activity?.toolName, "shell_execute")
        XCTAssertEqual(runtime.activity?.startedAt, baseDate)
        XCTAssertEqual(runtime.readiness, .ready)

        runtime.appendOutput(token: token, line: "after clear", at: baseDate)
        XCTAssertEqual(runtime.lines.count, 1)
        XCTAssertEqual(runtime.lines[0].text, "after clear")

        runtime.finishActivity(token: token, failed: false, at: baseDate.addingTimeInterval(2))
        XCTAssertNil(runtime.activity)
        XCTAssertEqual(runtime.lines.count, 2)
        XCTAssertEqual(runtime.lines.last?.text, "✓ Inspect · 2s")
    }
}
