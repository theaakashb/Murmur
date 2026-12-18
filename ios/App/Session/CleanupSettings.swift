import Foundation

/// The cleanup style and the five cleanup switches, stored under the Mac's keys (app/Settings.swift) so a value means the same on both.
extension Style {
    var cleanupStyle: CleanupStyle {
        switch self { case .strict: .strict; case .polish: .polish; case .professional: .professional }
    }
    var label: String { cleanupStyle.label }
    var help: String { cleanupStyle.help }
    var needsModel: Bool { cleanupStyle.needsModel }
    /// A stored style: a removed `faithful` becomes Natural, and a missing or unknown value falls back to `fallback`.
    static func stored(_ raw: String?, fallback: Style = .polish) -> Style {
        guard let raw else { return fallback }
        if raw == "faithful" { return .strict }
        return Style(rawValue: raw) ?? fallback
    }
}

extension CleanupOptions.Flag {
    /// The Mac's stored key and default for each switch.
    var defaultsKey: String {
        switch self {
        case .fillers: "cleanupFillers"; case .corrections: "cleanupCorrections"; case .lists: "cleanupLists"; case .punctuation: "cleanupPunctuation"
        case .polish: "cleanupPolish"; case .professional: "cleanupProfessional"; case .spoken: "cleanupSpokenCommands"
        }
    }
    var fallback: Bool {
        switch self {
        case .fillers, .corrections, .lists, .punctuation, .spoken: true
        case .polish, .professional: false
        }
    }
}

/// iPhone cleanup preferences: the five switches are stored like the Mac's. The style lives in the shared session
/// (`VoicePreference`), which the app, the keyboard and the live pipeline all read and write.
enum CleanupSettings {
    /// The old app-only style key, read once by `migrate` and removed afterwards so the session is the only copy.
    static let styleKey = "style"

    /// The five switches; the style decides Polish and Professional (see `DictationCleanup.settings`).
    static func options(_ defaults: UserDefaults = .standard) -> CleanupOptions {
        CleanupOptions(fillers: value(.fillers, defaults), corrections: value(.corrections, defaults), lists: value(.lists, defaults),
                       punctuation: value(.punctuation, defaults), spoken: value(.spoken, defaults))
    }
    static func store(_ options: CleanupOptions, _ defaults: UserDefaults = .standard) {
        for flag in CleanupOptions.Flag.toggles { defaults.set(options[keyPath: flag.path], forKey: flag.defaultsKey) }
    }

    /// Phones upgraded from builds that never stored the Polish and Professional flags: store the flags of the style so a
    /// later all-off and one switch back on returns to it, as on the Mac.
    static func seedModelFlags(_ defaults: UserDefaults = .standard, style: Style) {
        let polish = CleanupOptions.Flag.polish.defaultsKey, professional = CleanupOptions.Flag.professional.defaultsKey
        guard defaults.object(forKey: polish) == nil, defaults.object(forKey: professional) == nil else { return }
        guard style.needsModel else { return }
        defaults.set(style == .polish, forKey: polish)
        defaults.set(style == .professional, forKey: professional)
    }

    /// The stored Polish and Professional flags as a style, or nil when neither flag was ever stored.
    static func storedModelStyle(_ defaults: UserDefaults = .standard) -> Style? {
        let polish = CleanupOptions.Flag.polish.defaultsKey, professional = CleanupOptions.Flag.professional.defaultsKey
        guard defaults.object(forKey: polish) != nil || defaults.object(forKey: professional) != nil else { return nil }
        return defaults.bool(forKey: professional) ? .professional : defaults.bool(forKey: polish) ? .polish : .strict
    }

    /// A phone that had Faithful selected (in Settings or on the keyboard) keeps its words as said: Natural with every switch off.
    /// Otherwise a style stored by an older build seeds the shared session when it has none yet. The legacy key is removed
    /// afterwards, leaving the session as the single source of the style.
    static func migrate(_ defaults: UserDefaults = .standard, session: SharedStore? = nil) {
        let legacy = defaults.string(forKey: styleKey)
        let rawSession = session.flatMap { rawStyle(in: $0) }
        if legacy == "faithful" || rawSession == "faithful" {
            defaults.set(Style.strict.rawValue, forKey: styleKey)
            store(.allOff, defaults)
        }
        let resolved = Style.stored(legacy, fallback: .polish)
        if let session {
            if rawSession == nil, legacy != nil {
                var s = session.session; s.style = resolved; session.session = s
            } else if rawSession == "faithful" {
                var s = session.session; s.style = .strict; session.session = s
            }
        }
        seedModelFlags(defaults, style: resolved)
        defaults.removeObject(forKey: styleKey)
    }

    /// The style as written in the shared session file, or nil when the file or key is absent.
    static func rawStyle(in store: SharedStore) -> String? {
        (try? Data(contentsOf: store.dir.appendingPathComponent("session.json")))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["style"] as? String
    }

    private static func value(_ flag: CleanupOptions.Flag, _ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: flag.defaultsKey) as? Bool ?? flag.fallback
    }
}

/// The single source of truth for the cleanup style: the App Group session, which the app UI, the keyboard and the live
/// pipeline all read and write. The five switches stay in UserDefaults (app-only) and are written through the same calls,
/// so the style and the switches a dictation uses never come from two different copies.
@MainActor
final class VoicePreference: ObservableObject {
    static let shared = VoicePreference(store: SharedStore(), defaults: .standard)

    @Published private(set) var style: Style
    private let store: SharedStore
    private let defaults: UserDefaults

    init(store: SharedStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        let stored = CleanupSettings.rawStyle(in: store).map { Style.stored($0) }
            ?? Style.stored(defaults.string(forKey: CleanupSettings.styleKey))
        // Every switch off means Word for word, whatever style an older build or another writer left behind.
        style = CleanupSettings.options(defaults).anyEnabled ? stored : .strict
    }

    var options: CleanupOptions { CleanupSettings.options(defaults) }
    /// Word for word: Natural with every switch off. The words stay as dictated and no cleanup runs.
    var isWordForWord: Bool { style == .strict && !options.anyEnabled }

    /// Picks a style. Polish and Professional over every switch off restore the standard edits; the style goes to the session.
    @discardableResult
    func select(_ style: Style) -> CleanupOptions {
        var o = options
        if style.needsModel, !o.anyEnabled { o = .standard }
        CleanupSettings.store(o, defaults)
        defaults.set(style.needsModel, forKey: CleanupOptions.Flag.polish.defaultsKey)
        defaults.set(style == .professional, forKey: CleanupOptions.Flag.professional.defaultsKey)
        write(style)
        return o
    }

    /// Word for word: every switch off and Natural, so the pipeline returns the words untouched.
    func selectWordForWord() {
        CleanupSettings.store(.allOff, defaults)
        defaults.set(false, forKey: CleanupOptions.Flag.polish.defaultsKey)
        defaults.set(false, forKey: CleanupOptions.Flag.professional.defaultsKey)
        write(.strict)
    }

    /// After a switch changes: with every switch off the style is Natural; a switch back on returns the stored Polish or
    /// Professional choice, as the Mac's `cleanupStyle` getter works it out from its stored flags. With no stored flags the
    /// current style stands (a fresh phone's Polish default).
    @discardableResult
    func switchesChanged(_ options: CleanupOptions) -> Style {
        CleanupSettings.store(options, defaults)
        CleanupSettings.seedModelFlags(defaults, style: style)
        let next: Style
        if !options.anyEnabled { next = .strict }
        else if let model = CleanupSettings.storedModelStyle(defaults) { next = model }
        else { next = style }
        write(next)
        return next
    }

    /// The keyboard writes the shared session directly; call when the app becomes active or a screen appears.
    func refresh() {
        if let raw = CleanupSettings.rawStyle(in: store) { set(Style.stored(raw)) }
    }

    private func set(_ s: Style) {
        if style != s { style = s }
    }

    private func write(_ s: Style) {
        var session = store.session
        if session.style != s || CleanupSettings.rawStyle(in: store) == nil {
            session.style = s
            store.session = session
        }
        set(s)
    }
}
