import CoreML
import FluidAudio
import Foundation

final class ParakeetTranscriber: Transcriber {
    private var manager: AsrManager?

    func load() async throws {
        let models = try await AsrModels.downloadAndLoad(version: .v3, encoderComputeUnits: .cpuAndNeuralEngine)
        try Task.checkCancellation()   // unloaded while loading: do not keep the models alive
        manager = AsrManager(models: models)
    }

    func transcribe(_ samples16k: [Float]) async throws -> String {
        guard let manager else { throw EngineError.notLoaded }
        var state = try TdtDecoderState()
        return try await manager.transcribe(samples16k, decoderState: &state).text
    }

    /// Frees the loaded speech model; the next `load()` loads it again.
    func unload() { manager = nil }

    enum EngineError: Error { case notLoaded }
}
