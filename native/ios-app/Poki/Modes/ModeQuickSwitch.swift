// ModeQuickSwitch.swift — pokimuse
// The compact mode picker beside the message field. Mode selection no longer needs its own tab:
// the person can switch Poki Automation, Muse Sandbox and Auto straight from the composer, and the
// choice persists through ModeController exactly like the home page's picker.
import SwiftUI

struct ModeQuickSwitch: View {
    @Environment(\.modeController) private var modes
    @Environment(\.openMuseTerminal) private var openMuseTerminal
    @Environment(\.colorScheme) private var scheme
    var buttonDiameter: CGFloat = 44
    var hitHeight: CGFloat = 44

    private func shortTitle(_ mode: PokiMode) -> String {
        switch mode {
        case .poki: ModeCopy.text(en: "Poki", zhHans: "Poki", zhHant: "Poki")
        case .muse: ModeCopy.text(en: "Muse", zhHans: "Muse", zhHant: "Muse")
        case .auto: ModeCopy.text(en: "Auto", zhHans: "自动", zhHant: "自動")
        }
    }

    var body: some View {
        Menu {
            ForEach(PokiMode.allCases) { mode in
                let isCurrent = modes.preference == mode
                Button {
                    modes.select(mode)
                } label: {
                    Label {
                        Text(verbatim: mode.title + (isCurrent ? currentSuffix : ""))
                    } icon: {
                        Image(systemName: isCurrent ? "checkmark.circle.fill" : mode.symbol)
                    }
                }
                .accessibilityIdentifier("composer.mode.\(mode.rawValue)")
                .accessibilityValue(Text(verbatim: isCurrent ? currentLabel : ""))
                .accessibilityAddTraits(isCurrent ? AccessibilityTraits.isSelected : AccessibilityTraits())
            }
            if let openTerminal = openMuseTerminal {
                Divider()
                Button {
                    openTerminal()
                } label: {
                    Label {
                        Text(verbatim: ModeCopy.text(en: "Linux Terminal", zhHans: "Linux 终端", zhHant: "Linux 終端"))
                    } icon: {
                        Image(systemName: "terminal")
                    }
                }
                .accessibilityIdentifier("composer.mode.terminal")
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: modes.preference.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(verbatim: shortTitle(modes.preference))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Tint.blueText.opacity(0.8))
            }
            .foregroundStyle(Tint.blueText)
            .padding(.horizontal, 7)
            .frame(height: buttonDiameter)
            .background(Tint.blue.opacity(scheme == .dark ? 0.26 : 0.13), in: .capsule)
            .overlay(Capsule().strokeBorder(Tint.blue.opacity(scheme == .dark ? 0.55 : 0.34), lineWidth: 0.8))
            .frame(height: hitHeight)
            .contentShape(.interaction, Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Mode", zhHans: "模式", zhHant: "模式")))
        .accessibilityValue(Text(verbatim: modes.preference.title + currentSuffix))
        .accessibilityHint(Text(verbatim: ModeCopy.text(en: "Shows the selected mode. Open to switch.", zhHans: "显示当前选中的模式，点按可切换。", zhHant: "顯示目前選取的模式，點按可切換。")))
        .accessibilityAddTraits(.isSelected)
        .accessibilityIdentifier("composer.mode")
        .animation(.snappy(duration: 0.2), value: modes.preference)
    }

    private var currentSuffix: String {
        ModeCopy.text(en: " (Current)", zhHans: "（当前）", zhHant: "（目前）")
    }

    private var currentLabel: String {
        ModeCopy.text(en: "Current", zhHans: "当前选中", zhHant: "目前選取")
    }
}
