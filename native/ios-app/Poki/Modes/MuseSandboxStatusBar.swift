// MuseSandboxStatusBar.swift — pokimuse
// Compact status strip above the composer while Muse mode is active. It shows the sandbox tool
// call currently running (the model's tool_title) with a spinner and an elapsed-seconds timer;
// when idle it folds into a single thin line (green terminal glyph + short title) that expands on
// tap to the full card (readiness, /var/poki/workspace, terminal button). Both the main status
// area and the trailing terminal capsule ask the shared runtime to open the live terminal, so the
// click path is shared and recorded by MuseSandboxRuntime. The inline process timeline is now the
// grouped execution chain (MuseSandboxExecutionChainView), honouring the ChatViewDensity setting.
import SwiftUI

/// Pure, view-independent snapshot of the status strip's copy. Built by
/// `MuseSandboxStatusPresenter.summary` from `MuseSandboxRuntime` state so every state can be
/// unit tested without rendering SwiftUI.
struct MuseSandboxStatusSummary: Equatable {
    let headline: String
    let detail: String
    let isRunning: Bool
    let toolTitle: String?
    let startedAt: Date?
    let accessibilityValue: String
}

/// Turns runtime state into the status strip's copy. `runtime.activity` is the primary live
/// source; `fallbackTitle` (ChatModel's legacy `museToolTitle`) is used only while the runtime
/// has no activity, in which case there is no start time and therefore no elapsed timer.
@MainActor
enum MuseSandboxStatusPresenter {
    static func summary(runtime: MuseSandboxRuntime,
                        fallbackTitle: String? = nil,
                        now: Date = Date()) -> MuseSandboxStatusSummary {
        let detail = readinessDetail(runtime.readiness)
        let toolTitle: String?
        let startedAt: Date?
        if let activity = runtime.activity {
            toolTitle = activity.title
            startedAt = activity.startedAt
        } else if let fallback = normalizedTitle(fallbackTitle) {
            toolTitle = fallback
            startedAt = nil
        } else {
            toolTitle = nil
            startedAt = nil
        }
        let isRunning = toolTitle != nil
        let headline = toolTitle ?? ModeCopy.text(
            en: "Muse Sandbox · iSH Linux",
            zhHans: "Muse 沙箱 · iSH Linux",
            zhHant: "Muse 沙箱 · iSH Linux")
        let accessibilityValue: String
        if let toolTitle {
            var value = ModeCopy.text(
                en: "Running: \(toolTitle) · \(detail)",
                zhHans: "正在运行：\(toolTitle) · \(detail)",
                zhHant: "正在執行：\(toolTitle) · \(detail)")
            if let startedAt {
                value += " · \(MuseSandboxRuntime.elapsedSeconds(since: startedAt, now: now))s"
            }
            accessibilityValue = value
        } else {
            accessibilityValue = ModeCopy.text(
                en: "Idle · \(detail)",
                zhHans: "空闲 · \(detail)",
                zhHant: "閒置 · \(detail)")
        }
        return MuseSandboxStatusSummary(
            headline: headline,
            detail: detail,
            isRunning: isRunning,
            toolTitle: toolTitle,
            startedAt: startedAt,
            accessibilityValue: accessibilityValue)
    }

    /// Readiness line shown under the title in every state; the shared workspace path is
    /// always present so the person knows where sandbox files live.
    static func readinessDetail(_ readiness: MuseSandboxReadiness,
                                health: LinuxSandboxHealth = LinuxSandbox.shared.health) -> String {
        let workspace = MuseSandboxRuntime.workspacePath
        // The sandbox layer can repair its rootfs and then needs the app relaunched to boot a
        // fresh guest; surface that here instead of claiming the sandbox is ready.
        if health.needsAppRelaunch {
            return ModeCopy.text(
                en: "Sandbox repaired · reopen the app to continue · \(workspace)",
                zhHans: "沙箱已自动修复 · 重新打开 App 即可继续 · \(workspace)",
                zhHant: "沙箱已自動修復 · 重新開啟 App 即可繼續 · \(workspace)")
        }
        if health.isRecovering {
            return ModeCopy.text(
                en: "Recovering sandbox… · \(workspace)",
                zhHans: "正在自动恢复沙箱… · \(workspace)",
                zhHant: "正在自動恢復沙箱… · \(workspace)")
        }
        switch readiness {
        case .ready:
            return ModeCopy.text(
                en: "Alpine Linux ready · \(workspace)",
                zhHans: "Alpine Linux 已就绪 · \(workspace)",
                zhHant: "Alpine Linux 已就緒 · \(workspace)")
        case .rootfsInstalled:
            return ModeCopy.text(
                en: "Alpine rootfs installed · \(workspace)",
                zhHans: "Alpine rootfs 已安装 · \(workspace)",
                zhHant: "Alpine rootfs 已安裝 · \(workspace)")
        case .notInstalled:
            return ModeCopy.text(
                en: "First use prepares Alpine Linux · \(workspace)",
                zhHans: "首次使用会准备 Alpine Linux · \(workspace)",
                zhHant: "首次使用會準備 Alpine Linux · \(workspace)")
        }
    }

    static func normalizedTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - On-demand idle presentation

    /// Running cards stay full; an idle strip fits on one thin line until the person expands it.
    static func showsFullStrip(isRunning: Bool, idleExpanded: Bool) -> Bool {
        isRunning || idleExpanded
    }

    /// Tapping the main status area opens the live terminal while running or once the idle card
    /// is expanded; while collapsed idle it only expands the card.
    static func idleTapOpensTerminal(isRunning: Bool, idleExpanded: Bool) -> Bool {
        isRunning || idleExpanded
    }

    /// The trailing terminal capsule is always present while running and in the expanded idle
    /// card; the collapsed idle strip hides it to stay one line high.
    static func showsTerminalButton(isRunning: Bool, idleExpanded: Bool) -> Bool {
        isRunning || idleExpanded
    }

    /// Short headline on the collapsed idle strip.
    static func idleShortHeadline() -> String {
        ModeCopy.text(en: "Muse Sandbox", zhHans: "Muse 沙箱", zhHant: "Muse 沙箱")
    }

    static func idleExpandHint() -> String {
        ModeCopy.text(en: "Shows sandbox readiness, workspace and terminal button",
                      zhHans: "展开沙箱就绪状态、工作区与终端按钮",
                      zhHant: "展開沙箱就緒狀態、工作區與終端按鈕")
    }

    static func idleCollapseHint() -> String {
        ModeCopy.text(en: "Collapses back to the one-line status strip",
                      zhHans: "收起为一行状态条",
                      zhHant: "收起為一行狀態條")
    }

    static func collapseTitle() -> String {
        ModeCopy.text(en: "Collapse", zhHans: "收起", zhHant: "收起")
    }
}

struct MuseSandboxStatusBar: View {
    /// The running sandbox tool call's tool_title (chat.museToolTitle); nil when no tool is running.
    var activityTitle: String?
    /// Injectable runtime for tests and previews; the shared runtime is used when nil.
    var runtime: MuseSandboxRuntime? = nil
    /// Conversation id used to scope the execution chain's remembered expansion state.
    var sessionID: String? = nil

    @Environment(\.modeController) private var modes
    @Environment(\.openMuseTerminal) private var openMuseTerminal
    @AppStorage(ChatViewDensity.storageKey) private var densityRaw = ChatViewDensity.defaultValue.rawValue
    @State private var idleExpanded = false

    private var live: MuseSandboxRuntime { runtime ?? .shared }

    private var density: ChatViewDensity {
        ChatViewDensity(rawValue: densityRaw) ?? .defaultValue
    }

    private var mainAccessibilityLabel: String {
        ModeCopy.text(en: "Open Muse live terminal",
                      zhHans: "打开 Muse 实时终端",
                      zhHant: "開啟 Muse 即時終端")
    }

    private var mainAccessibilityHint: String {
        ModeCopy.text(en: "Shows the live Muse sandbox terminal",
                      zhHans: "查看 Muse 沙箱的实时终端输出",
                      zhHant: "查看 Muse 沙箱的即時終端輸出")
    }

    private var terminalTitle: String {
        ModeCopy.text(en: "Terminal", zhHans: "终端", zhHant: "終端")
    }

    private var terminalAccessibilityHint: String {
        ModeCopy.text(en: "Opens the Muse live terminal",
                      zhHans: "打开 Muse 实时终端",
                      zhHant: "開啟 Muse 即時終端")
    }

    var body: some View {
        if showsStrip {
            strip
        } else {
            EmptyView()
        }
    }

    /// Fixed Muse always shows the strip. In Auto the sandbox tools can run while the routed
    /// mode is Poki, so the strip appears there too while a sandbox tool is actually active;
    /// it disappears as soon as the call ends instead of occupying the composer permanently.
    private var showsStrip: Bool {
        if modes.active == .muse { return true }
        return modes.preference == .auto && live.activity != nil
    }

    private var strip: some View {
        let summary = MuseSandboxStatusPresenter.summary(runtime: live, fallbackTitle: activityTitle)
        let showsFull = MuseSandboxStatusPresenter.showsFullStrip(isRunning: summary.isRunning, idleExpanded: idleExpanded)
        let showsInline = MuseSandboxTimelinePresenter.showsInlinePanel(timeline: live.timeline,
                                                                          isRunning: live.activity != nil,
                                                                          density: density)
        return VStack(spacing: 6) {
            if showsInline {
                timelinePanel
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottom)))
            }
            if showsFull {
                fullCard(summary)
            } else {
                idleStrip(summary)
            }
        }
        .animation(.snappy(duration: 0.25), value: showsInline)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .task(id: modes.active) { await refreshReadinessIfMuse() }
        .task(id: live.activity?.token) { await refreshReadinessIfMuse() }
        .onChange(of: live.activity?.token) { _, newValue in
            if newValue != nil { idleExpanded = false }
        }
        .onChange(of: modes.active) { _, _ in idleExpanded = false }
    }

    // MARK: - Idle one-line strip

    /// Idle state collapsed to one thin line: green terminal glyph + short title + chevron. Tap to
    /// expand the full card (readiness, workspace path, terminal button).
    private func idleStrip(_ summary: MuseSandboxStatusSummary) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { idleExpanded = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: density.isCompact ? 11 : 12, weight: .semibold))
                    .foregroundStyle(Tint.green)
                    .accessibilityHidden(true)
                Text(verbatim: MuseSandboxStatusPresenter.idleShortHeadline())
                    .font(.allo(density.isCompact ? .caption : .footnote, .semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, density.isCompact ? 3 : 5)
            .frame(maxWidth: .infinity, minHeight: density.isCompact ? 22 : 28, alignment: .leading)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
            .overlay(Capsule().strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("muse.statusbar")
        .accessibilityLabel(Text(verbatim: mainAccessibilityLabel))
        .accessibilityHint(Text(verbatim: MuseSandboxStatusPresenter.idleExpandHint()))
        .accessibilityValue(Text(verbatim: summary.accessibilityValue))
    }

    // MARK: - Full card (running / expanded idle)

    private func fullCard(_ summary: MuseSandboxStatusSummary) -> some View {
        HStack(spacing: 8) {
            Button {
                if MuseSandboxStatusPresenter.idleTapOpensTerminal(isRunning: summary.isRunning, idleExpanded: idleExpanded) {
                    live.requestTerminalOpen(via: openMuseTerminal)
                } else {
                    withAnimation(.easeInOut(duration: 0.15)) { idleExpanded = true }
                }
            } label: {
                mainLabel(summary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("muse.statusbar")
            .accessibilityLabel(Text(verbatim: mainAccessibilityLabel))
            .accessibilityHint(Text(verbatim: mainAccessibilityHint))
            .accessibilityValue(Text(verbatim: summary.accessibilityValue))

            if MuseSandboxStatusPresenter.showsTerminalButton(isRunning: summary.isRunning, idleExpanded: idleExpanded) {
                Button {
                    live.requestTerminalOpen(via: openMuseTerminal)
                } label: {
                    terminalLabel
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("muse.statusbar.terminal")
                .accessibilityLabel(Text(verbatim: terminalTitle))
                .accessibilityHint(Text(verbatim: terminalAccessibilityHint))
            }

            if !summary.isRunning {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { idleExpanded = false }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 28, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("muse.statusbar.collapse")
                .accessibilityLabel(Text(verbatim: MuseSandboxStatusPresenter.collapseTitle()))
                .accessibilityHint(Text(verbatim: MuseSandboxStatusPresenter.idleCollapseHint()))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("muse.statusbar.container")
    }

    /// Grouped execution-chain panel under the chat: one collapsed row per model run, expandable
    /// per session, with Expand all / Collapse all. The panel fits its content height up to the
    /// density's cap and scrolls internally past it, so one row never leaves a blank block under
    /// the status strip. Compact density trims the cap; while idle in compact density the strip
    /// stays a single line (see showsInlinePanel).
    private var timelinePanel: some View {
        let maxHeight = density.isCompact
            ? MuseSandboxChainPresenter.compactInlineHeight
            : MuseSandboxTimelinePresenter.maxInlineHeight
        return MuseSandboxExecutionChainView(
            items: MuseSandboxTimelinePresenter.compactItems(live.timeline),
            sessionID: sessionID,
            style: .compact,
            maxHeight: maxHeight,
            autoScroll: true,
            emptyText: nil
        )
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MuseSandboxTimelinePresenter.inlineIdentifier)
    }

    private func mainLabel(_ summary: MuseSandboxStatusSummary) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Tint.green)
                Image(systemName: "terminal.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: summary.headline)
                        .font(.allo(.subheadline, .semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if summary.isRunning {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Tint.green)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 4)
                    if summary.isRunning, let startedAt = summary.startedAt {
                        TimelineView(.periodic(from: startedAt, by: 1)) { context in
                            Text(verbatim: elapsedText(since: startedAt, now: context.date))
                                .font(.allo(.caption, .semibold).monospacedDigit())
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(1)
                        }
                        .accessibilityHidden(true)
                    }
                }
                Text(verbatim: summary.detail)
                    .font(.allo(.caption2))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var terminalLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: "terminal")
                .font(.system(size: 11, weight: .semibold))
            Text(verbatim: terminalTitle)
                .font(.allo(.caption, .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Tint.blueText)
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
        .background(Capsule().fill(Color(.secondarySystemFill)))
        .overlay(Capsule().strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5))
        .contentShape(Capsule())
    }

    private func elapsedText(since start: Date, now: Date) -> String {
        "\(MuseSandboxRuntime.elapsedSeconds(since: start, now: now))s"
    }

    @MainActor
    private func refreshReadinessIfMuse() async {
        guard modes.active == .muse || modes.preference == .auto else { return }
        await live.refreshReadiness()
    }
}
