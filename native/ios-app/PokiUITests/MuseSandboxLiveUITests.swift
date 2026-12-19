import XCTest

/// UI-level coverage for the Muse sandbox status strip: both the status strip itself and its
/// terminal capsule must open the live Muse terminal, and the strip exists only in Muse mode.
final class MuseSandboxLiveUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launchChat(mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-pokiChat", "empty",
            "-pokimuse.mode.preference", mode,
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        return app
    }

    func testMuseStatusStripAndTerminalButtonOpenLiveTerminal() {
        let app = launchChat(mode: "muse")

        let status = app.buttons["muse.statusbar"]
        XCTAssertTrue(status.waitForExistence(timeout: 20), "Muse status strip should appear above the composer")
        let terminalButton = app.buttons["muse.statusbar.terminal"]
        XCTAssertTrue(terminalButton.waitForExistence(timeout: 5), "Terminal capsule should sit on the status strip")

        // Tapping the whole status strip opens the live terminal.
        status.tap()
        let screen = app.descendants(matching: .any)["modes.muse.screen"]
        XCTAssertTrue(screen.waitForExistence(timeout: 10), "Status strip tap should present MuseModeView")
        XCTAssertTrue(app.descendants(matching: .any)["modes.muse.linux"].waitForExistence(timeout: 10))

        // Return to chat and open the terminal from the dedicated terminal button.
        app.buttons["modes.muse.back"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 10), "Closing the terminal should return to chat with the strip")

        app.buttons["muse.statusbar.terminal"].tap()
        XCTAssertTrue(screen.waitForExistence(timeout: 10), "Terminal button should present MuseModeView")
        XCTAssertTrue(app.descendants(matching: .any)["modes.muse.linux"].waitForExistence(timeout: 10))
        app.buttons["modes.muse.back"].tap()
    }

    func testMuseStatusStripHiddenOutsideMuseMode() {
        let app = launchChat(mode: "poki")

        XCTAssertTrue(app.textViews["capsule.field"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["muse.statusbar"].exists, "Muse strip must stay hidden in Poki mode")
        XCTAssertFalse(app.buttons["muse.statusbar.terminal"].exists)
    }
}
