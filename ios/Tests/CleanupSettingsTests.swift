import XCTest
@testable import Murmur

final class CleanupSettingsTests: XCTestCase {
    private func defaults() -> (UserDefaults, String) {
        let suite = "cleanup-settings-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    func testFreshDefaultsAreStandardWithPolishStyle() {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        XCTAssertEqual(CleanupSettings.options(d), .standard)
        XCTAssertEqual(CleanupSettings.style(d), .polish)
    }

    func testFaithfulBecomesNaturalWithEverySwitchOff() throws {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        d.set("faithful", forKey: "style")
        CleanupSettings.migrate(d)
        XCTAssertEqual(CleanupSettings.style(d), .strict)
        XCTAssertEqual(CleanupSettings.options(d), .allOff)
        XCTAssertFalse(DictationCleanup.settings(CleanupSettings.style(d), options: CleanupSettings.options(d)).options.anyEnabled)
        // A second launch leaves later switch changes alone.
        d.set(true, forKey: "cleanupFillers")
        CleanupSettings.migrate(d)
        XCTAssertTrue(CleanupSettings.options(d).fillers)
    }

    func testFaithfulSelectedOnTheKeyboardMigratesToo() throws {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        let session = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: session) }
        try Data(#"{"listening":false,"dictating":false,"level":0,"style":"faithful"}"#.utf8).write(to: session)
        CleanupSettings.migrate(d, sessionFile: session)
        XCTAssertEqual(CleanupSettings.style(d), .strict)
        XCTAssertEqual(CleanupSettings.options(d), .allOff)
    }

    func testOtherStoredStylesKeepTheirSwitches() {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        d.set("polish", forKey: "style")
        CleanupSettings.migrate(d)
        XCTAssertEqual(CleanupSettings.style(d), .polish)
        XCTAssertEqual(CleanupSettings.options(d), .standard)
    }

    func testSelectingPolishOverAllOffRestoresStandardEdits() {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        CleanupSettings.store(.allOff, d)
        d.set(Style.strict.rawValue, forKey: "style")
        let o = CleanupSettings.select(.polish, d)
        XCTAssertEqual(o, .standard)
        XCTAssertEqual(CleanupSettings.options(d), .standard)
        XCTAssertEqual(CleanupSettings.style(d), .polish)
    }

    func testLastSwitchOffMakesTheStyleNatural() {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        CleanupSettings.select(.professional, d)
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .strict)
        XCTAssertEqual(CleanupSettings.style(d), .strict)
        XCTAssertEqual(CleanupSettings.options(d), .allOff)
    }

    /// All switches off and one back on returns the earlier Polish or Professional choice, as on the Mac.
    func testSwitchBackOnReturnsTheEarlierStyle() {
        for chosen in [Style.polish, .professional] {
            let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
            CleanupSettings.select(chosen, d)
            var o = CleanupSettings.options(d)
            for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
            XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .strict)
            o.fillers = true
            XCTAssertEqual(CleanupSettings.switchesChanged(o, d), chosen)
            XCTAssertEqual(CleanupSettings.style(d), chosen)
            XCTAssertTrue(CleanupSettings.options(d).fillers)
        }
    }

    /// Choosing Natural stores no model level, so a later switch back on stays Natural, as on the Mac.
    func testSwitchBackOnAfterNaturalStaysNatural() {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        CleanupSettings.select(.professional, d)
        CleanupSettings.select(.strict, d)
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .strict)
        o.punctuation = true
        XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .strict)
        XCTAssertEqual(CleanupSettings.style(d), .strict)
    }

    /// Phones upgraded from builds that never stored the Polish and Professional flags still restore their style.
    func testUpgradedPhoneWithStoredModelStyleRestoresAfterAllOff() {
        for (stored, expected) in [("polish", Style.polish), ("professional", Style.professional)] {
            let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
            d.set(stored, forKey: "style")
            CleanupSettings.migrate(d)
            var o = CleanupSettings.options(d)
            for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
            XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .strict)
            o.fillers = true
            XCTAssertEqual(CleanupSettings.switchesChanged(o, d), expected)
            XCTAssertEqual(CleanupSettings.style(d), expected)
        }
    }

    /// The same on first read without a migration pass: the flags come from the stored style before it is cleared.
    func testFirstReadWithStoredModelStyleRestoresAfterAllOff() {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        d.set("professional", forKey: "style")
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .strict)
        o.spoken = true
        XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .professional)
    }

    /// A stored Natural with no flags stays Natural when a switch comes back on.
    func testUpgradedNaturalStaysNatural() {
        let (d, suite) = defaults(); defer { d.removePersistentDomain(forName: suite) }
        d.set("strict", forKey: "style")
        CleanupSettings.migrate(d)
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .strict)
        o.lists = true
        XCTAssertEqual(CleanupSettings.switchesChanged(o, d), .strict)
    }

    func testRemovedStyleDecodesAsNatural() throws {
        let json = Data(#"{"listening":false,"dictating":false,"level":0,"style":"faithful"}"#.utf8)
        let state = try JSONDecoder().decode(SessionState.self, from: json)
        XCTAssertEqual(state.style, .strict)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        let id = UUID().uuidString
        try Data(#"[{"id":"\#(id)","raw":"a","cleaned":"A","style":"faithful","at":"2026-12-17T00:00:00Z","delivered":false}]"#.utf8).write(to: dir.appendingPathComponent("history.json"))
        XCTAssertEqual(try store.readHistoryChecked().first?.style, .strict)
    }
}
