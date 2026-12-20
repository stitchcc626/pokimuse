// MuseSandboxMessageChainTests.swift — pokimuse
// Unit tests for the per-message Muse execution chain: timeline filtering by turn token in
// chronological order, choosing the last assistant entry per turn so split bubbles show one
// chain, and the sessionID+turnToken expansion memory reused under a message bubble.
import Foundation
import XCTest
@testable import Poki

final class MuseSandboxMessageChainTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 2_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        baseDate.addingTimeInterval(seconds)
    }

    private func makeItem(turnToken: UUID, kind: MuseSandboxTimelineItem.Kind = .command,
                          title: String = "step", at seconds: TimeInterval) -> MuseSandboxTimelineItem {
        MuseSandboxTimelineItem(
            token: UUID(),
            turnToken: turnToken,
            kind: kind,
            title: title,
            toolName: kind == .command ? "shell_execute" : "",
            command: kind == .command ? "ls" : "",
            startedAt: at(seconds),
            endedAt: at(seconds + 1))
    }

    // MARK: - Filtering

    func testItemsFiltersOneTurnTokenAndKeepsChronologicalOrder() {
        let firstTurn = UUID()
        let secondTurn = UUID()
        let items = [
            makeItem(turnToken: firstTurn, kind: .thinking, title: "深度思考", at: 0),
            makeItem(turnToken: secondTurn, at: 1),
            makeItem(turnToken: firstTurn, at: 2),
            makeItem(turnToken: secondTurn, at: 3),
            makeItem(turnToken: firstTurn, kind: .thinking, title: "深度思考", at: 4)
        ]
        let filtered = MuseSandboxMessageChain.items(in: items, for: firstTurn)
        XCTAssertEqual(filtered.map(\.id), [items[0].id, items[2].id, items[4].id])
        XCTAssertTrue(filtered.allSatisfy { $0.turnToken == firstTurn })
        XCTAssertFalse(filtered.contains { $0.id == items[1].id || $0.id == items[3].id })
        XCTAssertEqual(MuseSandboxMessageChain.items(in: items, for: UUID()).count, 0)
        XCTAssertEqual(MuseSandboxMessageChain.items(in: [], for: firstTurn).count, 0)
    }

    // MARK: - Last assistant entry per turn

    func testLastAssistantEntryIDsPicksOnlyLastPokiEntryPerToken() {
        let firstTurn = UUID()
        let secondTurn = UUID()
        var firstBubble = ChatEntry(.poki("第一段"))
        firstBubble.museTurnToken = firstTurn
        var firstBubbleContinuation = ChatEntry(.poki("第二段"))
        firstBubbleContinuation.museTurnToken = firstTurn
        var secondBubble = ChatEntry(.poki("另一轮"))
        secondBubble.museTurnToken = secondTurn
        var secondBubbleContinuation = ChatEntry(.poki("另一轮续"))
        secondBubbleContinuation.museTurnToken = secondTurn
        let plainBubble = ChatEntry(.poki("普通回复"))
        let userEntry = ChatEntry(.you("问", delivered: true))
        var planWithToken = ChatEntry(.plan([]))
        planWithToken.museTurnToken = firstTurn

        let entries = [userEntry, firstBubble, firstBubbleContinuation, planWithToken,
                       secondBubble, plainBubble, secondBubbleContinuation]
        let ids = MuseSandboxMessageChain.lastAssistantEntryIDs(entries: entries)
        XCTAssertEqual(ids, Set([firstBubbleContinuation.id, secondBubbleContinuation.id]))
        XCTAssertFalse(ids.contains(firstBubble.id), "A split turn shows the chain once, under its last bubble")
        XCTAssertFalse(ids.contains(secondBubble.id))
        XCTAssertFalse(ids.contains(planWithToken.id), "Non-.poki entries never render the chain")
        XCTAssertFalse(ids.contains(plainBubble.id), "Entries without a turn token render no chain")
    }

    func testLastAssistantEntryIDsIsEmptyWithoutTokenizedBubbles() {
        let entries = [ChatEntry(.poki("普通回复")), ChatEntry(.you("问", delivered: true))]
        XCTAssertTrue(MuseSandboxMessageChain.lastAssistantEntryIDs(entries: entries).isEmpty)
        XCTAssertTrue(MuseSandboxMessageChain.lastAssistantEntryIDs(entries: []).isEmpty)
    }

    // MARK: - Expansion memory

    func testExpansionDefaultsCollapsedAndRemembersSessionTurnKey() {
        let suiteName = "MuseSandboxMessageChainTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = MuseSandboxChainExpansionStore(defaults: defaults)
        let session = "session-a"
        let turn = UUID()
        XCTAssertFalse(store.isExpanded(sessionID: session, turnToken: turn), "Collapsed by default")
        store.setExpanded(true, sessionID: session, turnToken: turn)
        XCTAssertTrue(store.isExpanded(sessionID: session, turnToken: turn))
        XCTAssertEqual(MuseSandboxChainExpansionStore.entryKey(sessionID: session, turnToken: turn),
                       "session-a|\(turn.uuidString.lowercased())")
        XCTAssertFalse(store.isExpanded(sessionID: "session-b", turnToken: turn), "Other sessions stay untouched")
        store.setExpanded(false, sessionID: session, turnToken: turn)
        XCTAssertFalse(store.isExpanded(sessionID: session, turnToken: turn))
        store.reset()
        XCTAssertFalse(store.isExpanded(sessionID: session, turnToken: turn))
    }
}
