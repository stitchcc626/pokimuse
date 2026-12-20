// PokimuseTabBarTests.swift — pokimuse
// Unit tests for the bottom tab bar model: four first-level entries (Chat, Files, Senses,
// Settings), distinct glyphs, Settings as an action, unique accessibility identifiers, and the
// full-screen hide rules.
import XCTest
@testable import Poki

final class PokimuseTabBarTests: XCTestCase {
    func testFourFirstLevelEntriesInOrder() {
        XCTAssertEqual(PokimuseTab.allCases, [.chat, .files, .senses, .settings])
        XCTAssertEqual(PokimuseTab.allCases.count, 4)
    }

    func testFilesTabUsesFolderGlyphsAndNamespacedIdentifier() {
        XCTAssertEqual(PokimuseTab.files.rawValue, "files")
        XCTAssertEqual(PokimuseTab.files.symbol, "folder")
        XCTAssertEqual(PokimuseTab.files.selectedSymbol, "folder.fill")
        XCTAssertEqual(PokimuseTab.files.accessibilityIdentifier, "pokimuse.tab.files")
        XCTAssertFalse(PokimuseTab.files.opensSettings)
        XCTAssertFalse(PokimuseTab.files.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func testEveryTabHasATitleAndDistinctOutlinedAndFilledGlyphs() {
        let titles = PokimuseTab.allCases.map(\.title)
        XCTAssertTrue(titles.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        XCTAssertEqual(Set(titles).count, titles.count)

        let symbols = PokimuseTab.allCases.map(\.symbol)
        XCTAssertEqual(Set(symbols).count, symbols.count)
        let selectedSymbols = PokimuseTab.allCases.map(\.selectedSymbol)
        XCTAssertEqual(Set(selectedSymbols).count, selectedSymbols.count)
        for tab in PokimuseTab.allCases {
            XCTAssertNotEqual(tab.symbol, tab.selectedSymbol, "\(tab.rawValue) needs a filled selected glyph")
            XCTAssertTrue(tab.selectedSymbol.hasSuffix(".fill"), "\(tab.rawValue) selected glyph should be filled")
        }
    }

    func testSettingsIsAnActionNotAPage() {
        XCTAssertTrue(PokimuseTab.settings.opensSettings)
        XCTAssertEqual(PokimuseTab.allCases.filter { $0.opensSettings }, [.settings])
    }

    func testAccessibilityIdentifiersAreUniqueAndNamespaced() {
        let ids = PokimuseTab.allCases.map(\.accessibilityIdentifier)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.allSatisfy { $0.hasPrefix("pokimuse.tab.") })
    }

    func testTabBarHidesUnderFullScreenLayersButNotThePadSettingsSheet() {
        func visible(curtain: Bool = false, welcoming: Bool = false, whatsNewOpen: Bool = false,
                     detailsOpen: Bool = false, split: Bool = false) -> Bool {
            PokimuseTabBarVisibility.isVisible(curtain: curtain, welcoming: welcoming, whatsNewOpen: whatsNewOpen,
                                               detailsOpen: detailsOpen, split: split)
        }
        XCTAssertTrue(visible())
        XCTAssertFalse(visible(curtain: true))
        XCTAssertFalse(visible(welcoming: true))
        XCTAssertFalse(visible(whatsNewOpen: true))
        XCTAssertFalse(visible(detailsOpen: true))
        XCTAssertTrue(visible(detailsOpen: true, split: true), "The iPad settings sheet leaves the bar in place")
    }
}
