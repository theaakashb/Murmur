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

    /// Every cleanup switch off in the defaults, as an earlier build could leave them.
    private func storeAllOff(_ defaults: UserDefaults) {
        for flag in CleanupOptions.Flag.toggles { defaults.set(false, forKey: flag.defaultsKey) }
    }

    func testFreshPhoneDefaultsToPolish() {
        let (d, store, voice) = make()
        XCTAssertEqual(voice.style, .polish)
        XCTAssertEqual(store.session.style, .polish)
        XCTAssertEqual(Style.allCases.map(\.label), ["Tidy", "Natural", "Polish", "Professional"])
    }

    /// Migration: the old faithful style becomes Tidy, its closest replacement, from either storage place.
    func testFaithfulLegacyKeyBecomesTidy() {
        let (d, store, voice) = make()
        d.set("faithful", forKey: "style")
        CleanupSettings.migrate(d, session: store)
        voice.refresh()
        XCTAssertEqual(voice.style, .tidy)
        XCTAssertEqual(store.session.style, .tidy)
        XCTAssertNil(d.string(forKey: "style"), "the legacy key is removed; the session is the only copy")
        // A second launch is stable: the retired switch keys no longer influence anything.
        XCTAssertEqual(VoicePreference(store: store, defaults: d).style, .tidy)
    }

    func testFaithfulSessionValueBecomesTidy() throws {
        let (d, store, voice) = make()
        try Data(#"{"listening":false,"dictating":false,"level":0,"style":"faithful"}"#.utf8)
            .write(to: store.dir.appendingPathComponent("session.json"))
        voice.refresh()
        XCTAssertEqual(voice.style, .tidy)
        XCTAssertEqual(store.session.style, .tidy)
    }

    /// Regression (follow-up 6): the old every-switch-off Word-for-word state becomes Tidy, whatever style
    /// encoded it, and even when no style was ever stored.
    func testEverySwitchOffBecomesTidy() throws {
        do {
            let (d, store, _) = make()
            storeAllOff(d)
            var s = store.session; s.style = .strict; store.session = s   // Word for word, as #183 stored it
            CleanupSettings.migrate(d, session: store)
            XCTAssertEqual(store.session.style, .tidy, "Word for word did not become Tidy")
            let voice = VoicePreference(store: store, defaults: d)
            XCTAssertEqual(voice.style, .tidy)
        }
        do {
            // Only the switches said word for word; no style was ever picked or encoded (no session.json yet).
            let suite = "cleanup-settings-\(UUID().uuidString)"
            let d = UserDefaults(suiteName: suite)!
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            addTeardownBlock { d.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
            let store = SharedStore(dir: dir)
            storeAllOff(d)
            XCTAssertNil(CleanupSettings.rawStyle(in: store))
            CleanupSettings.migrate(d, session: store)   // as MurmurApp.init does, before VoicePreference exists
            for flag in CleanupOptions.Flag.toggles { XCTAssertNil(d.object(forKey: flag.defaultsKey), "the switch keys are retired") }
            let voice = VoicePreference(store: store, defaults: d)
            XCTAssertEqual(voice.style, .tidy, "an all-off phone with no stored style defaulted to Polish")
            XCTAssertEqual(store.session.style, .tidy)
        }
    }

    /// Other stored styles stand exactly as they were, whatever the retired switches said.
    func testOtherStoredStylesStand() {
        do {
            let (d, store, _) = make()
            storeAllOff(d)
            var s = store.session; s.style = .professional; store.session = s
            XCTAssertEqual(VoicePreference(store: store, defaults: d).style, .professional, "a Professional phone was moved off its style")
        }
        do {
            let (d, store, _) = make()
            storeAllOff(d)
            var t = store.session; t.style = .polish; store.session = t
            XCTAssertEqual(VoicePreference(store: store, defaults: d).style, .polish, "a Polish phone was moved off its style")
        }
        do {
            // Natural stands when the switches were not all off.
            let (d, store, _) = make()
            d.set(false, forKey: "cleanupFillers")   // a partial switch choice: ignored now
            var s = store.session; s.style = .strict; store.session = s
            XCTAssertEqual(VoicePreference(store: store, defaults: d).style, .strict)
        }
    }

    /// An upgrader whose onboarding wrote only the legacy key keeps that choice over the encoded default
    /// polish in the session, as in the earlier migration.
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

    /// The shared session is the one place the style lives: a change the keyboard writes there is picked up,
    /// and no app-only copy is left in UserDefaults.
    func testSessionIsTheSingleSourceOfStyle() {
        let (d, store, voice) = make()
        voice.select(.professional)
        XCTAssertNil(d.string(forKey: "style"))
        var s = store.session; s.style = .tidy; store.session = s   // the keyboard's write
        voice.refresh()
        XCTAssertEqual(voice.style, .tidy)
        XCTAssertEqual(VoicePreference(store: store, defaults: d).style, .tidy)
    }

    /// Regression (follow-up 6): a style picked on the keyboard chip persists — nothing reverts on the next
    /// app open, and the pipeline reads the same style from the session.
    func testKeyboardChipChoicePersists() {
        for picked in Style.allCases {
            let (d, store, voice) = make()
            var s = store.session; s.style = picked; store.session = s   // the chip's write
            voice.refresh()
            XCTAssertEqual(voice.style, picked, "the chip's \(picked.label) pick was normalized away")
            XCTAssertEqual(VoicePreference(store: store, defaults: d).style, picked, "a relaunch lost the chip's pick")
        }
    }

    func testRemovedStyleDecodesAsTidy() throws {
        let json = Data(#"{"listening":false,"dictating":false,"level":0,"style":"faithful"}"#.utf8)
        let state = try JSONDecoder().decode(SessionState.self, from: json)
        XCTAssertEqual(state.style, .tidy)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        let id = UUID().uuidString
        try Data(#"[{"id":"\#(id)","raw":"a","cleaned":"A","style":"faithful","at":"2026-12-17T00:00:00Z","delivered":false}]"#.utf8).write(to: dir.appendingPathComponent("history.json"))
        XCTAssertEqual(try store.readHistoryChecked().first?.style, .tidy)
    }
}
