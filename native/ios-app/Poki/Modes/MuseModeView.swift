// MuseModeView.swift — pokimuse
// The Muse sandbox screen: the real built-in Linux environment (iSH-ARM64 + Alpine rootfs).
// The web/relay preview from the previous alpha is retired; the sandbox runs on this iPhone.
import SwiftUI

struct MuseModeView: View {
    @Environment(\.modeController) private var modes

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            MuseLinuxSandboxView(sessionID: "muse-mode")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
        .accessibilityIdentifier("modes.muse.screen")
    }

    private var topBar: some View {
        ZStack {
            VStack(spacing: 1) {
                Text(verbatim: ModeCopy.text(en: "Muse Sandbox", zhHans: "Muse 沙箱", zhHant: "Muse 沙箱"))
                    .font(.allo(.headline, .semibold))
                Text(verbatim: ModeCopy.text(en: "Built-in Linux · iSH ARM64", zhHans: "内置 Linux · iSH ARM64", zhHant: "內建 Linux · iSH ARM64"))
                    .font(.allo(.caption2)).foregroundStyle(.secondary)
            }
            HStack {
                Button { modes.hideMuseForNow() } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        Text(verbatim: "Poki").font(.allo(.subheadline, .semibold))
                    }
                    .padding(.vertical, 8).padding(.trailing, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Tint.blueText)
                .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Back to Poki Automation", zhHans: "返回 Poki 自动化", zhHant: "返回 Poki 自動化")))
                .accessibilityIdentifier("modes.muse.back")
                Spacer(minLength: 8)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
    }
}