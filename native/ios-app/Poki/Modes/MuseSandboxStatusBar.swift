// MuseSandboxStatusBar.swift — pokimuse
// Compact status strip above the composer while Muse mode is active. It shows the sandbox tool
// call currently running (the model's tool_title) with a spinner and an elapsed-seconds timer,
// or the sandbox name when idle, plus the iSH/Alpine readiness and the shared workspace path.
// Both the main status area and the trailing terminal capsule ask the shared runtime to open
// the live terminal, so the click path is shared and recorded by MuseSandboxRuntime.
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
    static func readinessDetail(_ readiness: MuseSandboxReadiness) -> String {
        let workspace = MuseSandboxRuntime.workspacePath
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
}

struct MuseSandboxStatusBar: View {
    /// The running sandbox tool call's tool_title (chat.museToolTitle); nil when no tool is running.
    var activityTitle: String?
    /// Injectable runtime for tests and previews; the shared runtime is used when nil.
    var runtime: MuseSandboxRuntime? = nil

    @Environment(\.modeController) private var modes
    @Environment(\.openMuseTerminal) private var openMuseTerminal

    private var live: MuseSandboxRuntime { runtime ?? .shared }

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
        if modes.active == .muse {
            strip
        } else {
            EmptyView()
        }
    }

    private var strip: some View {
        let summary = MuseSandboxStatusPresenter.summary(runtime: live, fallbackTitle: activityTitle)
        return VStack(spacing: 6) {
            if MuseSandboxTimelinePresenter.showsInlinePanel(timeline: live.timeline, isRunning: live.activity != nil) {
                timelinePanel
            }
            HStack(spacing: 8) {
                Button {
                    live.requestTerminalOpen(via: openMuseTerminal)
                } label: {
                    mainLabel(summary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("muse.statusbar")
                .accessibilityLabel(Text(verbatim: mainAccessibilityLabel))
                .accessibilityHint(Text(verbatim: mainAccessibilityHint))
                .accessibilityValue(Text(verbatim: summary.accessibilityValue))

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
            .task(id: modes.active) { await refreshReadinessIfMuse() }
            .task(id: live.activity?.token) { await refreshReadinessIfMuse() }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Compact, scrollable copy of the same process timeline, visible in chat while Muse is active
    /// and kept after the task finishes so the thinking/command history stays readable.
    private var timelinePanel: some View {
        MuseSandboxTimelineView(
            items: MuseSandboxTimelinePresenter.compactItems(live.timeline),
            style: .compact,
            maxHeight: MuseSandboxTimelinePresenter.maxInlineHeight,
            autoScroll: true,
            emptyText: nil
        )
        .frame(maxHeight: MuseSandboxTimelinePresenter.maxInlineHeight)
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
        guard modes.active == .muse else { return }
        await live.refreshReadiness()
    }
}
