// HomeModePicker.swift — pokimuse
// The home page's three-way mode selector: Poki Automation, Muse Sandbox, Auto. The choice
// persists through ModeController and the Auto line shows the model's choice, source, and
// sanitized reason (or the heuristic fallback).
import SwiftUI

struct HomeModePicker: View {
    @Environment(\.modeController) private var modes
    @Environment(\.openMuseTerminal) private var openMuseTerminal
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(PokiMode.allCases) { mode in
                    option(mode)
                }
            }
            .padding(4)
            .background(Capsule().fill(Color(.secondarySystemFill).opacity(scheme == .dark ? 0.55 : 0.75)))
            .overlay(Capsule().strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5))
            .frame(maxWidth: 340)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Mode", zhHans: "模式", zhHant: "模式")))
            caption
        }
        .padding(.top, 2)
    }

    private func option(_ mode: PokiMode) -> some View {
        let selected = modes.preference == mode
        return Button {
            modes.select(mode)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode.symbol).font(.system(size: 11, weight: .semibold))
                Text(verbatim: mode.title)
                    .font(.allo(.footnote, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(Capsule().fill(selected ? Tint.blue : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("modes.choice.\(mode.rawValue)")
        .accessibilityLabel(Text(verbatim: mode.title))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    @ViewBuilder private var caption: some View {
        if modes.preference == .auto {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if modes.isDeciding { ProgressView().controlSize(.mini) }
                Text(verbatim: modes.autoStatusText)
                    .font(.allo(.caption))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if !modes.isDeciding {
                    Button { modes.rerunAutoDecision() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(6)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Tint.blueText)
                    .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Decide again", zhHans: "重新决策", zhHant: "重新決策")))
                    .accessibilityIdentifier("modes.auto.retry")
                }
            }
            .frame(maxWidth: 330)
            .accessibilityIdentifier("modes.auto.status")
        } else {
            VStack(spacing: 8) {
                Text(verbatim: modes.preference.detail)
                    .font(.allo(.caption))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 330)
                    .accessibilityIdentifier("modes.detail")
                if modes.preference == .muse, let openTerminal = openMuseTerminal {
                    Button {
                        openTerminal()
                    } label: {
                        Label {
                            Text(verbatim: ModeCopy.text(en: "Open Sandbox Terminal", zhHans: "Muse 沙箱终端", zhHant: "Muse 沙箱終端"))
                                .font(.allo(.caption, .semibold))
                        } icon: {
                            Image(systemName: "terminal")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Tint.blueText)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(Capsule().fill(Color(.secondarySystemFill).opacity(scheme == .dark ? 0.55 : 0.75)))
                        .overlay(Capsule().strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("modes.openTerminal")
                }
            }
        }
    }
}
