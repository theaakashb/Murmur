import XCTest

final class MurmurUITests: XCTestCase {
    private func launch(onboarded: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest"] + (onboarded ? ["-onboarded"] : [])
        continueAfterFailure = false
        app.launch()
        return app
    }
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func testOnboardingWalk() {
        let app = launch(onboarded: false)
        XCTAssertTrue(app.staticTexts["What would you rather say than type?"].waitForExistence(timeout: 10))
        app.buttons["Messages I answer all day"].tap()
        shot("1-uses")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Say it out loud."].waitForExistence(timeout: 20)); shot("2-say")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["What do you want to sound like?"].waitForExistence(timeout: 20)); shot("3-voice")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Now put it in Messages."].waitForExistence(timeout: 20)); shot("4-keyboard")
        app.buttons["next"].tap()
        XCTAssertTrue(app.staticTexts["Now say it in Messages."].waitForExistence(timeout: 20)); shot("5-say-in")
        app.buttons["next"].tap()
        XCTAssertTrue(app.buttons["done"].waitForExistence(timeout: 20)); shot("6-win")
        app.buttons["done"].tap()
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 20)); shot("7-home")
    }

    func testHomeAndSettings() {
        let app = launch(onboarded: true)
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 10)); shot("home")
        app.tabBars.buttons["History"].tap(); shot("history")
        app.tabBars.buttons["Dictionary"].tap(); shot("dictionary")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 20)); shot("settings")
        XCTAssertTrue(app.buttons["Diagnostics"].exists)
    }
}
