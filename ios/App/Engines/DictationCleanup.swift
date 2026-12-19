import Foundation

/// The Mac's local-model route (Processing.providerClean) for the phone: Murmur Cleanup 1.2B on CPU, every output judged by CleanupPipeline.judge,
/// the model's punctuation on the local rules when its words are rejected, and the local rules alone when the model fails.
/// Named apart from the Mac's `CleanupPipeline`, which this compiles in and calls.
actor DictationCleanup {
    static let shared = DictationCleanup(cleaner: LlamaCleaner(), modelURL: { ModelStore.shared.localURL(.murmurCleanupQ8) })

    private static let punctuationOnly = CleanupOptions(fillers: false, corrections: false, lists: false, punctuation: true)
    private let cleaner: CleanupEngine
    private let modelURL: () -> URL?
    private let storedOptions: () -> CleanupOptions?
    private let modelSupported: () -> Bool
    private var loading: Task<Void, Error>?
    /// Dictionary terms the guard may respell to, and the model's `[vocab:]` line.
    var terms: [String] = []

    init(cleaner: CleanupEngine, modelURL: @escaping () -> URL?, options: @escaping () -> CleanupOptions? = { nil },
         supported: @escaping () -> Bool = { CleanupModelSupport.isSupported }) {
        self.cleaner = cleaner; self.modelURL = modelURL; self.storedOptions = options; self.modelSupported = supported
    }

    /// The iPhone's styles carry their own edits (the switches are gone): every style runs the standard edits.
    /// Natural (`.strict`) is one Polish model pass held to the full guard; Polish and Professional are trusted
    /// (malfunction checks only), as on the Mac. Tidy never reaches the model at all (see `cleanup`).
    static func settings(_ style: Style, options: CleanupOptions?) -> (options: CleanupOptions, trusted: Bool) {
        var o = options ?? .standard
        switch style {
        case .tidy:
            return (o, false)
        case .strict:
            if o.anyEnabled { o.polish = true }
            o.professional = false
            return (o, false)
        case .polish:
            o.polish = true; o.professional = false
            return (o, true)
        case .professional:
            o.polish = true; o.professional = true
            return (o, true)
        }
    }

    /// Tidy is the local rules alone with every rule on: the cleanup model is never loaded, present or not.
    /// For the other styles, when the model is missing or cannot load, the local rules alone clean the text
    /// instead of failing the dictation. A phone that cannot run the cleanup model never looks for or loads it.
    func cleanup(raw: String, style: Style, options: CleanupOptions? = nil) async throws -> String {
        if style == .tidy || !modelSupported() {
            let o = style == .tidy ? (options ?? .standard) : Self.settings(style, options: options ?? storedOptions()).options
            return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? raw : Self.localOnly(raw, terms: terms, options: o)
        }
        let (options, trusted) = Self.settings(style, options: options ?? storedOptions())
        if !options.anyEnabled || raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return raw }
        guard let url = modelURL() else { return Self.localOnly(raw, terms: terms, options: options) }
        do { try await ready(url) } catch { return Self.localOnly(raw, terms: terms, options: options) }
        var parts: [String] = []
        for section in CleanupSections.split(raw, target: 150, keepingCorrectionsAttached: true) {
            let text = await clean(section, style: style, options: options, trusted: trusted)
            if !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: " ")
    }

    /// The local rules over the same sections, used when the cleanup model is unavailable.
    private static func localOnly(_ raw: String, terms: [String], options: CleanupOptions) -> String {
        var parts: [String] = []
        for section in CleanupSections.split(raw, target: 150, keepingCorrectionsAttached: true) {
            let text = localRules(section, terms: terms, options: options).text
            if !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: " ")
    }

    /// Loads the cleanup model on CPU when it is present and this phone can run it; false when it is missing, unsupported or cannot load, so the guide's previews can fall back to the local rules.
    func prepareModel() async -> Bool {
        guard modelSupported(), let url = modelURL() else { return false }
        do { try await ready(url); return true } catch { return false }
    }

    func unload() { cleaner.unload(); loading = nil }

    private func ready(_ url: URL) async throws {
        if loading == nil { loading = Task { try await cleaner.load(model: url, gpuLayers: 0) } }
        do { try await loading?.value } catch { loading = nil; throw error }
    }
    /// Loads the cleanup model ahead of the first cleanup, when this style uses it. Tidy never does, and neither does a phone that cannot run the model.
    func warm(style: Style, options: CleanupOptions? = nil) async {
        if style != .tidy, modelSupported(), let url = modelURL() { try? await ready(url) }
    }

    private func clean(_ section: String, style: Style, options: CleanupOptions, trusted: Bool) async -> String {
        let sent = options.professional && options.corrections ? CleanupGuard.applyCommaFreeCorrections(section) : section
        let output: String
        do { output = try await cleaner.clean(sent, style: style).0 } catch { return Self.localRules(section, terms: terms, options: options).text }
        switch CleanupPipeline.judge(raw: section, cleaned: output, options: options, trusted: trusted, checksProfessional: true, allowedTerms: terms, soundsLike: DictionaryStore.soundsLike) {
        case .cleaned(let text), .unchanged(let text): return text
        case .rejected: break
        }
        // Transfer punctuation onto the full local cleanup, so rejecting the model's rewrite never skips the enabled local operations.
        // Only when that switch is on, as on the Mac (Processing.providerClean).
        let fallback = Self.localRules(section, terms: terms, options: options).text
        if options.punctuation, let words = CleanupPipeline.punctuated(raw: fallback, cleaned: output, terms: terms),
           case .cleaned(let text) = CleanupPipeline.judge(raw: fallback, cleaned: words, options: Self.punctuationOnly, allowedTerms: terms) { return text }
        return fallback
    }

    /// Every enabled local operation, guarded (Processing.localRules): nil `reason` means the rules passed; otherwise `text` has only spoken commands and "instead" corrections applied.
    static func localRules(_ text: String, terms: [String], options: CleanupOptions) -> (text: String, reason: CleanupFailureReason?) {
        var options = options
        let text = options.corrections && options.polish ? RuleCleaner.applyInsteadCorrections(options.spoken ? RuleCleaner.spokenCommands(text) : text) : text
        options.polish = false // Broader AI grammar and phrasing edits have no local fallback.
        options.professional = false
        switch CleanupPipeline.process(raw: text, options: options, cleaner: RuleCleaner(), allowedTerms: terms) {
        case .cleaned(let cleaned), .unchanged(let cleaned): return (cleaned, nil)
        case .rejected(let reason): return (text, reason)
        }
    }
}
