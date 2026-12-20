// MuseSandboxExecutionChain.swift — pokimuse
// Pure model, presenter and persistence for the grouped Muse execution chain: every thinking
// card and command card of one model run (shared turn token) folds into one "execution chain"
// group. Groups collapse by default; per-session expansion memory lives in UserDefaults, keyed by
// sessionID + turn token so different conversations never share state. Also holds the single-line
// item summaries (thinking count, tool name/duration/status) and the bulk expand/collapse action
// copy. Nothing here renders SwiftUI, so all of it is unit tested directly.
import CoreGraphics
import Foundation

/// One execution-chain group: all thinking and command cards of a single model run, in order.
struct MuseSandboxExecutionGroup: Identifiable, Equatable, Sendable {
    let turnToken: UUID
    let items: [MuseSandboxTimelineItem]

    var id: UUID { turnToken }

    /// Number of thinking cards (segments) in this round.
    var thinkingCount: Int { items.reduce(0) { $0 + ($1.kind == .thinking ? 1 : 0) } }

    /// Number of command/tool cards in this round.
    var toolCount: Int { items.reduce(0) { $0 + ($1.kind == .command ? 1 : 0) } }

    /// True while any card of the round has not been finalized yet.
    var isRunning: Bool { items.contains { $0.endedAt == nil } }

    /// True when any command card of the round finished with a failure.
    var hasFailed: Bool { items.contains { $0.kind == .command && $0.failed } }
}

/// Folds an ordered timeline into consecutive groups that share a turn token. Items of one round
/// are contiguous in practice; consecutive grouping keeps the chronological order even if a
/// legacy item (turn token == own token) sits between two rounds.
enum MuseSandboxChainGrouper {
    static func groups(from timeline: [MuseSandboxTimelineItem]) -> [MuseSandboxExecutionGroup] {
        var result: [MuseSandboxExecutionGroup] = []
        var currentToken: UUID?
        var bucket: [MuseSandboxTimelineItem] = []
        for item in timeline {
            if currentToken == item.turnToken, !bucket.isEmpty {
                bucket.append(item)
            } else {
                if let currentToken, !bucket.isEmpty {
                    result.append(MuseSandboxExecutionGroup(turnToken: currentToken, items: bucket))
                }
                currentToken = item.turnToken
                bucket = [item]
            }
        }
        if let currentToken, !bucket.isEmpty {
            result.append(MuseSandboxExecutionGroup(turnToken: currentToken, items: bucket))
        }
        return result
    }
}

/// Status of one detail row: running, finished successfully, or finished with a failure.
enum MuseSandboxChainItemStatus: Equatable, Sendable {
    case running
    case succeeded
    case failed
}

/// View-independent copy, identifiers, status and summary helpers for the execution chain.
enum MuseSandboxChainPresenter {
    static let chainIdentifier = "muse.chain"
    static let groupIdentifierPrefix = "muse.chain.group"
    static let itemIdentifierPrefix = "muse.chain.item"
    static let itemDetailIdentifierPrefix = "muse.chain.itemDetail"
    static let expandAllIdentifier = "muse.chain.expandAll"
    static let collapseAllIdentifier = "muse.chain.collapseAll"
    static let messageChainIdentifier = "muse.chain.message"
    static let terminalIdentifier = "muse.chain.terminal"
    static let compactInlineHeight: CGFloat = 150
    static let expandedTextMaxHeightCompact: CGFloat = 120
    static let expandedTextMaxHeightFull: CGFloat = 200
    /// Inline panel row metrics used for the initial placeholder before layout measures content.
    static let compactRowHeight: CGFloat = 28
    static let fullRowHeight: CGFloat = 34
    static let compactRowSpacing: CGFloat = 4
    static let fullRowSpacing: CGFloat = 6
    static let compactVerticalPadding: CGFloat = 8
    static let fullVerticalPadding: CGFloat = 20
    static let compactBulkHeaderHeight: CGFloat = 24
    static let fullBulkHeaderHeight: CGFloat = 28
    static let expandedDetailInitialHeightCompact: CGFloat = 36
    static let expandedDetailInitialHeight: CGFloat = 44

    // MARK: - Inline layout

    /// The inline panel fits its measured content height and caps at `maxHeight`; content taller
    /// than the cap scrolls inside the panel instead of the panel reserving the whole cap while
    /// only one row is visible.
    static func fittedInlineHeight(contentHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        let cap = maxHeight.isFinite ? max(0, maxHeight) : 0
        guard contentHeight.isFinite else { return cap }
        return min(max(0, contentHeight), cap)
    }

    static func inlinePanelScrolls(contentHeight: CGFloat, maxHeight: CGFloat) -> Bool {
        contentHeight.isFinite && contentHeight > max(0, maxHeight)
    }

    /// Rows the inline panel draws: one group header per group plus one detail row per item of each
    /// expanded group.
    static func visibleRowCount(groups: [MuseSandboxExecutionGroup], expandedTokens: Set<UUID>) -> Int {
        groups.reduce(0) { total, group in
            total + 1 + (expandedTokens.contains(group.turnToken) ? group.items.count : 0)
        }
    }

    /// Placeholder height before the first layout measurement: content rows, spacing, vertical
    /// padding and the bulk-actions header. Once measured, `fittedInlineHeight` uses the real
    /// content height.
    static func estimatedInlineHeight(rowCount: Int, includesBulkHeader: Bool = true,
                                      style: MuseSandboxTimelineView.Style = .compact) -> CGFloat {
        let rows = max(0, rowCount)
        let compact = style == .compact
        let rowHeight = compact ? compactRowHeight : fullRowHeight
        let spacing = compact ? compactRowSpacing : fullRowSpacing
        let padding = compact ? compactVerticalPadding : fullVerticalPadding
        let header = includesBulkHeader ? (compact ? compactBulkHeaderHeight : fullBulkHeaderHeight) : 0
        let blocks = rows + (includesBulkHeader ? 1 : 0)
        return padding + CGFloat(rows) * rowHeight + header + CGFloat(max(0, blocks - 1)) * spacing
    }

    // MARK: - Copy

    static func thinkingTitle() -> String {
        ModeCopy.text(en: "Thinking", zhHans: "深度思考", zhHant: "深度思考")
    }

    static func toolsTitle() -> String {
        ModeCopy.text(en: "Tools", zhHans: "工具", zhHant: "工具")
    }

    static func chainTitle() -> String {
        ModeCopy.text(en: "Execution chain", zhHans: "执行链路", zhHant: "執行鏈路")
    }

    static func expandAllTitle() -> String {
        ModeCopy.text(en: "Expand all", zhHans: "全部展开", zhHant: "全部展開")
    }

    static func collapseAllTitle() -> String {
        ModeCopy.text(en: "Collapse all", zhHans: "全部收起", zhHant: "全部收起")
    }

    static func runningText() -> String {
        ModeCopy.text(en: "Running", zhHans: "运行中", zhHant: "運行中")
    }

    static func failedText() -> String {
        ModeCopy.text(en: "Failed", zhHans: "失败", zhHant: "失敗")
    }

    static func succeededText() -> String {
        ModeCopy.text(en: "Done", zhHans: "完成", zhHant: "完成")
    }

    static func expandedStateText() -> String {
        ModeCopy.text(en: "Expanded", zhHans: "已展开", zhHant: "已展開")
    }

    static func collapsedStateText() -> String {
        ModeCopy.text(en: "Collapsed", zhHans: "已收起", zhHant: "已收起")
    }

    static func expandHint() -> String {
        ModeCopy.text(en: "Expand detail", zhHans: "展开详情", zhHant: "展開詳情")
    }

    static func collapseHint() -> String {
        ModeCopy.text(en: "Collapse detail", zhHans: "收起详情", zhHant: "收起詳情")
    }

    static func terminalTitle() -> String {
        ModeCopy.text(en: "Terminal", zhHans: "终端", zhHant: "終端")
    }

    static func terminalAccessibilityHint() -> String {
        ModeCopy.text(en: "Opens the Muse live terminal",
                      zhHans: "打开 Muse 实时终端",
                      zhHant: "開啟 Muse 即時終端")
    }

    /// Unique accessibility identifier for the per-message terminal button (first turn token of
    /// the chain shown), so several message chains in one conversation stay distinguishable.
    static func terminalButtonIdentifier(_ turnTokens: [UUID]) -> String {
        "\(terminalIdentifier).\(turnTokens.first?.uuidString ?? "shared")"
    }

    /// Unique accessibility identifier for the per-message chain wrapper of `turnToken`.
    static func messageChainElementIdentifier(_ turnToken: UUID) -> String {
        "\(messageChainIdentifier).\(turnToken.uuidString)"
    }

    // MARK: - Identifiers

    static func groupIdentifier(_ group: MuseSandboxExecutionGroup) -> String {
        "\(groupIdentifierPrefix).\(group.turnToken.uuidString)"
    }

    static func itemIdentifier(_ item: MuseSandboxTimelineItem) -> String {
        "\(itemIdentifierPrefix).\(item.id.uuidString)"
    }

    static func itemDetailIdentifier(_ item: MuseSandboxTimelineItem) -> String {
        "\(itemDetailIdentifierPrefix).\(item.id.uuidString)"
    }

    // MARK: - Titles and status

    /// "深度思考 3 · 工具 1" / "Thinking 3 · Tools 1". Zero-count halves are omitted, so a
    /// command-only group reads "工具 1" and a thinking-only group reads "深度思考 3".
    static func groupTitle(_ group: MuseSandboxExecutionGroup) -> String {
        var parts: [String] = []
        if group.thinkingCount > 0 { parts.append("\(thinkingTitle()) \(group.thinkingCount)") }
        if group.toolCount > 0 { parts.append("\(toolsTitle()) \(group.toolCount)") }
        return parts.isEmpty ? chainTitle() : parts.joined(separator: " · ")
    }

    static func groupStateText(_ group: MuseSandboxExecutionGroup) -> String {
        if group.isRunning { return runningText() }
        if group.hasFailed { return failedText() }
        return succeededText()
    }

    static func groupAccessibilityValue(_ group: MuseSandboxExecutionGroup, isExpanded: Bool) -> String {
        "\(groupStateText(group)) · \(isExpanded ? expandedStateText() : collapsedStateText())"
    }

    static func itemTitle(_ item: MuseSandboxTimelineItem) -> String {
        item.kind == .thinking ? thinkingTitle() : item.title
    }

    static func status(_ item: MuseSandboxTimelineItem) -> MuseSandboxChainItemStatus {
        if item.isRunning { return .running }
        if item.kind == .command && item.failed { return .failed }
        return .succeeded
    }

    static func statusText(_ status: MuseSandboxChainItemStatus) -> String {
        switch status {
        case .running: return runningText()
        case .failed: return failedText()
        case .succeeded: return succeededText()
        }
    }

    /// Trailing copy on a single-line detail row: thinking shows its character count; a command
    /// shows its live/final duration, plus the running/failed state (successful rows stay quiet).
    static func itemTrailingText(_ item: MuseSandboxTimelineItem, now: Date = Date()) -> String {
        switch item.kind {
        case .thinking:
            return item.countLabel
        case .command:
            let itemStatus = MuseSandboxChainPresenter.status(item)
            var parts = [item.displayDuration(now: now)]
            if itemStatus != .succeeded { parts.append(statusText(itemStatus)) }
            return parts.joined(separator: " · ")
        }
    }

    static func itemAccessibilityLabel(_ item: MuseSandboxTimelineItem) -> String {
        switch item.kind {
        case .thinking: return "\(thinkingTitle()) \(item.countLabel)"
        case .command: return item.title
        }
    }

    static func itemAccessibilityValue(_ item: MuseSandboxTimelineItem, now: Date = Date()) -> String {
        switch item.kind {
        case .thinking:
            return "\(thinkingTitle()) · \(item.countLabel)"
        case .command:
            return "\(statusText(status(item))) · \(item.displayDuration(now: now))"
        }
    }

    /// Full detail for an expanded detail row: the complete thinking text, or the command
    /// (plus arguments for non-shell tools) and streamed output.
    static func expandedDetail(_ item: MuseSandboxTimelineItem) -> String {
        MuseSandboxTimelinePresenter.expandedDetail(item)
    }
}

/// Pure helpers for the per-message execution chain shown under an assistant bubble: which
/// timeline items belong to one turn, and which assistant entries should render the chain once
/// per turn (only the last `.poki` entry carrying that turn token).
enum MuseSandboxMessageChain {
    /// Timeline items belonging to `turnToken`, in their original chronological order.
    static func items(in timeline: [MuseSandboxTimelineItem], for turnToken: UUID) -> [MuseSandboxTimelineItem] {
        timeline.filter { $0.turnToken == turnToken }
    }

    /// IDs of the assistant entries that render their turn's chain: for every turn token with at
    /// least one `.poki` entry, the last such entry's id. A turn split across several streaming
    /// `.poki` entries therefore shows the chain only under its newest bubble.
    static func lastAssistantEntryIDs(entries: [ChatEntry]) -> Set<UUID> {
        var lastByToken: [UUID: UUID] = [:]
        for entry in entries {
            guard case .poki = entry.kind, let token = entry.museTurnToken else { continue }
            lastByToken[token] = entry.id
        }
        return Set(lastByToken.values)
    }
}

/// Per-session persistence of chain expansion state. Group entries are keyed by
/// "sessionID|turnToken"; a session-level default records the last "Expand all"/"Collapse all"
/// so groups that appear later in that session inherit it. Default when nothing is stored is
/// collapsed.
struct MuseSandboxChainExpansionStore {
    static let entriesKey = "muse.chain.expansion.entries.v1"
    static let sessionDefaultsKey = "muse.chain.expansion.sessionDefault.v1"
    static let defaultSessionKey = "default"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Normalized session component of the key. nil/blank collapses to a shared "default" slot.
    static func sessionKey(_ sessionID: String?) -> String {
        let trimmed = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? defaultSessionKey : trimmed
    }

    static func entryKey(sessionID: String?, turnToken: UUID) -> String {
        "\(sessionKey(sessionID))|\(turnToken.uuidString.lowercased())"
    }

    private func loadEntries() -> [String: Bool] {
        guard let raw = defaults.dictionary(forKey: Self.entriesKey) else { return [:] }
        var entries: [String: Bool] = [:]
        for (key, value) in raw {
            if let flag = value as? Bool { entries[key] = flag }
        }
        return entries
    }

    private func loadSessionDefaults() -> [String: Bool] {
        guard let raw = defaults.dictionary(forKey: Self.sessionDefaultsKey) else { return [:] }
        var entries: [String: Bool] = [:]
        for (key, value) in raw {
            if let flag = value as? Bool { entries[key] = flag }
        }
        return entries
    }

    /// Stored state of one group: explicit group entry first, then the session default,
    /// else collapsed (false).
    func isExpanded(sessionID: String?, turnToken: UUID) -> Bool {
        let key = Self.entryKey(sessionID: sessionID, turnToken: turnToken)
        if let entry = loadEntries()[key] { return entry }
        return loadSessionDefaults()[Self.sessionKey(sessionID)] ?? false
    }

    /// Remembers one group's expansion for this session only.
    func setExpanded(_ expanded: Bool, sessionID: String?, turnToken: UUID) {
        var entries = loadEntries()
        entries[Self.entryKey(sessionID: sessionID, turnToken: turnToken)] = expanded
        defaults.set(entries, forKey: Self.entriesKey)
    }

    /// "Expand all" / "Collapse all": applies to every group of the current session, persists
    /// each group entry and the session default for groups that appear later in the session.
    func setAll(expanded: Bool, sessionID: String?, turnTokens: [UUID]) {
        var entries = loadEntries()
        for token in turnTokens {
            entries[Self.entryKey(sessionID: sessionID, turnToken: token)] = expanded
        }
        defaults.set(entries, forKey: Self.entriesKey)
        var sessionDefaults = loadSessionDefaults()
        sessionDefaults[Self.sessionKey(sessionID)] = expanded
        defaults.set(sessionDefaults, forKey: Self.sessionDefaultsKey)
    }

    /// Expansion set for the given groups of one session.
    func expandedTokens(sessionID: String?, turnTokens: [UUID]) -> Set<UUID> {
        Set(turnTokens.filter { isExpanded(sessionID: sessionID, turnToken: $0) })
    }

    /// Removes all persisted expansion state (used by tests and session cleanup).
    func reset() {
        defaults.removeObject(forKey: Self.entriesKey)
        defaults.removeObject(forKey: Self.sessionDefaultsKey)
    }
}
