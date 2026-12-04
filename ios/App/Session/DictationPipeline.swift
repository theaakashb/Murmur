import Foundation

/// Seam between the listening session and the engines (Parakeet + cleanup). Another module supplies the implementation.
protocol DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult
}

/// Settable holder; the app sets `current` once the engines are ready.
enum DictationPipelines {
    static var current: DictationPipeline? = LocalDictationPipeline()
}

actor LocalDictationPipeline: DictationPipeline {
    private let transcriber = ParakeetTranscriber()
    private var loaded = false

    func run(samples: [Float], style: Style) async throws -> DictationResult {
        if !loaded { try await transcriber.load(); loaded = true }
        let raw = try await transcriber.transcribe(samples)
        let prepared = try await MainActor.run { try PhoneDictionary.shared.apply(raw) }
        let cleaned = try await DictationCleanup.shared.cleanup(raw: prepared, style: style)
        return DictationResult(raw: raw, cleaned: cleaned, style: style)
    }
}
