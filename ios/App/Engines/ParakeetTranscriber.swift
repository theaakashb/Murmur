import CoreML
import FluidAudio
import Foundation
import UIKit

/// Which processors the speech model runs on. iOS 27 lets a backgrounded app use the Neural Engine only with the
/// Background Inference entitlement, which the app does not have; the CPU needs none. The GPU is no fallback:
/// background GPU needs its own entitlement and a continued-processing task, and Metal already fails here in the
/// background (see the CPU-only cleanup).
enum SpeechCompute: String, Equatable {
    /// Preprocessor on the CPU; encoder, decoder and joint on `.cpuAndNeuralEngine` (FluidAudio's default).
    case neuralEngine = "Neural Engine"
    /// Every component on `.cpuOnly`.
    case cpu = "CPU"

    var units: MLComputeUnits { self == .cpu ? .cpuOnly : .cpuAndNeuralEngine }

    /// The Neural Engine in the foreground; the CPU when the app loads in the background (a Control Center cold start).
    static func preferred(background: Bool) -> SpeechCompute { background ? .cpu : .neuralEngine }
}

final class ParakeetTranscriber: Transcriber {
    typealias Recognize = ([Float]) async throws -> String

    private let loadEngine: (SpeechCompute) async throws -> Recognize
    private let isBackground: () async -> Bool
    private let log: (String) -> Void
    private var engine: Recognize?
    /// Where the loaded model runs; nil when nothing is loaded.
    private(set) var compute: SpeechCompute?

    init(loadEngine: @escaping (SpeechCompute) async throws -> Recognize = ParakeetTranscriber.loadParakeet,
         isBackground: @escaping () async -> Bool = { await MainActor.run { UIApplication.shared.applicationState == .background } },
         log: @escaping (String) -> Void = AudioLog.add) {
        self.loadEngine = loadEngine
        self.isBackground = isBackground
        self.log = log
    }

    /// Loads on the Neural Engine in the foreground and on the CPU in the background; a failed Neural Engine load
    /// falls back to the CPU instead of failing the dictation.
    func load() async throws {
        let background = await isBackground()
        let wanted = SpeechCompute.preferred(background: background)
        do {
            try await load(on: wanted, background: background)
        } catch where wanted == .neuralEngine && !(error is CancellationError) {
            log("speech model: Neural Engine load failed (app \(Self.state(background))): \(error); loading on CPU")
            try await load(on: .cpu, background: background)
        }
    }

    /// A transcription the Neural Engine refuses (the app went to the background after the load) is retried once on the CPU.
    func transcribe(_ samples16k: [Float]) async throws -> String {
        guard let engine, let compute else { throw EngineError.notLoaded }
        let started = Date()
        do {
            let text = try await engine(samples16k)
            await logTranscribed(samples16k, on: compute, since: started)
            return text
        } catch where compute == .neuralEngine && !(error is CancellationError) {
            let background = await isBackground()
            log("speech model: Neural Engine transcription failed (app \(Self.state(background))): \(error); retrying on CPU")
            unload()
            try await load(on: .cpu, background: background)
            guard let cpu = self.engine else { throw EngineError.notLoaded }
            let retried = Date()
            let text = try await cpu(samples16k)
            await logTranscribed(samples16k, on: .cpu, since: retried)
            return text
        }
    }

    /// Frees the loaded speech model; the next `load()` loads it again.
    func unload() { engine = nil; compute = nil }

    enum EngineError: Error { case notLoaded }

    private func load(on target: SpeechCompute, background: Bool) async throws {
        let started = Date()
        let loaded = try await loadEngine(target)
        try Task.checkCancellation()   // unloaded while loading: do not keep the models alive
        engine = loaded
        compute = target
        log("speech model: loaded on \(target.rawValue) in \(Self.seconds(since: started)) s (app \(Self.state(background)))")
    }

    /// Audio length and timing only: no speech, no text.
    private func logTranscribed(_ samples: [Float], on target: SpeechCompute, since started: Date) async {
        let elapsed = Self.seconds(since: started)
        let audio = String(format: "%.1f", Double(samples.count) / 16_000)
        log("speech model: transcribed \(audio) s of audio on \(target.rawValue) in \(elapsed) s (app \(Self.state(await isBackground())))")
    }

    private static func state(_ background: Bool) -> String { background ? "background" : "foreground" }
    private static func seconds(since date: Date) -> String { String(format: "%.2f", -date.timeIntervalSinceNow) }

    /// FluidAudio applies the configuration's units to the decoder and joint and `encoderComputeUnits` to the
    /// encoder, so both are set; the split v3 preprocessor stays on the CPU either way.
    static func loadParakeet(_ target: SpeechCompute) async throws -> Recognize {
        let configuration = MLModelConfigurationUtils.defaultConfiguration(computeUnits: target.units)
        let models = try await AsrModels.downloadAndLoad(configuration: configuration, version: .v3,
                                                         encoderComputeUnits: target.units)
        let manager = AsrManager(models: models)
        return { samples in
            var state = try TdtDecoderState()
            return try await manager.transcribe(samples, decoderState: &state).text
        }
    }
}
