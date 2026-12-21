// HomeModePicker.swift — pokimuse
// The home page's mode selector, restyled for Clear Sky Companion: a full-width quiet surface
// that holds a raised white selected pill with the brand line and check, an icon plus a short
// plain-language subtitle. ModeController, persistence and Auto routing are unchanged.
import SwiftUI

struct HomeModePicker: View {
    @Environment(\.modeController) private var modes
    @Environment(\.openMuseTerminal) private var openMuseTerminal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var titleSize = 14.0
    @ScaledMetric(relativeTo: .subheadline) private var glyphSize = 15.0
    @ScaledMetric(relativeTo: .caption) private var subtitleSize = 11.0
    @ScaledMetric(relativeTo: .caption) private var checkSize = 11.0

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                // The approved bar has two equal tabs: Poki phone helper and Sandbox AI helper.
                // Auto remains available by long-pressing the bar and through its routing caption.
                ForEach([PokiMode.poki, .muse], id: \.self) { mode in option(mode) }
            }
            .padding(4)
            .background(Capsule().fill(PokiTheme.surface2))
            .overlay(Capsule().strokeBorder(PokiTheme.line, lineWidth: 1).allowsHitTesting(false))
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Mode", zhHans: "模式", zhHant: "模式")))
            .accessibilityHint(Text(verbatim: ModeCopy.text(en: "Long press for Auto routing", zhHans: "长按可选择自动模式", zhHant: "長按可選擇自動模式")))
            .accessibilityAction(named: Text(verbatim: ModeCopy.text(en: "Auto routing", zhHans: "自动模式", zhHant: "自動模式"))) {
                modes.select(.auto)
            }
            .contextMenu {
                Button { modes.select(.auto) } label: {
                    Label {
                        Text(verbatim: ModeCopy.text(en: "Auto route", zhHans: "自动选择模式", zhHant: "自動選擇模式"))
                    } icon: { Image(systemName: "sparkles") }
                }
                .accessibilityIdentifier("modes.choice.auto")
            }
            if modes.preference == .auto { autoCaption }
            if modes.preference == .muse, let openTerminal = openMuseTerminal { terminalButton(openTerminal) }
        }
        .padding(.top, 2)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: modes.preference)
    }

    private func option(_ mode: PokiMode) -> some View {
        let selected = modes.preference == mode
        return Button { modes.select(mode) } label: {
            ViewThatFits(in: .horizontal) {
                optionContent(mode, selected: selected, subtitle: true, check: true)
                optionContent(mode, selected: selected, subtitle: true, check: false)
                optionContent(mode, selected: selected, subtitle: false, check: false)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(selected ? PokiTheme.brandInk : PokiTheme.ink2)
            .background {
                if selected {
                    Capsule().fill(PokiTheme.surface)
                        .overlay(Capsule().strokeBorder(PokiTheme.brandLine, lineWidth: 1).allowsHitTesting(false))
                        .pokiShadow(.card, cornerRadius: 22)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("modes.choice.\(mode.rawValue)")
        .accessibilityLabel(Text(verbatim: mainLabel(mode) + " " + subLabel(mode)))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func optionContent(_ mode: PokiMode, selected: Bool, subtitle: Bool, check: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: glyph(mode))
                .font(.system(size: glyphSize, weight: .semibold))
                .foregroundStyle(selected ? PokiTheme.brand : PokiTheme.ink3)
            Text(verbatim: mainLabel(mode))
                .font(.system(size: titleSize, weight: selected ? .bold : .semibold))
            if subtitle {
                Text(verbatim: subLabel(mode))
                    .font(.system(size: subtitleSize, weight: .semibold))
                    .opacity(selected ? 0.95 : 0.88)
            }
            if check, selected {
                Image(systemName: "checkmark")
                    .font(.system(size: checkSize, weight: .bold))
                    .foregroundStyle(PokiTheme.brand)
                    .padding(.leading, 1)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.72)
    }

    private func mainLabel(_ mode: PokiMode) -> String {
        switch mode {
        case .poki: "Poki"
        case .muse: ModeCopy.text(en: "Sandbox", zhHans: "沙盒", zhHant: "沙盒")
        case .auto: ModeCopy.text(en: "Auto", zhHans: "自动", zhHant: "自動")
        }
    }

    private func subLabel(_ mode: PokiMode) -> String {
        switch mode {
        case .poki: ModeCopy.text(en: "Phone helper", zhHans: "手机助手", zhHant: "手機助手")
        case .muse: ModeCopy.text(en: "AI help", zhHans: "AI 帮忙", zhHant: "AI 幫忙")
        case .auto: ModeCopy.text(en: "Smart", zhHans: "智能", zhHant: "智慧")
        }
    }

    private func glyph(_ mode: PokiMode) -> String {
        switch mode {
        case .poki: "iphone"
        case .muse: "cube"
        case .auto: "sparkles"
        }
    }

    /// Auto still explains its current routing pick right under the segmented control, with the
    /// same status text and retry action as before. Poki and Muse no longer print paragraphs here.
    @ViewBuilder private var autoCaption: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if modes.isDeciding { ProgressView().controlSize(.mini) }
            Text(verbatim: modes.autoStatusText)
                .font(.allo(.caption))
                .foregroundStyle(PokiTheme.ink3)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !modes.isDeciding {
                Button { modes.rerunAutoDecision() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(6)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(PokiTheme.brandInk)
                .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Decide again", zhHans: "重新决策", zhHant: "重新決策")))
                .accessibilityIdentifier("modes.auto.retry")
            }
        }
        .frame(maxWidth: 330)
        .accessibilityIdentifier("modes.auto.status")
    }

    private func terminalButton(_ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            Label {
                Text(verbatim: ModeCopy.text(en: "Open Sandbox Terminal", zhHans: "Muse 沙箱终端", zhHant: "Muse 沙箱終端"))
                    .font(.system(size: 13, weight: .semibold))
            } icon: {
                Image(systemName: "terminal").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(PokiTheme.brandInk)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Capsule().fill(PokiTheme.surface))
            .overlay(Capsule().strokeBorder(PokiTheme.brandLine, lineWidth: 1).allowsHitTesting(false))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("modes.openTerminal")
    }
}
