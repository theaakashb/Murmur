import XCTest
@testable import Murmur

@MainActor
final class CleanupSettingsTests: XCTestCase {
    private func make() -> (defaults: UserDefaults, store: SharedStore, voice: VoicePreference) {
        let suite = "cleanup-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = SharedStore(dir: dir)
        return (defaults, store, VoicePreference(store: store, defaults: defaults))
    }

    func testFreshDefaultsAreStandardWithPolishStyle() {
        let (d, _, voice) = make()
        XCTAssertEqual(CleanupSettings.options(d), .standard)
        XCTAssertEqual(voice.style, .polish)
        XCTAssertEqual(voice.options, .standard)
        XCTAssertFalse(voice.isWordForWord)
    }

    func testFaithfulBecomesNaturalWithEverySwitchOff() {
        let (d, store, voice) = make()
        d.set("faithful", forKey: "style")
        CleanupSettings.migrate(d, session: store)
        voice.refresh()
        XCTAssertEqual(voice.style, .strict)
        XCTAssertEqual(CleanupSettings.options(d), .allOff)
        XCTAssertTrue(voice.isWordForWord)
        XCTAssertNil(d.string(forKey: "style"), "the legacy key is removed; the session is the only copy")
        XCTAssertEqual(store.session.style, .strict)
        XCTAssertFalse(DictationCleanup.settings(voice.style, options: CleanupSettings.options(d)).options.anyEnabled)
        // A second launch leaves later switch changes alone.
        d.set(true, forKey: "cleanupFillers")
        CleanupSettings.migrate(d, session: store)
        XCTAssertTrue(CleanupSettings.options(d).fillers)
    }

    func testFaithfulSelectedOnTheKeyboardMigratesToo() throws {
        let (d, store, voice) = make()
        try Data(#"{"listening":false,"dictating":false,"level":0,"style":"faithful"}"#.utf8)
            .write(to: store.dir.appendingPathComponent("session.json"))
        CleanupSettings.migrate(d, session: store)
        voice.refresh()
        XCTAssertEqual(voice.style, .strict)
        XCTAssertEqual(CleanupSettings.options(d), .allOff)
        XCTAssertTrue(voice.isWordForWord)
    }

    func testOtherStoredStylesKeepTheirSwitches() {
        let (d, store, voice) = make()
        d.set("polish", forKey: "style")
        CleanupSettings.migrate(d, session: store)
        voice.refresh()
        XCTAssertEqual(voice.style, .polish)
        XCTAssertEqual(CleanupSettings.options(d), .standard)
        XCTAssertEqual(store.session.style, .polish)
    }

    func testSelectingPolishOverAllOffRestoresStandardEdits() {
        let (d, _, voice) = make()
        CleanupSettings.store(.allOff, d)
        voice.select(.strict)
        let o = voice.select(.polish)
        XCTAssertEqual(o, .standard)
        XCTAssertEqual(CleanupSettings.options(d), .standard)
        XCTAssertEqual(voice.style, .polish)
    }

    func testLastSwitchOffMakesTheStyleNatural() {
        let (d, _, voice) = make()
        voice.select(.professional)
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(voice.switchesChanged(o), .strict)
        XCTAssertEqual(voice.style, .strict)
        XCTAssertEqual(CleanupSettings.options(d), .allOff)
        XCTAssertTrue(voice.isWordForWord)
    }

    /// All switches off and one back on returns the earlier Polish or Professional choice, as on the Mac.
    func testSwitchBackOnReturnsTheEarlierStyle() {
        for chosen in [Style.polish, .professional] {
            let (d, _, voice) = make()
            voice.select(chosen)
            var o = CleanupSettings.options(d)
            for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
            XCTAssertEqual(voice.switchesChanged(o), .strict)
            o.fillers = true
            XCTAssertEqual(voice.switchesChanged(o), chosen)
            XCTAssertEqual(voice.style, chosen)
            XCTAssertTrue(CleanupSettings.options(d).fillers)
        }
    }

    /// Choosing Natural stores no model level, so a later switch back on stays Natural, as on the Mac.
    func testSwitchBackOnAfterNaturalStaysNatural() {
        let (d, _, voice) = make()
        voice.select(.professional)
        voice.select(.strict)
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(voice.switchesChanged(o), .strict)
        o.punctuation = true
        XCTAssertEqual(voice.switchesChanged(o), .strict)
        XCTAssertEqual(voice.style, .strict)
    }

    /// Phones upgraded from builds that never stored the Polish and Professional flags still restore their style.
    func testUpgradedPhoneWithStoredModelStyleRestoresAfterAllOff() {
        for (stored, expected) in [("polish", Style.polish), ("professional", Style.professional)] {
            let (d, store, voice) = make()
            d.set(stored, forKey: "style")
            CleanupSettings.migrate(d, session: store)
            voice.refresh()
            var o = CleanupSettings.options(d)
            for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
            XCTAssertEqual(voice.switchesChanged(o), .strict)
            o.fillers = true
            XCTAssertEqual(voice.switchesChanged(o), expected)
            XCTAssertEqual(voice.style, expected)
        }
    }

    /// The same on first read without a migration pass: the flags come from the stored style before it is cleared.
    func testFirstReadWithStoredModelStyleRestoresAfterAllOff() {
        let (d, store, _) = make()
        d.set("professional", forKey: "style")
        let voice = VoicePreference(store: store, defaults: d)
        XCTAssertEqual(voice.style, .professional)
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(voice.switchesChanged(o), .strict)
        o.spoken = true
        XCTAssertEqual(voice.switchesChanged(o), .professional)
    }

    /// A stored Natural with no flags stays Natural when a switch comes back on.
    func testUpgradedNaturalStaysNatural() {
        let (d, store, voice) = make()
        d.set("strict", forKey: "style")
        CleanupSettings.migrate(d, session: store)
        voice.refresh()
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(voice.switchesChanged(o), .strict)
        o.lists = true
        XCTAssertEqual(voice.switchesChanged(o), .strict)
    }

    /// The shared session is the one place the style lives: a change the keyboard writes there is picked up, and no
    /// app-only copy is left in UserDefaults.
    func testSessionIsTheSingleSourceOfStyle() {
        let (d, store, voice) = make()
        voice.select(.professional)
        XCTAssertNil(d.string(forKey: "style"))
        var s = store.session; s.style = .strict; store.session = s   // the keyboard's write
        voice.refresh()
        XCTAssertEqual(voice.style, .strict)
        XCTAssertEqual(VoicePreference(store: store, defaults: d).style, .strict)
    }

    /// Word for word is Natural with every switch off: the pipeline gets no cleanup at all.
    func testWordForWordTurnsEverySwitchOff() {
        let (d, store, voice) = make()
        voice.select(.professional)
        voice.selectWordForWord()
        XCTAssertEqual(voice.style, .strict)
        XCTAssertEqual(CleanupSettings.options(d), .allOff)
        XCTAssertTrue(voice.isWordForWord)
        XCTAssertEqual(store.session.style, .strict)
        XCTAssertEqual(DictationCleanup.settings(voice.style, options: voice.options).options.anyEnabled, false)
    }

    /// A leftover model style with every switch off still reads as Word for word, so it cannot run cleanup.
    func testAllSwitchesOffReadsAsWordForWord() {
        let (d, store, _) = make()
        CleanupSettings.store(.allOff, d)
        d.set("polish", forKey: "style")
        let voice = VoicePreference(store: store, defaults: d)
        XCTAssertEqual(voice.style, .strict)
        XCTAssertTrue(voice.isWordForWord)
    }

    /// An upgrader whose onboarding wrote only the legacy key keeps that choice even when session.json already holds
    /// the encoded default polish; the legacy key is retired after that one migration.
    func testUpgraderKeepsOnboardingStyleOverDefaultSession() {
        let (d, store, _) = make()
        d.set("professional", forKey: "style")
        var s = store.session; s.listening = true; store.session = s   // persist() writes "style":"polish"
        CleanupSettings.migrate(d, session: store)
        XCTAssertEqual(store.session.style, .professional)
        XCTAssertEqual(VoicePreference(store: store, defaults: d).style, .professional)
        XCTAssertNil(d.string(forKey: "style"), "the legacy key is retired")
        // Once retired, a later session choice is not overridden by the old legacy value.
        var t = store.session; t.style = .polish; store.session = t
        CleanupSettings.migrate(d, session: store)
        XCTAssertEqual(store.session.style, .polish)
    }

    /// A non-default choice already in the shared session wins over the legacy key.
    func testNonDefaultSessionStyleWinsOverLegacyKey() {
        let (d, store, _) = make()
        d.set("professional", forKey: "style")
        var s = store.session; s.style = .strict; store.session = s
        CleanupSettings.migrate(d, session: store)
        XCTAssertEqual(store.session.style, .strict)
    }

    /// Every switch off is Word for word everywhere: a model style written by the keyboard chip is normalized and
    /// persisted on init and refresh so the app, Settings, keyboard and pipeline agree.
    func testModelStyleOverAllOffIsNormalizedEverywhere() {
        let (d, store, voice) = make()
        voice.selectWordForWord()
        var s = store.session; s.style = .polish; store.session = s   // keyboard chip
        let relaunched = VoicePreference(store: store, defaults: d)
        XCTAssertTrue(relaunched.isWordForWord)
        XCTAssertEqual(store.session.style, .strict, "init persists the normalized style for the keyboard and pipeline")
        XCTAssertFalse(DictationCleanup.settings(store.session.style, options: CleanupSettings.options(d)).options.anyEnabled)
        // The keyboard writes Polish again; refresh normalizes and persists it too.
        s = store.session; s.style = .polish; store.session = s
        voice.refresh()
        XCTAssertEqual(voice.style, .strict)
        XCTAssertEqual(CleanupSettings.options(d), .allOff)
        XCTAssertEqual(store.session.style, .strict)
        XCTAssertFalse(DictationCleanup.settings(store.session.style, options: CleanupSettings.options(d)).options.anyEnabled)
    }

    /// A Natural upgrader seeds no model flag on either launch, so all-off and one switch back on stays Natural
    /// rather than falling back to Polish.
    func testNaturalUpgraderStaysNaturalAcrossLaunches() {
        let (d, store, _) = make()
        d.set("strict", forKey: "style")
        var s = store.session; s.style = .strict; store.session = s
        CleanupSettings.migrate(d, session: store)
        CleanupSettings.migrate(d, session: store)
        XCTAssertNil(CleanupSettings.storedModelStyle(d))
        let voice = VoicePreference(store: store, defaults: d)
        var o = CleanupSettings.options(d)
        for flag in CleanupOptions.Flag.toggles { o[keyPath: flag.path] = false }
        XCTAssertEqual(voice.switchesChanged(o), .strict)
        o.fillers = true
        XCTAssertEqual(voice.switchesChanged(o), .strict)
        XCTAssertEqual(voice.style, .strict)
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
