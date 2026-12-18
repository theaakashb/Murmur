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
        guard storedStyle == "faithful" || sessionStyle == "faithful" else { return }
        defaults.set(Style.strict.rawValue, forKey: styleKey)
        store(.allOff, defaults)
    }

    /// Choosing a style. Polish and Professional over every switch off restore the standard edits, as on the Mac.
    @discardableResult static func select(_ style: Style, _ defaults: UserDefaults = .standard) -> CleanupOptions {
        var o = options(defaults)
        if style.needsModel, !o.anyEnabled { o = .standard }
        store(o, defaults)
        defaults.set(style.rawValue, forKey: styleKey)
        return o
    }

    /// After a switch changes: with every switch off the style is Natural, as on the Mac.
    static func switchesChanged(_ options: CleanupOptions, _ defaults: UserDefaults = .standard) -> Style {
        store(options, defaults)
        if !options.anyEnabled { defaults.set(Style.strict.rawValue, forKey: styleKey); return .strict }
        return style(defaults)
    }

    private static func value(_ flag: CleanupOptions.Flag, _ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: flag.defaultsKey) as? Bool ?? flag.fallback
    }
}
