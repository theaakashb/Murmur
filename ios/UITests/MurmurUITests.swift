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

    /// Home shows a recording with Finish and Cancel whoever started it, and keeps showing it across a trip to the
    /// background and back. Cancel returns to ready; Finish settles back to ready with the result.
    func testHomeShowsARecordingWithFinishAndCancel() {
        let app = launch(onboarded: true, extra: ["-homestate", "recording"])
        let state = app.descendants(matching: .any)["listeningState"]
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        XCTAssertTrue(state.label.hasPrefix("Recording"), "Home says Recording: \(state.label)")
        XCTAssertTrue(app.buttons["finishRecording"].exists, "Finish is offered on Home while recording")
        XCTAssertTrue(app.buttons["cancelRecording"].exists, "Cancel is offered on Home while recording")
        XCTAssertFalse(app.buttons["talk"].exists, "no second way to start while recording")
        shot("home-recording")
        // Background and back: the recording is still shown, with its controls.
        // Activating before iOS has moved the app out leaves it suspended behind the Home Screen, so wait for that first.
        XCUIDevice.shared.press(.home)
        let left = expectation(for: NSPredicate { _, _ in [.runningBackground, .runningBackgroundSuspended].contains(app.state) }, evaluatedWith: nil)
        wait(for: [left], timeout: 10)
        app.activate()
        XCTAssertTrue(state.waitForExistence(timeout: 10), "a foreground return still shows the recording")
        XCTAssertTrue(state.label.hasPrefix("Recording"), "after a foreground return: \(state.label)")
        XCTAssertTrue(app.buttons["finishRecording"].exists)
        XCTAssertFalse(app.buttons["talk"].exists, "still none after a foreground return")
        app.buttons["cancelRecording"].tap()
        XCTAssertTrue(app.buttons["stopListening"].waitForExistence(timeout: 5), "Cancel returns to the ready state")
        XCTAssertFalse(state.label.hasPrefix("Recording"))
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 5), "Tap to talk is back after Cancel")
        shot("home-after-cancel")

        // Finish: with no audio captured in this harness the dictation fails cleanly and the session returns to ready.
        let second = launch(onboarded: true, extra: ["-homestate", "recording"])
        XCTAssertTrue(second.buttons["finishRecording"].waitForExistence(timeout: 10))
        second.buttons["finishRecording"].tap()
        XCTAssertTrue(second.buttons["stopListening"].waitForExistence(timeout: 10), "Finish settles back to ready")
        XCTAssertTrue(second.staticTexts["Nothing heard. Try again."].waitForExistence(timeout: 5))
        XCTAssertTrue(second.buttons["talk"].waitForExistence(timeout: 5), "Tap to talk is back after Finish")
        shot("home-after-finish")
    }

    /// While the text is being written Home only says so: nothing to start, finish or cancel.
    func testHomeOffersNothingToTapWhileProcessing() {
        let app = launch(onboarded: true, extra: ["-homestate", "processing"])
        let state = app.descendants(matching: .any)["listeningState"]
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        XCTAssertTrue(state.label.hasPrefix("Writing it down"), state.label)
        for id in ["talk", "finishRecording", "cancelRecording"] { XCTAssertFalse(app.buttons[id].exists, id) }
        shot("home-processing")
    }

    /// Recordings without text are one line below "Tap to talk", however many there are. The list behind it recovers
    /// and discards, and the line goes with the last one. Also at the largest text size.
    func testHomeShowsOneLineForRecordingsWithoutText() {
        for size in ["L", "AccessibilityXXXL"] {
            let text = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + size]
            let app = launch(onboarded: true, extra: ["-recordings", "3"] + text)
            let lines = app.buttons.matching(identifier: "recordingsWithoutText"), line = lines.firstMatch, talk = app.buttons["talk"]
            let recover = app.buttons.matching(identifier: "recover"), discard = app.buttons.matching(identifier: "discard")
            func expectLine(_ label: String) {
                let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: line)
                XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed, "\(size): \(label)")
            }
            func tapScrolling(_ element: XCUIElement) {
                for _ in 0..<4 where !element.isHittable || element.frame.maxY > app.tabBars.firstMatch.frame.minY { app.swipeUp() }
                XCTAssertTrue(element.isHittable, "\(size): \(element)")
                element.tap()
            }
            expectLine("3 recordings without text")
            XCTAssertEqual(lines.count, 1)
            XCTAssertGreaterThanOrEqual(line.frame.minY, talk.frame.maxY, "\(size): the line sits below Tap to talk")
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Recover' OR label BEGINSWITH 'Discard'")).count, 0, "nothing to recover or discard on Home itself")
            shot("home-recordings-" + size)
            tapScrolling(line)
            XCTAssertTrue(recover.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(recover.count, 3); XCTAssertEqual(discard.count, 3)
            let first = app.descendants(matching: .any).matching(identifier: "recording").firstMatch
            XCTAssertTrue(first.label.contains("4 seconds"), "newest first, with its length: \(first.label)")
            XCTAssertFalse(recover.firstMatch.frame.intersects(discard.firstMatch.frame), size)
            XCTAssertTrue(app.frame.contains(recover.firstMatch.frame) && app.frame.contains(discard.firstMatch.frame), size)
            shot("recordings-" + size)
            tapScrolling(recover.firstMatch)   // back on Home with the text; the recording is gone from the list
            expectLine("2 recordings without text")
            tapScrolling(line)
            XCTAssertTrue(discard.firstMatch.waitForExistence(timeout: 5))
            tapScrolling(discard.firstMatch)
            let one = expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: discard)
            wait(for: [one], timeout: 5)
            tapScrolling(discard.firstMatch)   // the last one: the list closes by itself
            XCTAssertTrue(talk.waitForExistence(timeout: 5))
            XCTAssertFalse(line.exists, "\(size): no line when there is none")
            shot("home-no-recordings-" + size)
            app.terminate()
        }
    }

    /// A dictation that gave its text but is missing from History is not called a recording without text, on Home or in the list.
    func testHomeTellsDictationsMissingFromHistoryApart() {
        for size in ["L", "AccessibilityXXXL"] {
            for (missing, label) in [("1", "1 recording without text, 1 not in History"), ("2", "2 dictations not in History")] {
                let app = launch(onboarded: true, extra: ["-recordings", "2", "-notinhistory", missing, "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + size])
                let line = app.buttons["recordingsWithoutText"]
                let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: line)
                XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed, "\(size): \(label)")
                shot("home-not-in-history-\(missing)-\(size)")
                for _ in 0..<4 where !line.isHittable || line.frame.maxY > app.tabBars.firstMatch.frame.minY { app.swipeUp() }
                line.tap()
                let first = app.descendants(matching: .any).matching(identifier: "recording").firstMatch
                XCTAssertTrue(first.waitForExistence(timeout: 5))
                XCTAssertTrue(first.label.contains("4 seconds, not in History"), first.label)
                XCTAssertFalse(app.staticTexts["Recordings without text"].exists)
                shot("recordings-not-in-history-\(missing)-\(size)")
                app.terminate()
            }
        }
    }

    /// The line is gone while a dictation is recorded or written down, and never shown with nothing to recover.
    func testHomeHidesTheRecordingsLineWhileBusy() {
        for state in ["recording", "processing"] {
            let app = launch(onboarded: true, extra: ["-recordings", "3", "-homestate", state])
            XCTAssertTrue(app.descendants(matching: .any)["listeningState"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["recordingsWithoutText"].waitForExistence(timeout: 2), state)
            if state == "recording" {
                app.buttons["cancelRecording"].tap()
                XCTAssertTrue(app.buttons["recordingsWithoutText"].waitForExistence(timeout: 5), "back when it is over")
            }
            app.terminate()
        }
        let app = launch(onboarded: true)
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["recordingsWithoutText"].waitForExistence(timeout: 2))
    }

    /// At the largest text sizes Finish and Cancel stay on screen, tappable and apart.
    func testHomeRecordingControlsAtLargeText() {
        for size in ["XXXL", "AccessibilityXXXL"] {
            let app = launch(onboarded: true, extra: ["-homestate", "recording", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + size])
            let finish = app.buttons["finishRecording"], cancel = app.buttons["cancelRecording"]
            XCTAssertTrue(finish.waitForExistence(timeout: 10))
            shot("home-recording-" + size)
            XCTAssertTrue(finish.isHittable && cancel.isHittable, size)
            XCTAssertLessThan(finish.frame.height, 80, "Finish stays on one line at \(size)")
            XCTAssertTrue(app.frame.contains(finish.frame) && app.frame.contains(cancel.frame), size)
            XCTAssertFalse(finish.frame.insetBy(dx: -8, dy: 0).intersects(cancel.frame), "a tap on one can land on the other at \(size)")
            app.terminate()
        }
    }

    /// The Live Activity's content in each state: Finish while recording, nothing while processing (so a second tap
    /// can never reach Stop), Stop for "Stop staying ready", and none on a failure notice.
    func testLiveActivityStates() {
        let expected: [(state: String, title: String, action: String?)] = [
            ("recording", "Murmur is recording", "Finish recording"),
            ("loading", "Murmur is recording", "Finish recording"),
            ("processing", "Murmur is writing it down", nil),
            ("ready", "Murmur is ready", "Stop staying ready"),
            ("paused", "Murmur is paused", "Stop staying ready"),
            ("failure", "Murmur couldn't record", nil),
        ]
        for entry in expected {
            let app = launch(onboarded: true, extra: ["-activitystate", entry.state])
            XCTAssertTrue(app.staticTexts[entry.title].waitForExistence(timeout: 10), "\(entry.state) title")
            XCTAssertEqual(app.buttons["Finish recording"].exists, entry.action == "Finish recording", "\(entry.state) Finish")
            XCTAssertEqual(app.buttons["Stop staying ready"].exists, entry.action == "Stop staying ready", "\(entry.state) Stop")
            shot("live-activity-" + entry.state)
            app.terminate()
        }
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
        ("idle", ["Dictate", "Style, Polish", "Space", "Delete", "Return"]),
        ("idle-off", ["Dictate", "Space", "Delete", "Return"]),
        ("loading", ["Dictate", "Getting ready", "Style, Polish", "Space", "Delete", "Return"]),
        ("notready", ["Dictate", "Not ready", "Style, Polish", "Space", "Delete", "Return"]),
        ("noaccess", ["Finish setup, turn on Full Access"]),
        ("talking", ["Cancel dictation", "Finish dictation"]),
        ("starting", ["Cancel dictation", "Finish dictation"]),
        ("processing", ["Stop waiting"]),
        ("status", ["Stay ready", "Stop"]),
        ("status-loading", ["Stay ready", "Stop"]),
        ("confirm", ["Discard", "Insert"]),
        ("confirm-short", ["Discard", "Insert"]),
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

    /// Idle, the keyboard has the record action, the style picker and one row of space, delete and return: no number
    /// or punctuation keys and no Undo. The globe key shows only when the host needs an input-mode switch.
    func testKeyboardIdleHasStylePickerAndKeyRow() {
        let app = launch(onboarded: true, extra: ["-kbstate", "idle"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Dictate"].exists)
        XCTAssertTrue(app.buttons["Ready in the background"].exists, "the Ready chip sits in the recording format")
        XCTAssertGreaterThanOrEqual(app.buttons["Ready in the background"].frame.height, 44, "the Ready chip keeps its tap target")
        XCTAssertTrue(app.buttons["Style, Polish"].exists, "the style picker is back")
        for key in ["Space", "Delete", "Return"] { XCTAssertTrue(app.buttons[key].isHittable, "\(key) key") }
        XCTAssertFalse(app.buttons["Next keyboard"].exists, "no globe key when the host does not need one")
        for key in ["1", "2", "0", ".", ",", "?", "!", "Switch keyboard", "#+=", "123", "Undo"] {
            XCTAssertFalse(app.buttons[key].exists, "\(key) stays out")
        }
        // The key row sits below the record button, inside the keyboard.
        XCTAssertGreaterThan(app.buttons["Space"].frame.minY, app.buttons["Dictate"].frame.maxY)
        shot("keyboard-idle-keys")
    }

    /// While recording, the key row is off but the globe key still switches keyboards.
    func testKeyboardGlobeStaysOnWhileRecording() {
        let app = launch(onboarded: true, extra: ["-kbstate", "talking", "-kbglobe"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        let globe = app.buttons["Next keyboard"]
        XCTAssertTrue(globe.isEnabled && globe.isHittable, "the globe key works while recording")
        for key in ["Space", "Return"] { XCTAssertFalse(app.buttons[key].isEnabled, "\(key) is off while recording") }
        shot("keyboard-talking-globe")
    }

    /// The style menu lists the four styles and the chip follows the pick.
    func testKeyboardStyleMenu() {
        let app = launch(onboarded: true, extra: ["-kbstate", "idle"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        app.buttons["Style, Polish"].tap()
        for style in ["Tidy", "Natural", "Polish", "Professional"] {
            XCTAssertTrue(app.buttons[style].waitForExistence(timeout: 5), "\(style) in the menu")
        }
        shot("keyboard-style-menu")
        app.buttons["Professional"].tap()
        XCTAssertTrue(app.buttons["Style, Professional"].waitForExistence(timeout: 5), "the chip shows the pick")
    }

    /// The longest style name beside the longest readiness chip at the largest text size: one row, nothing overlapping.
    func testKeyboardTopRowFitsItsLongestChips() {
        let app = launch(onboarded: true, extra: ["-kbstate", "loading", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        app.buttons["Style, Polish"].tap()
        let professional = app.buttons["Professional"]
        XCTAssertTrue(professional.waitForExistence(timeout: 5))
        professional.tap()
        let style = app.buttons["Style, Professional"], ready = app.buttons["Getting ready"]
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        sleep(1)
        shot("keyboard-longest-chips")
        let cancel = app.buttons["Cancel dictation"].frame, finish = app.buttons["Finish dictation"].frame
        XCTAssertLessThanOrEqual(cancel.maxX, style.frame.minX + 1)
        XCTAssertLessThanOrEqual(style.frame.maxX, ready.frame.minX + 1)
        XCTAssertLessThanOrEqual(ready.frame.maxX, finish.minX + 1)
        XCTAssertEqual(style.frame.midY, ready.frame.midY, accuracy: 2)
        XCTAssertTrue(style.isHittable && ready.isHittable)
    }

    /// A one-line dictation sits centred between the offer's title and its buttons, not at the top of the scroll area.
    func testKeyboardConfirmShortDictationIsCentred() {
        let app = launch(onboarded: true, extra: ["-kbstate", "confirm-short"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        let text = app.staticTexts["See you at noon."]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        let title = app.staticTexts["Insert this dictation?"].frame, insert = app.buttons["Insert"].frame
        let above = text.frame.minY - title.maxY, below = insert.minY - text.frame.maxY
        XCTAssertEqual(above, below, accuracy: 8, "centred: \(above) pt above, \(below) pt below")
        shot("keyboard-confirm-short")
    }

    /// Every keyboard state keeps its buttons on screen and tappable at the largest accessibility text size.
    func testKeyboardStatesAtLargestText() {
        for entry in Self.keyboardStates {
            let app = launch(onboarded: true, extra: ["-kbstate", entry.state, "-kbglobe", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
            XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
            let panel = app.otherElements["keyboardPanel"]
            XCTAssertTrue(panel.waitForExistence(timeout: 5), "panel exists (\(entry.state))")
            shot("keyboard-a11y-" + entry.state)
            // The panel element starts at the top row, 6 pt below the keyboard's top; the keyboard is 252 pt tall and
            // clips whatever overflows it, so nothing may reach past its bottom.
            let frame = panel.frame
            let keyboardTop = frame.minY - 6, keyboardBottom = keyboardTop + 252
            XCTAssertLessThanOrEqual(frame.maxY, keyboardBottom + 1, "panel stays inside the 252 pt keyboard (\(entry.state))")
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

    /// The setup, off and failure messages scroll at the largest accessibility size while their button stays pinned;
    /// a message that fits on a large phone sits whole above its button and does not scroll.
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
            let panel = app.otherElements["keyboardPanel"].frame
            let overflows = message.frame.minY < panel.minY - 1 || message.frame.maxY > control.frame.minY - 9
            if overflows {
                let top = message.frame.minY
                message.swipeUp()
                XCTAssertLessThan(message.frame.minY, top, "the message scrolls (\(state))")
            }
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

    /// On a phone that cannot run the cleanup model the keyboard shows Tidy with no style menu.
    func testKeyboardTidyOnlyOnUnsupportedPhone() {
        let app = launch(onboarded: true, extra: ["-kbstate", "idle", "-tidyOnlyDevice", "-kbglobe"])
        XCTAssertTrue(app.staticTexts["Sam"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Dictate"].exists)
        let chip = app.descendants(matching: .any)["Style, Tidy"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        XCTAssertFalse(app.buttons["Polish"].waitForExistence(timeout: 2), "no menu of other styles")
        shot("keyboard-tidy-only-device")
    }

    /// The go-back screen's arrow has its own row at the top left, under the system back control, so the title,
    /// the text and the buttons start below it and never sit under it, at the default and the largest text size.
    func testGoBackScreenArrowRow() {
        for (label, extra) in [("default", [] as [String]), ("accessibility-xxxl", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])] {
            let app = launch(onboarded: true, extra: ["-goback"] + extra)
            // The title says how ready the speech model is, which depends on the simulator's downloads.
            let title = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Ready in the background.", "Getting ready…", "Not ready yet."])).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10), "go-back screen (\(label))")
            let window = app.windows.firstMatch.frame
            // Safe area (at most 62 pt) + 20 pt padding + the 44 pt arrow row + 10 pt spacing.
            XCTAssertGreaterThanOrEqual(title.frame.minY - window.minY, 44 + 10 + 20, "the title starts below the arrow row (\(label))")
            XCTAssertLessThan(title.frame.minY - window.minY, 62 + 20 + 44 + 10 + 2, "the arrow row is at the top (\(label))")
            let stay = app.buttons["Stay in Murmur"], start = app.buttons["Start recording now"]
            XCTAssertTrue(stay.exists && start.exists, "go-back buttons (\(label))")
            XCTAssertLessThanOrEqual(start.frame.maxY, stay.frame.minY + 1, "buttons do not overlap (\(label))")
            XCTAssertTrue(start.isHittable && stay.isHittable, "buttons stay on screen (\(label))")
            let body = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Tap the back control at the top left to go back, then tap the record button.'")).firstMatch
            XCTAssertTrue(body.exists, "the full instruction is shown, not cut short (\(label))")
            XCTAssertLessThanOrEqual(title.frame.maxY, start.frame.minY, "the text sits above the buttons (\(label))")
            shot("goback-" + label)
            app.terminate()
        }
    }
}
