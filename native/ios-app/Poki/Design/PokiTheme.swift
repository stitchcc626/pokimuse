import SwiftUI
import UIKit

/// Design tokens for the PokiMuse UI redesign ("Clear Sky Companion").
///
/// Colours, spacing and the `--radius-*` scale mirror `design/ui-redesign/assets/tokens.css`
/// and resolve through `UITraitCollection.userInterfaceStyle`, so views follow the system
/// appearance without a fixed colour scheme. Component-only constants and the two-layer
/// `--shadow-1` rendering are documented beside their definitions.
enum PokiTheme {

    // MARK: - Adaptive colour plumbing

    /// Resolves a `0xRRGGBB` literal to sRGB components.
    private static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    /// A UIKit dynamic colour: light in Light Mode, dark in Dark Mode.
    static func uiColor(
        light: UInt32,
        dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? rgb(dark, alpha: darkAlpha)
                : rgb(light, alpha: lightAlpha)
        }
    }

    /// A SwiftUI dynamic colour built from two `0xRRGGBB` literals.
    static func adaptive(
        light: UInt32,
        dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> Color {
        Color(uiColor: uiColor(light: light, dark: dark, lightAlpha: lightAlpha, darkAlpha: darkAlpha))
    }

    // MARK: - Brand

    static let brand = adaptive(light: 0x006FE8, dark: 0x4DA3FF)
    static let brandStrong = adaptive(light: 0x005CCB, dark: 0x7AB9FF)
    static let brandInk = adaptive(light: 0x075FCB, dark: 0x9CCBFF)
    static let brandSoft = adaptive(light: 0xE6F1FF, dark: 0x0E2A4D)
    static let brandLine = adaptive(light: 0xB9D8FF, dark: 0x1F4C80)
    static let onBrand = adaptive(light: 0xFFFFFF, dark: 0x04101F)

    // MARK: - Backgrounds and surfaces

    static let bg = adaptive(light: 0xEEF4FB, dark: 0x050B16)
    static let bgElevated = adaptive(light: 0xF8FBFF, dark: 0x08111F)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x0D1A2D)
    static let surface2 = adaptive(light: 0xF4F8FD, dark: 0x0A1628)
    static let surface3 = adaptive(light: 0xE9F1FA, dark: 0x12253E)
    static let surfaceGlass = adaptive(light: 0xFFFFFF, dark: 0x0A1628, lightAlpha: 0.80, darkAlpha: 0.82)

    // MARK: - Text

    static let ink = adaptive(light: 0x0E1B2E, dark: 0xEDF4FF)
    static let ink2 = adaptive(light: 0x46566C, dark: 0xA9B9D0)
    static let ink3 = adaptive(light: 0x5F6F86, dark: 0x8496B0)
    static let inkInverse = adaptive(light: 0xFFFFFF, dark: 0x06101E)

    // MARK: - Lines and controls

    static let line = adaptive(light: 0xDAE5F1, dark: 0x1C3049)
    static let lineStrong = adaptive(light: 0xBFD1E5, dark: 0x2A4565)
    static let controlLine = adaptive(light: 0x7488A3, dark: 0x5C7798)

    // MARK: - Semantic colours

    static let green = adaptive(light: 0x1FB86A, dark: 0x4BD58B)
    static let greenSoft = adaptive(light: 0xE3F5EB, dark: 0x0D2B1D)
    static let greenInk = adaptive(light: 0x0D693B, dark: 0x8BE8B4)
    static let greenLine = adaptive(light: 0xB9E7CD, dark: 0x1E5038)

    static let red = adaptive(light: 0xE5484D, dark: 0xFF7378)
    static let redSoft = adaptive(light: 0xFDECEC, dark: 0x3A1518)
    static let redInk = adaptive(light: 0x8C1D22, dark: 0xFFB3B6)
    static let redLine = adaptive(light: 0xF7C9CB, dark: 0x5E2A2E)

    static let amber = adaptive(light: 0xFFB020, dark: 0xFFC15A)
    static let amberSoft = adaptive(light: 0xFFF4DC, dark: 0x332608)
    static let amberInk = adaptive(light: 0x7A4B00, dark: 0xFFD98F)
    static let amberLine = adaptive(light: 0xF3DCA8, dark: 0x5A4314)

    /// Semantic aliases for status colours.
    static let success = green
    static let warning = amber
    static let danger = red

    // MARK: - Sky tints

    static let sky1 = adaptive(light: 0xDCEBFF, dark: 0x0D2342)
    static let sky2 = adaptive(light: 0xF5FAFF, dark: 0x071221)
    static let sky3 = adaptive(light: 0xE7F3FF, dark: 0x0A1B33)

    // MARK: - Shadows (tokens.css --shadow-1 / --shadow-brand colour component)

    /// Base tint of `--shadow-1`: soft navy in light, deep black in dark.
    static let cardShadow = adaptive(light: 0x0F2D5C, dark: 0x000000, lightAlpha: 0.06, darkAlpha: 0.35)
    /// Contact layer of light `--shadow-1` (`0 1px 2px rgba(15,45,92,.04)`).
    static let cardShadowContact = adaptive(light: 0x0F2D5C, dark: 0x0F2D5C, lightAlpha: 0.04, darkAlpha: 0)
    /// Cool-blue hairline of dark `--shadow-1` (`0 0 0 1px rgba(120,170,255,.06)`).
    static let cardShadowRing = adaptive(light: 0x78AAFF, dark: 0x78AAFF, lightAlpha: 0, darkAlpha: 0.06)
    /// Tint of `--shadow-brand` under primary buttons.
    static let brandShadow = adaptive(light: 0x0177FD, dark: 0x0177FD, lightAlpha: 0.28, darkAlpha: 0.36)
    /// Primary ambient/contact tint of `--shadow-2` for the raised message dock and hero.
    static let elevatedShadow = adaptive(light: 0x0F2D5C, dark: 0x000000, lightAlpha: 0.12, darkAlpha: 0.46)
    static let elevatedShadowContact = adaptive(light: 0x0F2D5C, dark: 0x000000, lightAlpha: 0.05, darkAlpha: 0.46)
    /// Cool-blue outside ring of dark `--shadow-2` (`rgba(120,170,255,.10)`).
    static let elevatedRing = adaptive(light: 0x78AAFF, dark: 0x78AAFF, lightAlpha: 0, darkAlpha: 0.10)

    /// Elevation metrics from tokens.css. SwiftUI has no literal box-shadow spread, so the dark
    /// 1 pt spread ring is drawn as an outside stroke; radii and vertical offsets are shared by
    /// the modifier and its tests.
    enum Elevation {
        static let cardY: CGFloat = 2
        static let contactY: CGFloat = 1
        static let lightCardRadius: CGFloat = 8
        static let darkCardRadius: CGFloat = 10
        static let lightContactRadius: CGFloat = 2
        static let ringWidth: CGFloat = 1
        static let brandY: CGFloat = 10
        static let lightBrandRadius: CGFloat = 24
        static let darkBrandRadius: CGFloat = 26
        static let elevatedLightRadius: CGFloat = 38
        static let elevatedLightY: CGFloat = 16
        static let elevatedContactRadius: CGFloat = 6
        static let elevatedContactY: CGFloat = 2
        static let elevatedDarkRadius: CGFloat = 44
        static let elevatedDarkY: CGFloat = 18
    }

    /// The elevation recipes implemented by `PokiShadowModifier`.
    enum ShadowStyle { case card, elevated, brand }

    // MARK: - Radius (tokens.css --radius-*)

    enum Radius {
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 28
        static let xxl: CGFloat = 36
        static let full: CGFloat = 999
        /// Component-specific corner radius shared by primary and secondary button styles; it is
        /// not one of the `--radius-*` tokens in tokens.css.
        static let button: CGFloat = 14
    }

    // MARK: - Spacing (tokens.css --sp-*)

    enum Spacing {
        static let s1: CGFloat = 4
        static let s2: CGFloat = 8
        static let s3: CGFloat = 12
        static let s4: CGFloat = 16
        static let s5: CGFloat = 20
        static let s6: CGFloat = 24
        static let s8: CGFloat = 32
        static let s10: CGFloat = 40
        static let s12: CGFloat = 48

        // T-shirt aliases for the same scale.
        static let xs = s1
        static let sm = s2
        static let md = s3
        static let lg = s4
        static let xl = s5
        static let xxl = s6
        static let xxxl = s8
    }

    /// Minimum tappable edge for every interactive control.
    static let hitTarget: CGFloat = 44
}

// MARK: - Button styles

private enum PokiButtonKind {
    case primary
    case secondary
    case iconSurface
    case iconPlain
}

/// Filled brand button: radius 14, brand fill, onBrand text, at least 44 pt high.
struct PokiPrimaryButtonStyle: ButtonStyle {
    /// When true (the default) the button fills the width offered by its container.
    var fillsWidth: Bool

    init(fillsWidth: Bool = true) {
        self.fillsWidth = fillsWidth
    }

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        PokiButtonLabel(
            label: configuration.label,
            isPressed: configuration.isPressed,
            kind: .primary,
            fillsWidth: fillsWidth
        )
    }
}

/// Outlined surface button: surface fill, 1 pt line, ink text, at least 44 pt high.
struct PokiSecondaryButtonStyle: ButtonStyle {
    /// When true (the default) the button fills the width offered by its container.
    var fillsWidth: Bool

    init(fillsWidth: Bool = true) {
        self.fillsWidth = fillsWidth
    }

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        PokiButtonLabel(
            label: configuration.label,
            isPressed: configuration.isPressed,
            kind: .secondary,
            fillsWidth: fillsWidth
        )
    }
}

/// 44 x 44 circular top-bar icon button. Surface-backed by default, or transparent.
struct PokiIconButtonStyle: ButtonStyle {
    enum Background: Equatable {
        case surface
        case plain
    }

    var background: Background

    init(background: Background = .surface) {
        self.background = background
    }

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        PokiButtonLabel(
            label: configuration.label,
            isPressed: configuration.isPressed,
            kind: background == .surface ? .iconSurface : .iconPlain,
            fillsWidth: false
        )
    }
}

private struct PokiButtonLabel<Label: View>: View {
    let label: Label
    let isPressed: Bool
    let kind: PokiButtonKind
    let fillsWidth: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var scaledMinHeight: CGFloat = PokiTheme.hitTarget

    init(label: Label, isPressed: Bool, kind: PokiButtonKind, fillsWidth: Bool) {
        self.label = label
        self.isPressed = isPressed
        self.kind = kind
        self.fillsWidth = fillsWidth
    }

    @ViewBuilder
    var body: some View {
        switch kind {
        case .primary, .secondary:
            textButton
        case .iconSurface, .iconPlain:
            iconButton
        }
    }

    // MARK: Text buttons (primary / secondary)

    private var textButton: some View {
        let isPrimary = kind == .primary
        let shape = RoundedRectangle(cornerRadius: PokiTheme.Radius.button, style: .continuous)
        let fill: Color
        if !isEnabled {
            fill = isPrimary ? PokiTheme.brand : PokiTheme.surface
        } else if isPressed {
            fill = isPrimary ? PokiTheme.brandStrong : PokiTheme.brandSoft
        } else {
            fill = isPrimary ? PokiTheme.brand : PokiTheme.surface
        }
        let foreground: Color = isPrimary ? PokiTheme.onBrand : PokiTheme.ink
        let stroke: Color = isPrimary ? .clear : (isPressed && isEnabled ? PokiTheme.brandLine : PokiTheme.line)
        return label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PokiTheme.Spacing.s5)
            .padding(.vertical, PokiTheme.Spacing.s2)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: max(PokiTheme.hitTarget, scaledMinHeight))
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(stroke, lineWidth: isPrimary ? 0 : 1))
            .contentShape(shape)
            .opacity(isEnabled ? (isPressed ? 0.90 : 1) : 0.46)
            .saturation(isEnabled ? 1 : 0.35)
            .scaleEffect(pressScale(resting: 0.98))
            .pokiShadow(isPrimary ? .brand : .card, cornerRadius: PokiTheme.Radius.button, enabled: isEnabled)
            .animation(reduceMotion ? nil : Animation.easeOut(duration: 0.14), value: isPressed)
            .animation(Animation.easeOut(duration: 0.16), value: isEnabled)
    }

    // MARK: Icon buttons (surface / plain)

    private var iconButton: some View {
        let isPlain = kind == .iconPlain
        let shape = RoundedRectangle(cornerRadius: PokiTheme.Radius.full, style: .continuous)
        let active = isPressed && isEnabled
        let fill: Color
        if active {
            fill = PokiTheme.brandSoft
        } else {
            fill = isPlain ? .clear : PokiTheme.surface
        }
        let foreground: Color = active ? PokiTheme.brandInk : PokiTheme.ink
        let stroke: Color
        if isPlain {
            stroke = .clear
        } else {
            stroke = active ? PokiTheme.brandLine : PokiTheme.line
        }
        return label
            .font(.system(size: 18, weight: .semibold))
            .multilineTextAlignment(.center)
            .frame(width: PokiTheme.hitTarget, height: PokiTheme.hitTarget)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(stroke, lineWidth: isPlain ? 0 : 1))
            .contentShape(shape)
            .opacity(isEnabled ? (isPressed ? 0.86 : 1) : 0.40)
            .scaleEffect(pressScale(resting: 0.96))
            .pokiShadow(.card, cornerRadius: PokiTheme.Radius.full, enabled: !isPlain && !active && isEnabled)
            .animation(reduceMotion ? nil : Animation.easeOut(duration: 0.14), value: isPressed)
            .animation(Animation.easeOut(duration: 0.16), value: isEnabled)
    }

    private func pressScale(resting: CGFloat) -> CGFloat {
        guard isPressed, isEnabled, !reduceMotion else { return 1 }
        return resting
    }
}

// MARK: - Card surface

/// Card chrome from tokens.css `.card`: surface fill, 1 pt line border, rounded corners
/// and the soft `--shadow-1` elevation. Adds 16 pt of inner padding by default.
struct PokiCardSurface: ViewModifier {
    var radius: CGFloat
    var padding: CGFloat
    var fill: Color
    var lineWidth: CGFloat
    var shadowed: Bool

    init(
        radius: CGFloat = PokiTheme.Radius.lg,
        padding: CGFloat = PokiTheme.Spacing.s4,
        fill: Color = PokiTheme.surface,
        lineWidth: CGFloat = 1,
        shadowed: Bool = true
    ) {
        self.radius = radius
        self.padding = padding
        self.fill = fill
        self.lineWidth = lineWidth
        self.shadowed = shadowed
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content
            .padding(padding)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(PokiTheme.line, lineWidth: lineWidth).allowsHitTesting(false))
            .pokiShadow(.card, cornerRadius: radius, enabled: shadowed)
    }
}

/// Draws the elevation tokens. Light `--shadow-1` uses both layers (`0 1px 2px`, then
/// `0 2px 8px`); dark uses its soft black shadow plus a 1 pt cool-blue outside ring.
/// `--shadow-brand` uses the light/dark radius and offset from tokens.css. Every decorative
/// ring is excluded from hit testing so it never steals touches from the control underneath.
struct PokiShadowModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var style: PokiTheme.ShadowStyle
    var cornerRadius: CGFloat
    var enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if !enabled {
            content
        } else if style == .brand {
            content.shadow(
                color: PokiTheme.brandShadow,
                radius: colorScheme == .dark ? PokiTheme.Elevation.darkBrandRadius : PokiTheme.Elevation.lightBrandRadius,
                x: 0,
                y: PokiTheme.Elevation.brandY
            )
        } else if style == .elevated, colorScheme == .dark {
            content
                .shadow(color: PokiTheme.elevatedShadow, radius: PokiTheme.Elevation.elevatedDarkRadius, x: 0,
                        y: PokiTheme.Elevation.elevatedDarkY)
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius + PokiTheme.Elevation.ringWidth / 2, style: .continuous)
                        .strokeBorder(PokiTheme.elevatedRing, lineWidth: PokiTheme.Elevation.ringWidth)
                        .padding(-PokiTheme.Elevation.ringWidth / 2)
                        .allowsHitTesting(false)
                }
        } else if style == .elevated {
            content
                .shadow(color: PokiTheme.elevatedShadowContact, radius: PokiTheme.Elevation.elevatedContactRadius, x: 0,
                        y: PokiTheme.Elevation.elevatedContactY)
                .shadow(color: PokiTheme.elevatedShadow, radius: PokiTheme.Elevation.elevatedLightRadius, x: 0,
                        y: PokiTheme.Elevation.elevatedLightY)
        } else if colorScheme == .dark {
            content
                .shadow(color: PokiTheme.cardShadow, radius: PokiTheme.Elevation.darkCardRadius, x: 0, y: PokiTheme.Elevation.cardY)
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius + PokiTheme.Elevation.ringWidth / 2, style: .continuous)
                        .strokeBorder(PokiTheme.cardShadowRing, lineWidth: PokiTheme.Elevation.ringWidth)
                        .padding(-PokiTheme.Elevation.ringWidth / 2)
                        .allowsHitTesting(false)
                }
        } else {
            content
                .shadow(color: PokiTheme.cardShadowContact, radius: PokiTheme.Elevation.lightContactRadius, x: 0, y: PokiTheme.Elevation.contactY)
                .shadow(color: PokiTheme.cardShadow, radius: PokiTheme.Elevation.lightCardRadius, x: 0, y: PokiTheme.Elevation.cardY)
        }
    }
}

extension View {
    /// Applies a token elevation recipe to this view.
    func pokiShadow(
        _ style: PokiTheme.ShadowStyle,
        cornerRadius: CGFloat = PokiTheme.Radius.lg,
        enabled: Bool = true
    ) -> some View {
        modifier(PokiShadowModifier(style: style, cornerRadius: cornerRadius, enabled: enabled))
    }

    /// Applies the shared Poki card surface. Pass `padding: 0` when the content
    /// already manages its own inset.
    func pokiCard(
        radius: CGFloat = PokiTheme.Radius.lg,
        padding: CGFloat = PokiTheme.Spacing.s4,
        fill: Color = PokiTheme.surface,
        lineWidth: CGFloat = 1,
        shadowed: Bool = true
    ) -> some View {
        modifier(PokiCardSurface(
            radius: radius,
            padding: padding,
            fill: fill,
            lineWidth: lineWidth,
            shadowed: shadowed
        ))
    }
}
