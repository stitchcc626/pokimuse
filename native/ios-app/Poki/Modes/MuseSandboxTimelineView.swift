// MuseSandboxTimelineView.swift — pokimuse
// Flat vertical rounded-capsule timeline of thinking and command cards for Muse sandbox runs.
// Each card is one line high while collapsed; tapping it expands the full thinking text or the
// complete command/arguments/output. Running command cards tick every second and freeze on their
// final duration once finished. The chat surface and the full terminal render the grouped
// execution-chain list (MuseSandboxExecutionChainView) instead; this flat view stays available
// for compact/full detail rendering and keeps the shared presenter helpers.
import SwiftUI

/// Pure, view-independent copy/identifiers/expansion helpers for the timeline; unit tested without
/// rendering SwiftUI.
enum MuseSandboxTimelinePresenter {
    static let containerIdentifier = "muse.timeline"
    static let thinkingIdentifier = "muse.timeline.thinking"
    static let commandIdentifier = "muse.timeline.command"
    static let inlineIdentifier = "muse.timeline.inline"
    static let maxInlineHeight: CGFloat = 190

    static func kindIdentifier(_ kind: MuseSandboxTimelineItem.Kind) -> String {
        kind == .thinking ? thinkingIdentifier : commandIdentifier
    }

    static func cardIdentifier(_ item: MuseSandboxTimelineItem) -> String {
        "muse.timeline.card.\(item.id.uuidString)"
    }

    static func expandedIdentifier(_ item: MuseSandboxTimelineItem) -> String {
        "muse.timeline.expanded.\(item.id.uuidString)"
    }

    static func countLabel(_ item: MuseSandboxTimelineItem) -> String? {
        item.kind == .thinking ? item.countLabel : nil
    }

    static func durationLabel(_ item: MuseSandboxTimelineItem, now: Date = Date()) -> String? {
        item.kind == .command ? item.displayDuration(now: now) : nil
    }

    /// Full content shown when a card is expanded: the complete thinking text, or the complete
    /// command (plus full arguments for non-shell tools) and streamed output.
    static func expandedDetail(_ item: MuseSandboxTimelineItem) -> String {
        switch item.kind {
        case .thinking:
            return item.thinkingText
        case .command:
            var parts: [String] = []
            let command = item.command.trimmingCharacters(in: .whitespacesAndNewlines)
            if !command.isEmpty { parts.append("$ " + item.command) }
            let args = item.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            if !args.isEmpty, item.toolName != "shell_execute" { parts.append(args) }
            if !item.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(item.output) }
            return parts.isEmpty ? (command.isEmpty ? ModeCopy.text(en: "No output", zhHans: "无输出", zhHant: "無輸出") : item.command) : parts.joined(separator: "\n\n")
        }
    }

    static func accessibilityLabel(_ item: MuseSandboxTimelineItem) -> String {
        switch item.kind {
        case .thinking: return "\(item.title) \(item.countLabel)"
        case .command: return item.title
        }
    }

    static func accessibilityValue(_ item: MuseSandboxTimelineItem, now: Date = Date()) -> String {
        switch item.kind {
        case .thinking:
            return "\(item.title) · \(item.countLabel)"
        case .command:
            var parts = [item.displayDuration(now: now)]
            if item.isRunning { parts.append("运行中") }
            if item.failed { parts.append("失败") }
            return parts.joined(separator: " · ")
        }
    }

    /// The compact panel under the chat is shown whenever there is any timeline history (even
    /// after the task finished) or a live activity. The detailed view keeps that history visible
    /// as group rows; the compact view only shows the panel while a run is active, so an idle
    /// compact chat stays a single thin status strip.
    static func showsInlinePanel(timeline: [MuseSandboxTimelineItem], isRunning: Bool, density: ChatViewDensity) -> Bool {
        guard !timeline.isEmpty || isRunning else { return false }
        if density == .compact && !isRunning { return false }
        return true
    }

    /// Backwards-compatible default (detailed view).
    static func showsInlinePanel(timeline: [MuseSandboxTimelineItem], isRunning: Bool) -> Bool {
        showsInlinePanel(timeline: timeline, isRunning: isRunning, density: ChatViewDensity.defaultValue)
    }

    /// Newest `limit` items for the compact inline panel; the full sandbox view shows everything.
    static func compactItems(_ timeline: [MuseSandboxTimelineItem], limit: Int = 60) -> [MuseSandboxTimelineItem] {
        guard limit > 0, timeline.count > limit else { return timeline }
        return Array(timeline.suffix(limit))
    }

    /// One-line textual summary of the timeline for tests/logs.
    static func summaryText(for timeline: [MuseSandboxTimelineItem], now: Date = Date()) -> String {
        timeline.map { item in
            switch item.kind {
            case .thinking: return "\(item.title) \(item.countLabel)"
            case .command: return "\(item.title) · \(item.displayDuration(now: now))"
            }
        }.joined(separator: " → ")
    }
}

struct MuseSandboxTimelineView: View {
    enum Style {
        case full
        case compact
    }

    let items: [MuseSandboxTimelineItem]
    var style: Style = .full
    var maxHeight: CGFloat? = nil
    var autoScroll: Bool = true
    var emptyText: String? = "思考与命令过程会显示在这里…"
    /// Chat timelines shrink message text to three quarters; the full terminal keeps full size.
    var scalesMessageText: Bool = true

    @State private var expandedIDs: Set<UUID> = []
    @State private var measuredContentHeight: CGFloat? = nil
    @State private var expandedDetailHeights: [UUID: CGFloat] = [:]
    private let bottomAnchor = "muse.timeline.bottom"

    private var isCompact: Bool { style == .compact }

    private var fittedHeight: CGFloat? {
        guard let maxHeight else { return nil }
        let rows = max(items.count, items.isEmpty && emptyText != nil ? 1 : 0)
        let estimated = MuseSandboxChainPresenter.estimatedInlineHeight(
            rowCount: rows, includesBulkHeader: false, style: style)
        return MuseSandboxChainPresenter.fittedInlineHeight(
            contentHeight: measuredContentHeight ?? estimated, maxHeight: maxHeight)
    }

    private func allo(_ textStyle: Font.TextStyle, _ weight: Font.Weight? = nil) -> Font {
        if scalesMessageText { return Font.alloMessage(textStyle, weight) }
        return Font.allo(textStyle, weight)
    }

    private func mono(_ textStyle: Font.TextStyle, _ weight: Font.Weight? = nil) -> Font {
        if scalesMessageText { return .messageMonospaced(textStyle, weight ?? .regular) }
        let font = Font.system(textStyle, design: .monospaced)
        return weight.map { font.weight($0) } ?? font
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                        if measuredContentHeight != height { measuredContentHeight = height }
                    }
            }
            .frame(height: fittedHeight)
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                guard autoScroll else { return }
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: items.last?.id) { _, _ in
                guard autoScroll else { return }
                scrollToBottom(proxy, animated: true)
            }
            .accessibilityIdentifier(MuseSandboxTimelinePresenter.containerIdentifier)
        }
        .animation(.snappy(duration: 0.25), value: fittedHeight)
    }

    @ViewBuilder
    private var content: some View {
        if maxHeight == nil {
            LazyVStack(alignment: .leading, spacing: isCompact ? 4 : 6) { rows }
                .padding(.horizontal, isCompact ? 4 : 12)
                .padding(.vertical, isCompact ? 4 : 10)
        } else {
            VStack(alignment: .leading, spacing: isCompact ? 4 : 6) { rows }
                .padding(.horizontal, isCompact ? 4 : 12)
                .padding(.vertical, isCompact ? 4 : 10)
        }
    }

    @ViewBuilder
    private var rows: some View {
        if items.isEmpty, let emptyText {
            Text(verbatim: emptyText)
                .font(mono(isCompact ? .caption : .footnote))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
        } else {
            ForEach(items) { item in
                card(item)
                    .id(item.id)
                    .accessibilityIdentifier(MuseSandboxTimelinePresenter.cardIdentifier(item))
            }
        }
        Color.clear.frame(height: 1).id(bottomAnchor)
    }

    // MARK: - Card

    @ViewBuilder
    private func card(_ item: MuseSandboxTimelineItem) -> some View {
        let isExpanded = expandedIDs.contains(item.id)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                toggle(item.id)
            } label: {
                header(item, isExpanded: isExpanded)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(MuseSandboxTimelinePresenter.kindIdentifier(item.kind))
            .accessibilityLabel(Text(verbatim: MuseSandboxTimelinePresenter.accessibilityLabel(item)))
            .accessibilityValue(Text(verbatim: MuseSandboxTimelinePresenter.accessibilityValue(item)))
            .accessibilityHint(Text(verbatim: isExpanded ? "收起详情" : "展开详情"))
            .accessibilityAddTraits(.isButton)
            if isExpanded {
                expandedContent(item)
                    .accessibilityIdentifier(MuseSandboxTimelinePresenter.expandedIdentifier(item))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: style == .compact ? 12 : 14, style: .continuous)
                .fill(background(item.kind))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style == .compact ? 12 : 14, style: .continuous)
                .strokeBorder(borderColor(item.kind), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }

    private func header(_ item: MuseSandboxTimelineItem, isExpanded: Bool) -> some View {
        HStack(spacing: style == .compact ? 5 : 7) {
            Image(systemName: item.kind == .thinking ? "lightbulb.fill" : "terminal")
                .font(.system(size: style == .compact ? 11 : 12, weight: .semibold))
                .foregroundStyle(item.kind == .thinking ? Color(.systemOrange) : Tint.green)
                .accessibilityHidden(true)
            Text(verbatim: item.title)
                .font(allo(isCompact ? .caption : .subheadline, .semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(item.title)
            if item.kind == .thinking {
                Text(verbatim: item.countLabel)
                    .font(allo(isCompact ? .caption2 : .caption, .medium).monospacedDigit())
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if item.kind == .command {
                durationView(item)
            }
            Image(systemName: "chevron.down")
                .font(.system(size: style == .compact ? 9 : 10, weight: .semibold))
                .foregroundStyle(Color(.tertiaryLabel))
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, style == .compact ? 8 : 11)
        .frame(minHeight: style == .compact ? 28 : 34)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func durationView(_ item: MuseSandboxTimelineItem) -> some View {
        if item.isRunning {
            TimelineView(.periodic(from: item.startedAt, by: 1)) { context in
                durationText(item.displayDuration(now: context.date), failed: false)
            }
        } else {
            durationText(item.displayDuration, failed: item.failed)
        }
    }

    private func durationText(_ text: String, failed: Bool) -> some View {
        Text(verbatim: text)
            .font(allo(isCompact ? .caption2 : .caption, .semibold).monospacedDigit())
            .foregroundStyle(failed ? Tint.red : Color(.secondaryLabel))
            .lineLimit(1)
    }

    @ViewBuilder
    private func expandedContent(_ item: MuseSandboxTimelineItem) -> some View {
        let detail = MuseSandboxTimelinePresenter.expandedDetail(item)
        let cap: CGFloat = isCompact ? 140 : 220
        let fallback = isCompact
            ? MuseSandboxChainPresenter.expandedDetailInitialHeightCompact
            : MuseSandboxChainPresenter.expandedDetailInitialHeight
        let height = MuseSandboxChainPresenter.fittedInlineHeight(
            contentHeight: expandedDetailHeights[item.id] ?? fallback, maxHeight: cap)
        Divider().opacity(0.4)
        ScrollView(.vertical) {
            Text(verbatim: detail.isEmpty ? ModeCopy.text(en: "No output", zhHans: "无输出", zhHant: "無輸出") : detail)
                .font(mono(isCompact ? .caption2 : .caption))
                .foregroundStyle(Color(.label))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, isCompact ? 8 : 11)
                .padding(.vertical, isCompact ? 6 : 8)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { measured in
                    if expandedDetailHeights[item.id] != measured { expandedDetailHeights[item.id] = measured }
                }
        }
        .frame(height: height)
    }

    private func background(_ kind: MuseSandboxTimelineItem.Kind) -> Color {
        switch kind {
        case .thinking: return Color(.systemBlue).opacity(0.12)
        case .command: return Color(.secondarySystemFill)
        }
    }

    private func borderColor(_ kind: MuseSandboxTimelineItem.Kind) -> Color {
        switch kind {
        case .thinking: return Color(.systemBlue).opacity(0.22)
        case .command: return Color(.separator).opacity(0.2)
        }
    }

    private func toggle(_ id: UUID) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(bottomAnchor, anchor: .bottom) }
        } else {
            proxy.scrollTo(bottomAnchor, anchor: .bottom)
        }
    }
}
