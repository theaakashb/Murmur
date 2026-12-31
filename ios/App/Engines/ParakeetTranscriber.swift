import CoreML
import FluidAudio
import Foundation
import UIKit

/// Which processors the speech model runs on. iOS 27 says a backgrounded app needs the Background Inference
/// entitlement, which the app has, for the Neural Engine; the CPU needs none. The GPU is no fallback:
/// background GPU needs its own entitlement and a continued-processing task, and Metal already fails here in the
/// background (see the CPU-only cleanup).
enum SpeechCompute: String, Equatable {
    /// Preprocessor on the CPU; encoder, decoder and joint on `.cpuAndNeuralEngine` (FluidAudio's default).
    case neuralEngine = "Neural Engine"
    /// Every component on `.cpuOnly`.
    case cpu = "CPU"

    var units: MLComputeUnits { self == .cpu ? .cpuOnly : .cpuAndNeuralEngine }
}

/// Whether iOS has already prepared the speech model for the Neural Engine in this install. It does that again after
/// every install or update (23 s on an iPhone 16 Pro), and later loads take under a second.
struct NeuralEngineCache {
    var isWarm: () -> Bool
    var noteWarm: () -> Void

    static let key = "speechNeuralEngineInstall"

    /// iOS moves the app to a new folder on every install, so a Debug reinstall with the same build number counts too.
    static var install: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return [build, ProcessInfo.processInfo.operatingSystemVersionString, Bundle.main.bundlePath].joined(separator: "|")
    }

    static func stored(_ defaults: UserDefaults = .standard, install: String = NeuralEngineCache.install) -> NeuralEngineCache {
        .init(isWarm: { defaults.string(forKey: key) == install }, noteWarm: { defaults.set(install, forKey: key) })
    }

    /// Always the plain Neural Engine load, for Diagnostics, which times exactly that.
    static let assumedWarm = NeuralEngineCache(isWarm: { true }, noteWarm: {})
}

/// Runs on the Neural Engine first, foreground and background alike: a backgrounded bench on an iPhone 16 Pro
/// (iOS 27.3) ran at Neural Engine speed, and the CPU is several times slower and costs battery. The CPU takes over
/// only when the Neural Engine actually refuses: a failed load, a thrown transcription, or one that stalls past
/// `deadline`. Once on the CPU the model stays there until it is unloaded.
///
/// The one exception is the first load of an install, which is slow on the Neural Engine: the CPU loads first and
/// transcribes until the Neural Engine takes over. The order matters: on a Mac (M3) a cold CPU load took 3 to 4 s, but
/// 17 s when started beside or after the Neural Engine load, because Core ML makes it wait for that one to end.
final class ParakeetTranscriber: Transcriber {
    typealias Recognize = ([Float]) async throws -> String
    struct Stalled: Error {}

    private let cache: NeuralEngineCache
    private let loadEngine: (SpeechCompute) async throws -> Recognize
    private let isBackground: () async -> Bool
    private let log: (String) -> Void
    private let deadline: (_ audioSeconds: Double) -> Double
    private let lock = NSLock()
    private var loaded: (engine: Recognize, compute: SpeechCompute)?
    private var cpuLoad: Task<Recognize, Error>?   // one CPU load shared by transcriptions that fail together
    private var takeover: Task<Recognize, Error>?  // the first Neural Engine load, while the CPU transcribes

    /// Where the loaded model runs; nil when nothing is loaded.
    var compute: SpeechCompute? { lock.withLock { loaded?.compute } }

    init(cache: NeuralEngineCache = .stored(),
         loadEngine: @escaping (SpeechCompute) async throws -> Recognize = ParakeetTranscriber.loadParakeet,
         isBackground: @escaping () async -> Bool = { await MainActor.run { UIApplication.shared.applicationState == .background } },
         log: @escaping (String) -> Void = AudioLog.add,
         deadline: @escaping (_ audioSeconds: Double) -> Double = ParakeetTranscriber.neuralEngineDeadline) {
        self.cache = cache
        self.loadEngine = loadEngine
        self.isBackground = isBackground
        self.log = log
        self.deadline = deadline
    }

    /// The Neural Engine did 26 s of audio in 0.23 s and a first 4 s clip in 0.33 s on that phone; 3 s plus a fifth of
    /// the audio is far past that, and well inside the keyboard's 90 s wait even with the CPU retry after it.
    static func neuralEngineDeadline(audioSeconds: Double) -> Double { 3 + audioSeconds / 5 }

    /// The first load of an install returns once the CPU can transcribe and leaves the Neural Engine loading. A failed
    /// Neural Engine load falls back to the CPU instead of failing the dictation, and so does the reverse on that first load.
    func load() async throws {
        let background = await isBackground()
        if let takeover = lock.withLock({ takeover }) {
            // Freed under memory pressure during the first Neural Engine load: a CPU load would wait for that one anyway.
            if let engine = try? await takeover.value {
                lock.withLock { loaded = (engine, .neuralEngine) }
                return
            }
        } else if !cache.isWarm() {
            log("speech model: first load of this install, CPU first and then the Neural Engine")
            do {
                try await load(on: .cpu, background: background)
                startTakeover()
                return
            } catch where !(error is CancellationError) {
                log("speech model: CPU load failed (app \(Self.state(background))): \(error); loading on Neural Engine")
            }
        }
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
            do {
                let text = try await engine(samples16k)
                await logTranscribed(audio, on: .cpu, since: started)
                return text
            } catch where !(error is CancellationError) {
                // On the first load the Neural Engine is still coming: wait for it rather than fail the dictation.
                _ = try? await lock.withLock({ takeover })?.value
                guard self.compute == .neuralEngine else { throw error }
                log("speech model: CPU transcription failed: \(error); retrying on Neural Engine")
                return try await transcribe(samples16k)
            }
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
        if target == .neuralEngine { cache.noteWarm() }
        log("speech model: loaded on \(target.rawValue) in \(Self.seconds(-started.timeIntervalSinceNow)) s (app \(Self.state(background)))")
    }

    /// Loads the Neural Engine while the CPU transcribes, then swaps it in; a transcription already running finishes on
    /// the CPU. A failed load leaves the CPU in place, and the next launch tries again.
    private func startTakeover() {
        lock.withLock {
            takeover = Task {
                let started = Date()
                do {
                    let engine = try await self.loadEngine(.neuralEngine)
                    let elapsed = Self.seconds(-started.timeIntervalSinceNow), background = await self.isBackground()
                    self.cache.noteWarm()
                    let kept = self.lock.withLock {
                        self.takeover = nil
                        guard self.loaded != nil else { return false }   // unloaded meanwhile: do not bring the model back
                        self.loaded = (engine, .neuralEngine)
                        return true
                    }
                    self.log("speech model: loaded on Neural Engine in \(elapsed) s (app \(Self.state(background)))\(kept ? "" : ", after the model was freed")")
                    return engine
                } catch {
                    self.lock.withLock { self.takeover = nil }
                    let background = await self.isBackground()
                    self.log("speech model: Neural Engine load failed (app \(Self.state(background))): \(error); staying on CPU")
                    throw error
                }
            }
        }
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
    /// encoder, so both are set; the split v3 preprocessor stays on the CPU either way. The CPU load only reads the
    /// files: `downloadAndLoad` answers a failed load by deleting the model and downloading it again.
    static func loadParakeet(_ target: SpeechCompute) async throws -> Recognize {
        let configuration = MLModelConfigurationUtils.defaultConfiguration(computeUnits: target.units)
        let models: AsrModels
        if target == .cpu {
            models = try AsrModels.loadLocal(from: AsrModels.defaultCacheDirectory(), version: .v3, configuration: configuration,
                                             encoderComputeUnits: target.units)
        } else {
            models = try await AsrModels.downloadAndLoad(configuration: configuration, version: .v3,
                                                         encoderComputeUnits: target.units)
        }
        let manager = AsrManager(models: models)
        return { samples in
            var state = try TdtDecoderState()
            return try await manager.transcribe(samples, decoderState: &state).text
        }
    }
}
