import XCTest

/// UI coverage for the context-usage entry moved out of the pinned bottom card and into the
/// Quick Actions menu. Not run yet: this machine has no iOS Simulator or device.
final class ChatContextUsageUITests: XCTestCase {
    func testContextUsageSheetOpensFromQuickActionsMenu() {
        let app = XCUIApplication()
        app.launchArguments = ["-pokiScreen", "chat", "-pokiChat", "working",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // Secondary actions live under a long press on the settings gear in the approved top bar.
        let actions = app.buttons["home.settings"]
        XCTAssertTrue(actions.waitForExistence(timeout: 20))
        actions.press(forDuration: 1.2)

        let usage = app.buttons["home.contextUsage"]
        XCTAssertTrue(usage.waitForExistence(timeout: 5),
                      "The Quick Actions menu must carry the context usage entry")
        XCTAssertFalse(app.descendants(matching: .any)["context.usageStrip"].exists,
                       "The usage card must stay out of the conversation's pinned bottom area")
        usage.tap()

        XCTAssertTrue(app.navigationBars["Context · 上下文"].waitForExistence(timeout: 10),
                      "The menu entry opens the context details sheet")
        XCTAssertTrue(app.descendants(matching: .any)["context.usageStrip"].waitForExistence(timeout: 5),
                      "The sheet shows the usage card at its top")
    }
}
