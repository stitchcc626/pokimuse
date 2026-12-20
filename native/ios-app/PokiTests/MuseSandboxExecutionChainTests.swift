// MuseSandboxExecutionChainTests.swift — pokimuse
// Unit tests for the grouped Muse execution chain: turn-token grouping of one round's thinking
// and command cards, group title/count formatting, single-line item summaries and success/fail
// status, expanded detail reuse, per-session UserDefaults expansion memory, bulk expand/collapse
// persistence and the runtime's turn-token lifecycle. No SwiftUI rendering is required.
import Foundation
import XCTest
@testable import Poki

@MainActor
final class MuseSandboxExecutionChainTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 2_000_000)

    private func makeRuntime() -> MuseSandboxRuntime {
        MuseSandboxRuntime(readiness: .ready)
    }

    private func at(_ seconds: TimeInterval) -> Date {
        baseDate.addingTimeInterval(seconds)
    }

    private func makeDefaults() -> UserDefaults {
        let name = "MuseSandboxChainExpansionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: - Grouping

    func testOneRoundOfThinkingAndCommandsFoldsIntoOneGroupWithCounts() {
        let runtime = makeRuntime()
        let think = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: think, delta: "先看目录", at: at(0))
        runtime.endThinking(token: think, at: at(1))
        let cmd1 = runtime.startActivity(title: "列出工作区", toolName: "shell_execute", command: "ls", at: at(1))
        runtime.finishActivity(token: cmd1, at: at(2))
        runtime.appendThinking(token: think, delta: "再读文件", at: at(3))
        runtime.endThinking(token: think, at: at(4))
        let cmd2 = runtime.startActivity(title: "读取脚本", toolName: "file_read", command: "file_read path=a.py", at: at(4))
        runtime.finishActivity(token: cmd2, at: at(5))

        let groups = MuseSandboxChainGrouper.groups(from: runtime.timeline)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].thinkingCount, 2)
        XCTAssertEqual(groups[0].toolCount, 2)
        XCTAssertEqual(groups[0].items.count, 4)
        XCTAssertTrue(groups[0].items.allSatisfy { $0.turnToken == groups[0].turnToken },
                      "Every thinking and command card of one round shares the turn token")
        XCTAssertFalse(groups[0].isRunning)
        XCTAssertFalse(groups[0].hasFailed)
    }

    func testNewThinkingRunStartsNewGroupAndKeepsChronologicalOrder() {
        let runtime = makeRuntime()
        let firstThink = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: firstThink, delta: "第一轮", at: at(0))
        runtime.endThinking(token: firstThink, at: at(1))
        let firstCmd = runtime.startActivity(title: "第一轮命令", toolName: "shell_execute", command: "pwd", at: at(1))
        runtime.finishActivity(token: firstCmd, at: at(2))

        let secondThink = runtime.startThinking(at: at(10))
        runtime.appendThinking(token: secondThink, delta: "第二轮", at: at(10))
        runtime.endThinking(token: secondThink, at: at(11))
        let secondCmd = runtime.startActivity(title: "第二轮命令", toolName: "shell_execute", command: "ls", at: at(11))
        runtime.finishActivity(token: secondCmd, failed: true, at: at(12))

        let groups = MuseSandboxChainGrouper.groups(from: runtime.timeline)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].thinkingCount, 1)
        XCTAssertEqual(groups[0].toolCount, 1)
        XCTAssertEqual(groups[1].thinkingCount, 1)
        XCTAssertEqual(groups[1].toolCount, 1)
        XCTAssertNotEqual(groups[0].turnToken, groups[1].turnToken)
        XCTAssertFalse(groups[0].hasFailed)
        XCTAssertTrue(groups[1].hasFailed)
    }

    func testCommandsWithoutThinkingRunAndManualCommandsEachOwnGroup() {
        let runtime = makeRuntime()
        let cmdA = runtime.startActivity(title: "Task A", toolName: "shell_execute", command: "echo a", at: at(0))
        runtime.finishActivity(token: cmdA, at: at(1))
        let cmdB = runtime.startActivity(title: "Task B", toolName: "shell_execute", command: "echo b", at: at(2))
        runtime.finishActivity(token: cmdB, at: at(3))
        let manual = runtime.startManualCommand(command: "ls -la", at: at(4))
        runtime.finishCommand(token: manual, failed: true, at: at(5))

        let groups = MuseSandboxChainGrouper.groups(from: runtime.timeline)
        XCTAssertEqual(groups.count, 3, "Commands outside a thinking run never merge across runs")
        XCTAssertEqual(MuseSandboxChainGrouper.groups(from: []).count, 0)
        for group in groups {
            XCTAssertEqual(group.thinkingCount, 0)
            XCTAssertEqual(group.toolCount, 1)
        }
        let manualGroup = groups.first { $0.turnToken == manual }
        XCTAssertNotNil(manualGroup)
        XCTAssertTrue(manualGroup?.hasFailed == true)
    }

    func testResetForStopAndTimelineClearEndTheCurrentTurn() {
        let runtime = makeRuntime()
        let think = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: think, delta: "思考", at: at(0))
        runtime.endThinking(token: think, at: at(1))
        let firstTurn = runtime.currentTurnToken
        XCTAssertNotNil(firstTurn)
        let cmd = runtime.startActivity(title: "first", toolName: "shell_execute", command: "ls", at: at(1))
        XCTAssertEqual(runtime.timeline.last { $0.token == cmd }?.turnToken, firstTurn)

        runtime.resetForStop(at: at(2))
        XCTAssertNil(runtime.currentTurnToken)
        let afterStop = runtime.startActivity(title: "after stop", toolName: "shell_execute", command: "pwd", at: at(3))
        XCTAssertEqual(runtime.timeline.last { $0.token == afterStop }?.turnToken, afterStop,
                       "A command after stop starts its own group")
        XCTAssertNotEqual(afterStop, firstTurn)

        let nextThink = runtime.startThinking(at: at(4))
        runtime.appendThinking(token: nextThink, delta: "again", at: at(4))
        XCTAssertNotNil(runtime.currentTurnToken)
        XCTAssertNotEqual(runtime.currentTurnToken, firstTurn)
        runtime.clearTerminal(includingTimeline: true)
        XCTAssertNil(runtime.currentTurnToken)
        XCTAssertTrue(runtime.timeline.isEmpty)
    }

    // MARK: - Titles and summaries

    func testGroupTitleUsesCountsAndOmitsZeroHalves() {
        let runtime = makeRuntime()
        let think = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: think, delta: "思考一", at: at(0))
        runtime.endThinking(token: think, at: at(1))
        let cmd = runtime.startActivity(title: "运行测试", toolName: "shell_execute", command: "swift test", at: at(1))
        runtime.finishActivity(token: cmd, at: at(2))
        runtime.appendThinking(token: think, delta: "思考二", at: at(3))
        runtime.endThinking(token: think, at: at(4))

        let groups = MuseSandboxChainGrouper.groups(from: runtime.timeline)
        let expected = "\(MuseSandboxChainPresenter.thinkingTitle()) 2 · \(MuseSandboxChainPresenter.toolsTitle()) 1"
        XCTAssertEqual(MuseSandboxChainPresenter.groupTitle(groups[0]), expected)
        XCTAssertEqual(MuseSandboxChainPresenter.groupIdentifier(groups[0]),
                       "muse.chain.group.\(groups[0].turnToken.uuidString)")
        XCTAssertEqual(MuseSandboxChainPresenter.thinkingTitle(),
                       ModeCopy.text(en: "Thinking", zhHans: "深度思考", zhHant: "深度思考"))
        XCTAssertEqual(MuseSandboxChainPresenter.toolsTitle(),
                       ModeCopy.text(en: "Tools", zhHans: "工具", zhHant: "工具"))
        if AppLocalization.language.hasPrefix("zh-Hans") {
            XCTAssertTrue(MuseSandboxChainPresenter.groupTitle(groups[0]).hasPrefix("深度思考 2 · 工具 1"))
        } else if !AppLocalization.language.hasPrefix("zh") {
            XCTAssertTrue(MuseSandboxChainPresenter.groupTitle(groups[0]).hasPrefix("Thinking 2 · Tools 1"))
        }

        let manual = runtime.startManualCommand(command: "pwd", at: at(10))
        runtime.finishCommand(token: manual, at: at(11))
        let manualGroup = MuseSandboxChainGrouper.groups(from: runtime.timeline).first { $0.turnToken == manual }
        XCTAssertNotNil(manualGroup)
        XCTAssertEqual(MuseSandboxChainPresenter.groupTitle(manualGroup!),
                       "\(MuseSandboxChainPresenter.toolsTitle()) 1")

        let thinkingOnly = MuseSandboxExecutionGroup(turnToken: UUID(), items: [
            MuseSandboxTimelineItem(token: UUID(), kind: .thinking, title: "深度思考", thinkingText: "x")
        ])
        XCTAssertEqual(MuseSandboxChainPresenter.groupTitle(thinkingOnly),
                       "\(MuseSandboxChainPresenter.thinkingTitle()) 1")
    }

    func testItemSummaryAndStatusForThinkingAndCommands() {
        let runtime = makeRuntime()
        let think = runtime.startThinking(at: at(0))
        runtime.appendThinking(token: think, delta: "abcd", at: at(0))
        runtime.endThinking(token: think, at: at(1))
        let cmd = runtime.startActivity(title: "运行测试", toolName: "shell_execute", command: "swift test", at: at(1))

        let thinkItem = runtime.timeline[0]
        XCTAssertEqual(MuseSandboxChainPresenter.itemTitle(thinkItem), MuseSandboxChainPresenter.thinkingTitle())
        XCTAssertEqual(MuseSandboxChainPresenter.itemTrailingText(thinkItem, now: at(50)), "4")
        XCTAssertEqual(MuseSandboxChainPresenter.status(thinkItem), .succeeded)
        XCTAssertEqual(MuseSandboxChainPresenter.itemAccessibilityLabel(thinkItem),
                       "\(MuseSandboxChainPresenter.thinkingTitle()) 4")
        XCTAssertEqual(MuseSandboxChainPresenter.itemAccessibilityValue(thinkItem),
                       "\(MuseSandboxChainPresenter.thinkingTitle()) · 4")

        let runningCmd = runtime.timeline[1]
        XCTAssertEqual(MuseSandboxChainPresenter.itemTitle(runningCmd), "运行测试")
        XCTAssertEqual(MuseSandboxChainPresenter.status(runningCmd), .running)
        XCTAssertEqual(MuseSandboxChainPresenter.itemTrailingText(runningCmd, now: at(6)),
                       "5s · \(MuseSandboxChainPresenter.runningText())")
        XCTAssertEqual(MuseSandboxChainPresenter.itemAccessibilityValue(runningCmd, now: at(6)),
                       "\(MuseSandboxChainPresenter.runningText()) · 5s")

        runtime.appendOutput(token: cmd, line: "Executed 3 tests", at: at(2))
        runtime.finishActivity(token: cmd, failed: true, at: at(9))
        let failedCmd = runtime.timeline[1]
        XCTAssertEqual(MuseSandboxChainPresenter.status(failedCmd), .failed)
        XCTAssertEqual(MuseSandboxChainPresenter.itemTrailingText(failedCmd, now: at(100)),
                       "8s · \(MuseSandboxChainPresenter.failedText())")
        XCTAssertEqual(MuseSandboxChainPresenter.groupAccessibilityValue(
                        MuseSandboxExecutionGroup(turnToken: failedCmd.turnToken, items: [failedCmd]),
                        isExpanded: false),
                       "\(MuseSandboxChainPresenter.failedText()) · \(MuseSandboxChainPresenter.collapsedStateText())")
        let detail = MuseSandboxChainPresenter.expandedDetail(failedCmd)
        XCTAssertTrue(detail.contains("$ swift test"))
        XCTAssertTrue(detail.contains("Executed 3 tests"))
        XCTAssertEqual(MuseSandboxChainPresenter.expandedDetail(thinkItem), "abcd")
        XCTAssertEqual(MuseSandboxChainPresenter.expandAllTitle(),
                       ModeCopy.text(en: "Expand all", zhHans: "全部展开", zhHant: "全部展開"))
        XCTAssertEqual(MuseSandboxChainPresenter.collapseAllTitle(),
                       ModeCopy.text(en: "Collapse all", zhHans: "全部收起", zhHant: "全部收起"))
    }

    func testSucceededCommandTrailingTextIsQuietAndUsesFinalDuration() {
        let runtime = makeRuntime()
        let cmd = runtime.startActivity(title: "构建", toolName: "shell_execute", command: "swift build", at: at(0))
        runtime.finishActivity(token: cmd, failed: false, at: at(12))
        let item = runtime.timeline[0]
        XCTAssertEqual(MuseSandboxChainPresenter.status(item), .succeeded)
        XCTAssertEqual(MuseSandboxChainPresenter.itemTrailingText(item, now: at(999)), "12s")
        XCTAssertEqual(MuseSandboxChainPresenter.statusText(.succeeded), MuseSandboxChainPresenter.succeededText())
    }

    // MARK: - Expansion memory

    func testExpansionDefaultsToCollapsedAndPersistsPerSessionAndGroup() {
        let defaults = makeDefaults()
        let store = MuseSandboxChainExpansionStore(defaults: defaults)
        let tokenA = UUID()
        let tokenB = UUID()

        XCTAssertFalse(store.isExpanded(sessionID: "chat-A", turnToken: tokenA), "Default is collapsed")
        store.setExpanded(true, sessionID: "chat-A", turnToken: tokenA)
        XCTAssertTrue(store.isExpanded(sessionID: "chat-A", turnToken: tokenA))
        XCTAssertTrue(MuseSandboxChainExpansionStore(defaults: defaults)
                        .isExpanded(sessionID: "chat-A", turnToken: tokenA),
                      "Expansion survives a fresh store reading the same defaults")
        XCTAssertFalse(store.isExpanded(sessionID: "chat-A", turnToken: tokenB), "Other groups stay collapsed")
        XCTAssertFalse(store.isExpanded(sessionID: "chat-B", turnToken: tokenA),
                       "Changing sessionID must not share expansion")
        XCTAssertFalse(store.isExpanded(sessionID: nil, turnToken: tokenA))
        XCTAssertNotEqual(MuseSandboxChainExpansionStore.entryKey(sessionID: "chat-A", turnToken: tokenA),
                          MuseSandboxChainExpansionStore.entryKey(sessionID: "chat-B", turnToken: tokenA))
        XCTAssertEqual(MuseSandboxChainExpansionStore.sessionKey(nil), "default")
        XCTAssertEqual(MuseSandboxChainExpansionStore.sessionKey("   "), "default")

        store.setExpanded(false, sessionID: "chat-A", turnToken: tokenA)
        XCTAssertFalse(store.isExpanded(sessionID: "chat-A", turnToken: tokenA))
    }

    func testSetAllPersistsEveryGroupAndSessionDefaultForLaterGroups() {
        let defaults = makeDefaults()
        let store = MuseSandboxChainExpansionStore(defaults: defaults)
        let a = UUID()
        let b = UUID()
        let later = UUID()

        store.setAll(expanded: true, sessionID: "chat-A", turnTokens: [a, b])
        XCTAssertTrue(store.isExpanded(sessionID: "chat-A", turnToken: a))
        XCTAssertTrue(store.isExpanded(sessionID: "chat-A", turnToken: b))
        XCTAssertTrue(store.isExpanded(sessionID: "chat-A", turnToken: later),
                      "Groups created later in the session inherit Expand all")
        let reloaded = MuseSandboxChainExpansionStore(defaults: defaults)
        XCTAssertEqual(reloaded.expandedTokens(sessionID: "chat-A", turnTokens: [a, b, later]), Set([a, b, later]))
        XCTAssertFalse(reloaded.isExpanded(sessionID: "chat-B", turnToken: a), "Other sessions stay collapsed")

        reloaded.setExpanded(false, sessionID: "chat-A", turnToken: a)
        XCTAssertFalse(reloaded.isExpanded(sessionID: "chat-A", turnToken: a))
        XCTAssertTrue(reloaded.isExpanded(sessionID: "chat-A", turnToken: b))

        reloaded.setAll(expanded: false, sessionID: "chat-A", turnTokens: [a, b])
        XCTAssertFalse(reloaded.isExpanded(sessionID: "chat-A", turnToken: later),
                       "Collapse all turns later groups off too")
        XCTAssertEqual(reloaded.expandedTokens(sessionID: "chat-A", turnTokens: [a, b, later]), Set<UUID>())

        reloaded.reset()
        XCTAssertFalse(reloaded.isExpanded(sessionID: "chat-A", turnToken: b))
    }

    // MARK: - Identifiers

    func testChainIdentifiersAreStableAndDistinct() {
        let item = MuseSandboxTimelineItem(token: UUID(), kind: .command, title: "cmd")
        let group = MuseSandboxExecutionGroup(turnToken: UUID(), items: [item])
        XCTAssertEqual(MuseSandboxChainPresenter.groupIdentifier(group), "muse.chain.group.\(group.turnToken.uuidString)")
        XCTAssertEqual(MuseSandboxChainPresenter.itemIdentifier(item), "muse.chain.item.\(item.id.uuidString)")
        XCTAssertEqual(MuseSandboxChainPresenter.itemDetailIdentifier(item), "muse.chain.itemDetail.\(item.id.uuidString)")
        XCTAssertEqual(MuseSandboxChainPresenter.expandAllIdentifier, "muse.chain.expandAll")
        XCTAssertEqual(MuseSandboxChainPresenter.collapseAllIdentifier, "muse.chain.collapseAll")
        XCTAssertNotEqual(MuseSandboxChainPresenter.itemIdentifier(item),
                          MuseSandboxChainPresenter.itemDetailIdentifier(item))
    }

    // MARK: - Inline panel height fitting

    func testFittedInlineHeightMatchesContentAndCapsAtMaximum() {
        XCTAssertEqual(MuseSandboxChainPresenter.fittedInlineHeight(contentHeight: 36, maxHeight: 150),
                       36, accuracy: 0.001,
                       "A one-row panel must be one row tall, not the full inline cap")
        XCTAssertEqual(MuseSandboxChainPresenter.fittedInlineHeight(contentHeight: 100, maxHeight: 150),
                       100, accuracy: 0.001)
        XCTAssertEqual(MuseSandboxChainPresenter.fittedInlineHeight(contentHeight: 150, maxHeight: 150),
                       150, accuracy: 0.001)
        XCTAssertEqual(MuseSandboxChainPresenter.fittedInlineHeight(contentHeight: 420, maxHeight: 150),
                       150, accuracy: 0.001,
                       "Content taller than the cap stops growing the panel and scrolls inside it")
        XCTAssertEqual(MuseSandboxChainPresenter.fittedInlineHeight(contentHeight: -10, maxHeight: 150), 0)
        XCTAssertEqual(MuseSandboxChainPresenter.fittedInlineHeight(contentHeight: 80, maxHeight: -1), 0)
        XCTAssertEqual(MuseSandboxChainPresenter.fittedInlineHeight(contentHeight: .nan, maxHeight: 150), 150)

        XCTAssertFalse(MuseSandboxChainPresenter.inlinePanelScrolls(contentHeight: 36, maxHeight: 150))
        XCTAssertFalse(MuseSandboxChainPresenter.inlinePanelScrolls(contentHeight: 150, maxHeight: 150))
        XCTAssertTrue(MuseSandboxChainPresenter.inlinePanelScrolls(contentHeight: 151, maxHeight: 150))
    }

    func testVisibleRowCountAndEstimatedHeightGrowAsGroupsExpand() {
        let first = UUID()
        let second = UUID()
        let items = (0..<3).map { index in
            MuseSandboxTimelineItem(token: UUID(), kind: index == 0 ? .thinking : .command, title: "row-\(index)")
        }
        let groups = [
            MuseSandboxExecutionGroup(turnToken: first, items: Array(items.prefix(2))),
            MuseSandboxExecutionGroup(turnToken: second, items: Array(items.suffix(1)))
        ]

        XCTAssertEqual(MuseSandboxChainPresenter.visibleRowCount(groups: groups, expandedTokens: []), 2,
                       "Collapsed groups draw one header row each")
        XCTAssertEqual(MuseSandboxChainPresenter.visibleRowCount(groups: groups, expandedTokens: [first]), 4,
                       "An expanded group adds one row per item")
        XCTAssertEqual(MuseSandboxChainPresenter.visibleRowCount(groups: groups, expandedTokens: [first, second]), 5)
        XCTAssertEqual(MuseSandboxChainPresenter.visibleRowCount(groups: [], expandedTokens: [first]), 0)

        let collapsed = MuseSandboxChainPresenter.estimatedInlineHeight(rowCount: 2, style: .compact)
        let expanded = MuseSandboxChainPresenter.estimatedInlineHeight(rowCount: 4, style: .compact)
        XCTAssertGreaterThan(expanded, collapsed)
        XCTAssertEqual(collapsed, 96, accuracy: 0.001,
                       "8 padding + 24 header + 2x28 rows + 2x4 spacing")
        XCTAssertEqual(MuseSandboxChainPresenter.estimatedInlineHeight(rowCount: 2, includesBulkHeader: false, style: .compact),
                       68, accuracy: 0.001)
        XCTAssertEqual(MuseSandboxChainPresenter.estimatedInlineHeight(rowCount: 0, includesBulkHeader: false, style: .compact),
                       8, accuracy: 0.001)
        XCTAssertGreaterThan(
            MuseSandboxChainPresenter.estimatedInlineHeight(rowCount: 2, style: .full),
            MuseSandboxChainPresenter.estimatedInlineHeight(rowCount: 2, style: .compact),
            "The full terminal rows are taller than the compact chat panel rows")
    }
}
