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

/// iPhone cleanup preferences: the five switches are stored like the Mac's; the style is the existing "style" key.
enum CleanupSettings {
    static let styleKey = "style"

    /// The five switches; the style decides Polish and Professional (see `DictationCleanup.settings`).
    static func options(_ defaults: UserDefaults = .standard) -> CleanupOptions {
        CleanupOptions(fillers: value(.fillers, defaults), corrections: value(.corrections, defaults), lists: value(.lists, defaults),
                       punctuation: value(.punctuation, defaults), spoken: value(.spoken, defaults))
    }
    static func store(_ options: CleanupOptions, _ defaults: UserDefaults = .standard) {
        for flag in CleanupOptions.Flag.toggles { defaults.set(options[keyPath: flag.path], forKey: flag.defaultsKey) }
    }
    static func style(_ defaults: UserDefaults = .standard) -> Style { Style.stored(defaults.string(forKey: styleKey)) }

    /// A phone that had Faithful selected (in Settings or on the keyboard) keeps its words as said: Natural with every switch off.
    /// Reads the stored style and, when given, the App Group session file's raw style before it is decoded.
    static func migrate(_ defaults: UserDefaults = .standard, sessionFile: URL? = nil) {
        let storedStyle = defaults.string(forKey: styleKey)
        let sessionStyle = sessionFile.flatMap { url in
            (try? Data(contentsOf: url)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["style"] as? String
        }
        if storedStyle == "faithful" || sessionStyle == "faithful" {
            defaults.set(Style.strict.rawValue, forKey: styleKey)
            store(.allOff, defaults)
        }
        seedModelFlags(defaults)
    }

    /// Phones upgraded from builds that never stored the Polish and Professional flags: store the flags of the stored
    /// style so a later all-off and one switch back on returns to it, as on the Mac.
    private static func seedModelFlags(_ defaults: UserDefaults) {
        let polish = CleanupOptions.Flag.polish.defaultsKey, professional = CleanupOptions.Flag.professional.defaultsKey
        guard defaults.object(forKey: polish) == nil, defaults.object(forKey: professional) == nil else { return }
        let style = self.style(defaults)
        guard style.needsModel else { return }
        defaults.set(style == .polish, forKey: polish)
        defaults.set(style == .professional, forKey: professional)
    }

    /// Choosing a style. Polish and Professional over every switch off restore the standard edits, as on the Mac.
    /// The Polish and Professional flags are stored like the Mac's, so a later all-off and one switch back on returns to the chosen style.
    @discardableResult static func select(_ style: Style, _ defaults: UserDefaults = .standard) -> CleanupOptions {
        var o = options(defaults)
        if style.needsModel, !o.anyEnabled { o = .standard }
        store(o, defaults)
        defaults.set(style.rawValue, forKey: styleKey)
        defaults.set(style.needsModel, forKey: CleanupOptions.Flag.polish.defaultsKey)
        defaults.set(style == .professional, forKey: CleanupOptions.Flag.professional.defaultsKey)
        return o
    }

    /// After a switch changes: with every switch off the style is Natural; a switch back on returns the stored Polish or
    /// Professional choice, as the Mac's `cleanupStyle` getter works it out from its stored flags. With no stored flags the
    /// stored style stands (a fresh phone's Polish default).
    static func switchesChanged(_ options: CleanupOptions, _ defaults: UserDefaults = .standard) -> Style {
        store(options, defaults)
        seedModelFlags(defaults)
        if !options.anyEnabled { defaults.set(Style.strict.rawValue, forKey: styleKey); return .strict }
        let style = storedModelStyle(defaults) ?? self.style(defaults)
        defaults.set(style.rawValue, forKey: styleKey)
        return style
    }

    /// The stored Polish and Professional flags as a style, or nil when neither flag was ever stored.
    private static func storedModelStyle(_ defaults: UserDefaults) -> Style? {
        let polish = CleanupOptions.Flag.polish.defaultsKey, professional = CleanupOptions.Flag.professional.defaultsKey
        guard defaults.object(forKey: polish) != nil || defaults.object(forKey: professional) != nil else { return nil }
        return defaults.bool(forKey: professional) ? .professional : defaults.bool(forKey: polish) ? .polish : .strict
    }

    private static func value(_ flag: CleanupOptions.Flag, _ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: flag.defaultsKey) as? Bool ?? flag.fallback
    }
}
