import Foundation
import XCTest
@testable import Poki

final class ContextUsageTests: XCTestCase {
    private func message(_ role: ContextRole, _ text: String, tool: String? = nil, error: Bool? = nil) -> ContextMessage {
        ContextMessage(role: role, text: text, toolName: tool, isError: error, timestamp: 1)
    }

    // MARK: Token usage

    func testTokenUsageAccumulatesProviderAndEstimatedSeparately() {
        let providerUsage = TokenUsage(input: 100, output: 20, reasoning: 10, cacheRead: 300, cacheWrite: 40)
        let estimate = TokenUsage(input: 50, output: 5, reasoning: 2)
        XCTAssertEqual(providerUsage.totalTokens, 460)
        XCTAssertEqual(providerUsage.promptTokens, 440)

        var usage = SessionUsage()
        usage.record(UsageRecord(usage: providerUsage, source: .provider, contextTokens: 460, contextLimit: 128_000))
        usage.record(UsageRecord(usage: estimate, source: .estimated, contextTokens: 515, contextLimit: 128_000))

        XCTAssertEqual(usage.providerTotal, providerUsage)
        XCTAssertEqual(usage.estimatedTotal, estimate)
        XCTAssertEqual(usage.total, TokenUsage(input: 150, output: 25, reasoning: 12, cacheRead: 300, cacheWrite: 40))
        XCTAssertEqual(usage.lastContextTokens, 515)
        XCTAssertEqual(usage.peakContextTokens, 515)
        XCTAssertEqual(usage.lastContextLimit, 128_000)
        XCTAssertTrue(usage.isMixedSources)
        XCTAssertEqual(usage.sourceSummary, "服务端用量 + 估算")
        XCTAssertEqual(usage.lastContextSource, .estimated)
        XCTAssertEqual(usage.contextSourceLabel, "估算")
        usage.updateContext(tokens: 120, limit: 128_000)
        XCTAssertEqual(usage.lastContextSource, .estimated, "compaction/manual context counts are marked as estimates")
        XCTAssertEqual(usage.contextSourceLabel, "估算")
        XCTAssertEqual(UsageSource.provider.label, "服务端用量")
        XCTAssertEqual(UsageSource.estimated.label, "估算")
        XCTAssertTrue(UsageSource.estimated.detail.contains("不是计费"))
    }

    func testSessionUsageRecordCapKeepsCumulativeTotals() {
        var usage = SessionUsage()
        for _ in 0..<20 {
            usage.record(UsageRecord(usage: TokenUsage(input: 1, output: 1), source: .provider), maxRecords: 5)
        }
        XCTAssertEqual(usage.records.count, 5)
        XCTAssertEqual(usage.providerTotal.totalTokens, 40)
        XCTAssertEqual(usage.estimatedTotal, .zero)
    }

    func testContextUpdateAfterCompactionDoesNotInventUsageRecord() {
        var usage = SessionUsage()
        usage.record(UsageRecord(usage: TokenUsage(input: 100, output: 10), source: .provider, contextTokens: 500, contextLimit: 32_768))
        XCTAssertEqual(usage.lastContextSource, .provider)
        usage.updateContext(tokens: 120, limit: 32_768)
        XCTAssertEqual(usage.lastContextSource, .estimated)
        XCTAssertEqual(usage.records.count, 1)
        XCTAssertEqual(usage.total.totalTokens, 110)
        XCTAssertEqual(usage.lastContextTokens, 120)
        XCTAssertEqual(usage.peakContextTokens, 500)
    }

    func testTokenEstimator() {
        XCTAssertEqual(TokenEstimator.tokens(in: ""), 0)
        XCTAssertEqual(TokenEstimator.tokens(in: "abcd"), 1)
        XCTAssertEqual(TokenEstimator.tokens(in: "abcdefgh"), 2)
        XCTAssertGreaterThanOrEqual(TokenEstimator.tokens(in: "你好世界"), 2)
        XCTAssertEqual(TokenEstimator.tokens(role: .user, text: "hello"), 2 + 4)
        XCTAssertEqual(TokenEstimator.contextTokens(messages: []), 0)
        XCTAssertGreaterThan(TokenEstimator.contextTokens(messages: [message(.user, "hello"), message(.assistant, "hi")]), 0)
    }

    // MARK: Budget and settings

    func testContextBudgetUsesConservativeDefaultWhenUnknown() {
        XCTAssertEqual(ContextBudget.resolved(reportedWindow: nil).contextWindow, 32_768)
        XCTAssertEqual(ContextBudget.resolved(reportedWindow: 0).contextWindow, 32_768)
        XCTAssertEqual(ContextBudget.resolved(reportedWindow: 512).contextWindow, 32_768)

        let budget = ContextBudget.resolved(reportedWindow: 200_000)
        XCTAssertEqual(budget.contextWindow, 200_000)
        XCTAssertEqual(budget.outputReserve, 16_384)
        XCTAssertEqual(budget.usableWindow, 200_000 - 16_384)
        XCTAssertEqual(budget.pressure(used: 0), .normal)
        XCTAssertEqual(budget.pressure(used: 110_000), .elevated)
        XCTAssertEqual(budget.pressure(used: 160_000), .high)
        XCTAssertEqual(budget.pressure(used: 190_000), .critical)
        XCTAssertTrue(budget.shouldAutoCompact(used: 170_000, ratio: 0.80))
        XCTAssertFalse(budget.shouldAutoCompact(used: 170_000, ratio: 0))
        XCTAssertEqual(budget.remaining(used: 190_000), 0)
    }

    func testAutoCompactThresholdIsSelectableAndPersisted() {
        let suite = "poki.context.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ContextSettings.autoCompactRatio(defaults: defaults), ContextSettings.defaultAutoCompactRatio)
        XCTAssertEqual(ContextSettings.keepRecent(defaults: defaults), ContextSettings.defaultKeepRecent)

        defaults.set(0.0, forKey: ContextSettings.autoCompactKey)
        XCTAssertEqual(ContextSettings.autoCompactRatio(defaults: defaults), 0, "zero disables automatic compaction")
        defaults.set(0.75, forKey: ContextSettings.autoCompactKey)
        XCTAssertEqual(ContextSettings.autoCompactRatio(defaults: defaults), 0.75)
        defaults.set(12, forKey: ContextSettings.keepRecentKey)
        XCTAssertEqual(ContextSettings.keepRecent(defaults: defaults), 12)
        XCTAssertEqual(ContextSettings.autoCompactLabel(0), "关闭")
        XCTAssertEqual(ContextSettings.autoCompactLabel(0.8), "80%")
    }

    // MARK: Compaction

    func testEmptyAndShortSessionsSkipCompaction() {
        if case .skipped = ContextCompactor.compact(messages: [], keepRecent: 4) {} else {
            XCTFail("An empty session should not compact")
        }
        if case .skipped = ContextCompactor.compact(messages: [message(.system, "system prompt")], keepRecent: 4) {} else {
            XCTFail("A system-only session should not compact")
        }
        let short = [message(.system, "system"), message(.user, "hello"), message(.assistant, "hi")]
        if case .skipped = ContextCompactor.compact(messages: short, keepRecent: 8) {} else {
            XCTFail("A session shorter than the recent window should not compact")
        }
    }

    func testCompactionKeepsSystemPromptRecentMessagesAndArchive() throws {
        let conversation: [ContextMessage] = [
            message(.system, "SYSTEM PROMPT"),
            message(.user, "first request"),
            message(.assistant, "first answer"),
            message(.user, "second request"),
            message(.assistant, "second answer"),
            message(.user, "third request"),
            message(.assistant, "third answer"),
        ]
        let result = ContextCompactor.compact(messages: conversation, keepRecent: 2, model: "test/model", archiveID: "archive-basic")
        guard case .compacted(let compacted) = result else { return XCTFail("expected compaction") }

        XCTAssertEqual(compacted.plan.droppedIndices, [1, 2, 3, 4])
        XCTAssertEqual(compacted.plan.keptIndices, [0, 5, 6])
        XCTAssertEqual(compacted.keptMessages.map(\.text), ["SYSTEM PROMPT", "third request", "third answer"])
        XCTAssertEqual(compacted.archive.messages.count, conversation.count, "archive keeps every original message")
        XCTAssertEqual(compacted.archive.messages.last?.text, "third answer")
        XCTAssertEqual(compacted.archive.replacedMessageCount, 4)
        XCTAssertEqual(compacted.archive.keptMessageCount, 3)
        XCTAssertEqual(compacted.archive.summary, compacted.summary)
        XCTAssertTrue(compacted.summary.contains("first request"), "summary covers dropped user request")
        XCTAssertTrue(compacted.summary.contains("Context summary"))

        let reduced = ContextCompactor.messagesAfterCompaction(summary: compacted.summary, kept: compacted.keptMessages)
        XCTAssertEqual(reduced.first?.role, .user)
        XCTAssertEqual(reduced.first?.text, compacted.summary)
        XCTAssertEqual(reduced.last?.text, "third answer", "newest message stays intact after summary replacement")
        XCTAssertFalse(reduced.contains { $0.text == "first request" }, "old messages are replaced by the summary")
    }

    func testCompactionToolBoundaryKeepsCallAndResultsTogether() {
        let messages: [ContextMessage] = [
            message(.system, "system"),
            message(.user, "task"),
            message(.assistant, "[tool call look]"),
            message(.tool, "result 1", tool: "look"),
            message(.tool, "result 2", tool: "look"),
            message(.user, "follow up"),
            message(.assistant, "final answer"),
        ]
        let narrow = ContextCompactor.plan(messages: messages, keepRecent: 2)
        XCTAssertTrue(narrow.keptIndices.contains(0), "system prompt kept")
        XCTAssertEqual(narrow.keptIndices.last, 6, "newest message kept")
        let firstKeptConversational = narrow.keptIndices.first { $0 != 0 }.map { messages[$0].role }
        XCTAssertNotEqual(firstKeptConversational, .tool, "kept window never starts with an orphan tool result")
        XCTAssertTrue(narrow.droppedIndices.contains(2) && narrow.droppedIndices.contains(3) && narrow.droppedIndices.contains(4),
                      "tool call and its results are dropped together")

        let wide = ContextCompactor.plan(messages: messages, keepRecent: 4)
        XCTAssertTrue(wide.keptIndices.contains(2), "assistant tool call kept when its results are kept")
        XCTAssertTrue(wide.keptIndices.contains(3) && wide.keptIndices.contains(4))
        XCTAssertEqual(wide.keptIndices.last, 6)
    }

    func testVeryLongSessionCompactsToBoundedSummaryWithoutLosingNewest() throws {
        var longMessages: [ContextMessage] = [message(.system, "system")]
        for i in 0..<3_000 {
            if i % 5 == 4 {
                longMessages.append(message(.tool, "tool output \(i) " + String(repeating: "x", count: 200), tool: "look", error: i % 15 == 4))
            } else if i % 2 == 0 {
                longMessages.append(message(.user, "request number \(i) " + String(repeating: "u", count: 120)))
            } else {
                longMessages.append(message(.assistant, "answer number \(i) " + String(repeating: "a", count: 120)))
            }
        }
        let result = ContextCompactor.compact(messages: longMessages, keepRecent: 8, model: "long/model", archiveID: "archive-long")
        guard case .compacted(let compacted) = result else { return XCTFail("expected compaction") }

        XCTAssertEqual(compacted.archive.messages.count, longMessages.count, "very long history is archived in full")
        XCTAssertEqual(compacted.keptMessages.last?.text, longMessages.last?.text, "latest message survives")
        XCTAssertGreaterThanOrEqual(compacted.keptMessages.count, 8)
        XCTAssertEqual(compacted.keptMessages.filter { $0.role == .system }.count, 1)
        XCTAssertLessThanOrEqual(compacted.summary.count, 4_050, "summary stays within the configured character budget")
        XCTAssertTrue(compacted.summary.contains("Context summary"))
        let keptConversational = compacted.plan.keptIndices.filter { longMessages[$0].role != .system }
        XCTAssertGreaterThanOrEqual(keptConversational.count, 8)
    }

    func testSummaryFailureKeepsOriginalHistoryInArchive() {
        struct Boom: Error {}
        let conversation: [ContextMessage] = [
            message(.system, "SYSTEM PROMPT"),
            message(.user, "first request"),
            message(.assistant, "first answer"),
            message(.user, "latest request"),
            message(.assistant, "latest answer"),
        ]
        let result = ContextCompactor.compact(messages: conversation, keepRecent: 2, model: "test/model", archiveID: "archive-fail") { _ in
            throw Boom()
        }
        guard case .failed(let archive, let reason) = result else { return XCTFail("expected failure") }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertTrue(archive.summary.isEmpty)
        XCTAssertEqual(archive.messages.map(\.text), conversation.map(\.text), "failed summary still archives the full original history")
        XCTAssertEqual(archive.messages.last?.text, "latest answer")

        let blank = ContextCompactor.compact(messages: conversation, keepRecent: 2, archiveID: "archive-blank") { _ in "   " }
        guard case .failed(let blankArchive, _) = blank else { return XCTFail("empty summary is a failure") }
        XCTAssertEqual(blankArchive.messages.count, conversation.count)
    }

    func testPrivateArchiveStoreRoundTripAndRestoreKeepsNewestMessage() throws {
        let conversation: [ContextMessage] = [
            message(.system, "SYSTEM PROMPT"),
            message(.user, "first request"),
            message(.assistant, "first answer"),
            message(.user, "second request"),
            message(.assistant, "final answer"),
        ]
        let result = ContextCompactor.compact(messages: conversation, keepRecent: 2, model: "test/model", archiveID: "archive-store")
        guard case .compacted(let compacted) = result else { return XCTFail("expected compaction") }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("poki-context-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContextArchiveStore(directory: directory)
        let url = try store.fileURL(for: compacted.archive.id)
        XCTAssertTrue(url.path.hasPrefix(directory.standardizedFileURL.path), "archive file stays in the provided private directory")
        XCTAssertFalse(url.path.contains("/Documents/"), "archive must not be written under Documents")
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)

        try store.save(compacted.archive)
        XCTAssertTrue(store.exists(id: compacted.archive.id))
        let loaded = try store.load(id: compacted.archive.id)
        XCTAssertEqual(loaded, compacted.archive)
        let restored = ContextCompactor.restoredMessages(from: loaded)
        XCTAssertEqual(restored.map(\.text), conversation.map(\.text))
        XCTAssertEqual(restored.last?.text, "final answer", "restored latest message stays intact")
        XCTAssertEqual(restored.last?.role, .assistant)

        XCTAssertThrowsError(try store.fileURL(for: "../escape"))
        XCTAssertThrowsError(try store.load(id: "missing"))
        try store.delete(id: compacted.archive.id)
        XCTAssertFalse(store.exists(id: compacted.archive.id))
    }

    func testPrivateArchiveStoreNeverTargetsDocumentsDirectory() {
        let path = ContextArchiveStore.applicationSupport.directory.standardizedFileURL.path
        XCTAssertTrue(path.contains("Application Support"), "archives live in Application Support: \(path)")
        XCTAssertFalse(path.contains("/Documents/") || path.hasSuffix("/Documents"), "archives are not in Documents")
    }

    // MARK: Session restore with compaction

    func testRestoredSessionWithActiveCompactionUsesSummaryAndNewMessagesOnly() {
        let old = Date(timeIntervalSince1970: 1_000)
        let compactedAt = Date(timeIntervalSince1970: 1_500)
        let recent = Date(timeIntervalSince1970: 2_000)
        var oldRequest = ChatEntry(.you("OLD SECRET REQUEST", delivered: true)); oldRequest.at = old
        var oldReply = ChatEntry(.poki("OLD REPLY")); oldReply.at = old
        var newRequest = ChatEntry(.you("NEW MESSAGE AFTER COMPACTION", delivered: true)); newRequest.at = recent
        var session = SavedSession(id: "restored", kind: .poki, client: nil, title: "Context", started: old, updated: recent, live: false, outcome: .done, entries: [oldRequest, oldReply, newRequest], calls: [])
        session.contextCompaction = ContextCompactionState(summary: "SUMMARY OF OLD MESSAGES", compactedAt: compactedAt, archiveID: "archive-1", model: "test/model", replacedMessageCount: 2, keptMessageCount: 0)
        session.contextUsage = SessionUsage()

        let context = session.modelContext
        XCTAssertTrue(context.contains("SUMMARY OF OLD MESSAGES"))
        XCTAssertTrue(context.contains("NEW MESSAGE AFTER COMPACTION"))
        XCTAssertFalse(context.contains("OLD SECRET REQUEST"), "messages before the compaction are replaced by the summary")
        XCTAssertFalse(context.contains("OLD REPLY"), "old replies are replaced by the summary")
    }

    func testLegacySavedSessionWithoutContextFieldsStillDecodes() throws {
        var session = SavedSession(id: "legacy", kind: .poki, client: nil, title: "Legacy", started: Date(timeIntervalSince1970: 1), updated: Date(timeIntervalSince1970: 2), live: false, outcome: nil, entries: [], calls: [])
        session.contextUsage = SessionUsage()
        session.contextCompaction = ContextCompactionState(summary: "x", archiveID: "a")
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        json.removeValue(forKey: "contextUsage")
        json.removeValue(forKey: "contextArchives")
        json.removeValue(forKey: "contextCompaction")
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(SavedSession.self, from: data)
        XCTAssertNil(decoded.contextUsage)
        XCTAssertNil(decoded.contextArchives)
        XCTAssertNil(decoded.contextCompaction)
        XCTAssertEqual(decoded.id, "legacy")
    }
}
