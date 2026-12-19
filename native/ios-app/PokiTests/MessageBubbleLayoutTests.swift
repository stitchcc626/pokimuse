import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class MessageBubbleLayoutTests: XCTestCase {
    func testAssistantBubbleFillsAvailableWidthMinusSmallMargins() {
        XCTAssertEqual(MessageBubbleLayout.assistantHorizontalMargin, 10)
        XCTAssertLessThanOrEqual(MessageBubbleLayout.assistantHorizontalMargin, 12)
        XCTAssertGreaterThanOrEqual(MessageBubbleLayout.assistantHorizontalMargin, 8)
        XCTAssertEqual(CGFloat.messageInsetPadding, 60)
        XCTAssertNotEqual(MessageBubbleLayout.assistantHorizontalMargin, CGFloat.messageInsetPadding,
                          "The assistant answer no longer uses the old 60 pt side inset")
        for width in [CGFloat(320), 375, 390, 430, 720] {
            let bubble = MessageBubbleLayout.assistantBubbleWidth(in: width)
            XCTAssertEqual(bubble, width - MessageBubbleLayout.assistantHorizontalMargin * 2, accuracy: 0.01)
            XCTAssertGreaterThan(bubble / width, 0.7, "Assistant bubble must not shrink to 70 percent at width \(width)")
            XCTAssertGreaterThanOrEqual(bubble, width - 24, "Assistant bubble should keep only a small margin at width \(width)")
        }
        XCTAssertEqual(MessageBubbleLayout.assistantBubbleWidth(in: 10), 0, "Narrow widths clamp at zero")
    }

    func testOutgoingBubbleCapIsKeptUnchanged() {
        XCTAssertEqual(MessageBubbleLayout.outgoingBubbleMaxWidth, 320)
        XCTAssertLessThan(MessageBubbleLayout.assistantHorizontalMargin, MessageBubbleLayout.outgoingBubbleMaxWidth)
    }

    func testHostedAssistantBubbleUsesTheOfferedWidthInsteadOfShrinkingToText() {
        let size = bubbleSize("Hi")
        XCTAssertGreaterThanOrEqual(size.width, 370, "A one-word reply still fills the 390 pt canvas minus margins")
    }

    func testLongUnbrokenPathWrapsInsideAssistantBubble() {
        let short = bubbleSize("Short")
        let long = bubbleSize(String(repeating: "/very-long-path-segment", count: 10))
        XCTAssertGreaterThan(long.height, short.height * 2, "Long unbroken paths must wrap onto several lines")
        XCTAssertLessThanOrEqual(long.width, 390.5)
    }

    private func bubbleSize(_ text: String) -> CGSize {
        let bubble = MessageBubble(direction: .incoming, text: text, tail: true)
            .environment(\.dynamicTypeSize, .large)
        let controller = UIHostingController(rootView: bubble)
        return controller.sizeThatFits(in: CGSize(width: 390, height: 4_000))
    }

    func testOverflowFadeAppearsOnlyWhenContentExceedsViewport() {
        XCTAssertEqual(MessageBubbleLayout.scrollEdges(offset: 0, contentWidth: 300, viewportWidth: 340), .none)
        XCTAssertEqual(MessageBubbleLayout.scrollEdges(offset: 0, contentWidth: 340, viewportWidth: 340), .none)

        let start = MessageBubbleLayout.scrollEdges(offset: 0, contentWidth: 800, viewportWidth: 340)
        XCTAssertEqual(start, HorizontalScrollEdges(hasOverflow: true, showsLeadingFade: false, showsTrailingFade: true))

        let middle = MessageBubbleLayout.scrollEdges(offset: 180, contentWidth: 800, viewportWidth: 340)
        XCTAssertEqual(middle, HorizontalScrollEdges(hasOverflow: true, showsLeadingFade: true, showsTrailingFade: true))

        let end = MessageBubbleLayout.scrollEdges(offset: 460, contentWidth: 800, viewportWidth: 340)
        XCTAssertEqual(end, HorizontalScrollEdges(hasOverflow: true, showsLeadingFade: true, showsTrailingFade: false))

        let pastEnd = MessageBubbleLayout.scrollEdges(offset: 9_000, contentWidth: 800, viewportWidth: 340)
        XCTAssertFalse(pastEnd.showsTrailingFade)
        XCTAssertTrue(pastEnd.showsLeadingFade)

        let unknownViewport = MessageBubbleLayout.scrollEdges(offset: 10, contentWidth: 800, viewportWidth: 0)
        XCTAssertEqual(unknownViewport, .none, "Before layout there is no overflow to show")
    }

    func testTableAndCodeScrollConfigurationIsAlwaysHorizontal() {
        XCTAssertTrue(MessageBubbleLayout.showsHorizontalScrollIndicators)
        XCTAssertTrue(MessageBubbleLayout.tableAlwaysWrapsInHorizontalScroll)
        XCTAssertTrue(MessageBubbleLayout.tablePinsHeaderRow)
        XCTAssertFalse(MessageBubbleLayout.tablePinsFirstColumn)
        XCTAssertGreaterThan(MessageBubbleLayout.scrollFadeWidth, 0)
        XCTAssertGreaterThanOrEqual(MessageBubbleLayout.codeCollapsedLineLimit, 8)
    }

    func testCodeBlockCollapseAndExpand() {
        let short = (1...5).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertFalse(MessageBubbleLayout.isCodeCollapsible(short))
        XCTAssertEqual(MessageBubbleLayout.visibleCode(short, expanded: false), short)

        let long = (1...30).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertTrue(MessageBubbleLayout.isCodeCollapsible(long))
        let collapsed = MessageBubbleLayout.visibleCode(long, expanded: false)
        let prefix = (1...MessageBubbleLayout.codeCollapsedLineLimit).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertEqual(collapsed, prefix + "\n…")
        XCTAssertEqual(MessageBubbleLayout.visibleCode(long, expanded: true), long, "Expanding shows the whole snippet")
    }

    func testLongEnglishURLsAndPathsGainBreakOpportunities() {
        XCTAssertEqual(AnswerTextBreaker.breakable("short words here"), "short words here", "Short words keep normal word wrapping")
        XCTAssertEqual(AnswerTextBreaker.breakable("这是一段中文文本，不需要插入断点"), "这是一段中文文本，不需要插入断点")

        let path = "/Users/example/Library/Application Support/very/long/unbroken/path/report.json"
        let broken = AnswerTextBreaker.breakable(path)
        XCTAssertTrue(broken.contains(String(AnswerTextBreaker.zeroWidthSpace)), "Long path must allow breaks between characters")
        XCTAssertEqual(broken.replacingOccurrences(of: String(AnswerTextBreaker.zeroWidthSpace), with: ""), path)

        let url = "https://example.com/a/very/long/url/with/no/spaces?query=1234567890"
        let brokenURL = AnswerTextBreaker.breakable(url)
        XCTAssertTrue(brokenURL.contains(String(AnswerTextBreaker.zeroWidthSpace)))
        XCTAssertEqual(brokenURL.replacingOccurrences(of: String(AnswerTextBreaker.zeroWidthSpace), with: ""), url)
    }

    func testBreakableAttributedStringPreservesPlainWords() {
        let path = "/var/log/poki/sessions/1234567890abcdef/very-long-english-word-file.log"
        let source = AttributedString(path)
        let broken = AnswerTextBreaker.breakable(source)
        XCTAssertTrue(String(broken.characters).contains("\u{200B}"))
        XCTAssertEqual(AnswerTextBreaker.plain(source), path)
        XCTAssertEqual(AnswerTextBreaker.plain(broken).replacingOccurrences(of: "\u{200B}", with: ""), path)
    }
}
