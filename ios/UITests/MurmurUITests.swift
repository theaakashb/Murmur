import XCTest

final class MurmurUITests: XCTestCase {
    private func launch(onboarded: Bool, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest"] + (onboarded ? ["-onboarded"] : []) + extra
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
        app.buttons["Show details"].tap(); shot("6-win-details")
        app.buttons["done"].tap()
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 20)); shot("7-home")
    }

    func testSampleSentencePath() {
        let app = launch(onboarded: false)
        app.buttons["Messages I answer all day"].tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["Use a Sample Sentence"].waitForExistence(timeout: 20)); shot("2-say-sample")
        app.buttons["Use a Sample Sentence"].tap()
        XCTAssertTrue(app.staticTexts["What do you want to sound like?"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Here’s a sample sentence three ways."].exists)
        for label in ["Natural", "Polish", "Professional"] {
            XCTAssertTrue(app.buttons[label].exists || app.staticTexts[label].exists, "\(label) style is offered")
        }
        shot("3-voice-sample")
    }

    func testHomeAndSettings() {
        let app = launch(onboarded: true)
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 10)); shot("home")
        app.tabBars.buttons["History"].tap(); shot("history")
        app.tabBars.buttons["Dictionary"].tap(); shot("dictionary-empty")
        let field = app.textFields["Preferred spelling"]
        field.tap(); field.typeText("Murmur")
        app.textFields.element(boundBy: 1).tap(); app.textFields.element(boundBy: 1).typeText("mermer, mur mur")
        shot("dictionary-filled")
        app.buttons["addEntry"].tap()
        app.staticTexts["Names and terms Murmur should spell correctly."].tap()
        XCTAssertTrue(app.buttons["Edit Murmur"].waitForExistence(timeout: 5)); shot("dictionary")
        app.buttons["Delete Murmur"].tap()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Diagnostics"].waitForExistence(timeout: 20)); shot("settings")
        XCTAssertTrue(app.switches["Remove filler words"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Fix punctuation and capitalization"].exists)
    }

    func testLargerText() {
        let app = launch(onboarded: true, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"])
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 10)); shot("home-large")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Diagnostics"].waitForExistence(timeout: 20)); shot("settings-large")
    }

    private func styleRow(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cleanup style'")).firstMatch
    }
    private func expectStyle(_ app: XCUIApplication, _ style: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = styleRow(app)
        let exp = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", style), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: 5), .completed, "style row reads \(row.label)", file: file, line: line)
    }
    private func setSwitch(_ app: XCUIApplication, _ title: String, on: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let sw = app.switches[title]
        XCTAssertTrue(sw.waitForExistence(timeout: 5), "\(title) exists", file: file, line: line)
        let target = on ? "1" : "0"
        if (sw.value as? String) != target { sw.tap() }
    }

    /// Through the real Settings screen: the switches going all off and one back on return the style the user picked,
    /// while an explicit Natural stays Natural.
    func testStyleSurvivesSwitchesOffAndOn() {
        let app = launch(onboarded: true)
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(styleRow(app).waitForExistence(timeout: 20))
        let switches = ["Remove filler words", "Apply spoken corrections", "Format spoken lists", "Fix punctuation and capitalization", "Spoken commands and numbers"]
        // Start with every switch off so picking Professional restores the standard edits.
        for s in switches { setSwitch(app, s, on: false) }
        expectStyle(app, "Natural")
        styleRow(app).tap()
        XCTAssertTrue(app.buttons["Professional"].waitForExistence(timeout: 5))
        app.buttons["Professional"].tap()
        expectStyle(app, "Professional")
        for s in switches { setSwitch(app, s, on: false) }
        expectStyle(app, "Natural")
        setSwitch(app, "Remove filler words", on: true)
        expectStyle(app, "Professional")
        // An explicit Natural pick stays Natural across a switch change.
        styleRow(app).tap()
        XCTAssertTrue(app.buttons["Natural"].waitForExistence(timeout: 5))
        app.buttons["Natural"].tap()
        expectStyle(app, "Natural")
        setSwitch(app, "Fix punctuation and capitalization", on: true)
        expectStyle(app, "Natural")
    }

    func testKeyboardStates() {
        for state in ["idle", "listening", "typed", "setup"] {
            let app = launch(onboarded: true, extra: ["-kbstate", state])
            XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
            shot("keyboard-" + state)
            app.terminate()
        }
    }
}
