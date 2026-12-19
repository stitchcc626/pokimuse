// MuseSandboxStatusBar.swift — pokimuse
// Compact status strip above the composer while Muse mode is active. It names the iSH/Alpine
// sandbox, shows what the current sandbox tool call is doing (the model's tool_title) or whether
// the Alpine rootfs is ready, and offers the sandbox terminal without leaving the conversation.
import SwiftUI

struct MuseSandboxStatusBar: View {
    /// The running sandbox tool call's tool_title (chat.museToolTitle); nil when no tool is running.
    var activityTitle: String?

    @Environment(\.modeController) private var modes
    @Environment(\.openMuseTerminal) private var openMuseTerminal
    @Environment(\.colorScheme) private var scheme

    private var activity: String? {
        guard let activityTitle else { return nil }
        let trimmed = activityTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var title: String {
        ModeCopy.text(en: "Muse Sandbox · iSH Linux", zhHans: "Muse 沙箱 · iSH Linux", zhHant: "Muse 沙箱 · iSH Linux")
    }

    private var readiness: String {
        if LinuxRootfsManager.shared.isInstalled {
            return ModeCopy.text(en: "Alpine Linux ready · /var/poki/workspace",
                                 zhHans: "Alpine Linux 已就绪 · /var/poki/workspace",
                                 zhHant: "Alpine Linux 已就緒 · /var/poki/workspace")
        }
        return ModeCopy.text(en: "First use prepares Alpine Linux · /var/poki/workspace",
                             zhHans: "首次使用会准备 Alpine Linux · /var/poki/workspace",
                             zhHant: "首次使用會準備 Alpine Linux · /var/poki/workspace")
    }

    private var status: String {
        if let activity {
            return ModeCopy.text(en: "Running: \(activity)",
                                 zhHans: "正在执行：\(activity)",
                                 zhHant: "正在執行：\(activity)")
        }
        return readiness
    }

    private var terminalTitle: String {
        ModeCopy.text(en: "Terminal", zhHans: "终端", zhHant: "終端")
    }

    var body: some View {
        if modes.active == .muse {
            strip
        } else {
            EmptyView()
        }
    }

    private var strip: some View {
        HStack(spacing: 10) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Tint.blueText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(.allo(.caption, .semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if activity != nil {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Tint.blueText)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: status)
                        .font(.allo(.caption2))
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if let openTerminal = openMuseTerminal {
                Button(action: openTerminal) {
                    Label {
                        Text(verbatim: terminalTitle)
                            .font(.allo(.caption, .semibold))
                    } icon: {
                        Image(systemName: "terminal")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Tint.blueText)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 30)
                    .background(Capsule().fill(Color(.secondarySystemFill).opacity(scheme == .dark ? 0.55 : 0.75)))
                    .overlay(Capsule().strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: terminalTitle))
                .accessibilityIdentifier("muse.statusbar.terminal")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), fallback: .bar)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: status))
        .accessibilityIdentifier("muse.statusbar")
    }
}
