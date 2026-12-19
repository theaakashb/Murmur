import Foundation

extension CleanupOptions.Flag {
    /// The Mac's stored key for each switch; read by the one-off migration off the retired switches.
    var defaultsKey: String {
        switch self {
        case .fillers: "cleanupFillers"; case .corrections: "cleanupCorrections"; case .lists: "cleanupLists"; case .punctuation: "cleanupPunctuation"
        case .polish: "cleanupPolish"; case .professional: "cleanupProfessional"; case .spoken: "cleanupSpokenCommands"
        }
    }
}

/// The iPhone's cleanup styles and their wording. The Mac's `CleanupStyle` (compiled in from `../app/`) carries the
/// labels and help text for the three shared styles; Tidy is iPhone-only: the reintroduced faithful mode, every
/// rule on through the local rules alone, never the cleanup model.
extension Style {
    var cleanupStyle: CleanupStyle? {
        switch self { case .tidy: nil; case .strict: .strict; case .polish: .polish; case .professional: .professional }
    }
    var label: String { cleanupStyle?.label ?? "Tidy" }
    var help: String {
        cleanupStyle?.help
            ?? "Removes fillers, fixes punctuation and applies spoken corrections and commands, without the cleanup model: “Let’s meet Thursday at the cafe.”"
    }
    /// On iPhone every style except Tidy uses the cleanup model (Natural is one guarded model pass).
    var needsModel: Bool { self != .tidy }
    /// A stored style: a removed `faithful` becomes Tidy, its closest replacement; a missing or unknown value falls back to Polish.
    static func stored(_ raw: String?, fallback: Style = .polish) -> Style {
        guard let raw else { return fallback }
        if raw == "faithful" { return .tidy }
        return Style(rawValue: raw) ?? fallback
    }
}

/// The Mac's five cleanup switches are gone from the iPhone: each style carries its own edits (see
/// `DictationCleanup.settings`), and the style lives in the shared session (`VoicePreference`), which the app,
/// the keyboard and the live pipeline all read and write.
enum CleanupSettings {
    /// The old app-only style key, read once by `migrate` and removed afterwards so the session is the only copy.
    static let styleKey = "style"

    /// The style the phone lands on now that the switches are gone: a stored `faithful`, or the old
    /// every-switch-off Word-for-word state, becomes Tidy; every other stored style stands exactly as it was.
    /// Old switch values are otherwise ignored. The session's encoded default polish gives way to a non-default
    /// legacy choice, as in the earlier migration.
    static func resolvedStyle(sessionStyle: Style?, legacy: String?, defaults: UserDefaults) -> Style {
        if sessionStyle == .tidy || legacy == "faithful" { return .tidy }
        let legacyStyle = legacy.map { Style.stored($0) }
        var chosen = sessionStyle ?? legacyStyle ?? .polish
        if sessionStyle == .polish, let legacyStyle, legacyStyle != .polish { chosen = legacyStyle }
        if chosen == .strict || (sessionStyle == nil && legacyStyle == nil), switchesWereAllOff(defaults) { return .tidy }
        return chosen
    }

    /// Whether an earlier build left every cleanup switch off: the old Word for word state, whatever style encoded it.
    private static func switchesWereAllOff(_ defaults: UserDefaults) -> Bool {
        let allStored = CleanupOptions.Flag.toggles.allSatisfy { defaults.object(forKey: $0.defaultsKey) != nil }
        guard allStored else { return false }
        return CleanupOptions.Flag.toggles.allSatisfy { !(defaults.object(forKey: $0.defaultsKey) as? Bool ?? true) }
    }

    /// Retires the pre-switches state into the session: resolves the style (see `resolvedStyle`), writes it when the
    /// session has a style, a legacy key named one, or the switches alone said Tidy (they are deleted next, so the
    /// choice would otherwise be lost), then clears the legacy key and the old switch keys so later passes see a
    /// clean state.
    static func migrate(_ defaults: UserDefaults = .standard, session: SharedStore? = nil) {
        let legacy = defaults.string(forKey: styleKey)
        let rawSession = session.flatMap { rawStyle(in: $0) }
        let resolved = resolvedStyle(sessionStyle: rawSession.map { Style.stored($0) }, legacy: legacy, defaults: defaults)
        if let session, rawSession != nil || legacy != nil || resolved == .tidy, rawSession != resolved.rawValue {
            var s = session.session; s.style = resolved; session.session = s
        }
        for flag in CleanupOptions.Flag.toggles { defaults.removeObject(forKey: flag.defaultsKey) }
        for key in [CleanupOptions.Flag.polish.defaultsKey, CleanupOptions.Flag.professional.defaultsKey, "cleanupModelFlagsSeeded"] {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: styleKey)
    }

    /// The style as written in the shared session file, or nil when the file or key is absent.
    static func rawStyle(in store: SharedStore) -> String? {
        (try? Data(contentsOf: store.dir.appendingPathComponent("session.json")))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["style"] as? String
    }
}

/// The single source of truth for the cleanup style: the App Group session, which the app UI, the keyboard and the
/// live pipeline all read and write. The keyboard chip writes the style here directly; a pick persists at once.
@MainActor
final class VoicePreference: ObservableObject {
    static let shared = VoicePreference(store: SharedStore(), defaults: .standard)

    @Published private(set) var style: Style
    private let store: SharedStore
    private let defaults: UserDefaults
    /// A phone that cannot run the cleanup model lands on Tidy and stays there.
    private let cleanupSupported: Bool

    init(store: SharedStore, defaults: UserDefaults = .standard, cleanupSupported: Bool = CleanupModelSupport.isSupported) {
        self.store = store
        self.defaults = defaults
        self.cleanupSupported = cleanupSupported
        let sessionStyle = CleanupSettings.rawStyle(in: store).map { Style.stored($0) }
        let legacy = defaults.string(forKey: CleanupSettings.styleKey)
        let resolved = cleanupSupported ? CleanupSettings.resolvedStyle(sessionStyle: sessionStyle, legacy: legacy, defaults: defaults) : .tidy
        style = resolved
        if resolved != (sessionStyle ?? legacy.map { Style.stored($0) }) || sessionStyle != nil { write(resolved) }
    }

    /// Picks a style; the style goes to the session, which the keyboard and the pipeline read directly.
    /// On a phone that cannot run the cleanup model the pick is Tidy.
    @discardableResult
    func select(_ style: Style) -> Style {
        let picked = cleanupSupported ? style : .tidy
        write(picked)
        return picked
    }

    /// The keyboard writes the shared session directly; call when the app becomes active or a screen appears.
    /// A pick made on the chip persists: nothing is normalized away, except on a phone that cannot run the model.
    func refresh() {
        let raw = CleanupSettings.rawStyle(in: store).map { Style.stored($0) } ?? style
        write(cleanupSupported ? raw : .tidy)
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
