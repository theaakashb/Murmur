import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Processing routes: which transcriber and cleaner a dictation uses, what each one
// sends off this Mac, and the async glue between the providers and the controller.
// Foundation only, so app/check_routes.swift runs on Linux. Controller.swift keeps the AppKit
// calls (NSAlert, Keychain-backed store, NSSpellChecker) and only acts on these decisions.
//
// Rules enforced here:
// - No fallback. A Custom Provider route that fails or is not configured never runs the local model or
//   another provider; the session ends in the Error phase with its audio or raw text kept.
// - Each stage that sends data off this Mac is disclosed inline in Settings. A local model
//   server on a loopback address sends nothing off this Mac and needs none.
// - Messages are built from fixed strings and `ProviderError.userMessage`; they never contain a
//   key, a response body or transcript text.


enum TranscriptionRoute: String, CaseIterable, Sendable {
    /// Parakeet through the bundled ModelBench helper. The default.
    case local
    /// A custom OpenAI-compatible endpoint.
    case custom = "cloud"
}

/// The one place a Custom Provider transcriber is constructed: a user-configured OpenAI-compatible audio transcription
/// endpoint. Custom servers may not require a key.
func makeTranscriptionProvider(key: APIKey?, apiBaseURL: String, model: String) -> TranscriptionProvider? {
    let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return nil }
    return try? OpenAICompatibleTranscriptionProvider(baseURL: apiBaseURL, model: name, apiKey: key)
}

/// Where Natural, Polish and Professional run. Tidy runs the built-in rules on any of them. "local-rules" (Local rules) was removed:
/// a stored one loads as Tidy on the Local model (`Prefs.migrateLocalRulesRoute`).
enum CleanupChoice: String, CaseIterable, Identifiable, Sendable {
    /// The managed local model (LocalCleanup.swift): downloaded on request, runs on this Mac. The default.
    case localModel = "local-model"
    case customAPI = "custom-api"

    var id: String { rawValue }

    /// How Home and diagnostics name cleanup that runs no model (Tidy, or Natural off the Local model).
    static let rulesDisplayName = "Local rules (this Mac)"

    var displayName: String {
        switch self {
        case .localModel: return "Local model (this Mac)"
        case .customAPI: return "Custom Provider"
        }
    }

    /// ProcessingCoordinator's route: every choice goes through a provider (Tidy still runs only rules).
    var processingRoute: CleanupRoute { .custom }

    var providerID: ProviderID? {
        switch self {
        case .localModel: return .localModel
        case .customAPI: return .customAPI
        }
    }

    var credentialID: ProviderID? { self == .customAPI ? .customCleanup : providerID }
}

/// The one place a cleanup provider is constructed. Nil for invalid custom settings.
func makeCleanupProvider(_ choice: CleanupChoice, key: APIKey?, apiBaseURL: String, model: String, reasoningEffort: String = "") -> CleanupProvider? {
    switch choice {
    case .localModel: return LocalModelCleanupProvider()
    case .customAPI:
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var provider = try? OpenAICompatibleCleanupProvider(baseURL: apiBaseURL, model: name, apiKey: key)
        let effort = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
        provider?.reasoningEffort = effort.isEmpty ? nil : effort
        return provider
    }
}

extension Prefs {
    static let transcriptionRoute = Setting("transcriptionRoute", TranscriptionRoute.local)
    static let cleanupChoice = Setting("cleanupChoice", CleanupChoice.localModel)
    static let customAPIBaseURL = Setting("customAPIBaseURL", "")
    static let customTranscriptionAPIBaseURL = Setting("customTranscriptionAPIBaseURL", "")
    static let customAPIModel = Setting("customAPIModel", "")
    static let customTranscriptionModel = Setting("customTranscriptionModel", "")
    static let customAPIReasoningEffort = Setting("customAPIReasoningEffort", "low")
    /// The Local rules cleanup route was removed, since Tidy covers it. A stored Local rules route, none (Local rules was the
    /// default), or any value that is not a current route (a retired one such as `murmur-cloud` or `apple-intelligence` loaded
    /// as Local rules) becomes Tidy on the Local model, so Natural, Polish or Professional chosen later uses the model. Writes
    /// the result back, so it runs once.
    static func migrateLocalRulesRoute(in defaults: UserDefaults) {
        let key = cleanupChoice.key, stored = defaults.string(forKey: key)
        guard stored.flatMap(CleanupChoice.init(rawValue:)) == nil else { return }
        defaults[cleanupTidy] = true; defaults.set(CleanupChoice.localModel.rawValue, forKey: key)
    }
}

/// Route settings persisted in UserDefaults. Keys are never stored here (they live in the Keychain).
struct RouteSettings: Equatable, Sendable {
    /// Shown in the empty address and model fields. A custom provider has no default: nothing is sent until the user enters their own.
    static let placeholderAPIURL = "https://api.example.com/v1"
    static let placeholderModel = "model-name"

    var transcription: TranscriptionRoute = .local
    var cleanup: CleanupChoice = .localModel
    var customAPIBaseURL = ""
    var customTranscriptionAPIBaseURL = ""
    var customAPIModel = ""
    var customTranscriptionModel = ""
    /// Sent to the custom cleanup provider as `reasoning_effort`; empty sends none. Low measured about 80% fewer output
    /// tokens and half the latency on gpt-oss (Groq, November 2026).
    var customAPIReasoningEffort = "low"

    /// The endpoint setting a custom provider's key is bound to (customTranscription follows its own address, customCleanup the
    /// cleanup one); nil for providers whose key has no destination. Changing it requires saving the key again (`CustomAPIKeyBinding`).
    func apiBaseURL(for provider: ProviderID) -> String? {
        switch provider {
        case .customTranscription: return customTranscriptionAPIBaseURL
        case .customCleanup: return customAPIBaseURL
        default: return nil
        }
    }

    /// Migrates a removed Local rules route first (`Prefs.migrateLocalRulesRoute`), so the style loaded after it is Tidy.
    static func load(from defaults: UserDefaults) -> RouteSettings {
        Prefs.migrateLocalRulesRoute(in: defaults)
        return RouteSettings(transcription: defaults[Prefs.transcriptionRoute], cleanup: defaults[Prefs.cleanupChoice], customAPIBaseURL: defaults[Prefs.customAPIBaseURL],
                      customTranscriptionAPIBaseURL: defaults[Prefs.customTranscriptionAPIBaseURL], customAPIModel: defaults[Prefs.customAPIModel],
                      customTranscriptionModel: defaults[Prefs.customTranscriptionModel], customAPIReasoningEffort: defaults[Prefs.customAPIReasoningEffort])
    }

    func save(to defaults: UserDefaults) {
        defaults[Prefs.transcriptionRoute] = transcription; defaults[Prefs.cleanupChoice] = cleanup
        defaults[Prefs.customAPIBaseURL] = customAPIBaseURL; defaults[Prefs.customTranscriptionAPIBaseURL] = customTranscriptionAPIBaseURL
        defaults[Prefs.customAPIModel] = customAPIModel; defaults[Prefs.customTranscriptionModel] = customTranscriptionModel
        defaults[Prefs.customAPIReasoningEffort] = customAPIReasoningEffort
    }
}

/// Only the endpoint identifier lives in preferences; the secret stays in the Keychain.
enum CustomAPIKeyBinding {
    static let preference = "customAPIKeyEndpoint"
    static func preference(_ provider: ProviderID) -> String { provider == .customAPI ? preference : "\(preference).\(provider.rawValue)" }

    static func endpoint(_ raw: String) throws -> String {
        let url = try LocalEndpoint.normalize(raw)
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if components.port == (components.scheme == "https" ? 443 : 80) { components.port = nil }
        return components.string!
    }

    static func save(_ key: APIKey, at address: String, defaults: UserDefaults, credentials: CredentialStore, provider: ProviderID = .customAPI) throws {
        let destination = try endpoint(address)
        // Fail closed if replacing a key fails partway through: never keep the old binding.
        defaults.removeObject(forKey: preference(provider))
        try credentials.save(key, for: provider)
        defaults.set(destination, forKey: preference(provider))
    }

    static func read(at address: String, defaults: UserDefaults, credentials: CredentialStore, provider: ProviderID = .customAPI) throws -> APIKey? {
        guard credentials.exists(provider) else { return nil }
        guard defaults.string(forKey: preference(provider)) == (try endpoint(address)) else { throw CredentialError.destinationMismatch }
        return try credentials.read(provider)
    }

    /// The key for any provider: a custom provider's only through its bound endpoint, the others straight from the store.
    static func readKey(for provider: ProviderID, routes: RouteSettings, defaults: UserDefaults, credentials: CredentialStore) throws -> APIKey? {
        guard let address = routes.apiBaseURL(for: provider) else { return try credentials.read(provider) }
        return try read(at: address, defaults: defaults, credentials: credentials, provider: provider)
    }

    /// True when the saved key is bound to a different endpoint than `address`, so it must be saved again.
    static func needsConfirmation(at address: String, defaults: UserDefaults, provider: ProviderID = .customAPI) -> Bool {
        guard let destination = try? endpoint(address) else { return false }
        return defaults.string(forKey: preference(provider)) != destination
    }

    /// Forgets the endpoint a key was bound to (the key itself is deleted through the store).
    static func clear(defaults: UserDefaults, provider: ProviderID = .customAPI) { defaults.removeObject(forKey: preference(provider)) }
}


/// What a dictation would use with these settings and keys, decided before recording starts.
struct RoutePlan {
    /// Nil means local transcription (Parakeet).
    let transcriber: TranscriptionProvider?
    /// Nil means the local rule cleaner, or cleanup that sends nothing (all options off).
    let cleaner: CleanupProvider?
    /// Why a dictation cannot start on this route, or nil. Never triggers a fallback.
    let refusal: String?
    /// Stages whose data leaves this Mac, in transcription-then-cleanup order.
    let stages: [DataDisclosure]

    var usesLocalModel: Bool { transcriber == nil && refusal == nil }

    /// `cleanupSendsText` is false when every cleanup option is off: the provider is not called
    /// then, so nothing is sent and no key is needed.
    static func make(_ settings: RouteSettings, cleanupSendsText: Bool, key: (ProviderID) -> APIKey?) -> RoutePlan {
        var stages: [DataDisclosure] = []
        var refusal: String?
        var transcriber: TranscriptionProvider?
        switch settings.transcription {
        case .local: break
        case .custom:
            transcriber = makeTranscriptionProvider(key: key(.customTranscription), apiBaseURL: settings.customTranscriptionAPIBaseURL, model: settings.customTranscriptionModel)
            if transcriber == nil { refusal = ProviderError.invalidConfiguration(.customAPI).userMessage }
            if let disclosure = transcriber?.disclosure, !disclosure.staysOnThisMac { stages.append(disclosure) }
        }
        var cleaner: CleanupProvider?
        if cleanupSendsText, let provider = settings.cleanup.providerID {
            let storedKey = settings.cleanup == .localModel ? nil : key(settings.cleanup.credentialID ?? provider)
            cleaner = makeCleanupProvider(settings.cleanup, key: storedKey, apiBaseURL: settings.customAPIBaseURL, model: settings.customAPIModel, reasoningEffort: settings.customAPIReasoningEffort)
            if cleaner == nil, refusal == nil { refusal = ProviderError.invalidConfiguration(provider).userMessage }
            if let disclosure = cleaner?.disclosure, !disclosure.staysOnThisMac { stages.append(disclosure) }
        }
        return RoutePlan(transcriber: transcriber, cleaner: cleaner, refusal: refusal, stages: stages)
    }
}



enum ProviderTranscriptionOutcome: Equatable, Sendable {
    case transcript(String)
    /// Silence was skipped before sending (`skipped`), or the provider heard nothing.
    case noSpeech(skipped: Bool)
    /// `message` is safe to show; `keepAudio` follows the provider error's disposition.
    case failed(message: String, keepAudio: Bool)
    case cancelled
}

/// What the pre-check and transcriber saw, kept in the History entry (never logged).
struct ProviderTranscriptionDetail: Sendable, Equatable {
    var clipSeconds: Double? = nil
    var peakP50: Float? = nil, peakP90: Float? = nil
    /// The pre-check's level (second-highest 100 ms peak); nil when the audio was not decoded.
    var silencePeak: Float? = nil
    /// `.unchecked` when the audio was not decoded (no level).
    var precheck = Precheck.unchecked
    var segments: [TranscriptSegment]? = nil
    /// Why the outcome was no speech.
    var noSpeechReason: NoSpeechReason? = nil

    /// Content-free line for the unified log: reason, clip loudness and pre-check level, segment scores. Never text.
    var noSpeechLogLine: String {
        func f(_ value: Float?) -> String { value.map { String(format: "%.4f", $0) } ?? "-" }
        let scores = (segments ?? []).compactMap(\.avgLogprob)
        let range = scores.isEmpty ? "-" : String(format: "%.2f/%.2f", scores.min()!, scores.max()!)
        return "no-speech reason=\(noSpeechReason?.rawValue ?? "unknown") clip=\(clipSeconds.map { String(format: "%.2f", $0) } ?? "-") p50=\(f(peakP50)) p90=\(f(peakP90)) "
            + "silence=\(f(silencePeak))/\(f(silencePeak == nil ? nil : AudioFormat.silencePeak)) segments=\(segments?.count ?? 0) logprob-min-max=\(range)"
    }
}

enum ProviderTranscription {
    static let unreadableAudio = "The recording could not be read."
    static let unknownFailure = "Cloud transcription failed."

    /// Reads the recording off the main thread and runs the provider.
    static func run(provider: TranscriptionProvider, audioFile: URL) async -> ProviderTranscriptionOutcome {
        await runDetailed(provider: provider, audioFile: audioFile).outcome
    }

    static func runDetailed(provider: TranscriptionProvider, audioFile: URL, languages: DictationLanguages = .english, vocabulary: [String] = []) async -> (outcome: ProviderTranscriptionOutcome, detail: ProviderTranscriptionDetail) {
        guard let data = try? Data(contentsOf: audioFile) else { return (.failed(message: unreadableAudio, keepAudio: true), ProviderTranscriptionDetail()) }
        return await runDetailed(provider: provider, audioData: data, languages: languages, vocabulary: vocabulary)
    }

    /// One provider call at most: silence pre-check, then one request, no retry, no fallback.
    /// No free-form prompt is ever attached; `vocabulary` (preferred spellings) reaches only a provider with a
    /// documented vocabulary field (VOCABULARY.md).
    /// The detail (clip loudness, pre-check, segments) is for History; it never changes the outcome.
    static func runDetailed(provider: TranscriptionProvider, audioData: Data, languages: DictationLanguages = .english, vocabulary: [String] = []) async -> (outcome: ProviderTranscriptionOutcome, detail: ProviderTranscriptionDetail) {
        var prepared = UploadAudio.prepare(audioData, language: languages.uploadLanguage)
        prepared.payload.vocabulary = vocabulary
        var detail = ProviderTranscriptionDetail(clipSeconds: prepared.duration, silencePeak: prepared.peak)
        if let peaks = prepared.payload.levels.flatMap(OpenAITranscriptionFormat.peakPercentiles) { detail.peakP50 = peaks.p50; detail.peakP90 = peaks.p90 }
        if let peak = prepared.peak {
            if provider.shouldSkip(peakLevel: peak, durationSeconds: prepared.duration) { detail.precheck = .skipped; detail.noSpeechReason = .precheck; return (.noSpeech(skipped: true), detail) }
            detail.precheck = .passed
        }
        if Task.isCancelled { return (.cancelled, detail) }
        do {
            let result = try await provider.transcribeDetailed(prepared.payload)
            let text = result.text
            detail.segments = result.segments; detail.noSpeechReason = result.noSpeechReason
            if Task.isCancelled { return (.cancelled, detail) }
            // A transcript of only punctuation (" .") is silence too: nothing is pasted.
            if !text.contains(where: { $0.isLetter || $0.isNumber }) {
                detail.noSpeechReason = detail.noSpeechReason ?? (!text.isEmpty ? .punctuationOnly : .empty)
                return (.noSpeech(skipped: false), detail)
            }
            return (.transcript(text), detail)
        } catch let error as ProviderError {
            if error == .cancelled || Task.isCancelled { return (.cancelled, detail) }
            return (.failed(message: error.userMessage, keepAudio: error.disposition != .discard), detail)
        } catch {
            if Task.isCancelled { return (.cancelled, detail) }
            return (.failed(message: unknownFailure, keepAudio: true), detail)
        }
    }

    /// Text for the Error phase.
    static func message(_ outcome: ProviderTranscriptionOutcome) -> String? {
        switch outcome {
        case .transcript: return nil
        case .noSpeech: return "No speech was detected. Check your microphone and try again."
        case .failed(let message, let keepAudio): return keepAudio ? message + " Audio is saved for retry for up to \(RetryWindow.text)." : message
        case .cancelled: return "Canceled. The recording was deleted."
        }
    }
}


/// Runs one async request at a time for the controller. Main actor only. `cancel()` cancels the
/// Task (which cancels the HTTP request) and guarantees `deliver` is never called for it, even
/// if the work had already finished and was waiting for the main actor.
@MainActor final class ProviderRequest {
    private var task: Task<Void, Never>?
    private var token = UUID()

    var isActive: Bool { task != nil }

    func start<T>(_ work: @escaping @MainActor () async -> T, deliver: @escaping @MainActor (T) -> Void) {
        cancel()
        let current = UUID()
        token = current
        task = Task { @MainActor [weak self] in
            let value = await work()
            guard let self, self.token == current, !Task.isCancelled else { return }
            self.task = nil
            deliver(value)
        }
    }

    func cancel() {
        token = UUID()
        task?.cancel()
        task = nil
    }
}
