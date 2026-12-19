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
        XCTAssertTrue(app.staticTexts["Say it out loud."].waitForExistence(timeout: 20))
        // A sentence to read, and the model's progress while Start waits for it.
        XCTAssertTrue(app.otherElements["sampleSentence"].exists || app.staticTexts["Read this out loud"].exists)
        XCTAssertTrue(app.staticTexts["Downloading the speech model: 62% of 0.5 GB. It downloads once."].exists)
        XCTAssertFalse(app.buttons["dictate"].isEnabled, "Start waits for the speech model")
        XCTAssertTrue(app.buttons["Skip. Use the sample sentence."].exists, "a way on while the model downloads")
        shot("2-say-downloading")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["What do you want to sound like?"].waitForExistence(timeout: 20)); shot("3-voice")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Now put it in Messages."].waitForExistence(timeout: 20)); shot("4-keyboard")
        app.buttons["next"].tap()
        XCTAssertTrue(app.staticTexts["Send your first message."].waitForExistence(timeout: 20))
        for step in 1...6 { XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Step \(step). ")).firstMatch.exists, "walkthrough step \(step)") }
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'back control at the top left'")).firstMatch.exists)
        shot("5-first-message")
        app.buttons["next"].tap()
        XCTAssertTrue(app.buttons["done"].waitForExistence(timeout: 20)); shot("6-win")
        app.buttons["Show details"].tap(); shot("6-win-details")
        app.buttons["done"].tap()
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 20)); shot("7-home")
    }

    /// Without the cleanup model the sample is offered in Tidy alone, and the page says why.
    func testSampleSentencePathTidyOnly() {
        let app = launch(onboarded: false)
        app.buttons["Messages I answer all day"].tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["Skip. Use the sample sentence."].waitForExistence(timeout: 20))
        app.buttons["Skip. Use the sample sentence."].tap()
        XCTAssertTrue(app.staticTexts["What do you want to sound like?"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Here’s a sample sentence one way."].exists)
        XCTAssertTrue(app.buttons["style-Tidy"].isSelected, "the only offered style shows as the one Continue saves")
        for label in ["Natural", "Polish", "Professional"] { XCTAssertFalse(app.buttons["style-" + label].exists, "\(label) needs the cleanup model") }
        XCTAssertTrue(app.staticTexts["previewNotice"].exists)
        XCTAssertFalse(app.staticTexts["Word for word"].exists, "the separate Word for word offer is gone; its all-off state is now Tidy")
        shot("3-voice-tidy-only")
    }

    /// The first dictation shown in Tidy, then the same sentence in all four styles with the cleanup model; the pick is saved.
    func testFirstDictationInTidyThenPickAStyle() {
        let app = launch(onboarded: false, extra: ["-guideHeard", "-cleanupReady"])
        app.buttons["Messages I answer all day"].tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Murmur wrote, in Tidy"].waitForExistence(timeout: 20) || app.otherElements["heard"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["heard"].label.contains("Tidy"))
        XCTAssertFalse(app.buttons["Skip. Use the sample sentence."].exists)
        shot("2-say-tidy-result")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["What do you want to sound like?"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Here’s your sentence four ways."].waitForExistence(timeout: 10))
        for label in ["Tidy", "Natural", "Polish", "Professional"] { XCTAssertTrue(app.buttons["style-" + label].exists, "\(label) is offered") }
        app.buttons["style-Professional"].tap()
        XCTAssertTrue(app.buttons["style-Professional"].isSelected)
        shot("3-voice-four-styles")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Now put it in Messages."].waitForExistence(timeout: 20))
    }

    /// A phone that cannot run the cleanup model: Settings and the guide offer Tidy alone and say why, with no download.
    func testUnsupportedPhoneOffersTidyOnly() {
        let app = launch(onboarded: true, extra: ["-tidyOnlyDevice"])
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Diagnostics"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Cleanup style"].exists)
        XCTAssertTrue(app.staticTexts["Tidy"].exists)
        XCTAssertTrue(app.staticTexts["cleanupStyleNote"].exists)
        XCTAssertTrue(app.staticTexts["Not available on this iPhone"].exists)
        XCTAssertFalse(app.staticTexts["Not downloaded"].exists)
        shot("settings-tidy-only-device")
        app.terminate()

        let guide = launch(onboarded: false, extra: ["-tidyOnlyDevice"])
        guide.buttons["Messages I answer all day"].tap()
        guide.buttons["Continue"].tap()
        XCTAssertTrue(guide.buttons["Skip. Use the sample sentence."].waitForExistence(timeout: 20))
        guide.buttons["Skip. Use the sample sentence."].tap()
        XCTAssertTrue(guide.staticTexts["What do you want to sound like?"].waitForExistence(timeout: 20))
        XCTAssertTrue(guide.buttons["style-Tidy"].isSelected)
        for label in ["Natural", "Polish", "Professional"] { XCTAssertFalse(guide.buttons["style-" + label].exists, "\(label) needs the cleanup model") }
        XCTAssertTrue(guide.staticTexts["previewNotice"].waitForExistence(timeout: 5))
        XCTAssertTrue(guide.staticTexts["previewNotice"].label.contains("enough memory"))
        XCTAssertFalse(guide.buttons["Download the cleanup model"].exists)
        shot("3-voice-tidy-only-device")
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
        // The cleanup switches are gone: the style menu carries the four styles instead.
        XCTAssertTrue(styleRow(app).waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["Remove filler words"].exists)
        XCTAssertFalse(app.switches["Fix punctuation and capitalization"].exists)
        styleRow(app).tap()
        for label in ["Tidy", "Natural", "Polish", "Professional"] {
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 5), "\(label) is offered in the style menu")
        }
        XCTAssertFalse(app.buttons["Word for word"].exists, "the Word for word menu entry is gone")
        app.buttons["Tidy"].tap()
        expectStyle(app, "Tidy")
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
    /// Through the real Settings screen: the style picked in the menu is the one shown, and it survives leaving
    /// Settings and coming back (the screen re-reads the shared session the keyboard also writes), for every style.
    func testStylePickSurvivesLeavingSettings() {
        let app = launch(onboarded: true)
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(styleRow(app).waitForExistence(timeout: 20))
        for style in ["Professional", "Tidy", "Natural", "Polish"] {
            styleRow(app).tap()
            XCTAssertTrue(app.buttons[style].waitForExistence(timeout: 5), "\(style) is offered")
            app.buttons[style].tap()
            expectStyle(app, style)
            app.tabBars.buttons["Home"].tap()
            XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 10))
            app.tabBars.buttons["Settings"].tap()
            expectStyle(app, style)
        }
    }

    func testKeyboardStates() {
        for state in ["idle", "listening", "typed", "setup"] {
            let app = launch(onboarded: true, extra: ["-kbstate", state])
            XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
            shot("keyboard-" + state)
            app.terminate()
        }
    }

    /// The insert offer shows the whole dictation and scrolls when it is long; Insert and Discard stay on screen
    /// at the default and at larger text sizes, up to the largest accessibility size.
    func testKeyboardConfirmLongDictation() {
        let sizes = [("default", [] as [String]), ("large", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"]),
                     ("accessibility-xxxl", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])]
        for (label, extra) in sizes {
            let app = launch(onboarded: true, extra: ["-kbstate", "confirm"] + extra)
            XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
            let insert = app.buttons["Insert"], discard = app.buttons["Discard"]
            XCTAssertTrue(insert.waitForExistence(timeout: 5), "Insert is shown (\(label))")
            XCTAssertTrue(discard.exists, "Discard is shown (\(label))")
            XCTAssertTrue(insert.isHittable && discard.isHittable, "Insert and Discard stay tappable (\(label))")
            // The extension pins the keyboard to 252 pt and clips what overflows; it starts 6 pt above the panel title.
            let keyboardBottom = app.staticTexts["Insert this dictation?"].frame.minY - 6 + 252
            XCTAssertLessThanOrEqual(insert.frame.maxY, keyboardBottom + 1, "Insert stays inside the keyboard (\(label))")
            XCTAssertLessThanOrEqual(discard.frame.maxY, keyboardBottom + 1, "Discard stays inside the keyboard (\(label))")
            XCTAssertGreaterThanOrEqual(insert.frame.height, 44, "Insert keeps its tap target (\(label))")
            shot("keyboard-confirm-long-" + label)
            let text = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Hey Sam'")).firstMatch
            XCTAssertTrue(text.exists, "the dictation text is shown (\(label))")
            XCTAssertGreaterThan(text.frame.height, 2 * insert.frame.height, "the dictation is not cut to two lines (\(label))")
            let top = text.frame.minY
            text.swipeUp()
            XCTAssertLessThan(text.frame.minY, top, "the long dictation scrolls (\(label))")
            XCTAssertTrue(insert.isHittable && discard.isHittable, "buttons stay tappable after scrolling (\(label))")
            shot("keyboard-confirm-long-scrolled-" + label)
            app.terminate()
        }
    }

    /// On a phone that cannot run the cleanup model the keyboard shows Tidy with no style menu.
    func testKeyboardTidyOnlyOnUnsupportedPhone() {
        let app = launch(onboarded: true, extra: ["-kbstate", "idle", "-tidyOnlyDevice"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["Style, Tidy"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Polish"].exists)
        shot("keyboard-tidy-only-device")
    }
}
