import XCTest

/// Drives the real Murmur keyboard extension inside a system host app (Messages), not the in-app KeyboardShot harness.
/// It turns the keyboard and Full Access on in Settings, so it changes the simulator: it runs only when asked,
/// with `TEST_RUNNER_MURMUR_REAL_KEYBOARD=1 xcodebuild test -only-testing:MurmurUITests/RealKeyboardUITests …`.
/// Each state is seeded through the app's `-kbseed` test seam, which writes the App Group files the extension reads.
final class RealKeyboardUITests: XCTestCase {
    private let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    private let host = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MURMUR_REAL_KEYBOARD"] == "1", "changes simulator settings; opt in with TEST_RUNNER_MURMUR_REAL_KEYBOARD=1")
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func tap(_ e: XCUIElement, _ what: String) {
        XCTAssertTrue(e.waitForExistence(timeout: 10), "\(what) shown")
        e.tap()
    }

    /// Adds the Murmur keyboard and turns on Full Access, once per simulator.
    private func enableKeyboard() {
        settings.launch()
        // Settings reopens on the page it showed last: walk back to its root first.
        while settings.navigationBars.buttons["BackButton"].firstMatch.exists { settings.navigationBars.buttons["BackButton"].firstMatch.tap() }
        tap(settings.buttons["com.apple.settings.general"].firstMatch, "General")
        tap(settings.buttons["com.apple.settings.general.keyboard"].firstMatch, "Keyboard")
        tap(settings.cells["KEYBOARDS"].firstMatch, "Keyboards")
        let murmur = settings.cells["cc.clouddev.murmur.ios.keyboard"].firstMatch
        if !murmur.waitForExistence(timeout: 3) {
            tap(settings.cells["AddNewKeyboard"].firstMatch, "Add New Keyboard")
            tap(settings.staticTexts["Murmur"].firstMatch, "Murmur in the list")
        }
        tap(murmur, "Murmur keyboard")
        let full = settings.switches["Allow Full Access"].firstMatch
        XCTAssertTrue(full.waitForExistence(timeout: 10))
        if (full.value as? String) != "1" {
            full.switches.firstMatch.exists ? full.switches.firstMatch.tap() : full.tap()
            tap(settings.alerts.buttons["Allow"].firstMatch, "Allow Full Access alert")
        }
        XCTAssertEqual(full.value as? String, "1", "Full Access on")
        settings.terminate()
    }

    /// Writes one keyboard state into the App Group through the app's test seam, then quits the app so only the
    /// extension reads it. For `ready` the app stays running behind the host: the keyboard's Ready chip waits for the
    /// app to answer its ping, so this also covers that round trip between the two real processes.
    private func seed(_ state: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-onboarded", "-kbseed", state]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(1)
        if state != "ready" { app.terminate() }
    }

    /// Opens a Messages conversation, focuses its message field and switches to the Murmur keyboard until `marker`
    /// (a label only the Murmur keyboard shows in the seeded state) appears.
    @discardableResult
    private func openMurmur(showing marker: XCUIElement) -> XCUIElement {
        host.activate()
        let field = host.textFields["messageBodyField"].firstMatch
        if !field.waitForExistence(timeout: 3) {
            tap(host.cells.firstMatch, "a conversation")
            XCTAssertTrue(field.waitForExistence(timeout: 10), "message field")
        }
        field.tap()
        let intro = host.buttons["Continue"].firstMatch
        if intro.waitForExistence(timeout: 1) { intro.tap() }
        for _ in 0..<4 where !marker.waitForExistence(timeout: 3) {
            let globe = host.buttons["Next keyboard"].firstMatch
            if globe.exists { globe.tap() }
        }
        XCTAssertTrue(marker.waitForExistence(timeout: 5), "Murmur keyboard shows \(marker)")
        sleep(1)   // let the panel settle before the screenshot
        return field
    }

    private func states() -> [(seed: String, marker: XCUIElement)] {
        [("clear", host.staticTexts["Tap to record"].firstMatch),
         ("ready", host.buttons["Ready in the background"].firstMatch),
         ("recording", host.staticTexts["Recording"].firstMatch),
         ("confirm-short", host.staticTexts["See you at noon."].firstMatch),
         ("confirm-long", host.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The order shipped'")).firstMatch)]
    }

    /// Screenshots of every state in the real extension. Run it once per appearance: set it with
    /// `xcrun simctl ui <device> appearance dark`, then reboot the simulator (apps kept drawing light until a reboot),
    /// and name it with `TEST_RUNNER_MURMUR_LOOK=dark` for the screenshot names.
    func testRealKeyboardStates() {
        enableKeyboard()
        let look = ProcessInfo.processInfo.environment["MURMUR_LOOK"] ?? "light"
        for (state, marker) in states() {
            seed(state)
            openMurmur(showing: marker)
            shot("real-\(look)-\(state)")
            host.terminate()
        }
    }

    /// In the real extension: a one-line offer sits centred, Insert puts it in the Messages field, and the key row's
    /// space and delete (tap and hold) edit that field. Return is covered by the unit tests: in Messages it can send.
    func testRealKeyboardInsertAndKeys() {
        enableKeyboard()
        seed("confirm-short")
        let field = openMurmur(showing: host.staticTexts["See you at noon."].firstMatch)
        let text = host.staticTexts["See you at noon."].firstMatch.frame
        let title = host.staticTexts["Insert this dictation?"].firstMatch.frame
        let insert = host.buttons["Insert"].firstMatch
        let above = text.minY - title.maxY, below = insert.frame.minY - text.maxY
        XCTAssertEqual(above, below, accuracy: 8, "the one-line offer is centred: \(above) pt above, \(below) pt below")
        insert.tap()
        let space = host.buttons["Space"].firstMatch, delete = host.buttons["Delete"].firstMatch
        XCTAssertTrue(space.waitForExistence(timeout: 5), "back to idle with the key row")
        XCTAssertTrue(host.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Style,'")).firstMatch.exists, "style picker on the idle screen")
        XCTAssertEqual(field.value as? String, "See you at noon.", "Insert put the dictation in the field")
        shot("real-inserted")
        delete.tap()
        XCTAssertEqual(field.value as? String, "See you at noon", "delete removes one character")
        space.tap()
        XCTAssertEqual(field.value as? String, "See you at noon ", "space types a space")
        delete.press(forDuration: 2)
        let left = (field.value as? String) ?? ""
        XCTAssertTrue(left.isEmpty || left == "Message" || left.count < 8, "holding delete repeats (left: \(left))")
        shot("real-after-delete-hold")
        // The style menu opens inside the extension, and the pick outlives this keyboard.
        for style in ["Professional", "Natural"] {
            host.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Style,'")).firstMatch.tap()
            tap(host.buttons[style].firstMatch, "\(style) in the menu")
            XCTAssertTrue(host.buttons["Style, \(style)"].waitForExistence(timeout: 5), "the chip shows \(style)")
        }
        host.buttons["Style, Natural"].tap()
        XCTAssertTrue(host.buttons["Tidy"].firstMatch.waitForExistence(timeout: 5))
        shot("real-style-menu")
        host.buttons["Tidy"].firstMatch.tap()
        host.terminate()
        seed("ready")
        openMurmur(showing: host.buttons["Style, Tidy"].firstMatch)
        host.terminate()
    }
}
