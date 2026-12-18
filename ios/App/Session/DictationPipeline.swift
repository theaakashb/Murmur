import Foundation

/// Seam between the listening session and the engines (Parakeet + cleanup). Another module supplies the implementation.
protocol DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult
    /// Called when a dictation starts, so the models load while the user talks.
    func warm(style: Style) async
    /// Frees the speech model under critical memory pressure; the next dictation reloads it.
    func unloadSpeech() async
}
extension DictationPipeline {
    func warm(style: Style) async {}
    func unloadSpeech() async {}
}

/// Settable holder; the app sets `current` once the engines are ready.
enum DictationPipelines {
    static var current: DictationPipeline? = LocalDictationPipeline()
}

actor LocalDictationPipeline: DictationPipeline {
    private let transcriber = ParakeetTranscriber()
    private var loading: Task<Void, Error>?

    private func ready() async throws {
        if loading == nil { loading = Task { try await transcriber.load() } }
        do { try await loading?.value } catch { loading = nil; throw error }
    }
    func warm(style: Style) async { try? await ready(); await DictationCleanup.shared.warm(style: style) }
    func unloadSpeech() async {
        loading?.cancel()
        loading = nil
        transcriber.unload()
    }

    func run(samples: [Float], style: Style) async throws -> DictationResult {
        try await ready()
        let raw = try await transcriber.transcribe(samples)
        let prepared = try await MainActor.run { try PhoneDictionary.shared.apply(raw) }
        let cleaned = try await DictationCleanup.shared.cleanup(raw: prepared, style: style)
        return DictationResult(raw: raw, cleaned: cleaned, style: style)
    }
}
