// MuseSandboxExecutionChainView.swift — pokimuse
// Grouped Muse execution-chain list shared by the chat inline panel and the full sandbox terminal.
// One row per model run ("深度思考 3 · 工具 1" with a chevron); groups collapse by default and
// expansion is remembered per session in UserDefaults. Expanding a group lists one-line detail
// rows (thinking: bulb + count; command: tool name/title + duration + green/red status); tapping a
// detail row expands its full monospaced, selectable content (command, arguments, output, thinking
// text). A small text header offers Expand all / Collapse all for the current session.
import SwiftUI

struct MuseSandboxExecutionChainView: View {
    let items: [MuseSandboxTimelineItem]
    var sessionID: String? = nil
    var style: MuseSandboxTimelineView.Style = .compact
    var maxHeight: CGFloat? = nil
    var autoScroll: Bool = true
    var emptyText: String? = nil
    var showsBulkActions: Bool = true
    /// Optional live-terminal action shown in the header (used by the per-message chain under a
    /// chat bubble). Kept separate from the group row buttons so no Button is nested inside another.
    var terminalAction: (() -> Void)? = nil
    var expansionDefaults: UserDefaults = .standard
    /// Chat panels shrink message text to three quarters; the full terminal screen keeps full size.
    var scalesMessageText: Bool = true

    @State private var expandedGroups: Set<UUID> = []
    @State private var expandedItems: Set<UUID> = []
    @State private var measuredContentHeight: CGFloat? = nil
    @State private var expandedDetailHeights: [UUID: CGFloat] = [:]
    private let bottomAnchor = "muse.chain.bottom"

    private var groups: [MuseSandboxExecutionGroup] {
        MuseSandboxChainGrouper.groups(from: items)
    }

    private var groupTokens: [UUID] { groups.map(\.turnToken) }

    private var store: MuseSandboxChainExpansionStore {
        MuseSandboxChainExpansionStore(defaults: expansionDefaults)
    }

    private var isCompact: Bool { style == .compact }
    private var rowSpacing: CGFloat { isCompact ? 4 : 6 }
    private var horizontalPadding: CGFloat { isCompact ? 4 : 12 }
    private var verticalPadding: CGFloat { isCompact ? 4 : 10 }

    private var visibleRowCount: Int {
        MuseSandboxChainPresenter.visibleRowCount(groups: groups, expandedTokens: expandedGroups)
    }

    private var showsHeader: Bool {
        (showsBulkActions || terminalAction != nil) && !groups.isEmpty
    }

    private var estimatedHeight: CGFloat {
        MuseSandboxChainPresenter.estimatedInlineHeight(
            rowCount: visibleRowCount,
            includesBulkHeader: showsHeader,
            style: style)
    }

    /// Inline panels take exactly their content height up to `maxHeight` (then scroll inside);
    /// the full terminal view passes nil and fills the space it is given.
    private var fittedHeight: CGFloat? {
        guard let maxHeight else { return nil }
        return MuseSandboxChainPresenter.fittedInlineHeight(
            contentHeight: measuredContentHeight ?? estimatedHeight,
            maxHeight: maxHeight)
    }

    /// Chat rows shrink with the message text; the full terminal screen keeps regular sizes.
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
                syncExpansion()
                guard autoScroll else { return }
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: items.last?.id) { _, _ in
                guard autoScroll else { return }
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: sessionID) { _, _ in
                expandedItems = []
                syncExpansion()
            }
            .onChange(of: groupTokens) { _, _ in
                syncExpansion()
            }
            .accessibilityIdentifier(MuseSandboxTimelinePresenter.containerIdentifier)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MuseSandboxChainPresenter.chainIdentifier)
        .animation(.snappy(duration: 0.25), value: fittedHeight)
    }

    /// Inline panels lay out eagerly so the measured height covers every row; the full terminal
    /// keeps the lazy stack for long histories.
    @ViewBuilder
    private var content: some View {
        if maxHeight == nil {
            LazyVStack(alignment: .leading, spacing: rowSpacing) {
                rows
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
        } else {
            VStack(alignment: .leading, spacing: rowSpacing) {
                rows
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
        }
    }

    @ViewBuilder
    private var rows: some View {
        if groups.isEmpty, let emptyText {
            Text(verbatim: emptyText)
                .font(mono(isCompact ? .caption : .footnote))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
        } else {
            if showsHeader {
                chainHeader
            }
            ForEach(groups) { group in
                groupRow(group)
                    .id(group.turnToken)
            }
        }
        Color.clear.frame(height: 1).id(bottomAnchor)
    }

    // MARK: - Header (chain title, optional terminal action, bulk actions)

    private var chainHeader: some View {
        HStack(spacing: 10) {
            Text(verbatim: MuseSandboxChainPresenter.chainTitle())
                .font(.allo(style == .compact ? .caption2 : .caption, .semibold))
                .foregroundStyle(Color(.secondaryLabel))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let terminalAction {
                Button(action: terminalAction) {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                            .font(.system(size: style == .compact ? 9 : 10, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(verbatim: MuseSandboxChainPresenter.terminalTitle())
                            .font(.allo(style == .compact ? .caption2 : .caption, .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Tint.blueText)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(Capsule().fill(Color(.secondarySystemFill)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MuseSandboxChainPresenter.terminalButtonIdentifier(groupTokens))
                .accessibilityLabel(Text(verbatim: MuseSandboxChainPresenter.terminalTitle()))
                .accessibilityHint(Text(verbatim: MuseSandboxChainPresenter.terminalAccessibilityHint()))
            }
            if showsBulkActions {
                Button {
                    setAllExpanded(true)
                } label: {
                    Text(verbatim: MuseSandboxChainPresenter.expandAllTitle())
                        .font(.allo(style == .compact ? .caption2 : .caption, .semibold))
                        .foregroundStyle(Tint.blueText)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MuseSandboxChainPresenter.expandAllIdentifier)
                Button {
                    setAllExpanded(false)
                } label: {
                    Text(verbatim: MuseSandboxChainPresenter.collapseAllTitle())
                        .font(.allo(style == .compact ? .caption2 : .caption, .semibold))
                        .foregroundStyle(Tint.blueText)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MuseSandboxChainPresenter.collapseAllIdentifier)
            }
        }
        .padding(.horizontal, style == .compact ? 4 : 2)
    }

    // MARK: - Group row

    @ViewBuilder
    private func groupRow(_ group: MuseSandboxExecutionGroup) -> some View {
        let isExpanded = expandedGroups.contains(group.turnToken)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { toggleGroup(group.turnToken) }
            } label: {
                groupHeader(group, isExpanded: isExpanded)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(MuseSandboxChainPresenter.groupIdentifier(group))
            .accessibilityLabel(Text(verbatim: MuseSandboxChainPresenter.groupTitle(group)))
            .accessibilityValue(Text(verbatim: MuseSandboxChainPresenter.groupAccessibilityValue(group, isExpanded: isExpanded)))
            .accessibilityHint(Text(verbatim: isExpanded ? MuseSandboxChainPresenter.collapseHint() : MuseSandboxChainPresenter.expandHint()))
            .accessibilityAddTraits(.isButton)

            if isExpanded {
                VStack(alignment: .leading, spacing: style == .compact ? 2 : 4) {
                    ForEach(group.items) { item in
                        itemRow(item)
                    }
                }
                .padding(.horizontal, style == .compact ? 4 : 8)
                .padding(.bottom, style == .compact ? 4 : 7)
                .transition(.opacity)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: style == .compact ? 12 : 14, style: .continuous)
                .fill(Color(.secondarySystemFill))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style == .compact ? 12 : 14, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.2), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }

    private func groupHeader(_ group: MuseSandboxExecutionGroup, isExpanded: Bool) -> some View {
        HStack(spacing: style == .compact ? 5 : 7) {
            if group.isRunning {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Tint.green)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: group.hasFailed ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: style == .compact ? 10 : 11, weight: .semibold))
                    .foregroundStyle(group.hasFailed ? Tint.red : Tint.green)
                    .accessibilityHidden(true)
            }
            Text(verbatim: MuseSandboxChainPresenter.groupTitle(group))
                .font(allo(isCompact ? .caption : .subheadline, .semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .truncationMode(.tail)
            if group.isRunning, !isExpanded,
               let runningItem = group.items.first(where: { $0.endedAt == nil }) {
                Text(verbatim: "· \(MuseSandboxChainPresenter.itemTitle(runningItem))")
                    .font(allo(isCompact ? .caption2 : .caption, .semibold))
                    .foregroundStyle(Tint.green)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: style == .compact ? 9 : 10, weight: .semibold))
                .foregroundStyle(Color(.tertiaryLabel))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, style == .compact ? 8 : 11)
        .frame(minHeight: style == .compact ? 28 : 34)
        .contentShape(Rectangle())
    }

    // MARK: - Detail row

    @ViewBuilder
    private func itemRow(_ item: MuseSandboxTimelineItem) -> some View {
        let isExpanded = expandedItems.contains(item.id)
        let itemStatus = MuseSandboxChainPresenter.status(item)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { toggleItem(item.id) }
            } label: {
                itemHeader(item, isExpanded: isExpanded)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(MuseSandboxChainPresenter.itemIdentifier(item))
            .accessibilityLabel(Text(verbatim: MuseSandboxChainPresenter.itemAccessibilityLabel(item)))
            .accessibilityValue(Text(verbatim: MuseSandboxChainPresenter.itemAccessibilityValue(item)))
            .accessibilityHint(Text(verbatim: isExpanded ? MuseSandboxChainPresenter.collapseHint() : MuseSandboxChainPresenter.expandHint()))
            .accessibilityAddTraits(.isButton)

            if isExpanded {
                expandedContent(item)
                    .accessibilityIdentifier(MuseSandboxChainPresenter.itemDetailIdentifier(item))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: style == .compact ? 9 : 11, style: .continuous)
                .fill(itemBackground(item, status: itemStatus))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style == .compact ? 9 : 11, style: .continuous)
                .strokeBorder(
                    itemStatus == .running ? Tint.green.opacity(0.5) : Color(.separator).opacity(0.16),
                    lineWidth: itemStatus == .running ? 1 : 0.5)
        )
        .accessibilityElement(children: .contain)
    }

    private func itemHeader(_ item: MuseSandboxTimelineItem, isExpanded: Bool) -> some View {
        HStack(spacing: style == .compact ? 5 : 7) {
            itemLeadingIcon(item)
            Text(verbatim: MuseSandboxChainPresenter.itemTitle(item))
                .font(allo(isCompact ? .caption2 : .caption, .semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .truncationMode(.tail)
            if item.kind == .command, !item.toolName.isEmpty, item.toolName != item.title {
                Text(verbatim: item.toolName)
                    .font(mono(isCompact ? .caption2 : .caption))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            itemTrailing(item)
            Image(systemName: "chevron.right")
                .font(.system(size: style == .compact ? 8 : 9, weight: .semibold))
                .foregroundStyle(Color(.tertiaryLabel))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, style == .compact ? 6 : 8)
        .frame(minHeight: style == .compact ? 24 : 28)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func itemLeadingIcon(_ item: MuseSandboxTimelineItem) -> some View {
        let itemStatus = MuseSandboxChainPresenter.status(item)
        let iconSize: CGFloat = style == .compact ? 10 : 11
        if item.kind == .thinking {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(Color(.systemOrange))
                .accessibilityHidden(true)
        } else {
            switch itemStatus {
            case .running:
                ProgressView()
                    .controlSize(.mini)
                    .tint(Tint.green)
                    .accessibilityHidden(true)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: iconSize + 1, weight: .semibold))
                    .foregroundStyle(Tint.green)
                    .accessibilityHidden(true)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: iconSize + 1, weight: .semibold))
                    .foregroundStyle(Tint.red)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func itemTrailing(_ item: MuseSandboxTimelineItem) -> some View {
        let itemStatus = MuseSandboxChainPresenter.status(item)
        if item.kind == .thinking {
            HStack(spacing: 4) {
                if itemStatus == .running {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Tint.green)
                        .accessibilityHidden(true)
                }
                Text(verbatim: item.countLabel)
                    .font(allo(isCompact ? .caption2 : .caption, .medium).monospacedDigit())
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                if itemStatus == .running {
                    statusBadge(itemStatus)
                }
            }
        } else {
            HStack(spacing: 4) {
                if item.isRunning {
                    TimelineView(.periodic(from: item.startedAt, by: 1)) { context in
                        durationLabel(item.displayDuration(now: context.date), color: statusColor(itemStatus))
                    }
                } else {
                    durationLabel(item.displayDuration, color: statusColor(itemStatus))
                }
                if itemStatus != .succeeded {
                    statusBadge(itemStatus)
                }
            }
        }
    }

    private func statusBadge(_ status: MuseSandboxChainItemStatus) -> some View {
        Text(verbatim: MuseSandboxChainPresenter.statusText(status))
            .font(allo(isCompact ? .caption2 : .caption, .semibold))
            .foregroundStyle(statusColor(status))
            .lineLimit(1)
    }

    private func durationLabel(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(allo(isCompact ? .caption2 : .caption, .semibold).monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
    }

    @ViewBuilder
    private func expandedContent(_ item: MuseSandboxTimelineItem) -> some View {
        let detail = MuseSandboxChainPresenter.expandedDetail(item)
        let cap = isCompact
            ? MuseSandboxChainPresenter.expandedTextMaxHeightCompact
            : MuseSandboxChainPresenter.expandedTextMaxHeightFull
        let fallback = isCompact
            ? MuseSandboxChainPresenter.expandedDetailInitialHeightCompact
            : MuseSandboxChainPresenter.expandedDetailInitialHeight
        let height = MuseSandboxChainPresenter.fittedInlineHeight(
            contentHeight: expandedDetailHeights[item.id] ?? fallback,
            maxHeight: cap)
        Divider().opacity(0.4)
        ScrollView(.vertical) {
            Text(verbatim: detail.isEmpty
                 ? ModeCopy.text(en: "No output", zhHans: "无输出", zhHant: "無輸出")
                 : detail)
                .font(mono(isCompact ? .caption2 : .caption))
                .foregroundStyle(Color(.label))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, isCompact ? 6 : 8)
                .padding(.vertical, isCompact ? 5 : 7)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { measured in
                    if expandedDetailHeights[item.id] != measured { expandedDetailHeights[item.id] = measured }
                }
        }
        .frame(height: height)
    }

    // MARK: - Colors

    private func statusColor(_ status: MuseSandboxChainItemStatus) -> Color {
        switch status {
        case .failed: return Tint.red
        case .succeeded: return Tint.green
        case .running: return Tint.green
        }
    }

    private func itemBackground(_ item: MuseSandboxTimelineItem, status: MuseSandboxChainItemStatus) -> Color {
        if status == .running { return Tint.green.opacity(0.14) }
        return item.kind == .thinking ? Color(.systemBlue).opacity(0.08) : Color(.systemBackground).opacity(0.55)
    }

    // MARK: - Expansion

    private func syncExpansion() {
        let tokens = groupTokens
        expandedGroups = store.expandedTokens(sessionID: sessionID, turnTokens: tokens)
        expandedItems = expandedItems.intersection(Set(items.map(\.id)))
    }

    private func toggleGroup(_ token: UUID) {
        let next = !expandedGroups.contains(token)
        if next { expandedGroups.insert(token) } else { expandedGroups.remove(token) }
        store.setExpanded(next, sessionID: sessionID, turnToken: token)
    }

    private func toggleItem(_ id: UUID) {
        if expandedItems.contains(id) {
            expandedItems.remove(id)
        } else {
            expandedItems.insert(id)
        }
    }

    private func setAllExpanded(_ expanded: Bool) {
        let tokens = groupTokens
        store.setAll(expanded: expanded, sessionID: sessionID, turnTokens: tokens)
        expandedGroups = expanded ? Set(tokens) : []
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(bottomAnchor, anchor: .bottom) }
        } else {
            proxy.scrollTo(bottomAnchor, anchor: .bottom)
        }
    }
}
