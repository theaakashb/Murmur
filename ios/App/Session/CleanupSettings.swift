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
    /// Set once the Polish and Professional flags have been seeded from the style, so later launches never seed again.
    static let modelFlagsSeededKey = "cleanupModelFlagsSeeded"

    /// The five switches; the style decides Polish and Professional (see `DictationCleanup.settings`).
    static func options(_ defaults: UserDefaults = .standard) -> CleanupOptions {
        CleanupOptions(fillers: value(.fillers, defaults), corrections: value(.corrections, defaults), lists: value(.lists, defaults),
                       punctuation: value(.punctuation, defaults), spoken: value(.spoken, defaults))
    }
    static func store(_ options: CleanupOptions, _ defaults: UserDefaults = .standard) {
        for flag in CleanupOptions.Flag.toggles { defaults.set(options[keyPath: flag.path], forKey: flag.defaultsKey) }
    }

    /// Phones upgraded from builds that never stored the Polish and Professional flags: store the flags of the style once
    /// so a later all-off and one switch back on returns to it, as on the Mac. A stored choice or an earlier seeding is
    /// never overridden, so a Natural phone never picks up a Polish fallback on a later launch.
    static func seedModelFlags(_ defaults: UserDefaults = .standard, style: Style) {
        guard !defaults.bool(forKey: modelFlagsSeededKey) else { return }
        defaults.set(true, forKey: modelFlagsSeededKey)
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
    /// Otherwise a style stored by an older build seeds the shared session when the session has none or only the encoded
    /// default polish, which upgraders already have because `persist()` wrote the whole state. A non-default choice in the
    /// session wins. The legacy key is removed afterwards, leaving the session as the single source of the style.
    static func migrate(_ defaults: UserDefaults = .standard, session: SharedStore? = nil) {
        let legacy = defaults.string(forKey: styleKey)
        let rawSession = session.flatMap { rawStyle(in: $0) }
        if legacy == "faithful" || rawSession == "faithful" {
            defaults.set(Style.strict.rawValue, forKey: styleKey)
            store(.allOff, defaults)
        }
        let legacyStyle = legacy.map { Style.stored($0) }
        let sessionStyle = rawSession.map { Style.stored($0) }
        let resolved: Style
        if let sessionStyle, sessionStyle != .polish { resolved = sessionStyle }
        else if let legacyStyle { resolved = legacyStyle }
        else { resolved = sessionStyle ?? .polish }
        if let session, rawSession != nil || legacy != nil, rawSession != resolved.rawValue {
            var s = session.session; s.style = resolved; session.session = s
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
        let normalized = Self.normalized(stored, defaults: defaults)
        style = normalized
        // Every switch off is Word for word in the session too, so the keyboard and pipeline agree.
        if normalized != stored || CleanupSettings.rawStyle(in: store) != nil { write(normalized) }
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
    /// Normalizes every switch off to Word for word and persists it, so the app, Settings, keyboard and pipeline agree.
    func refresh() {
        let raw = CleanupSettings.rawStyle(in: store).map { Style.stored($0) } ?? style
        write(Self.normalized(raw, defaults: defaults))
    }

    /// Every switch off means Word for word, whatever style an older build or another writer left behind.
    private static func normalized(_ style: Style, defaults: UserDefaults) -> Style {
        CleanupSettings.options(defaults).anyEnabled ? style : .strict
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
