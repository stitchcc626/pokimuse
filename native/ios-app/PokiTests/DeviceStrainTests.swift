import SwiftUI
import UIKit
import XCTest
@testable import Poki

/// What the home page does for a phone short of battery or running hot: the suggestions are a fixed
/// 2 × 2 grid of cards with no auto-scrolling rows to stop, the bear is its flat picture under strain,
/// and the bear comes back once the phone is back to normal.
@MainActor
final class DeviceStrainTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() {
        DeviceStrain.shared.lowPower = false
        DeviceStrain.shared.hot = false
        window?.isHidden = true
        window = nil
    }

    func testTheSuggestionsAreAFixedGridWithNoMarqueeToRest() throws {
        let window = try show(HomePage(home: true, pick: { _ in }) { EmptyView() })
        settle { !Self.suggestionCards(in: window).isEmpty }
        let cards = Self.suggestionCards(in: window)
        XCTAssertEqual(cards.count, 4, "The home page shows the first four suggestion cards")
        XCTAssertEqual(Set(cards.map(\.id)).count, 4, "Each default suggestion has its own accessible card")
        XCTAssertTrue(cards.allSatisfy { $0.frame.width > 100 && $0.frame.height >= 84 },
                      "Cards meet the design's 84 pt minimum two-column target: \(cards.map(\.frame))")

        let rows = Self.rows(of: cards)
        XCTAssertEqual(rows.count, 2, "Four cards form two rows: \(cards.map(\.frame))")
        for row in rows {
            XCTAssertEqual(row.count, 2, "Each row holds two cards: \(row.map(\.frame))")
            let xs = row.map(\.frame.minX).sorted()
            XCTAssertGreaterThan(xs[1] - xs[0], 100, "The second column starts to the right of the first")
        }
        XCTAssertTrue(Self.marquees(in: window).isEmpty, "The fixed grid mounts no auto-scrolling rows")

        DeviceStrain.shared.lowPower = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        XCTAssertTrue(DeviceStrain.shared.resting, "Low Power Mode still reaches the light and bear consumers")
        XCTAssertTrue(DeviceStrain.shared.conservingGPU)
        XCTAssertEqual(Self.suggestionCards(in: window), cards, "Low Power Mode leaves the fixed grid standing")
        XCTAssertTrue(Self.marquees(in: window).isEmpty)

        DeviceStrain.shared.lowPower = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        XCTAssertFalse(DeviceStrain.shared.resting, "Leaving Low Power Mode restores the light and bear")
        XCTAssertEqual(Self.suggestionCards(in: window), cards, "Leaving Low Power Mode changes nothing on the fixed grid")
        XCTAssertTrue(Self.marquees(in: window).isEmpty)
    }

    /// The P1 regression: at 375 × 667 the content and the four cards flow in a ScrollView, so the
    /// mode explanation ends above the first suggestion row instead of underneath the overlay.
    func testShortHomePageHasNoOverlapBetweenModeCopyAndSuggestions() throws {
        let storage = try IsolatedTestStorage(prefix: "device-strain-short")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil })
        controller.select(.poki)
        let page = HomePage(home: true, pick: { _ in }) { EmptyView() }
            .environment(\.modeController, controller)
            .frame(width: 375, height: 667, alignment: .topLeading)
        let window = try show(page)
        settle(for: 5) {
            Self.suggestionCards(in: window).count == 4 && Self.accessibilityElement(in: window, identifier: "home.greeting") != nil
        }
        let cards = Self.suggestionCards(in: window)
        let greeting = try XCTUnwrap(Self.accessibilityElement(in: window, identifier: "home.greeting"))
        let greetingFrame = greeting.accessibilityFrame
        XCTAssertEqual(cards.count, 4)
        XCTAssertGreaterThan(greetingFrame.height, 0, "The greeting is laid out on the short page")
        XCTAssertGreaterThanOrEqual(cards.map(\.frame.minY).min() ?? 0, greetingFrame.maxY - 0.5,
                                    "Suggestion cards flow below greeting and hero: greeting=\(greetingFrame), cards=\(cards.map(\.frame))")
        XCTAssertTrue(Self.marquees(in: window).isEmpty, "The short page uses the flowing layout, not a marquee")
    }

    func testAHotPhoneStillDrawsTheFlatBearAndKeepsTheFixedGrid() throws {
        let window = try show(VStack {
            PokiPortrait(mood: .ready, side: 80)
            HomePage(home: true, pick: { _ in }) { EmptyView() }
        })
        // HomePage's approved hero is a static artwork now; this explicit model portrait is the one renderer.
        settle(for: 10) { !Self.suggestionCards(in: window).isEmpty && Self.bears(in: window) == 1 }
        let cards = Self.suggestionCards(in: window)
        XCTAssertFalse(cards.isEmpty)
        XCTAssertTrue(Self.marquees(in: window).isEmpty, "The suggestion grid never scrolls on its own")
        XCTAssertEqual(Self.bears(in: window), 1, "The explicit three-dimensional portrait draws on a phone at ease")

        DeviceStrain.shared.hot = true
        settle(for: 10) { Self.bears(in: window) == 0 }
        XCTAssertEqual(Self.bears(in: window), 0, "Running hot, the bear must be its flat picture, with no renderer")
        XCTAssertTrue(DeviceStrain.shared.resting)
        XCTAssertEqual(Self.suggestionCards(in: window), cards, "The fixed suggestion grid stays mounted and unchanged")

        DeviceStrain.shared.hot = false
        settle(for: 10) { Self.bears(in: window) == 1 }
        XCTAssertEqual(Self.bears(in: window), 1, "Cooled down, the three-dimensional portrait comes back")
        XCTAssertFalse(DeviceStrain.shared.resting)
        XCTAssertEqual(Self.suggestionCards(in: window), cards, "The suggestion grid stays mounted and unchanged")
        XCTAssertTrue(Self.marquees(in: window).isEmpty)
    }

    private func show(_ page: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: page.environment(\.accessibilityEnabled, true))
        window.makeKeyAndVisible()
        self.window = window
        return window
    }

    private func settle(for seconds: TimeInterval = 3, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// The three-dimensional bear's renderers on the page (`BearCanvas`, private to its file).
    private static func bears(in view: UIView) -> Int {
        (String(describing: type(of: view)) == "BearCanvas" ? 1 : 0) + view.subviews.reduce(0) { $0 + bears(in: $1) }
    }

    private static func marquees(in view: UIView) -> [MarqueeScrollView] {
        (view as? MarqueeScrollView).map { [$0] } ?? view.subviews.flatMap { marquees(in: $0) }
    }

    private struct SuggestionCard: Equatable {
        var id: String
        var frame: CGRect
    }

    /// The suggestion cards on the page as VoiceOver sees them: one entry per button, keeping
    /// duplicates when two cards happen to use the same app identifier.
    private static func suggestionCards(in root: NSObject) -> [SuggestionCard] {
        var found: [SuggestionCard] = []
        var pending: [NSObject] = [root]
        var visited = Set<ObjectIdentifier>()
        let selector = NSSelectorFromString("accessibilityIdentifier")
        while let item = pending.popLast() {
            guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
            if item.responds(to: selector), let id = item.perform(selector)?.takeUnretainedValue() as? String,
               id.hasPrefix("home.idea."), item.accessibilityTraits.contains(.button) {
                found.append(SuggestionCard(id: id, frame: item.accessibilityFrame))
            }
            if let view = item as? UIView { pending.append(contentsOf: view.subviews) }
            if let children = item.accessibilityElements { pending.append(contentsOf: children.compactMap { $0 as? NSObject }) }
            let count = item.accessibilityElementCount()
            if count > 0 && count < 1000 {
                for index in 0..<count {
                    if let child = item.accessibilityElement(at: index) as? NSObject { pending.append(child) }
                }
            }
        }
        return found.sorted { lhs, rhs in
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            if abs(lhs.frame.minY - rhs.frame.minY) > 0.5 { return lhs.frame.minY < rhs.frame.minY }
            return lhs.frame.minX < rhs.frame.minX
        }
    }

    private static func rows(of cards: [SuggestionCard]) -> [[SuggestionCard]] {
        var rows: [[SuggestionCard]] = []
        for card in cards.sorted(by: { $0.frame.minY < $1.frame.minY }) {
            if let last = rows.indices.last, abs(rows[last][0].frame.minY - card.frame.minY) <= 1 {
                rows[last].append(card)
            } else {
                rows.append([card])
            }
        }
        return rows
    }

    private static func accessibilityElement(in root: NSObject, identifier: String) -> NSObject? {
        var pending: [NSObject] = [root]
        var visited = Set<ObjectIdentifier>()
        let selector = NSSelectorFromString("accessibilityIdentifier")
        while let item = pending.popLast() {
            guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
            if item.responds(to: selector), let id = item.perform(selector)?.takeUnretainedValue() as? String, id == identifier {
                return item
            }
            if let view = item as? UIView { pending.append(contentsOf: view.subviews) }
            if let children = item.accessibilityElements { pending.append(contentsOf: children.compactMap { $0 as? NSObject }) }
            let count = item.accessibilityElementCount()
            if count > 0 && count < 1000 {
                for index in 0..<count {
                    if let child = item.accessibilityElement(at: index) as? NSObject { pending.append(child) }
                }
            }
        }
        return nil
    }
}
