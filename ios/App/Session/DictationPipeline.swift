import Foundation

/// Seam between the listening session and the engines (Parakeet + cleanup). Another module supplies the implementation.
protocol DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult
}

/// Settable holder; the app sets `current` once the engines are ready.
enum DictationPipelines {
    static var current: DictationPipeline?
}
