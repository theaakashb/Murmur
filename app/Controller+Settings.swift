import AppKit

// The controller's persisted user settings. Prefs (Settings.swift) holds each key and default once;
// `persisted` below lists every setting once, and init, applySettings and the settings window's
// apply-on-change all walk it, so a setting is one Prefs entry, one @Published property and one row here.

extension Prefs {
    static let dictationLanguages = Setting("dictationLanguages", ["en"])
    static let shortcut = Setting("shortcut", ShortcutBinding.defaultID)
    static let voiceEditShortcut = Setting("voiceEditShortcut", EditTrigger.sameKey)
    static let modelDirectory = Setting("modelDirectory", ModelFacts.batch.directory(FileManager.default.homeDirectoryForCurrentUser).path)
}

/// One row of `AppController.persisted`: where a setting is held, how it loads and saves, and its current value.
@MainActor struct PersistedSetting {
    let load: (UserDefaults, AppController) -> Void
    let save: (UserDefaults, AppController) -> Void
    let value: (AppController) -> AnyHashable

    /// `savedByProcessing`: ProcessingCoordinator.update persists it (with the ledger sync), so applySettings must not.
    init<V: Hashable>(_ setting: Setting<V>, _ path: ReferenceWritableKeyPath<AppController, V>, savedByProcessing: Bool = false) {
        load = { defaults, controller in controller[keyPath: path] = defaults[setting] }
        save = { defaults, controller in if !savedByProcessing { defaults[setting] = controller[keyPath: path] } }
        value = { $0[keyPath: path] }
    }
    init<V: Hashable & RawRepresentable>(_ setting: Setting<V>, _ path: ReferenceWritableKeyPath<AppController, V>) where V.RawValue == String {
        load = { defaults, controller in controller[keyPath: path] = defaults[setting] }
        save = { defaults, controller in defaults[setting] = controller[keyPath: path] }
        value = { $0[keyPath: path] }
    }
}

extension AppController {
    /// Every setting that is stored in UserDefaults and applies as soon as it changes (README "Settings and recovery").
    /// The model folder is the exception: its own watcher applies it. Routes are `routeSettings`.
    static let persisted: [PersistedSetting] = [
        PersistedSetting(Prefs.shortcut, \.shortcut), PersistedSetting(Prefs.voiceEditShortcut, \.voiceEditShortcut), PersistedSetting(Prefs.showMenuBar, \.showMenuBar), PersistedSetting(Prefs.showInDock, \.showInDock), PersistedSetting(Prefs.meetingIndicator, \.meetingIndicator), PersistedSetting(Prefs.dictationIndicator, \.dictationIndicator),
        PersistedSetting(Prefs.inputDeviceUID, \.inputDeviceUID), PersistedSetting(Prefs.intelligentLeadingSpace, \.intelligentLeadingSpace),
        PersistedSetting(Prefs.automaticInsertion, \.automaticInsertion), PersistedSetting(Prefs.pressToToggle, \.pressToToggle),
        PersistedSetting(Prefs.recordingSounds, \.recordingSounds),
        PersistedSetting(Prefs.dictationLanguages, \.dictationLanguages),
        PersistedSetting(Prefs.liveWords, \.liveWords), PersistedSetting(Prefs.liveWordsOnCustom, \.liveWordsOnCustom),
        PersistedSetting(Prefs.retention, \.retention), PersistedSetting(Prefs.historyMode, \.historyMode),
        PersistedSetting(Prefs.updateChecks, \.updateChecksEnabled), PersistedSetting(Prefs.readableLearning, \.learningRequiresReadableField),
        PersistedSetting(Prefs.screenContext, \.screenContext, savedByProcessing: true),
        PersistedSetting(Prefs.learningEnabled, \.learningEnabled, savedByProcessing: true),
    ]

    func loadSettings(from defaults: UserDefaults) {
        for setting in Self.persisted { setting.load(defaults, self) }
        cleanupOptions = CleanupOptions { defaults[$0.setting] }
    }
    func saveSettings(to defaults: UserDefaults) { for setting in Self.persisted { setting.save(defaults, self) } }

    /// The cleanup switches as options; `ProcessingCoordinator.update` persists them.
    var cleanupOptions: CleanupOptions {
        get { CleanupOptions { self[keyPath: $0.global] } }
        set { for flag in CleanupOptions.Flag.allCases { self[keyPath: flag.global] = newValue[keyPath: flag.path] } }
    }

    /// Faithful disables the edit toggles; choosing another style restores the standard edits. The one place the style maps to the cleanup flags and route.
    var cleanupStyle: CleanupStyle {
        get {
            guard cleanupOptions.anyEnabled else { return .faithful }
            // Local rules has no model levels: its one cleanup is Natural. A stored level is kept for when a model route is chosen again.
            return !cleanupChoice.runsModelLevels ? .strict : cleanupProfessional ? .professional : cleanupPolish ? .polish : .strict
        }
        set {
            if newValue == .faithful { useFaithfulTranscription(); return }
            if cleanupStyle == .faithful { for flag in CleanupOptions.Flag.toggles { self[keyPath: flag.global] = true } }
            cleanupPolish = newValue.needsModel; cleanupProfessional = newValue == .professional
            // Polish and Professional need a model route; from Local rules they move to the Local model.
            if newValue.needsModel, !cleanupChoice.runsModelLevels { cleanupChoice = .localModel }
        }
    }

    func engineProvider() -> CleanupProvider? {
        let routes = appliedRoutes
        return aiEngine?.provider(routes: routes, key: { try? CustomAPIKeyBinding.readKey(for: $0, routes: routes, defaults: .standard, credentials: self.credentials) })
    }

    /// Changes whenever a setting that applies immediately changes; the settings window calls `settingsChanged` on it.
    var immediateSettings: [AnyHashable] { Self.persisted.map { $0.value(self) } + [cleanupOptions, installUpdatesAutomatically] }
}

extension CleanupOptions.Flag {
    var global: ReferenceWritableKeyPath<AppController, Bool> {
        switch self {
        case .fillers: \.cleanupFillers; case .corrections: \.cleanupCorrections; case .lists: \.cleanupLists; case .punctuation: \.cleanupPunctuation
        case .polish: \.cleanupPolish; case .professional: \.cleanupProfessional; case .spoken: \.cleanupSpoken
        }
    }
}
