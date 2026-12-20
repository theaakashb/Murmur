import CoreML
import FluidAudio
import Foundation
import UIKit

/// Which processors the speech model runs on. iOS 27 says a backgrounded app needs the Background Inference
/// entitlement, which the app does not have, for the Neural Engine; the CPU needs none. The GPU is no fallback:
/// background GPU needs its own entitlement and a continued-processing task, and Metal already fails here in the
/// background (see the CPU-only cleanup).
enum SpeechCompute: String, Equatable {
    /// Preprocessor on the CPU; encoder, decoder and joint on `.cpuAndNeuralEngine` (FluidAudio's default).
    case neuralEngine = "Neural Engine"
    /// Every component on `.cpuOnly`.
    case cpu = "CPU"

    var units: MLComputeUnits { self == .cpu ? .cpuOnly : .cpuAndNeuralEngine }
}

/// Runs on the Neural Engine first, foreground and background alike: a backgrounded bench on an iPhone 16 Pro
/// (iOS 27.3) ran at Neural Engine speed, and the CPU is several times slower and costs battery. The CPU takes over
/// only when the Neural Engine actually refuses: a failed load, a thrown transcription, or one that stalls past
/// `deadline`. Once on the CPU the model stays there until it is unloaded.
final class ParakeetTranscriber: Transcriber {
    typealias Recognize = ([Float]) async throws -> String
    struct Stalled: Error {}

    private let loadEngine: (SpeechCompute) async throws -> Recognize
    private let isBackground: () async -> Bool
    private let log: (String) -> Void
    private let deadline: (_ audioSeconds: Double) -> Double
    private let lock = NSLock()
    private var loaded: (engine: Recognize, compute: SpeechCompute)?
    private var cpuLoad: Task<Recognize, Error>?   // one CPU load shared by transcriptions that fail together

    /// Where the loaded model runs; nil when nothing is loaded.
    var compute: SpeechCompute? { lock.withLock { loaded?.compute } }

    init(loadEngine: @escaping (SpeechCompute) async throws -> Recognize = ParakeetTranscriber.loadParakeet,
         isBackground: @escaping () async -> Bool = { await MainActor.run { UIApplication.shared.applicationState == .background } },
         log: @escaping (String) -> Void = AudioLog.add,
         deadline: @escaping (_ audioSeconds: Double) -> Double = ParakeetTranscriber.neuralEngineDeadline) {
        self.loadEngine = loadEngine
        self.isBackground = isBackground
        self.log = log
        self.deadline = deadline
    }

    /// The Neural Engine did 26 s of audio in 0.23 s and a first 4 s clip in 0.33 s on that phone; 3 s plus a fifth of
    /// the audio is far past that, and well inside the keyboard's 90 s wait even with the CPU retry after it.
    static func neuralEngineDeadline(audioSeconds: Double) -> Double { 3 + audioSeconds / 5 }

    /// A failed Neural Engine load falls back to the CPU instead of failing the dictation.
    func load() async throws {
        let background = await isBackground()
        do {
            try await load(on: .neuralEngine, background: background)
        } catch where !(error is CancellationError) {
            log("speech model: Neural Engine load failed (app \(Self.state(background))): \(error); loading on CPU")
            try await load(on: .cpu, background: background)
        }
    }

    /// A Neural Engine transcription that throws or stalls is retried once on the CPU; the caller gets one result.
    func transcribe(_ samples16k: [Float]) async throws -> String {
        guard let current = lock.withLock({ loaded }) else { throw EngineError.notLoaded }
        let (engine, compute) = current
        let audio = Double(samples16k.count) / 16_000
        let started = Date()
        guard compute == .neuralEngine else {
            let text = try await engine(samples16k)
            await logTranscribed(audio, on: .cpu, since: started)
            return text
        }
        do {
            let text = try await Self.within(deadline(audio)) { try await engine(samples16k) }
            await logTranscribed(audio, on: .neuralEngine, since: started)
            return text
        } catch where !(error is CancellationError) {
            let background = await isBackground()
            let what = error is Stalled ? "stalled (app \(Self.state(background))): no result in \(Self.seconds(deadline(audio))) s"
                                        : "failed (app \(Self.state(background))): \(error)"
            log("speech model: Neural Engine transcription \(what); retrying on CPU")
            let cpu = try await cpuEngine(background: background)
            let retried = Date()
            let text = try await cpu(samples16k)
            await logTranscribed(audio, on: .cpu, since: retried)
            return text
        }
    }

    /// Frees the loaded speech model; the next `load()` loads it again.
    func unload() { lock.withLock { loaded = nil; cpuLoad = nil } }

    enum EngineError: Error { case notLoaded }

    private func load(on target: SpeechCompute, background: Bool) async throws {
        let started = Date()
        let engine = try await loadEngine(target)
        try Task.checkCancellation()   // unloaded while loading: do not keep the models alive
        lock.withLock { loaded = (engine, target) }
        log("speech model: loaded on \(target.rawValue) in \(Self.seconds(-started.timeIntervalSinceNow)) s (app \(Self.state(background)))")
    }

    /// The CPU engine, loaded once however many transcriptions failed together. It replaces the Neural Engine only
    /// once it has loaded, so a failed CPU load leaves a model in place for the next dictation to try again.
    private func cpuEngine(background: Bool) async throws -> Recognize {
        let task: Task<Recognize, Error> = lock.withLock {
            if let loaded, loaded.compute == .cpu { let engine = loaded.engine; return Task { () throws -> Recognize in engine } }
            if let cpuLoad { return cpuLoad }
            let task = Task { () throws -> Recognize in
                defer { self.lock.withLock { self.cpuLoad = nil } }
                let started = Date()
                let engine = try await self.loadEngine(.cpu)
                self.lock.withLock { self.loaded = (engine, .cpu) }
                self.log("speech model: loaded on CPU in \(Self.seconds(-started.timeIntervalSinceNow)) s (app \(Self.state(background)))")
                return engine
            }
            cpuLoad = task
            return task
        }
        return try await task.value
    }

    /// Runs `work` in its own task and gives up after `seconds`. A Core ML prediction ignores cancellation, so a task
    /// group would wait out a stall; here the stalled call keeps running and its result is dropped.
    static func within<T>(_ seconds: Double, _ work: @escaping () async throws -> T) async throws -> T {
        let once = Once()
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
            let timer = Task {
                try? await Task.sleep(for: .seconds(seconds))
                once { done.resume(throwing: Stalled()) }
            }
            Task {
                do { let value = try await work(); once { done.resume(returning: value) } }
                catch { once { done.resume(throwing: error) } }
                timer.cancel()
            }
        }
    }

    /// Resumes a continuation exactly once, whichever of the result and the timer comes first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func callAsFunction(_ body: () -> Void) {
            lock.lock(); defer { lock.unlock() }
            guard !done else { return }
            done = true
            body()
        }
    }

    /// Audio length and timing only: no speech, no text.
    private func logTranscribed(_ audio: Double, on target: SpeechCompute, since started: Date) async {
        let elapsed = Self.seconds(-started.timeIntervalSinceNow)
        log("speech model: transcribed \(String(format: "%.1f", audio)) s of audio on \(target.rawValue) in \(elapsed) s (app \(Self.state(await isBackground())))")
    }

    private static func state(_ background: Bool) -> String { background ? "background" : "foreground" }
    private static func seconds(_ value: Double) -> String { String(format: "%.2f", value) }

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
