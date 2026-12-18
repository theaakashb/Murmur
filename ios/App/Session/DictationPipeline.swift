import Foundation

/// Seam between the listening session and the engines (Parakeet + cleanup). Another module supplies the implementation.
protocol DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult
    /// Called when a dictation starts, so the models load while the user talks.
    func warm(style: Style) async
}
extension DictationPipeline {
    func warm(style: Style) async {}
}

/// Settable holder; the app sets `current` once the engines are ready.
enum DictationPipelines {
    static var current: DictationPipeline? = LocalDictationPipeline()
}

actor LocalDictationPipeline: DictationPipeline {
    /// The same shared loader the guide records with.
    let speech: SpeechModel
    private let cleanup: DictationCleanup

    init(speech: SpeechModel = .shared, cleanup: DictationCleanup = .shared) {
        self.speech = speech
        self.cleanup = cleanup
    }

    func warm(style: Style) async {
        try? await speech.prepare()
        await cleanup.warm(style: style)
    }

    func run(samples: [Float], style: Style) async throws -> DictationResult {
        let raw = try await speech.transcribe(samples)
        let prepared = try await MainActor.run { try PhoneDictionary.shared.apply(raw) }
        let cleaned = try await cleanup.cleanup(raw: prepared, style: style)
        return DictationResult(raw: raw, cleaned: cleaned, style: style)
    }
}
