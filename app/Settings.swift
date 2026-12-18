import Foundation

// Each persisted user setting's UserDefaults key and default, declared once. Foundation only. The
// controller's own settings (shortcut, model folder) extend `Prefs` in Controller+Settings.swift
// because their defaults come from non-Foundation files.

struct Setting<Value> {
    let key: String
    let fallback: Value
    init(_ key: String, _ fallback: Value) { self.key = key; self.fallback = fallback }
}

extension UserDefaults {
    /// A missing or wrongly typed value reads as the setting's default.
    subscript<V>(_ setting: Setting<V>) -> V {
        get { object(forKey: setting.key) as? V ?? setting.fallback }
        set { set(newValue, forKey: setting.key) }
    }
    /// A missing or unknown raw value reads as the setting's default.
    subscript<V: RawRepresentable>(_ setting: Setting<V>) -> V where V.RawValue == String {
        get { string(forKey: setting.key).flatMap(V.init(rawValue:)) ?? setting.fallback }
        set { set(newValue.rawValue, forKey: setting.key) }
    }
}

/// Where the dictation indicator and its cards sit on a display with a notch; without one, always the bottom.
enum DictationIndicator: String, CaseIterable, Sendable {
    case notch, bottom
}

/// Where the live meeting indicator sits once the meeting panel is minimized.
enum MeetingIndicator: String, CaseIterable, Sendable {
    case notch, menuBar = "menu-bar"
    /// Beside the notch needs a display that has one; without it the menu bar is used.
    func resolved(hasNotch: Bool) -> MeetingIndicator { self == .notch && hasNotch ? .notch : .menuBar }
    /// The menu bar item's text while it is the indicator.
    static func menuBarTitle(elapsed: String) -> String { " " + elapsed }
}

extension CleanupOptions.Flag {
    var setting: Setting<Bool> {
        switch self {
        case .fillers: Prefs.cleanupFillers; case .corrections: Prefs.cleanupCorrections; case .lists: Prefs.cleanupLists; case .punctuation: Prefs.cleanupPunctuation
        case .polish: Prefs.cleanupPolish; case .professional: Prefs.cleanupProfessional; case .spoken: Prefs.cleanupSpoken; case .tidy: Prefs.cleanupTidy
        }
    }
}

/// Murmur shipped as `cc.clouddev.dictation.development` through 0.3.8. macOS keys settings by bundle
/// identifier, so the first launch under the new one copies the old settings across, once. Values
/// already set under the new identifier win. The log subsystem keeps its old name on purpose: the
/// latency and health tools filter on it.
enum BundleIDMigration {
    static let oldIdentifier = "cc.clouddev.dictation.development"
    static let doneKey = "bundleIDSettingsMigrated"
    /// Returns true when it copied settings, so the caller can clear the old identifier's permissions.
    @discardableResult
    static func run(into defaults: UserDefaults, current: String?, old: [String: Any]?) -> Bool {
        guard current != oldIdentifier, !defaults.bool(forKey: doneKey) else { return false }
        defaults.set(true, forKey: doneKey)
        guard let old, !old.isEmpty else { return false }
        for (key, value) in old where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
        return true
    }
}

enum Prefs {
    static let cleanupFillers = Setting("cleanupFillers", true)
    static let cleanupCorrections = Setting("cleanupCorrections", true)
    static let cleanupLists = Setting("cleanupLists", true)
    static let cleanupPunctuation = Setting("cleanupPunctuation", true)
    static let cleanupPolish = Setting("cleanupPolish", false)
    static let cleanupProfessional = Setting("cleanupProfessional", false)
    static let cleanupSpoken = Setting("cleanupSpokenCommands", true)
    /// The Tidy style (`CleanupOptions.tidy`); the five edit switches are read only to migrate (`CleanupOptions.migrated`).
    static let cleanupTidy = Setting("cleanupTidy", false)
    /// The Local rules cleanup route was removed, since Tidy covers it. A stored Local rules route, or none (Local rules was the
    /// default), becomes Tidy on the Local model, so Natural, Polish or Professional chosen later uses the model. Writes the result
    /// back, so it runs once. The key is `Prefs.cleanupChoice`'s (Routes.swift).
    static func migrateLocalRulesRoute(in defaults: UserDefaults) {
        let key = "cleanupChoice", stored = defaults.string(forKey: key)
        guard stored == nil || stored == "local-rules" else { return }
        defaults[cleanupTidy] = true; defaults.set("local-model", forKey: key)
    }
    static let learningEnabled = Setting("learningEnabled", true)
    static let readableLearning = Setting("learningRequiresReadableField", false)
    /// Screen context for AI cleanup routes: opt-in, off by default. A writing mode can override it.
    static let screenContext = Setting("cleanupScreenContext", false)
    static let historyMode = Setting("historyMode", HistoryMode.on)
    static let updateChecks = Setting("updateChecksEnabled", true)
    static let retention = Setting("retention", HistoryRetention.thirtyDays)
    static let showMenuBar = Setting("showMenuBar", true)
    static let showInDock = Setting("showInDock", true)
    static let inputDeviceUID = Setting("inputDeviceUID", "")
    static let intelligentLeadingSpace = Setting("intelligentLeadingSpace", false)
    static let automaticInsertion = Setting("automaticInsertion", true)
    static let pressToToggle = Setting("pressToToggle", false)
    static let recordingSounds = Setting("recordingSounds", true)
    static let liveWords = Setting("liveWords", false)
    static let liveWordsOnCustom = Setting("liveWordsOnCloud", false)
    // Window and panel state, read by the views. `settingsSection` holds the raw value of `SettingsPane`.
    static let settingsSection = Setting("settingsSection", 0)
    static let sidebarCollapsed = Setting("sidebarCollapsed", false)
    static let showDetailedSettingsInfo = Setting("showDetailedSettingsInfo", false)
    static let meetingPanelCollapsed = Setting("meetingPanelCollapsed", false)
    static let dictationIndicator = Setting("dictationIndicator", DictationIndicator.notch)
    static let meetingIndicator = Setting("meetingIndicator", MeetingIndicator.notch)
    /// The live meeting panel's top-right corner, x then y.
    static let meetingPanelTopRight = Setting("meetingPanelTopRight", [Double]())
    /// The app build that last posted the model update notice, so each update posts it once.
    static let modelUpdateNoticeBuild = Setting("modelUpdateNoticeBuild", "")
    /// Folded "heard" words of dismissed dictionary suggestions. Derived from dictations, so Delete All Data removes it.
    static let dismissedSuggestions = Setting("dictionarySuggestionsDismissed", [String]())
}
