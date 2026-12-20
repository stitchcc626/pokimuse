// MuseSandboxTimelineTests.swift — pokimuse
// Unit tests for the Muse process timeline model: thinking/command interleaving order, thinking
// delta aggregation and 499/1K count formatting, command title/command/output extraction, live
// and final durations, stale-token isolation, retention/bounds, expansion/summary helpers and
// manual commands. No SwiftUI rendering is required.
import XCTest
@testable import Poki

@MainActor
final class MuseSandboxTimelineTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_000_000)

    private func makeRuntime() -> MuseSandboxRuntime {
        MuseSandboxRuntime(readiness: .ready)
    }

    private func at(_ seconds: TimeInterval) -> Date {
        baseDate.addingTimeInterval(seconds)
    }

    // MARK: - Ordering

    func testThinkingAndCommandsInterleaveInTrueOrder() {
        let runtime = makeRuntime()
        let thinkToken = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: thinkToken, delta: "先检查状态", at: at(0))
        runtime.endThinking(token: thinkToken, at: at(1))

        let cmdToken = runtime.startActivity(title: "再次检查构建任务与 selfcheck 状态",
                                             toolName: "shell_execute",
                                             command: "xcodebuild -list",
                                             arguments: "{\"command\":\"xcodebuild -list\"}",
                                             at: at(1.5))
        runtime.appendCommand(token: cmdToken, command: "xcodebuild -list", at: at(1.5))
        runtime.appendOutput(token: cmdToken, line: "Information about project", at: at(2))
        runtime.finishActivity(token: cmdToken, failed: false, at: at(25.5))

        // Same run token, but a command card now sits last: a new thinking card must be inserted.
        runtime.appendThinking(token: thinkToken, delta: "构建完成，继续验证", at: at(26))
        runtime.endThinking(token: thinkToken, at: at(27))

        XCTAssertEqual(runtime.timeline.map(\.kind), [.thinking, .command, .thinking])
        XCTAssertEqual(runtime.timeline[0].thinkingText, "先检查状态")
        XCTAssertEqual(runtime.timeline[0].title, "深度思考")
        XCTAssertEqual(runtime.timeline[0].displayDuration(now: at(100)), "1s")
        XCTAssertEqual(runtime.timeline[1].title, "再次检查构建任务与 selfcheck 状态")
        XCTAssertEqual(runtime.timeline[1].command, "xcodebuild -list")
        XCTAssertEqual(runtime.timeline[1].output, "Information about project")
        XCTAssertEqual(runtime.timeline[1].displayDuration, "24s")
        XCTAssertEqual(runtime.timeline[2].thinkingText, "构建完成，继续验证")
        XCTAssertNotEqual(runtime.timeline[2].id, runtime.timeline[0].id)
        XCTAssertNil(runtime.activity)
    }

    // MARK: - Thinking aggregation and count labels

    func testConsecutiveThinkingDeltasMergeIntoOneCardAndFormatCounts() {
        let runtime = makeRuntime()
        let token = runtime.startThinking(at: at(0))

        runtime.appendThinking(token: token, delta: String(repeating: "思", count: 200), at: at(0))
        runtime.appendThinking(token: token, delta: String(repeating: "考", count: 299), at: at(0.5))
        runtime.appendThinking(token: token, delta: "", at: at(0.6))

        XCTAssertEqual(runtime.timeline.count, 1)
        let first = runtime.timeline[0]
        XCTAssertEqual(first.kind, .thinking)
        XCTAssertEqual(first.count, 499)
        XCTAssertEqual(first.countLabel, "499")
        XCTAssertEqual(first.thinkingText, String(repeating: "思", count: 200) + String(repeating: "考", count: 299))
        XCTAssertTrue(first.isRunning)
        runtime.endThinking(token: token, at: at(1))
        XCTAssertFalse(runtime.timeline[0].isRunning)
        XCTAssertEqual(runtime.timeline[0].displayDuration(now: at(500)), "1s")

        // A thinking delta after a command finishes opens a separate thinking card.
        let cmd = runtime.startActivity(title: "运行测试", toolName: "shell_execute", command: "pytest", at: at(2))
        runtime.finishActivity(token: cmd, at: at(3))
        runtime.appendThinking(token: token, delta: String(repeating: "a", count: 1000), at: at(4))
        runtime.appendThinking(token: token, delta: String(repeating: "b", count: 499), at: at(4.5))

        XCTAssertEqual(runtime.timeline.map(\.kind), [.thinking, .command, .thinking])
        XCTAssertEqual(runtime.timeline[2].count, 1499)
        XCTAssertEqual(runtime.timeline[2].countLabel, "1K")
        XCTAssertEqual(runtime.timeline[0].countLabel, "499")
    }

    func testFormatCountUsesExactBelowThousandAndKAbbreviation() {
        XCTAssertEqual(MuseSandboxTimelineItem.formatCount(0), "0")
        XCTAssertEqual(MuseSandboxTimelineItem.formatCount(1), "1")
        XCTAssertEqual(MuseSandboxTimelineItem.formatCount(499), "499")
        XCTAssertEqual(MuseSandboxTimelineItem.formatCount(999), "999")
        XCTAssertEqual(MuseSandboxTimelineItem.formatCount(1000), "1K")
        XCTAssertEqual(MuseSandboxTimelineItem.formatCount(1499), "1K")
        XCTAssertEqual(MuseSandboxTimelineItem.formatCount(2000), "2K")
        XCTAssertEqual(MuseSandboxTimelineItem.formatCount(-3), "0")
    }

    // MARK: - Command extraction

    func testCommandCardContentExtractsShellCommandAndCompactsOtherTools() {
        let shell = MuseSandboxRuntime.commandCardContent(
            toolName: "shell_execute",
            arguments: ["command": "swift build 2>&1", "tool_title": "再次检查构建任务", "timeout": 120])
        XCTAssertEqual(shell.command, "swift build 2>&1")
        XCTAssertTrue(shell.argumentsText.contains("swift build 2>&1"))
        XCTAssertTrue(shell.argumentsText.contains("tool_title"))

        let read = MuseSandboxRuntime.commandCardContent(
            toolName: "file_read",
            arguments: ["path": "/var/poki/workspace/a.py", "offset": 10])
        XCTAssertEqual(read.command, "file_read offset=10 path=/var/poki/workspace/a.py")
        XCTAssertTrue(read.argumentsText.contains("/var/poki/workspace/a.py"))

        let empty = MuseSandboxRuntime.commandCardContent(toolName: "file_read", arguments: [:])
        XCTAssertEqual(empty.command, "file_read")
        XCTAssertEqual(empty.argumentsText, "")

        let whitespace = MuseSandboxRuntime.commandCardContent(
            toolName: "shell_execute", arguments: ["command": "  \n "])
        XCTAssertTrue(whitespace.command.hasPrefix("shell_execute"))
    }

    // MARK: - Durations and persistence

    func testCommandCardRunningDurationTicksAndFreezesAtFinalDuration() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "运行测试并收集输出", toolName: "shell_execute",
                                          command: "xcodebuild test", arguments: "{}", at: at(0))
        XCTAssertEqual(runtime.timeline.count, 1)
        let running = runtime.timeline[0]
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(running.duration(now: at(5.7)), 5.7, accuracy: 0.0001)
        XCTAssertEqual(running.displayDuration(now: at(5.7)), "5s")
        XCTAssertEqual(running.displayDuration(now: at(9.9)), "9s")
        XCTAssertNil(running.endedAt)

        runtime.finishActivity(token: token, failed: false, at: at(24))
        XCTAssertNil(runtime.activity)
        let finished = runtime.timeline[0]
        XCTAssertFalse(finished.isRunning)
        XCTAssertEqual(finished.endedAt, at(24))
        XCTAssertEqual(finished.displayDuration(now: at(24)), "24s")
        XCTAssertEqual(finished.displayDuration(now: at(9999)), "24s")
        XCTAssertFalse(finished.failed)
        XCTAssertFalse(runtime.timeline.isEmpty, "Finished cards stay in the timeline")
    }

    func testFailureStateAndOutputAreKeptOnFinishedCard() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "写入文件", toolName: "file_write",
                                          command: "file_write content=… path=/var/poki/workspace/a.py",
                                          arguments: "{\"path\":\"/var/poki/workspace/a.py\"}", at: at(0))
        runtime.appendOutput(token: token, line: "line one", at: at(0.5))
        runtime.appendOutput(token: token, line: "   ", at: at(0.6))
        runtime.appendOutput(token: token, line: "line two", at: at(0.7))
        runtime.finishActivity(token: token, failed: true, at: at(2.2))

        let card = runtime.timeline[0]
        XCTAssertTrue(card.failed)
        XCTAssertEqual(card.output, "line one\nline two")
        XCTAssertEqual(card.displayDuration(now: at(50)), "2s")
        XCTAssertEqual(card.toolName, "file_write")
        XCTAssertTrue(card.arguments.contains("/var/poki/workspace/a.py"))
    }

    // MARK: - Token isolation

    func testStaleThinkingTokenCannotAppendOrEndNewRun() {
        let runtime = makeRuntime()
        let oldToken = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: oldToken, delta: "旧思考", at: at(0))
        XCTAssertTrue(runtime.timeline.last?.isRunning == true)

        let newToken = runtime.startThinking(at: at(1))
        XCTAssertNotEqual(oldToken, newToken)
        XCTAssertFalse(runtime.timeline[0].isRunning, "Starting a new run closes the previous thinking card")
        XCTAssertEqual(runtime.timeline[0].displayDuration(now: at(100)), "1s")

        runtime.appendThinking(token: oldToken, delta: "stale", at: at(2))
        runtime.endThinking(token: oldToken, at: at(2))
        XCTAssertEqual(runtime.timeline.count, 1, "Stale delta must not create a card")

        runtime.appendThinking(token: newToken, delta: "新思考", at: at(3))
        runtime.appendThinking(token: oldToken, delta: "more stale", at: at(3.5))
        XCTAssertEqual(runtime.timeline.count, 2)
        XCTAssertEqual(runtime.timeline.last?.thinkingText, "新思考")
        XCTAssertTrue(runtime.timeline.last?.isRunning == true, "Stale end must not close the new thinking card")
        runtime.endThinking(token: newToken, at: at(4))
        XCTAssertFalse(runtime.timeline.last?.isRunning == true)
        XCTAssertEqual(runtime.timeline.last?.displayDuration(now: at(200)), "1s")
    }

    func testOldCommandFinishAndOutputOnlyTouchOldCard() {
        let runtime = makeRuntime()
        let tokenA = runtime.startActivity(title: "Task A", toolName: "shell_execute", command: "echo a", at: at(0))
        let tokenB = runtime.startActivity(title: "Task B", toolName: "file_read", command: "file_read path=b", at: at(1))

        runtime.appendOutput(token: tokenA, line: "old output", at: at(1.5))
        XCTAssertEqual(runtime.timeline[0].output, "old output")
        XCTAssertEqual(runtime.timeline[1].output, "")

        runtime.finishActivity(token: tokenA, failed: false, at: at(2))
        XCTAssertEqual(runtime.activity?.token, tokenB, "Stale finish must not clear the newer activity")
        XCTAssertEqual(runtime.timeline[1].title, "Task B")
        XCTAssertTrue(runtime.timeline[1].isRunning)
        XCTAssertFalse(runtime.timeline[0].isRunning)
        XCTAssertEqual(runtime.timeline[0].displayDuration(now: at(100)), "2s")

        runtime.finishActivity(token: tokenB, failed: false, at: at(4))
        XCTAssertNil(runtime.activity)
        XCTAssertEqual(runtime.timeline[1].displayDuration(now: at(100)), "3s")

        runtime.finishActivity(token: tokenA, failed: true, at: at(99))
        XCTAssertEqual(runtime.timeline[0].displayDuration(now: at(500)), "2s", "Repeated stale finish must not rewrite a finished card")
        XCTAssertFalse(runtime.timeline[0].failed)
    }

    // MARK: - Retention, clearing, bounds

    func testTimelineSurvivesNewTaskStopAndTerminalClear() {
        let runtime = makeRuntime()
        let firstThink = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: firstThink, delta: "第一轮思考", at: at(0))
        runtime.endThinking(token: firstThink, at: at(1))
        let first = runtime.startActivity(title: "第一轮命令", toolName: "shell_execute", command: "ls", at: at(1))
        runtime.finishActivity(token: first, at: at(2))
        XCTAssertEqual(runtime.timeline.count, 2)

        // New user task/run: history is kept.
        let secondThink = runtime.startThinking(at: at(10))
        runtime.appendThinking(token: secondThink, delta: "第二轮思考", at: at(10))
        runtime.endThinking(token: secondThink, at: at(11))
        let second = runtime.startActivity(title: "第二轮命令", toolName: "shell_execute", command: "pwd", at: at(11))
        XCTAssertEqual(runtime.timeline.count, 4)
        XCTAssertEqual(runtime.timeline.map(\.title), ["深度思考", "第一轮命令", "深度思考", "第二轮命令"])

        // Stop finalizes running cards but keeps history.
        runtime.resetForStop(at: at(15))
        XCTAssertNil(runtime.activity)
        XCTAssertEqual(runtime.timeline.count, 4)
        XCTAssertFalse(runtime.timeline.last!.isRunning)
        XCTAssertEqual(runtime.timeline.last!.displayDuration(now: at(100)), "4s")

        // Default terminal clear keeps timeline; explicit flag clears both.
        runtime.clearTerminal()
        XCTAssertTrue(runtime.lines.isEmpty)
        XCTAssertEqual(runtime.timeline.count, 4)
        runtime.clearTerminal(includingTimeline: true)
        XCTAssertTrue(runtime.timeline.isEmpty)
        XCTAssertTrue(runtime.lines.isEmpty)

        // Old token after clear cannot resurrect a thinking card.
        runtime.appendThinking(token: secondThink, delta: "ghost", at: at(20))
        XCTAssertTrue(runtime.timeline.isEmpty)
    }

    func testTimelineIsBoundedToNewestItems() {
        let runtime = makeRuntime()
        let total = MuseSandboxRuntime.maxTimelineItems + 15
        for index in 0..<total {
            let start = at(Double(index))
            let token = runtime.startActivity(title: "cmd-\(index)", toolName: "shell_execute",
                                              command: "echo \(index)", at: start)
            runtime.finishActivity(token: token, at: start.addingTimeInterval(0.5))
        }
        XCTAssertEqual(runtime.timeline.count, MuseSandboxRuntime.maxTimelineItems)
        XCTAssertEqual(runtime.timeline.first?.title, "cmd-15")
        XCTAssertEqual(runtime.timeline.last?.title, "cmd-\(total - 1)")
    }

    func testThinkingTextAndOutputAreBounded() {
        let runtime = makeRuntime()
        let token = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: token, delta: String(repeating: "x", count: MuseSandboxRuntime.maxThinkingCharacters + 50), at: at(0))
        XCTAssertEqual(runtime.timeline[0].thinkingText.count, MuseSandboxRuntime.maxThinkingCharacters + 1)
        XCTAssertTrue(runtime.timeline[0].thinkingText.hasSuffix("…"))

        let cmd = runtime.startActivity(title: "刷屏", toolName: "shell_execute", command: "yes", at: at(1))
        for index in 0..<3000 {
            runtime.appendOutput(token: cmd, line: "line-\(index)-\(String(repeating: "y", count: 20))", at: at(1))
        }
        let output = runtime.timeline.last!.output
        XCTAssertLessThanOrEqual(output.count, MuseSandboxRuntime.maxOutputCharacters + 1)
        XCTAssertTrue(output.hasPrefix("line-0-"))
    }

    // MARK: - Manual commands

    func testManualCommandRecordsCardWithOutputAndDuration() {
        let runtime = makeRuntime()
        let token = runtime.startManualCommand(command: "ls -la /var/poki/workspace", at: at(0))
        runtime.appendCommand(token: token, command: "ls -la /var/poki/workspace", at: at(0))
        runtime.appendOutput(token: token, line: "total 0", at: at(1))
        runtime.appendOutput(token: token, line: "drwxr-xr-x workspace", at: at(1.2))
        XCTAssertTrue(runtime.timeline[0].isRunning)
        runtime.appendExit(token: token, exitCode: 1, timedOut: false, duration: 3, at: at(3))
        runtime.finishCommand(token: token, failed: true, at: at(3))

        let card = runtime.timeline[0]
        XCTAssertEqual(card.kind, .command)
        XCTAssertEqual(card.toolName, "manual")
        XCTAssertEqual(card.title, "ls -la /var/poki/workspace")
        XCTAssertEqual(card.command, "ls -la /var/poki/workspace")
        XCTAssertEqual(card.output, "total 0\ndrwxr-xr-x workspace")
        XCTAssertTrue(card.failed)
        XCTAssertFalse(card.isRunning)
        XCTAssertEqual(card.displayDuration(now: at(500)), "3s")
        XCTAssertEqual(runtime.lines.map(\.kind), [.command, .output, .output, .error])
    }

    // MARK: - Expansion and summary helpers

    func testPresenterExpansionAndAccessibilityHelpers() {
        let runtime = makeRuntime()
        let thinkToken = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: thinkToken, delta: "先读代码再修改", at: at(0))
        runtime.endThinking(token: thinkToken, at: at(1))
        let cmdToken = runtime.startActivity(title: "运行测试", toolName: "shell_execute",
                                             command: "swift test 2>&1",
                                             arguments: "{\"command\":\"swift test 2>&1\"}", at: at(1))
        runtime.appendOutput(token: cmdToken, line: "Executed 3 tests", at: at(2))
        runtime.finishActivity(token: cmdToken, at: at(25))

        let thinking = runtime.timeline[0]
        let command = runtime.timeline[1]

        XCTAssertEqual(MuseSandboxTimelinePresenter.thinkingIdentifier, "muse.timeline.thinking")
        XCTAssertEqual(MuseSandboxTimelinePresenter.commandIdentifier, "muse.timeline.command")
        XCTAssertEqual(MuseSandboxTimelinePresenter.kindIdentifier(thinking.kind), "muse.timeline.thinking")
        XCTAssertEqual(MuseSandboxTimelinePresenter.kindIdentifier(command.kind), "muse.timeline.command")
        XCTAssertEqual(MuseSandboxTimelinePresenter.cardIdentifier(thinking), "muse.timeline.card.\(thinking.id.uuidString)")
        XCTAssertEqual(MuseSandboxTimelinePresenter.expandedIdentifier(command), "muse.timeline.expanded.\(command.id.uuidString)")

        XCTAssertEqual(MuseSandboxTimelinePresenter.countLabel(thinking), "7")
        XCTAssertNil(MuseSandboxTimelinePresenter.countLabel(command))
        XCTAssertNil(MuseSandboxTimelinePresenter.durationLabel(thinking, now: at(10)))
        XCTAssertEqual(MuseSandboxTimelinePresenter.durationLabel(command, now: at(10)), "24s")

        XCTAssertEqual(MuseSandboxTimelinePresenter.expandedDetail(thinking), "先读代码再修改")
        let detail = MuseSandboxTimelinePresenter.expandedDetail(command)
        XCTAssertTrue(detail.contains("$ swift test 2>&1"))
        XCTAssertTrue(detail.contains("Executed 3 tests"))
        XCTAssertFalse(detail.contains("\"command\""), "Shell command is shown directly without duplicating JSON arguments")

        XCTAssertEqual(MuseSandboxTimelinePresenter.accessibilityLabel(thinking), "深度思考 7")
        XCTAssertEqual(MuseSandboxTimelinePresenter.accessibilityValue(thinking, now: at(10)), "深度思考 · 7")
        XCTAssertEqual(MuseSandboxTimelinePresenter.accessibilityLabel(command), "运行测试")
        XCTAssertTrue(MuseSandboxTimelinePresenter.accessibilityValue(command, now: at(10)).contains("24s"))
        XCTAssertFalse(MuseSandboxTimelinePresenter.accessibilityValue(command, now: at(10)).contains("运行中"))

        XCTAssertTrue(MuseSandboxTimelinePresenter.showsInlinePanel(timeline: runtime.timeline, isRunning: false))
        XCTAssertFalse(MuseSandboxTimelinePresenter.showsInlinePanel(timeline: [], isRunning: false))
        XCTAssertTrue(MuseSandboxTimelinePresenter.showsInlinePanel(timeline: [], isRunning: true))
        // Detailed view keeps history as grouped rows; compact view hides the idle panel and only
        // shows the execution chain while a run is active.
        XCTAssertTrue(MuseSandboxTimelinePresenter.showsInlinePanel(timeline: runtime.timeline, isRunning: false, density: .detailed))
        XCTAssertTrue(MuseSandboxTimelinePresenter.showsInlinePanel(timeline: [], isRunning: true, density: .detailed))
        XCTAssertFalse(MuseSandboxTimelinePresenter.showsInlinePanel(timeline: runtime.timeline, isRunning: false, density: .compact))
        XCTAssertFalse(MuseSandboxTimelinePresenter.showsInlinePanel(timeline: [], isRunning: false, density: .compact))
        XCTAssertTrue(MuseSandboxTimelinePresenter.showsInlinePanel(timeline: [], isRunning: true, density: .compact))

        XCTAssertEqual(MuseSandboxTimelinePresenter.summaryText(for: runtime.timeline, now: at(10)),
                       "深度思考 7 → 运行测试 · 24s")
    }

    func testPresenterExpandsNonShellToolArguments() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "读取脚本", toolName: "file_read",
                                          command: "file_read path=/var/poki/workspace/a.py",
                                          arguments: MuseSandboxRuntime.prettyArguments(["path": "/var/poki/workspace/a.py"]),
                                          at: at(0))
        runtime.finishActivity(token: token, at: at(1))
        let card = runtime.timeline[0]
        let detail = MuseSandboxTimelinePresenter.expandedDetail(card)
        XCTAssertTrue(detail.contains("$ file_read path=/var/poki/workspace/a.py"))
        XCTAssertTrue(detail.contains("/var/poki/workspace/a.py"))
        XCTAssertTrue(MuseSandboxTimelinePresenter.accessibilityValue(card, now: at(5)).contains("1s"))
    }

    func testPresenterCompactItemsKeepsNewestWithinLimit() {
        let items = (0..<70).map { index in
            MuseSandboxTimelineItem(token: UUID(), kind: .command, title: "cmd-\(index)", startedAt: at(Double(index)))
        }
        let compact = MuseSandboxTimelinePresenter.compactItems(items, limit: 60)
        XCTAssertEqual(compact.count, 60)
        XCTAssertEqual(compact.first?.title, "cmd-10")
        XCTAssertEqual(compact.last?.title, "cmd-69")
        XCTAssertEqual(MuseSandboxTimelinePresenter.compactItems(Array(items.prefix(3)), limit: 60).count, 3)
    }

    // MARK: - Compatibility with existing activity API

    func testExistingActivityStartWithoutCommandStillCreatesCardAndAppendCommandFillsIt() {
        let runtime = makeRuntime()
        let token = runtime.startActivity(title: "Inspect", toolName: "shell_execute", at: at(0))
        XCTAssertEqual(runtime.timeline.count, 1)
        XCTAssertEqual(runtime.timeline[0].command, "shell_execute")
        runtime.appendCommand(token: token, command: "pwd", at: at(0.2))
        XCTAssertEqual(runtime.timeline[0].command, "pwd")
        runtime.finishActivity(token: token, at: at(2))
        XCTAssertEqual(runtime.timeline[0].displayDuration(now: at(50)), "2s")
        XCTAssertEqual(runtime.lines.map(\.kind), [.info, .command, .success])
    }
}
