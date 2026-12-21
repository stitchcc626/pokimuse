import SwiftUI
import UIKit
import XCTest
@testable import Poki

final class PokiThemeTests: XCTestCase {

    // MARK: - Helpers

    private struct RGBA {
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
        let alpha: CGFloat

        init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        init(_ hex: UInt32, alpha: CGFloat = 1) {
            self.init(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: alpha
            )
        }
    }

    private let lightTraits = UITraitCollection(userInterfaceStyle: .light)
    private let darkTraits = UITraitCollection(userInterfaceStyle: .dark)

    private func resolved(_ color: Color, in traits: UITraitCollection) -> RGBA {
        let resolved = UIColor(color).resolvedColor(with: traits)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        let ok = resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        XCTAssertTrue(ok, "Expected an RGB-resolvable colour")
        return RGBA(red: red, green: green, blue: blue, alpha: alpha)
    }

    private func assertHex(
        _ color: Color,
        traits: UITraitCollection,
        expected hex: UInt32,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let actual = resolved(color, in: traits)
        let expected = RGBA(hex)
        let accuracy: CGFloat = 0.5 / 255.0
        XCTAssertEqual(actual.red, expected.red, accuracy: accuracy, "\(label) red", file: file, line: line)
        XCTAssertEqual(actual.green, expected.green, accuracy: accuracy, "\(label) green", file: file, line: line)
        XCTAssertEqual(actual.blue, expected.blue, accuracy: accuracy, "\(label) blue", file: file, line: line)
        XCTAssertEqual(actual.alpha, 1, accuracy: 0.001, "\(label) alpha", file: file, line: line)
    }

    private func assertToken(
        _ color: Color,
        light: UInt32,
        dark: UInt32,
        _ name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertHex(color, traits: lightTraits, expected: light, "\(name) light", file: file, line: line)
        assertHex(color, traits: darkTraits, expected: dark, "\(name) dark", file: file, line: line)
    }

    // MARK: - Colours against design/ui-redesign/assets/tokens.css

    func testBrandColoursMatchTokensInLightAndDark() {
        assertToken(PokiTheme.brand, light: 0x006FE8, dark: 0x4DA3FF, "brand")
        assertToken(PokiTheme.brandStrong, light: 0x005CCB, dark: 0x7AB9FF, "brandStrong")
        assertToken(PokiTheme.brandInk, light: 0x075FCB, dark: 0x9CCBFF, "brandInk")
        assertToken(PokiTheme.brandSoft, light: 0xE6F1FF, dark: 0x0E2A4D, "brandSoft")
        assertToken(PokiTheme.brandLine, light: 0xB9D8FF, dark: 0x1F4C80, "brandLine")
        assertToken(PokiTheme.onBrand, light: 0xFFFFFF, dark: 0x04101F, "onBrand")
    }

    func testBackgroundAndSurfaceColoursMatchTokensInLightAndDark() {
        assertToken(PokiTheme.bg, light: 0xEEF4FB, dark: 0x050B16, "bg")
        assertToken(PokiTheme.bgElevated, light: 0xF8FBFF, dark: 0x08111F, "bgElevated")
        assertToken(PokiTheme.surface, light: 0xFFFFFF, dark: 0x0D1A2D, "surface")
        assertToken(PokiTheme.surface2, light: 0xF4F8FD, dark: 0x0A1628, "surface2")
        assertToken(PokiTheme.surface3, light: 0xE9F1FA, dark: 0x12253E, "surface3")
    }

    func testInkAndLineColoursMatchTokensInLightAndDark() {
        assertToken(PokiTheme.ink, light: 0x0E1B2E, dark: 0xEDF4FF, "ink")
        assertToken(PokiTheme.ink2, light: 0x46566C, dark: 0xA9B9D0, "ink2")
        assertToken(PokiTheme.ink3, light: 0x5F6F86, dark: 0x8496B0, "ink3")
        assertToken(PokiTheme.inkInverse, light: 0xFFFFFF, dark: 0x06101E, "inkInverse")
        assertToken(PokiTheme.line, light: 0xDAE5F1, dark: 0x1C3049, "line")
        assertToken(PokiTheme.lineStrong, light: 0xBFD1E5, dark: 0x2A4565, "lineStrong")
        assertToken(PokiTheme.controlLine, light: 0x7488A3, dark: 0x5C7798, "controlLine")
    }

    func testSemanticColoursMatchTokensInLightAndDark() {
        assertToken(PokiTheme.green, light: 0x1FB86A, dark: 0x4BD58B, "green")
        assertToken(PokiTheme.greenSoft, light: 0xE3F5EB, dark: 0x0D2B1D, "greenSoft")
        assertToken(PokiTheme.greenInk, light: 0x0D693B, dark: 0x8BE8B4, "greenInk")
        assertToken(PokiTheme.greenLine, light: 0xB9E7CD, dark: 0x1E5038, "greenLine")
        assertToken(PokiTheme.red, light: 0xE5484D, dark: 0xFF7378, "red")
        assertToken(PokiTheme.redSoft, light: 0xFDECEC, dark: 0x3A1518, "redSoft")
        assertToken(PokiTheme.redInk, light: 0x8C1D22, dark: 0xFFB3B6, "redInk")
        assertToken(PokiTheme.redLine, light: 0xF7C9CB, dark: 0x5E2A2E, "redLine")
        assertToken(PokiTheme.amber, light: 0xFFB020, dark: 0xFFC15A, "amber")
        assertToken(PokiTheme.amberSoft, light: 0xFFF4DC, dark: 0x332608, "amberSoft")
        assertToken(PokiTheme.amberInk, light: 0x7A4B00, dark: 0xFFD98F, "amberInk")
        assertToken(PokiTheme.amberLine, light: 0xF3DCA8, dark: 0x5A4314, "amberLine")
    }

    func testDynamicProviderSwitchesBetweenLightAndDarkTraits() {
        let dynamic = PokiTheme.uiColor(light: 0xEEF4FB, dark: 0x050B16)
        let light = dynamic.resolvedColor(with: lightTraits)
        let dark = dynamic.resolvedColor(with: darkTraits)

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        XCTAssertTrue(light.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        XCTAssertEqual(red, CGFloat(0xEE) / 255.0, accuracy: 0.001)
        XCTAssertEqual(green, CGFloat(0xF4) / 255.0, accuracy: 0.001)
        XCTAssertEqual(blue, CGFloat(0xFB) / 255.0, accuracy: 0.001)

        XCTAssertTrue(dark.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        XCTAssertEqual(red, CGFloat(0x05) / 255.0, accuracy: 0.001)
        XCTAssertEqual(green, CGFloat(0x0B) / 255.0, accuracy: 0.001)
        XCTAssertEqual(blue, CGFloat(0x16) / 255.0, accuracy: 0.001)
    }

    func testTranslucentTokensCarryTokenAlpha() {
        let glass = resolved(PokiTheme.surfaceGlass, in: lightTraits)
        XCTAssertEqual(glass.red, 1, accuracy: 0.001)
        XCTAssertEqual(glass.green, 1, accuracy: 0.001)
        XCTAssertEqual(glass.blue, 1, accuracy: 0.001)
        XCTAssertEqual(glass.alpha, 0.80, accuracy: 0.001)
        let darkGlass = resolved(PokiTheme.surfaceGlass, in: darkTraits)
        XCTAssertEqual(darkGlass.red, CGFloat(0x0A) / 255, accuracy: 0.001)
        XCTAssertEqual(darkGlass.green, CGFloat(0x16) / 255, accuracy: 0.001)
        XCTAssertEqual(darkGlass.blue, CGFloat(0x28) / 255, accuracy: 0.001)
        XCTAssertEqual(darkGlass.alpha, 0.82, accuracy: 0.001)

        let brandLight = resolved(PokiTheme.brandShadow, in: lightTraits)
        let brandDark = resolved(PokiTheme.brandShadow, in: darkTraits)
        for shadow in [brandLight, brandDark] {
            XCTAssertEqual(shadow.red, 1 / 255, accuracy: 0.001)
            XCTAssertEqual(shadow.green, 119 / 255, accuracy: 0.001)
            XCTAssertEqual(shadow.blue, 253 / 255, accuracy: 0.001)
        }
        XCTAssertEqual(brandLight.alpha, 0.28, accuracy: 0.001)
        XCTAssertEqual(brandDark.alpha, 0.36, accuracy: 0.001)
    }

    /// --shadow-1 has two layers in light mode and a cool-blue spread ring plus soft black
    /// shadow in dark mode. Each colour/alpha below is read from tokens.css:20 and :39.
    func testShadowOneTokensMatchLightAndDarkLayers() {
        let ambientLight = resolved(PokiTheme.cardShadow, in: lightTraits)
        XCTAssertEqual(ambientLight.red, 15 / 255, accuracy: 0.002)
        XCTAssertEqual(ambientLight.green, 45 / 255, accuracy: 0.002)
        XCTAssertEqual(ambientLight.blue, 92 / 255, accuracy: 0.002)
        XCTAssertEqual(ambientLight.alpha, 0.06, accuracy: 0.001)

        let contactLight = resolved(PokiTheme.cardShadowContact, in: lightTraits)
        XCTAssertEqual(contactLight.red, 15 / 255, accuracy: 0.002)
        XCTAssertEqual(contactLight.green, 45 / 255, accuracy: 0.002)
        XCTAssertEqual(contactLight.blue, 92 / 255, accuracy: 0.002)
        XCTAssertEqual(contactLight.alpha, 0.04, accuracy: 0.001)

        let ambientDark = resolved(PokiTheme.cardShadow, in: darkTraits)
        XCTAssertEqual(ambientDark.red, 0, accuracy: 0.001)
        XCTAssertEqual(ambientDark.green, 0, accuracy: 0.001)
        XCTAssertEqual(ambientDark.blue, 0, accuracy: 0.001)
        XCTAssertEqual(ambientDark.alpha, 0.35, accuracy: 0.001)

        let ringDark = resolved(PokiTheme.cardShadowRing, in: darkTraits)
        XCTAssertEqual(ringDark.red, 120 / 255, accuracy: 0.002)
        XCTAssertEqual(ringDark.green, 170 / 255, accuracy: 0.002)
        XCTAssertEqual(ringDark.blue, 1, accuracy: 0.002)
        XCTAssertEqual(ringDark.alpha, 0.06, accuracy: 0.001)
        XCTAssertEqual(resolved(PokiTheme.cardShadowContact, in: darkTraits).alpha, 0, accuracy: 0.001)
        XCTAssertEqual(resolved(PokiTheme.cardShadowRing, in: lightTraits).alpha, 0, accuracy: 0.001)
    }

    /// --shadow-2: raised dock/hero elevation (tokens.css:21 and :40).
    func testElevatedShadowTwoMatchesTokens() {
        let ambient = resolved(PokiTheme.elevatedShadow, in: lightTraits)
        XCTAssertEqual(ambient.red, 15 / 255, accuracy: 0.002)
        XCTAssertEqual(ambient.green, 45 / 255, accuracy: 0.002)
        XCTAssertEqual(ambient.blue, 92 / 255, accuracy: 0.002)
        XCTAssertEqual(ambient.alpha, 0.12, accuracy: 0.001)
        XCTAssertEqual(resolved(PokiTheme.elevatedShadowContact, in: lightTraits).alpha, 0.05, accuracy: 0.001)
        let dark = resolved(PokiTheme.elevatedShadow, in: darkTraits)
        XCTAssertEqual(dark.red, 0, accuracy: 0.001)
        XCTAssertEqual(dark.green, 0, accuracy: 0.001)
        XCTAssertEqual(dark.blue, 0, accuracy: 0.001)
        XCTAssertEqual(dark.alpha, 0.46, accuracy: 0.001)
        let ring = resolved(PokiTheme.elevatedRing, in: darkTraits)
        XCTAssertEqual(ring.red, 120 / 255, accuracy: 0.002)
        XCTAssertEqual(ring.green, 170 / 255, accuracy: 0.002)
        XCTAssertEqual(ring.blue, 1, accuracy: 0.002)
        XCTAssertEqual(ring.alpha, 0.10, accuracy: 0.001)
        XCTAssertEqual(PokiTheme.Elevation.elevatedLightRadius, 38)
        XCTAssertEqual(PokiTheme.Elevation.elevatedLightY, 16)
        XCTAssertEqual(PokiTheme.Elevation.elevatedContactRadius, 6)
        XCTAssertEqual(PokiTheme.Elevation.elevatedDarkRadius, 44)
        XCTAssertEqual(PokiTheme.Elevation.elevatedDarkY, 18)
    }

    func testApprovedClearSkyHeroArtworkIsBundled() {
        XCTAssertNotNil(UIImage(named: "hero-poki"), "The app ships the approved hero-poki.png from the design package")
    }

    func testSemanticAliasesAndSkyColoursMatchTokens() {
        assertToken(PokiTheme.success, light: 0x1FB86A, dark: 0x4BD58B, "success")
        assertToken(PokiTheme.warning, light: 0xFFB020, dark: 0xFFC15A, "warning")
        assertToken(PokiTheme.danger, light: 0xE5484D, dark: 0xFF7378, "danger")
        assertToken(PokiTheme.sky1, light: 0xDCEBFF, dark: 0x0D2342, "sky1")
        assertToken(PokiTheme.sky2, light: 0xF5FAFF, dark: 0x071221, "sky2")
        assertToken(PokiTheme.sky3, light: 0xE7F3FF, dark: 0x0A1B33, "sky3")
    }

    // MARK: - Constants

    func testRadiusTokensAndComponentButtonRadius() {
        XCTAssertEqual(PokiTheme.Radius.xs, 8)
        XCTAssertEqual(PokiTheme.Radius.sm, 12)
        XCTAssertEqual(PokiTheme.Radius.md, 16)
        XCTAssertEqual(PokiTheme.Radius.lg, 20)
        XCTAssertEqual(PokiTheme.Radius.xl, 28)
        XCTAssertEqual(PokiTheme.Radius.xxl, 36)
        XCTAssertEqual(PokiTheme.Radius.full, 999)
        XCTAssertEqual(PokiTheme.Radius.button, 14)
    }

    /// CSS --shadow-1 / --shadow-brand radii, offsets and ring width used by PokiShadowModifier.
    func testElevationMetricsMatchTokensCSS() {
        XCTAssertEqual(PokiTheme.Elevation.contactY, 1)
        XCTAssertEqual(PokiTheme.Elevation.lightContactRadius, 2)
        XCTAssertEqual(PokiTheme.Elevation.cardY, 2)
        XCTAssertEqual(PokiTheme.Elevation.lightCardRadius, 8)
        XCTAssertEqual(PokiTheme.Elevation.darkCardRadius, 10)
        XCTAssertEqual(PokiTheme.Elevation.ringWidth, 1)
        XCTAssertEqual(PokiTheme.Elevation.brandY, 10)
        XCTAssertEqual(PokiTheme.Elevation.lightBrandRadius, 24)
        XCTAssertEqual(PokiTheme.Elevation.darkBrandRadius, 26)
    }

    func testSpacingTokensMatchTokensCSS() {
        XCTAssertEqual(PokiTheme.Spacing.s1, 4)
        XCTAssertEqual(PokiTheme.Spacing.s2, 8)
        XCTAssertEqual(PokiTheme.Spacing.s3, 12)
        XCTAssertEqual(PokiTheme.Spacing.s4, 16)
        XCTAssertEqual(PokiTheme.Spacing.s5, 20)
        XCTAssertEqual(PokiTheme.Spacing.s6, 24)
        XCTAssertEqual(PokiTheme.Spacing.s8, 32)
        XCTAssertEqual(PokiTheme.Spacing.s10, 40)
        XCTAssertEqual(PokiTheme.Spacing.s12, 48)
        XCTAssertEqual(PokiTheme.Spacing.xs, 4)
        XCTAssertEqual(PokiTheme.Spacing.sm, 8)
        XCTAssertEqual(PokiTheme.Spacing.md, 12)
        XCTAssertEqual(PokiTheme.Spacing.lg, 16)
        XCTAssertEqual(PokiTheme.Spacing.xl, 20)
        XCTAssertEqual(PokiTheme.Spacing.xxl, 24)
        XCTAssertEqual(PokiTheme.Spacing.xxxl, 32)
    }

    func testHitTargetIs44Points() {
        XCTAssertEqual(PokiTheme.hitTarget, 44)
    }

    func testStyleDefaultsUseSharedTokens() {
        let card = PokiCardSurface()
        XCTAssertEqual(card.radius, PokiTheme.Radius.lg)
        XCTAssertEqual(card.padding, PokiTheme.Spacing.s4)
        XCTAssertEqual(card.lineWidth, 1)
        XCTAssertTrue(card.shadowed)
        XCTAssertEqual(PokiIconButtonStyle().background, .surface)
        XCTAssertEqual(PokiIconButtonStyle(background: .plain).background, .plain)
        XCTAssertTrue(PokiPrimaryButtonStyle().fillsWidth)
        XCTAssertTrue(PokiSecondaryButtonStyle().fillsWidth)
        XCTAssertFalse(PokiSecondaryButtonStyle(fillsWidth: false).fillsWidth)
        let shadow = PokiShadowModifier(style: .card, cornerRadius: PokiTheme.Radius.lg, enabled: true)
        XCTAssertEqual(shadow.style, .card)
        XCTAssertEqual(shadow.cornerRadius, PokiTheme.Radius.lg)
        XCTAssertTrue(shadow.enabled)
    }
}
