import Foundation

enum DictationCleanupError: Error { case modelMissing }

/// The Mac's local-model route (Processing.providerClean) for the phone: Murmur Cleanup 1.2B on CPU, every output judged by CleanupPipeline.judge,
/// the model's punctuation on the local rules when its words are rejected, and the local rules alone when the model fails.
/// Named apart from the Mac's `CleanupPipeline`, which this compiles in and calls.
actor DictationCleanup {
    static let shared = DictationCleanup(cleaner: LlamaCleaner(), modelURL: { ModelStore.shared.localURL(.murmurCleanupQ8) })

    private static let punctuationOnly = CleanupOptions(fillers: false, corrections: false, lists: false, punctuation: true)
    private let cleaner: CleanupEngine
    private let modelURL: () -> URL?
    private var loading: Task<Void, Error>?
    /// Dictionary terms the guard may respell to, and the model's `[vocab:]` line.
    var terms: [String] = []

    init(cleaner: CleanupEngine, modelURL: @escaping () -> URL?) { self.cleaner = cleaner; self.modelURL = modelURL }

    /// Faithful leaves the words alone. Natural (`.strict`) is one Polish model pass held to the full guard; Polish and Professional are trusted (malfunction checks only), as on the Mac.
    static func settings(_ style: Style) -> (options: CleanupOptions, trusted: Bool) {
        switch style {
        case .faithful: (.faithful, false)
        case .strict: (CleanupOptions(punctuation: true, polish: true, spoken: true), false)
        case .polish: (CleanupOptions(punctuation: true, polish: true, spoken: true), true)
        case .professional: (CleanupOptions(punctuation: true, professional: true, spoken: true), true)
        }
    }

    func cleanup(raw: String, style: Style) async throws -> String {
        let (options, trusted) = Self.settings(style)
        if !options.anyEnabled || raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return raw }
        guard let url = modelURL() else { throw DictationCleanupError.modelMissing }
        try await ready(url)
        var parts: [String] = []
        for section in CleanupSections.split(raw, target: 150, keepingCorrectionsAttached: true) {
            let text = await clean(section, style: style, options: options, trusted: trusted)
            if !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: " ")
    }

    func unload() { cleaner.unload(); loading = nil }

    private func ready(_ url: URL) async throws {
        if loading == nil { loading = Task { try await cleaner.load(model: url, gpuLayers: 0) } }
        do { try await loading?.value } catch { loading = nil; throw error }
    }
    /// Loads the cleanup model ahead of the first cleanup, when this style uses it.
    func warm(style: Style) async {
        if Self.settings(style).options.anyEnabled, let url = modelURL() { try? await ready(url) }
    }

    private func clean(_ section: String, style: Style, options: CleanupOptions, trusted: Bool) async -> String {
        let sent = options.professional && options.corrections ? CleanupGuard.applyCommaFreeCorrections(section) : section
        let output: String
        do { output = try await cleaner.clean(sent, style: style).0 } catch { return Self.localRules(section, terms: terms, options: options).text }
        switch CleanupPipeline.judge(raw: section, cleaned: output, options: options, trusted: trusted, allowedTerms: terms) {
        case .cleaned(let text), .unchanged(let text): return text
        case .rejected: break
        }
        // Transfer punctuation onto the full local cleanup, so rejecting the model's rewrite never skips the enabled local operations.
        let fallback = Self.localRules(section, terms: terms, options: options).text
        if let words = CleanupPipeline.punctuated(raw: fallback, cleaned: output, terms: terms),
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
