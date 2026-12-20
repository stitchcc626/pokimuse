// MessageTypefaceTests.swift — pokimuse
// Unit tests for the chat message typeface: messages use three quarters of their text style's size,
// keep Dynamic Type scaling from the same style, and use the same scale for monospaced message
// text. No SwiftUI rendering is required.
import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class MessageTypefaceTests: XCTestCase {
    private let ascendingStyles: [Font.TextStyle] = [
        .caption2, .caption, .footnote, .subheadline, .callout, .body, .headline, .title3, .title2, .title, .largeTitle
    ]

    func testMessageScaleIsThreeQuarters() {
        XCTAssertEqual(Typeface.messageScale, 0.75, accuracy: 0.0001)
        XCTAssertGreaterThan(Typeface.messageScale, 0)
        XCTAssertLessThan(Typeface.messageScale, 1)
    }

    func testMessageBaseSizeIsThreeQuartersOfEveryTextStyle() {
        let body = Typeface.baseSize(.body)
        XCTAssertEqual(body, 17, accuracy: 0.01, "Default body is 17 pt")
        XCTAssertEqual(Typeface.messageBaseSize(.body), 12.75, accuracy: 0.01)
        XCTAssertEqual(Typeface.messageBaseSize(.body), body * 0.75, accuracy: 0.001)
        for style in ascendingStyles {
            XCTAssertEqual(Typeface.messageBaseSize(style),
                           Typeface.baseSize(style.uiKit) * Typeface.messageScale,
                           accuracy: 0.001, "\(style)")
        }
    }

    func testMessageSizesAreMonotonicAcrossStyles() {
        let sizes = ascendingStyles.map(Typeface.messageBaseSize)
        for (smaller, larger) in zip(sizes, sizes.dropFirst()) {
            XCTAssertLessThanOrEqual(smaller, larger)
        }
        XCTAssertLessThan(Typeface.messageBaseSize(.caption2), Typeface.messageBaseSize(.caption))
        XCTAssertLessThan(Typeface.messageBaseSize(.caption), Typeface.messageBaseSize(.body))
        XCTAssertLessThan(Typeface.messageBaseSize(.body), Typeface.messageBaseSize(.title))
    }

    func testMessageUIFontScalesWithDynamicTypeFromTheSameStyle() throws {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        let accessibility = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)

        let body = try XCTUnwrap(Typeface.messageUIFont(.body, compatibleWith: large))
        XCTAssertEqual(body.pointSize, Typeface.messageBaseSize(.body), accuracy: 0.5)
        let larger = try XCTUnwrap(Typeface.messageUIFont(.body, compatibleWith: accessibility))
        XCTAssertGreaterThan(larger.pointSize, body.pointSize, "Message text must still grow with Dynamic Type")

        let regular = try XCTUnwrap(Typeface.messageUIFont(.body, .regular, compatibleWith: large))
        let semibold = try XCTUnwrap(Typeface.messageUIFont(.body, .semibold, compatibleWith: large))
        XCTAssertEqual(regular.pointSize, semibold.pointSize, accuracy: 0.01, "Weight must not change the size")

        let referenceLarge = try XCTUnwrap(Typeface.uiFont(.body, compatibleWith: large))
        let referenceAccessibility = try XCTUnwrap(Typeface.uiFont(.body, compatibleWith: accessibility))
        XCTAssertEqual(larger.pointSize / body.pointSize,
                       referenceAccessibility.pointSize / referenceLarge.pointSize,
                       accuracy: 0.02,
                       "Dynamic Type scaling uses the same text style as non-message text")
    }

    func testMonospacedMessageFontUsesThreeQuarterSizeAndMonospacedDesign() throws {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        let accessibility = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        for style in [Font.TextStyle.caption2, .caption, .footnote, .subheadline, .body] {
            let font = Typeface.messageMonospacedUIFont(style, compatibleWith: large)
            XCTAssertEqual(font.pointSize, Typeface.messageBaseSize(style), accuracy: 0.5, "\(style)")
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), "\(style)")
            let larger = Typeface.messageMonospacedUIFont(style, compatibleWith: accessibility)
            XCTAssertGreaterThan(larger.pointSize, font.pointSize, "\(style)")
        }
        XCTAssertEqual(Typeface.messageBaseSize(.footnote), 13 * 0.75, accuracy: 0.01)
    }
}