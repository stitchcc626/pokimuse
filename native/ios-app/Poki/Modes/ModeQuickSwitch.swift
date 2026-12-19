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

    var body: some View {
        Menu {
            ForEach(PokiMode.allCases) { mode in
                Button {
                    modes.select(mode)
                } label: {
                    Label {
                        Text(verbatim: mode.title)
                    } icon: {
                        Image(systemName: modes.preference == mode ? "checkmark" : mode.symbol)
                    }
                }
                .accessibilityIdentifier("composer.mode.\(mode.rawValue)")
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
            HStack(spacing: 1) {
                Image(systemName: modes.preference.symbol)
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(Color(.label))
            .frame(width: 32, height: buttonDiameter)
            .background(Color(.label).opacity(scheme == .dark ? 0.16 : 0.12), in: .capsule)
            .frame(height: hitHeight)
            .contentShape(.interaction, Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Mode", zhHans: "模式", zhHant: "模式")))
        .accessibilityValue(Text(verbatim: modes.preference.title))
        .accessibilityIdentifier("composer.mode")
    }
}
