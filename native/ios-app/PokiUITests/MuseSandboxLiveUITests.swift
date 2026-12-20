import XCTest

/// UI-level coverage for the Muse sandbox status strip: the idle strip starts as one thin line;
/// tapping it expands the full card, and then the status strip or the terminal capsule opens the
/// live Muse terminal. The strip exists only in Muse mode.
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
        // Idle: the strip starts as one thin line and the terminal capsule is not shown yet.
        XCTAssertFalse(app.buttons["muse.statusbar.terminal"].exists,
                       "The idle strip starts collapsed; the terminal capsule appears after expanding")
        status.tap()
        let terminalButton = app.buttons["muse.statusbar.terminal"]
        XCTAssertTrue(terminalButton.waitForExistence(timeout: 5), "Expanding the idle strip should reveal the terminal capsule")

        // Tapping the expanded status strip opens the live terminal.
        status.tap()
        let screen = app.descendants(matching: .any)["modes.muse.screen"]
        XCTAssertTrue(screen.waitForExistence(timeout: 10), "Expanded status strip tap should present MuseModeView")
        XCTAssertTrue(app.descendants(matching: .any)["modes.muse.linux"].waitForExistence(timeout: 10))

        // Return to chat and open the terminal from the dedicated terminal button.
        app.buttons["modes.muse.back"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 10), "Closing the terminal should return to chat with the strip")
        if !app.buttons["muse.statusbar.terminal"].waitForExistence(timeout: 2) {
            status.tap()
        }
        let terminalAfterBack = app.buttons["muse.statusbar.terminal"]
        XCTAssertTrue(terminalAfterBack.waitForExistence(timeout: 5), "Expanded strip should show the terminal capsule")
        terminalAfterBack.tap()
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
