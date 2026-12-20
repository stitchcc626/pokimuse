// ChatViewDensityTests.swift — pokimuse
// Pure logic for the chat view-density switch and the context usage strip's on-demand expansion.
import XCTest
@testable import Poki

final class ChatViewDensityTests: XCTestCase {
    func testDefaultIsDetailed() {
        XCTAssertEqual(ChatViewDensity.defaultValue, .detailed)
        XCTAssertEqual(ChatViewDensity.detailed.rawValue, "detailed")
        XCTAssertEqual(ChatViewDensity.compact.rawValue, "compact")
        XCTAssertEqual(ChatViewDensity.storageKey, "poki.chat.viewDensity")
        XCTAssertFalse(ChatViewDensity.detailed.isCompact)
        XCTAssertTrue(ChatViewDensity.compact.isCompact)
    }

    func testAllCasesAndCopy() {
        XCTAssertEqual(ChatViewDensity.allCases, [.detailed, .compact])
        XCTAssertFalse(ChatViewDensity.detailed.title.isEmpty)
        XCTAssertFalse(ChatViewDensity.compact.title.isEmpty)
        XCTAssertNotEqual(ChatViewDensity.detailed.symbol, ChatViewDensity.compact.symbol)
    }

    func testUsageStripVisibility() {
        XCTAssertTrue(ContextUsageVisibility.showsExpanded(fraction: 0.0, density: .detailed, manuallyExpanded: false))
        XCTAssertFalse(ContextUsageVisibility.showsExpanded(fraction: 0.0, density: .compact, manuallyExpanded: false))
        XCTAssertFalse(ContextUsageVisibility.showsExpanded(fraction: 0.59, density: .compact, manuallyExpanded: false))
        XCTAssertTrue(ContextUsageVisibility.showsExpanded(fraction: 0.60, density: .compact, manuallyExpanded: false))
        XCTAssertTrue(ContextUsageVisibility.showsExpanded(fraction: 0.92, density: .compact, manuallyExpanded: false))
        XCTAssertTrue(ContextUsageVisibility.showsExpanded(fraction: 0.10, density: .compact, manuallyExpanded: true))
    }

    func testAutoExpandThresholdIsSixtyPercent() {
        XCTAssertEqual(ContextUsageVisibility.autoExpandFraction, 0.60, accuracy: 0.0001)
    }
}