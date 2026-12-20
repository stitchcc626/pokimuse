import SwiftUI

/// Slim context-usage strip shown in the conversation page under the top bar area. It names whether
/// the figures come from server usage or a local estimate and opens the full context sheet on tap.
/// Pure visibility rule for the context usage strip, kept testable apart from SwiftUI.
/// 详细视图 always shows the full card; 精简视图 shows a thin bar and expands on its own at 60%.
enum ContextUsageVisibility {
    static let autoExpandFraction: Double = 0.60

    static func showsExpanded(fraction: Double, density: ChatViewDensity, manuallyExpanded: Bool) -> Bool {
        !density.isCompact || fraction >= autoExpandFraction || manuallyExpanded
    }
}

/// Pure formatting and percentage rules shared by the usage strip, the Quick Actions menu entry and
/// the UI tests, so the displayed percentage and source stay identical in both places.
enum ContextUsageText {
    /// Occupancy fraction clamped to 0...1, as the strip has always shown it.
    static func fraction(usedTokens: Int, budget: ContextBudget) -> Double {
        min(max(budget.fraction(used: usedTokens), 0), 1)
    }

    static func percent(usedTokens: Int, budget: ContextBudget) -> Int {
        Int((fraction(usedTokens: usedTokens, budget: budget) * 100).rounded())
    }

    static func percentText(usedTokens: Int, budget: ContextBudget) -> String {
        "\(percent(usedTokens: usedTokens, budget: budget))%"
    }

    /// Names where the figures come from: the context source while the session has no usage yet,
    /// otherwise every source that contributed to the cumulative total.
    static func sourceLabel(usage: SessionUsage) -> String {
        usage.isEmpty ? usage.contextSourceLabel : usage.sourceSummary
    }

    /// VoiceOver label for the usage strip and the menu entry.
    static func accessibilityLabel(usedTokens: Int, budget: ContextBudget, usage: SessionUsage) -> String {
        let percent = percent(usedTokens: usedTokens, budget: budget)
        let source = sourceLabel(usage: usage)
        return ModeCopy.text(
            en: "Context usage \(percent) percent, \(source)",
            zhHans: "上下文用量 \(percent)%，\(source)",
            zhHant: "上下文用量 \(percent)%，\(source)"
        )
    }

    /// Title of the Quick Actions menu's Context Usage item: name, percentage and source.
    static func menuTitle(usedTokens: Int, budget: ContextBudget, usage: SessionUsage) -> String {
        let percent = percentText(usedTokens: usedTokens, budget: budget)
        let source = sourceLabel(usage: usage)
        return ModeCopy.text(
            en: "Context usage · \(percent) · \(source)",
            zhHans: "上下文用量 · \(percent) · \(source)",
            zhHant: "上下文用量 · \(percent) · \(source)"
        )
    }
}

struct ContextUsageStrip: View {
    let usage: SessionUsage
    let usedTokens: Int
    let budget: ContextBudget
    /// Opens the full context sheet; nil where the strip is already shown inside that sheet.
    var onTap: (() -> Void)? = nil

    @AppStorage(ChatViewDensity.storageKey) private var densityRaw = ChatViewDensity.defaultValue.rawValue
    @State private var manuallyExpanded = false

    /// Compact view shows only a thin bar; at or above this fraction it expands on its own.
    static let autoExpandFraction: Double = ContextUsageVisibility.autoExpandFraction

    private var fraction: Double { ContextUsageText.fraction(usedTokens: usedTokens, budget: budget) }
    private var pressure: ContextPressure { budget.pressure(used: usedTokens) }
    private var sourceLabel: String { ContextUsageText.sourceLabel(usage: usage) }
    private var density: ChatViewDensity { ChatViewDensity(rawValue: densityRaw) ?? .defaultValue }
    private var isCompact: Bool { density.isCompact }
    private var autoExpanded: Bool { fraction >= Self.autoExpandFraction }
    private var showsExpanded: Bool {
        ContextUsageVisibility.showsExpanded(fraction: fraction, density: density, manuallyExpanded: manuallyExpanded)
    }

    private var tint: Color {
        switch pressure {
        case .normal: return .accentColor
        case .elevated: return .yellow
        case .high: return .orange
        case .critical: return .red
        }
    }

    private var percentText: String { ContextUsageText.percentText(usedTokens: usedTokens, budget: budget) }

    var body: some View {
        if showsExpanded {
            expanded
        } else {
            collapsed
        }
    }

    /// One thin bar with a small gauge glyph; tapping expands the card.
    private var collapsed: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { manuallyExpanded = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(tint)
                    .frame(height: 2)
                Text(percentText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("context.usageStrip.compact")
        .accessibilityLabel(Text(verbatim: ContextUsageText.accessibilityLabel(
            usedTokens: usedTokens, budget: budget, usage: usage
        )))
    }

    @ViewBuilder private var expanded: some View {
        if let onTap {
            Button(action: onTap) { expandedContent }
                .buttonStyle(.plain)
                .accessibilityIdentifier("context.usageStrip")
                .accessibilityLabel(Text(verbatim: ContextUsageText.accessibilityLabel(
                    usedTokens: usedTokens, budget: budget, usage: usage
                )))
        } else {
            expandedContent
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("context.usageStrip")
                .accessibilityLabel(Text(verbatim: ContextUsageText.accessibilityLabel(
                    usedTokens: usedTokens, budget: budget, usage: usage
                )))
        }
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Context")
                    .font(.caption2.weight(.semibold))
                Text(percentText)
                    .font(.caption2.monospacedDigit())
                Text("· \(sourceLabel)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(TokenCountFormat.short(usedTokens)) / \(TokenCountFormat.short(budget.contextWindow))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .tint(tint)
            if !usage.isEmpty {
                Text("Σ \(TokenCountFormat.short(usage.total.totalTokens)) tokens · \(sourceLabel)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
            if isCompact, autoExpanded {
                Text(verbatim: ModeCopy.text(
                    en: "Context above \(Int(Self.autoExpandFraction * 100))% · compact the conversation to make room.",
                    zhHans: "上下文已超过 \(Int(Self.autoExpandFraction * 100))%，建议压缩长对话以留出空间。",
                    zhHant: "上下文已超過 \(Int(Self.autoExpandFraction * 100))%，建議壓縮長對話以留出空間。"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(tint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Full context and token-usage sheet: occupancy, per-source totals, per-response records, manual
/// compaction, automatic threshold settings and restore points.
struct PokimuseContextView: View {
    let chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("poki.context.autoCompactRatio") private var autoCompactRatio = ContextSettings.defaultAutoCompactRatio
    @AppStorage("poki.context.keepRecentMessages") private var keepRecent = ContextSettings.defaultKeepRecent
    @State private var notice: String?
    @State private var noticeIsError = false

    private var budget: ContextBudget { chat.contextBudget }
    private var used: Int { chat.contextUsedTokens }
    private var fraction: Double { ContextUsageText.fraction(usedTokens: used, budget: budget) }

    var body: some View {
        NavigationStack {
            List {
                overviewSection
                if let notice {
                    Section {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(noticeIsError ? .red : .secondary)
                    }
                }
                totalsSection
                compactionSection
                if !chat.contextArchives.isEmpty { archivesSection }
                recordsSection
            }
            .navigationTitle("Context · 上下文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var overviewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                // The same usage card the conversation no longer pins above the message field; it is
                // shown only when context details are opened from the Quick Actions menu.
                ContextUsageStrip(usage: chat.tokenUsage, usedTokens: used, budget: budget)
                    .padding(.vertical, 2)
                ProgressView(value: fraction)
                    .tint(pressureColor)
                Text("\(TokenCountFormat.short(used)) / \(TokenCountFormat.short(budget.contextWindow)) tokens · \(Int((fraction * 100).rounded()))%")
                    .font(.subheadline.monospacedDigit())
                Text("占用来源：\(chat.tokenUsage.contextSourceLabel) · 为回复预留 \(TokenCountFormat.short(budget.outputReserve)) tokens · 可用剩余 \(TokenCountFormat.short(budget.remaining(used: used)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(budget.pressure(used: used).label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pressureColor)
                    if let advice = budget.pressure(used: used).advice {
                        Text(advice).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
            LabeledContent("上下文占用条", value: "\(Int((fraction * 100).rounded()))%")
        } header: {
            Text("Context window · 上下文窗口")
        }
    }

    private var totalsSection: some View {
        Section {
            LabeledContent("累计", value: "\(TokenCountFormat.short(chat.tokenUsage.total.totalTokens)) tokens")
            LabeledContent("来源", value: chat.tokenUsage.sourceSummary)
            LabeledContent("Input", value: TokenCountFormat.short(chat.tokenUsage.total.input))
            LabeledContent("Output", value: TokenCountFormat.short(chat.tokenUsage.total.output))
            LabeledContent("Reasoning", value: TokenCountFormat.short(chat.tokenUsage.total.reasoning))
            LabeledContent("Cache read / write", value: "\(TokenCountFormat.short(chat.tokenUsage.total.cacheRead)) / \(TokenCountFormat.short(chat.tokenUsage.total.cacheWrite))")
            if chat.tokenUsage.hasProviderUsage && chat.tokenUsage.hasEstimatedUsage {
                LabeledContent("其中 服务端用量", value: "\(TokenCountFormat.short(chat.tokenUsage.providerTotal.totalTokens)) tokens")
                LabeledContent("其中 估算", value: "\(TokenCountFormat.short(chat.tokenUsage.estimatedTotal.totalTokens)) tokens")
            }
            Text("“服务端用量”来自模型响应返回的 usage；“估算”由本地字符数近似，仅用于显示上下文占用，不是计费数据。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } header: {
            Text("Token usage · Token 用量")
        }
    }

    private var compactionSection: some View {
        Section {
            Picker("自动压缩阈值", selection: $autoCompactRatio) {
                ForEach(autoCompactChoices, id: \.self) { ratio in
                    Text(ContextSettings.autoCompactLabel(ratio)).tag(ratio)
                }
            }
            Picker("保留最近消息数", selection: $keepRecent) {
                ForEach(ContextSettings.keepRecentChoices, id: \.self) { count in
                    Text("\(count) 条").tag(count)
                }
            }
            Button {
                compactNow()
            } label: {
                Label("立即压缩上下文", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .disabled(chat.running || !chat.canCompactContext)
            if let compaction = chat.contextCompaction {
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前生效的摘要")
                        .font(.caption.weight(.semibold))
                    Text(compaction.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(10)
                    Text("压缩于 \(compaction.compactedAt.formatted(date: .abbreviated, time: .shortened)) · 替换 \(compaction.replacedMessageCount) 条 · 保留 \(compaction.keptMessageCount) 条")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Button {
                    restore(compaction.archiveID)
                } label: {
                    Label("恢复压缩前历史", systemImage: "arrow.uturn.backward")
                }
                .disabled(chat.running)
            }
        } header: {
            Text("Compaction · 压缩")
        } footer: {
            Text("自动压缩会在发送新消息前、上下文达到阈值时执行；压缩前会先把完整历史写入应用私有目录存档。")
        }
    }

    private var archivesSection: some View {
        Section {
            ForEach(chat.contextArchives) { archive in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(archive.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.footnote.weight(.medium))
                        Spacer()
                        Text("\(archive.messageCount) 条 · \(TokenCountFormat.short(archive.estimatedTokens)) tokens")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !archive.summary.isEmpty {
                        Text(archive.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Text("替换 \(archive.replacedMessageCount) 条 · 保留 \(archive.keptMessageCount) 条")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button {
                        restore(archive.id)
                    } label: {
                        Label("恢复此存档", systemImage: "arrow.uturn.backward.circle")
                    }
                    .disabled(chat.running)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Restore points · 恢复点")
        } footer: {
            Text("存档文件位于应用私有 Application Support 目录，不进入 Documents 或文件共享。恢复后会在下一条消息发送时作为上下文生效。")
        }
    }

    private var recordsSection: some View {
        Section {
            if chat.tokenUsage.records.isEmpty {
                Text("还没有模型用量记录。收到模型响应后，这里会逐条显示服务端用量或估算值。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(chat.tokenUsage.records.suffix(50).reversed())) { record in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(record.model.isEmpty ? "model" : record.model)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text(record.source.label)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(record.source == .provider ? Color.green.opacity(0.18) : Color.orange.opacity(0.20), in: Capsule())
                        }
                        Text("in \(TokenCountFormat.short(record.usage.input)) · out \(TokenCountFormat.short(record.usage.output)) · reasoning \(TokenCountFormat.short(record.usage.reasoning)) · cache \(TokenCountFormat.short(record.usage.cacheRead))/\(TokenCountFormat.short(record.usage.cacheWrite)) · total \(TokenCountFormat.short(record.usage.totalTokens))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("\(record.at.formatted(date: .omitted, time: .standard)) · context \(TokenCountFormat.short(record.contextTokens))/\(TokenCountFormat.short(record.contextLimit))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        } header: {
            Text("Per response · 每条模型响应")
        } footer: {
            Text("最多保留最近 \(SessionUsage.maxRecords) 条记录，累计值不受影响。")
        }
    }

    private var autoCompactChoices: [Double] {
        let choices = ContextSettings.autoCompactChoices
        return choices.contains(autoCompactRatio) ? choices : (choices + [autoCompactRatio]).sorted()
    }

    private var pressureColor: Color {
        switch budget.pressure(used: used) {
        case .normal: return .accentColor
        case .elevated: return .yellow
        case .high: return .orange
        case .critical: return .red
        }
    }

    private func compactNow() {
        switch chat.compactContext(keepRecent: keepRecent) {
        case .compacted(_, let replaced, let kept, _):
            notice = "已压缩：\(replaced) 条旧消息替换为摘要，保留最近 \(kept) 条；压缩前历史已存档。"
            noticeIsError = false
        case .skipped(let reason):
            notice = reason
            noticeIsError = false
        case .failed(let reason):
            notice = "摘要生成失败，原历史保持不变（存档已尽量保留）：\(reason)"
            noticeIsError = true
        }
    }

    private func restore(_ id: String) {
        if let error = chat.restoreContextArchive(id) {
            notice = "恢复失败：\(error)"
            noticeIsError = true
        } else {
            notice = "已恢复压缩前历史，将在下一条消息发送时生效。"
            noticeIsError = false
        }
    }
}
