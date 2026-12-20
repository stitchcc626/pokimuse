// ChatTopBarSlimTests.swift — pokimuse
// Pure logic for the slimmed conversation top bar and the context-usage entry in Quick Actions.
import XCTest
@testable import Poki

final class ChatTopBarSlimTests: XCTestCase {
    func testConversationTopBarIsShorterThanHomeBar() {
        XCTAssertEqual(HomeMotion.chatAvatar, 36)
        XCTAssertEqual(HomeMotion.chatPillHeight, 20)
        XCTAssertEqual(HomeMotion.chatHeadSpacing, 4)
        XCTAssertEqual(HomeMotion.topBarPadding, 6)
        XCTAssertEqual(HomeMotion.chatTopBarHeight, 66, accuracy: 0.001)
        XCTAssertLessThan(HomeMotion.chatAvatar, HomeMotion.avatar)
        XCTAssertLessThan(HomeMotion.chatPillHeight, 24)
        // The old conversation bar was 56 + 6 + 24 = 86 pt of content (92 pt with padding);
        // the slimmed bar must clearly reduce that height.
        XCTAssertLessThan(HomeMotion.chatTopBarHeight, HomeMotion.avatar + 6 + 24)
        XCTAssertEqual(HomeMotion.homeAvatar, 80, "the home page keeps its larger picture")
    }

    func testContextUsagePercentAndSourceStayUnchanged() {
        let budget = ContextBudget(contextWindow: 1_000_000)
        XCTAssertEqual(ContextUsageText.fraction(usedTokens: 5_600, budget: budget), 0.0056, accuracy: 0.000001)
        XCTAssertEqual(ContextUsageText.percent(usedTokens: 5_600, budget: budget), 1)
        XCTAssertEqual(ContextUsageText.percentText(usedTokens: 5_600, budget: budget), "1%")
        XCTAssertEqual(ContextUsageText.percent(usedTokens: 0, budget: budget), 0)
        XCTAssertEqual(ContextUsageText.percent(usedTokens: 2_000_000, budget: budget), 100, "clamped at 100%")
        XCTAssertEqual(ContextUsageText.sourceLabel(usage: SessionUsage()), "估算")

        var usage = SessionUsage()
        usage.record(UsageRecord(usage: TokenUsage(input: 1_000, output: 100), source: .provider,
                                 contextTokens: 5_600, contextLimit: 1_000_000))
        XCTAssertEqual(ContextUsageText.sourceLabel(usage: usage), "服务端用量")
        let title = ContextUsageText.menuTitle(usedTokens: 5_600, budget: budget, usage: usage)
        XCTAssertTrue(title.contains("1%"), title)
        XCTAssertTrue(title.contains("服务端用量"), title)
        XCTAssertTrue(title.contains("Context usage") || title.contains("上下文用量"), title)
        let label = ContextUsageText.accessibilityLabel(usedTokens: 5_600, budget: budget, usage: usage)
        XCTAssertTrue(label.contains("1%"), label)
        XCTAssertTrue(label.contains("服务端用量"), label)
    }

    func testMixedSourceSummaryIsUsedForMenuAndStrip() {
        let budget = ContextBudget(contextWindow: 200_000)
        var usage = SessionUsage()
        usage.record(UsageRecord(usage: TokenUsage(input: 500, output: 50), source: .provider,
                                 contextTokens: 1_000, contextLimit: 200_000))
        usage.record(UsageRecord(usage: TokenUsage(input: 100, output: 10), source: .estimated,
                                 contextTokens: 1_200, contextLimit: 200_000))
        XCTAssertEqual(ContextUsageText.sourceLabel(usage: usage), "服务端用量 + 估算")
        let title = ContextUsageText.menuTitle(usedTokens: 1_200, budget: budget, usage: usage)
        XCTAssertTrue(title.contains("1%"), title)
        XCTAssertTrue(title.contains("服务端用量 + 估算"), title)
    }
}
