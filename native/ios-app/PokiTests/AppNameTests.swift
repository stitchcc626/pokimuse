import Foundation
import XCTest

/// The app's name is PokiMuse everywhere it is shown as the app: the home screen name comes from
/// Info.plist's CFBundleDisplayName (POKI_DISPLAY_NAME in project-base.yml), localized by
/// InfoPlist.xcstrings. The catalog must not keep the upstream "Poki" value, which overrides the
/// Info.plist template and puts "Poki" under the icon.
final class AppNameTests: XCTestCase {
    private var iosAppDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func catalogValue(_ language: String) throws -> String? {
        let url = iosAppDirectory.appendingPathComponent("Poki/InfoPlist.xcstrings")
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: Any])
        let entry = try XCTUnwrap(strings["CFBundleDisplayName"] as? [String: Any])
        let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
        let localization = try XCTUnwrap(localizations[language] as? [String: Any])
        let unit = try XCTUnwrap(localization["stringUnit"] as? [String: Any])
        return unit["value"] as? String
    }

    func testDisplayNameCatalogTranslatesToPokiMuseInEveryLanguage() throws {
        for language in ["en", "zh-Hans", "zh-Hant"] {
            XCTAssertEqual(try catalogValue(language), "PokiMuse", "CFBundleDisplayName in \(language)")
        }
    }

    func testInfoPlistDisplayNameTemplateIsPokiMuse() throws {
        let url = iosAppDirectory.appendingPathComponent("project-base.yml")
        let text = try String(contentsOf: url, encoding: .utf8)
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(lines.contains("POKI_DISPLAY_NAME: PokiMuse"), "POKI_DISPLAY_NAME must be PokiMuse")
        XCTAssertTrue(lines.contains("CFBundleDisplayName: $(POKI_DISPLAY_NAME)"),
                      "CFBundleDisplayName must take POKI_DISPLAY_NAME")
    }
}
