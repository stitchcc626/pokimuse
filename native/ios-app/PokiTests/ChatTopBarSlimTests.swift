// ChatTopBarSlimTests.swift — pokimuse
// Pure logic for the Clear Sky Companion top bar, mode bar and flow-layout metrics.
import SwiftUI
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

    /// All three bar controls share one 44 pt target. Inside the 16 pt page inset, at the narrow
    /// 320 pt split width the content is 288 pt and the centre keeps 96 pt between the side groups,
    /// exactly clearing Settings and More. A regular 390 pt phone has room to spare.
    func testTopBarControlsShare44ptAndCenterClearsNarrowLayout() {
        XCTAssertEqual(ChatTopBarLayout.controlSide, 44)
        XCTAssertEqual(ChatTopBarLayout.rightControlsWidth, 96)
        XCTAssertEqual(ChatTopBarLayout.centerInset(home: false), 96)
        XCTAssertEqual(ChatTopBarLayout.centerWidth(totalWidth: 320, home: false), 96)
        XCTAssertEqual(ChatTopBarLayout.centerWidth(totalWidth: 390, home: false), 166)
        let rightGroupStartsAt = 320 - ChatTopBarLayout.edgeInset - ChatTopBarLayout.rightControlsWidth
        let centerEndsAt = 160 + ChatTopBarLayout.centerWidth(totalWidth: 320, home: false) / 2
        XCTAssertLessThanOrEqual(centerEndsAt, rightGroupStartsAt, "The centred capsule clears the right-hand controls")
    }

    /// Clear Sky Companion uses one flowing home: the prototype's 164 pt hero (128 pt compact),
    /// 84 pt cards at radius-lg with a 12 pt inset, and shadow-2 metrics for the raised dock.
    func testHomeFlowUsesDesignHeroAndCardMetrics() {
        XCTAssertEqual(HomePageLayout.heroSide, 164)
        XCTAssertLessThan(HomePageLayout.compactHeroSide, HomePageLayout.heroSide)
        XCTAssertEqual(PokiTheme.Radius.lg, 20, "Suggestion cards use the tokens' radius-lg")
        XCTAssertEqual(PokiTheme.Spacing.s3, 12, "Card inset is 12 pt")
        XCTAssertEqual(PokiTheme.Elevation.elevatedLightRadius, 38)
        XCTAssertEqual(PokiTheme.Elevation.elevatedLightY, 16)
        XCTAssertEqual(HomePageLayout.columnCount(for: .large), 2)
        XCTAssertEqual(HomePageLayout.columnCount(for: .accessibility3), 1)
    }

    @MainActor
    func testHomeShowsAtMostTheFirstFourSuggestionsInOrder() {
        let all = HomeIdea.examples
        XCTAssertGreaterThan(all.count, HomePageLayout.suggestionLimit)
        let visible = HomePageLayout.visibleSuggestions(from: all)
        XCTAssertEqual(visible.count, 4)
        XCTAssertEqual(visible.map(\.id), all.prefix(4).map(\.id))
        XCTAssertTrue(HomePageLayout.visibleSuggestions(from: []).isEmpty)
    }
}
