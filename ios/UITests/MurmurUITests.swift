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
        XCTAssertTrue(app.staticTexts["What will you dictate?"].waitForExistence(timeout: 10))
        app.buttons["Messages I answer all day"].tap()
        shot("1-uses")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Try a dictation."].waitForExistence(timeout: 20))
        // A sentence to read, what Tidy writes for it, and the model's progress while recording waits for it.
        XCTAssertTrue(app.otherElements["sampleSentence"].exists || app.staticTexts["Read this out loud"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["heard"].label.contains("Tidy"), "Tidy's sample output shows before any download")
        XCTAssertTrue(app.staticTexts["Downloading the speech model: 62% of 0.5 GB."].exists)
        XCTAssertTrue(app.buttons["continue"].exists, "Continue moves on without waiting for the download")
        XCTAssertFalse(app.buttons["dictate"].exists, "recording waits for the speech model")
        shot("2-say-downloading")
        app.buttons["continue"].tap()
        XCTAssertTrue(app.staticTexts["Pick a style."].waitForExistence(timeout: 20))
        // All four styles show their prewritten sample output immediately, with no cleanup model downloaded.
        for label in ["Tidy", "Natural", "Polish", "Professional"] { XCTAssertTrue(app.buttons["style-" + label].exists, "\(label) is offered without the cleanup model") }
        XCTAssertTrue(app.buttons["style-Natural"].label.contains("Hey Sam, so I’m running like fifteen minutes late"), "Natural shows the prewritten sample")
        XCTAssertTrue(app.buttons["style-Professional"].label.contains("Please start without me."), "Professional shows the prewritten sample")
        shot("3-voice")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Set up the Murmur keyboard."].waitForExistence(timeout: 20)); shot("4-keyboard")
        app.buttons["next"].tap()
        XCTAssertTrue(app.staticTexts["Send your first message."].waitForExistence(timeout: 20))
        for step in 1...5 { XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Step \(step). ")).firstMatch.exists, "walkthrough step \(step)") }
        shot("5-first-message")
        app.buttons["Show details"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'back control at the top left'")).firstMatch.exists)
        shot("5-first-message-details")
        app.buttons["Hide details"].tap()
        app.buttons["next"].tap()
        XCTAssertTrue(app.buttons["done"].waitForExistence(timeout: 20)); shot("6-win")
        app.buttons["Show details"].tap(); shot("6-win-details")
        app.buttons["done"].tap()
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 20)); shot("7-home")
    }

    /// Without the cleanup model downloaded, the style step shows all four styles from the prewritten samples.
    func testSampleSentenceShowsStylesWithoutTheCleanupModel() {
        let app = launch(onboarded: false)
        app.buttons["Messages I answer all day"].tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["continue"].waitForExistence(timeout: 20))
        app.buttons["continue"].tap()
        XCTAssertTrue(app.staticTexts["Pick a style."].waitForExistence(timeout: 20))
        for label in ["Tidy", "Natural", "Polish", "Professional"] { XCTAssertTrue(app.buttons["style-" + label].exists, "\(label) is offered without the cleanup model") }
        XCTAssertTrue(app.buttons["style-Natural"].label.contains("Hey Sam, so I’m running like fifteen minutes late"), "Natural shows the prewritten sample")
        XCTAssertTrue(app.buttons["style-Professional"].label.contains("Please start without me."), "Professional shows the prewritten sample")
        XCTAssertFalse(app.staticTexts["previewNotice"].exists, "no cleanup-model notice on a phone that can run it")
        XCTAssertFalse(app.buttons["Download the cleanup model"].exists)
        XCTAssertTrue(app.buttons["style-Tidy"].isSelected, "without a tap, Continue saves Tidy while the cleanup model is not ready")
        app.buttons["style-Natural"].tap()
        XCTAssertTrue(app.buttons["style-Natural"].isSelected)
        shot("3-voice-no-model")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Set up the Murmur keyboard."].waitForExistence(timeout: 20))
    }

    /// The first dictation shown in Tidy, then the sample sentence in all four styles; live output replaces the prewritten samples when the model is ready.
    func testFirstDictationInTidyThenPickAStyle() {
        let app = launch(onboarded: false, extra: ["-guideHeard", "-cleanupReady"])
        app.buttons["Messages I answer all day"].tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Murmur wrote, in Tidy"].waitForExistence(timeout: 20) || app.otherElements["heard"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["heard"].label.contains("Tidy"))
        shot("2-say-tidy-result")
        app.buttons["continue"].tap()
        XCTAssertTrue(app.staticTexts["Pick a style."].waitForExistence(timeout: 20))
        for label in ["Tidy", "Natural", "Polish", "Professional"] { XCTAssertTrue(app.buttons["style-" + label].exists, "\(label) is offered") }
        let live = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Live preview:'"), object: app.buttons["style-Professional"])
        XCTAssertEqual(XCTWaiter().wait(for: [live], timeout: 5), .completed, "live model output replaces the prewritten sample when the model is ready")
        app.buttons["style-Professional"].tap()
        XCTAssertTrue(app.buttons["style-Professional"].isSelected)
        shot("3-voice-four-styles")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Set up the Murmur keyboard."].waitForExistence(timeout: 20))
    }

    /// Every guide page at a large text size.
    func testOnboardingLargeText() {
        let app = launch(onboarded: false, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"])
        XCTAssertTrue(app.staticTexts["What will you dictate?"].waitForExistence(timeout: 10))
        app.buttons["Messages I answer all day"].tap(); shot("large-1-uses")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Try a dictation."].waitForExistence(timeout: 20)); shot("large-2-say")
        app.buttons["continue"].tap()
        XCTAssertTrue(app.staticTexts["Pick a style."].waitForExistence(timeout: 20)); shot("large-3-voice")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Set up the Murmur keyboard."].waitForExistence(timeout: 20)); shot("large-4-keyboard")
        app.buttons["next"].tap()
        XCTAssertTrue(app.staticTexts["Send your first message."].waitForExistence(timeout: 20)); shot("large-5-first-message")
        app.buttons["next"].tap()
        XCTAssertTrue(app.buttons["done"].waitForExistence(timeout: 20)); shot("large-6-win")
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
        XCTAssertTrue(guide.buttons["continue"].waitForExistence(timeout: 20))
        guide.buttons["continue"].tap()
        XCTAssertTrue(guide.staticTexts["Pick a style."].waitForExistence(timeout: 20))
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

    /// Every keyboard state and the buttons it keeps on screen.
    private static let keyboardStates: [(state: String, buttons: [String])] = [
        ("idle", ["Dictate"]),
        ("idle-off", ["Dictate"]),
        ("loading", ["Dictate"]),
        ("notready", ["Dictate"]),
        ("noaccess", ["Finish setup, turn on Full Access"]),
        ("talking", ["Cancel dictation", "Finish dictation"]),
        ("starting", ["Cancel dictation", "Finish dictation"]),
        ("processing", ["Stop waiting"]),
        ("status", ["Stay ready", "Stop"]),
        ("status-loading", ["Stay ready", "Stop"]),
        ("confirm", ["Discard", "Insert"]),
        ("off", ["Cancel"]),
        ("failed", ["OK"]),
        ("setup", ["Back"]),
    ]

    func testKeyboardStates() {
        for entry in Self.keyboardStates {
            let app = launch(onboarded: true, extra: ["-kbstate", entry.state, "-kbglobe"])
            XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
            for label in entry.buttons { XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 5), "\(label) in \(entry.state)") }
            XCTAssertTrue(app.buttons["Next keyboard"].exists, "globe key shown in \(entry.state)")
            shot("keyboard-" + entry.state)
            app.terminate()
        }
    }

    /// The keyboard's chip and status panel say "Ready" only when the app says the speech model is loaded; while
    /// it loads (or is not loaded) they say so instead, and the recording action stays available.
    func testKeyboardSaysGettingReadyUntilTheModelIsLoaded() {
        let loading = launch(onboarded: true, extra: ["-kbstate", "loading"])
        XCTAssertTrue(loading.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(loading.buttons["Getting ready"].waitForExistence(timeout: 5))
        XCTAssertFalse(loading.buttons["Ready in the background"].exists)
        XCTAssertTrue(loading.buttons["Dictate"].isHittable, "recording stays available while the model loads")
        shot("keyboard-loading")
        loading.terminate()

        let notReady = launch(onboarded: true, extra: ["-kbstate", "notready"])
        XCTAssertTrue(notReady.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(notReady.buttons["Not ready"].waitForExistence(timeout: 5))
        XCTAssertFalse(notReady.buttons["Ready in the background"].exists)
        shot("keyboard-notready")
        notReady.terminate()

        let status = launch(onboarded: true, extra: ["-kbstate", "status-loading"])
        XCTAssertTrue(status.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(status.staticTexts["Getting ready…"].waitForExistence(timeout: 5))
        XCTAssertFalse(status.staticTexts["Ready in the background"].exists)
        XCTAssertTrue(status.buttons["Stay ready"].exists && status.buttons["Stop"].exists)
        shot("keyboard-status-loading")
        status.terminate()

        let ready = launch(onboarded: true, extra: ["-kbstate", "status"])
        XCTAssertTrue(ready.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(ready.staticTexts["Ready in the background"].waitForExistence(timeout: 5))
        ready.terminate()
    }

    /// The keyboard has no typing keys, no style picker and no Undo: only the record action, plus the globe key when
    /// the host needs an input-mode switch.
    func testKeyboardHasOnlyTheRecordAction() {
        let app = launch(onboarded: true, extra: ["-kbstate", "idle"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Dictate"].exists)
        XCTAssertTrue(app.buttons["Ready in the background"].exists, "the Ready chip sits in the recording format")
        XCTAssertFalse(app.buttons["Next keyboard"].exists, "no globe key when the host does not need one")
        for key in ["1", "2", "0", ".", ",", "?", "!", "Delete", "Space", "return", "Switch keyboard", "#+=", "123", "Undo"] {
            XCTAssertFalse(app.buttons[key].exists, "\(key) is gone")
        }
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Style,'")).firstMatch.exists, "no style picker")
        shot("keyboard-idle-plain")
    }

    /// Every keyboard state keeps its buttons on screen and tappable at the largest accessibility text size.
    func testKeyboardStatesAtLargestText() {
        for entry in Self.keyboardStates {
            let app = launch(onboarded: true, extra: ["-kbstate", entry.state, "-kbglobe", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
            XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
            let panel = app.otherElements["keyboardPanel"]
            XCTAssertTrue(panel.waitForExistence(timeout: 5), "panel exists (\(entry.state))")
            shot("keyboard-a11y-" + entry.state)
            // The panel element spans from the top row (6 pt below the keyboard's top) to the globe key at its bottom.
            let frame = panel.frame
            XCTAssertEqual(frame.height, 246, accuracy: 1, "panel keeps the 252 pt keyboard height (\(entry.state))")
            let keyboardTop = frame.minY - 6, keyboardBottom = frame.maxY
            for label in entry.buttons {
                let b = app.buttons[label]
                XCTAssertTrue(b.waitForExistence(timeout: 5), "\(label) shown (\(entry.state))")
                XCTAssertTrue(b.isHittable, "\(label) tappable (\(entry.state))")
                XCTAssertGreaterThanOrEqual(b.frame.height, 44, "\(label) keeps its tap target (\(entry.state))")
                XCTAssertGreaterThanOrEqual(b.frame.minY, keyboardTop - 1, "\(label) inside the keyboard top (\(entry.state))")
                XCTAssertLessThanOrEqual(b.frame.maxY, keyboardBottom + 1, "\(label) inside the keyboard bottom (\(entry.state))")
            }
            let globe = app.buttons["Next keyboard"]
            XCTAssertTrue(globe.exists && globe.isHittable, "globe stays tappable (\(entry.state))")
            XCTAssertLessThanOrEqual(globe.frame.maxY, keyboardBottom + 1, "globe inside the keyboard (\(entry.state))")
            app.terminate()
        }
    }

    /// The setup, off and failure messages scroll at the largest accessibility size while their button stays pinned.
    func testKeyboardMessagesScrollAtLargestText() {
        let cases = [("setup", "Back", "Allow Full Access in Settings › Keyboards › Murmur."),
                     ("off", "Cancel", "Murmur isn't ready in the background. Open Murmur to start."),
                     ("failed", "OK", "Murmur stopped before answering. Check History.")]
        for (state, button, text) in cases {
            let app = launch(onboarded: true, extra: ["-kbstate", state, "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
            XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
            let message = app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
            XCTAssertTrue(message.waitForExistence(timeout: 5), "message shown (\(state))")
            let control = app.buttons[button]
            XCTAssertTrue(control.isHittable, "\(button) stays tappable (\(state))")
            let top = message.frame.minY
            message.swipeUp()
            XCTAssertLessThan(message.frame.minY, top, "the message scrolls (\(state))")
            XCTAssertTrue(control.isHittable, "\(button) stays tappable after scrolling (\(state))")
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

    /// On a phone that cannot run the cleanup model the keyboard still shows only the record action, with no style picker.
    func testKeyboardTidyOnlyOnUnsupportedPhone() {
        let app = launch(onboarded: true, extra: ["-kbstate", "idle", "-tidyOnlyDevice", "-kbglobe"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Dictate"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Style,'")).firstMatch.exists)
        shot("keyboard-tidy-only-device")
    }
}
