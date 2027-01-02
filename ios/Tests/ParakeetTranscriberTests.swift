import FluidAudio
import XCTest
@testable import Murmur

/// The speech model's compute fallback: the Neural Engine first, foreground and background, and the CPU only when the
/// Neural Engine fails to load, throws or stalls (iOS 27 may refuse it to a backgrounded app without the Background
/// Inference entitlement). The event log says which ran.
final class ParakeetTranscriberTests: XCTestCase {
    private struct ANEDenied: Error {}
    private struct CPULoadFailed: Error {}

    /// Records which compute each load asked for and fails, stalls or slows the engines on demand.
    private final class FakeEngines: @unchecked Sendable {
        private let lock = NSLock()
        private var _loads: [SpeechCompute] = []
        private var _runs: [SpeechCompute] = []
        var failNeuralEngineLoad = false
        var failNeuralEngineRun = false
        var stallNeuralEngineRun = false
        var failCPULoad = false
        var failCPURun = false
        var cpuLoadDelay: Duration = .zero
        private var _neuralEngineLoadHeld = false
        /// Keeps a Neural Engine load going, as the first one after an install does, until it is set back to false,
        /// or for 5 s, so that a test fails instead of hanging.
        var neuralEngineLoadHeld: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _neuralEngineLoadHeld }
            set { lock.lock(); _neuralEngineLoadHeld = newValue; lock.unlock() }
        }
        var loads: [SpeechCompute] { lock.lock(); defer { lock.unlock() }; return _loads }
        var runs: [SpeechCompute] { lock.lock(); defer { lock.unlock() }; return _runs }

        func load(_ compute: SpeechCompute) async throws -> ParakeetTranscriber.Recognize {
            lock.lock(); _loads.append(compute); lock.unlock()
            if compute == .neuralEngine {
                let limit = Date().addingTimeInterval(5)
                while neuralEngineLoadHeld, Date() < limit { try await Task.sleep(for: .milliseconds(2)) }
                if failNeuralEngineLoad { throw ANEDenied() }
            }
            if compute == .cpu {
                try await Task.sleep(for: cpuLoadDelay)
                if failCPULoad { throw CPULoadFailed() }
            }
            return { [self] _ in
                lock.lock(); _runs.append(compute); lock.unlock()
                if compute == .neuralEngine, stallNeuralEngineRun { try await Task.sleep(for: .seconds(3600)) }
                if compute == .neuralEngine, failNeuralEngineRun { throw ANEDenied() }
                if compute == .cpu, failCPURun { throw CPULoadFailed() }
                return "text on \(compute.rawValue)"
            }
        }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [String] = []
        var all: [String] { lock.lock(); defer { lock.unlock() }; return _all }
        func add(_ s: String) { lock.lock(); _all.append(s); lock.unlock() }
    }

    private final class AppState: @unchecked Sendable {
        private let lock = NSLock()
        private var _background: Bool
        init(background: Bool) { _background = background }
        var background: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _background }
            set { lock.lock(); _background = newValue; lock.unlock() }
        }
    }

    /// `cache` is warm unless a test is about the first load of an install.
    private func make(_ engines: FakeEngines, _ app: AppState, _ lines: Lines, deadline: Double = 60,
                      cache: NeuralEngineCache = .assumedWarm) -> ParakeetTranscriber {
        ParakeetTranscriber(cache: cache, loadEngine: engines.load, isBackground: { app.background }, log: lines.add, deadline: { _ in deadline })
    }

    func testComputeUnitsPerProcessor() {
        XCTAssertEqual(SpeechCompute.neuralEngine.units, .cpuAndNeuralEngine)
        XCTAssertEqual(SpeechCompute.cpu.units, .cpuOnly)
        // Measured Neural Engine times are 0.23 s for 26 s of audio and 0.33 s for a first 4 s clip.
        XCTAssertEqual(ParakeetTranscriber.neuralEngineDeadline(audioSeconds: 4), 3.8, accuracy: 0.001)
        XCTAssertEqual(ParakeetTranscriber.neuralEngineDeadline(audioSeconds: 60), 15, accuracy: 0.001)
    }

    func testForegroundLoadUsesTheNeuralEngine() async throws {
        let engines = FakeEngines(), lines = Lines()
        let t = make(engines, AppState(background: false), lines)
        try await t.load()
        XCTAssertEqual(engines.loads, [.neuralEngine])
        XCTAssertEqual(t.compute, .neuralEngine)
        let text = try await t.transcribe([Float](repeating: 0, count: 32_000))
        XCTAssertEqual(text, "text on Neural Engine")
        XCTAssertEqual(engines.runs, [.neuralEngine])
        XCTAssertTrue(lines.all[0].hasPrefix("speech model: loaded on Neural Engine in "), lines.all[0])
        XCTAssertTrue(lines.all[0].hasSuffix("(app foreground)"), lines.all[0])
        XCTAssertTrue(lines.all[1].hasPrefix("speech model: transcribed 2.0 s of audio on Neural Engine in "), lines.all[1])
    }

    /// A Control Center cold start launches the app in the background: it still asks for the Neural Engine first.
    func testBackgroundLoadTriesTheNeuralEngineFirst() async throws {
        let engines = FakeEngines(), lines = Lines()
        let t = make(engines, AppState(background: true), lines)
        try await t.load()
        XCTAssertEqual(engines.loads, [.neuralEngine])
        XCTAssertEqual(t.compute, .neuralEngine)
        XCTAssertTrue(lines.all[0].hasPrefix("speech model: loaded on Neural Engine in "), lines.all[0])
        XCTAssertTrue(lines.all[0].hasSuffix("(app background)"), lines.all[0])
        _ = try await t.transcribe([0])
        XCTAssertEqual(engines.runs, [.neuralEngine])
    }

    func testBackgroundNeuralEngineLoadFailureFallsBackToTheCPU() async throws {
        let engines = FakeEngines(), lines = Lines()
        engines.failNeuralEngineLoad = true
        let t = make(engines, AppState(background: true), lines)
        try await t.load()
        XCTAssertEqual(engines.loads, [.neuralEngine, .cpu])
        XCTAssertEqual(t.compute, .cpu)
        XCTAssertTrue(lines.all[0].hasPrefix("speech model: Neural Engine load failed (app background): "), lines.all[0])
    }

    func testFailedNeuralEngineLoadFallsBackToTheCPU() async throws {
        let engines = FakeEngines(), lines = Lines()
        engines.failNeuralEngineLoad = true
        let t = make(engines, AppState(background: false), lines)
        try await t.load()
        XCTAssertEqual(engines.loads, [.neuralEngine, .cpu])
        XCTAssertEqual(t.compute, .cpu)
        XCTAssertTrue(lines.all[0].hasPrefix("speech model: Neural Engine load failed (app foreground): "), lines.all[0])
        XCTAssertTrue(lines.all[0].hasSuffix("; loading on CPU"), lines.all[0])
        XCTAssertTrue(lines.all[1].hasPrefix("speech model: loaded on CPU in "), lines.all[1])
        let text = try await t.transcribe([0])
        XCTAssertEqual(text, "text on CPU")
    }

    /// Loaded on the Neural Engine in the foreground, then refused it once the app went to the background: the
    /// dictation is retried on the CPU and later ones stay there.
    func testNeuralEngineRefusedAfterBackgroundingRetriesOnTheCPU() async throws {
        let engines = FakeEngines(), lines = Lines(), app = AppState(background: false)
        let t = make(engines, app, lines)
        try await t.load()
        app.background = true
        engines.failNeuralEngineRun = true
        let text = try await t.transcribe([Float](repeating: 0, count: 16_000))
        XCTAssertEqual(text, "text on CPU")
        XCTAssertEqual(engines.loads, [.neuralEngine, .cpu])
        XCTAssertEqual(engines.runs, [.neuralEngine, .cpu])
        XCTAssertEqual(t.compute, .cpu)
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("speech model: Neural Engine transcription failed (app background): ") && $0.hasSuffix("; retrying on CPU") }, "\(lines.all)")
        XCTAssertTrue(lines.all.last!.hasPrefix("speech model: transcribed 1.0 s of audio on CPU in "), lines.all.last!)
        XCTAssertTrue(lines.all.last!.hasSuffix("(app background)"), lines.all.last!)

        _ = try await t.transcribe([0])
        XCTAssertEqual(engines.loads, [.neuralEngine, .cpu], "no reload once on the CPU")
        XCTAssertEqual(engines.runs, [.neuralEngine, .cpu, .cpu])
    }

    /// A Neural Engine call that never returns is abandoned at the deadline and the dictation runs on the CPU.
    func testStalledNeuralEngineRetriesOnTheCPU() async throws {
        let engines = FakeEngines(), lines = Lines(), app = AppState(background: false)
        let t = make(engines, app, lines, deadline: 0.05)
        try await t.load()
        app.background = true
        engines.stallNeuralEngineRun = true
        let text = try await t.transcribe([Float](repeating: 0, count: 16_000))
        XCTAssertEqual(text, "text on CPU")
        XCTAssertEqual(engines.loads, [.neuralEngine, .cpu])
        XCTAssertEqual(t.compute, .cpu)
        XCTAssertTrue(lines.all.contains { $0 == "speech model: Neural Engine transcription stalled (app background): no result in 0.05 s; retrying on CPU" }, "\(lines.all)")
        XCTAssertEqual(lines.all.filter { $0.hasPrefix("speech model: transcribed") }.count, 1, "one result per dictation: \(lines.all)")
    }

    /// A CPU reload that fails leaves the Neural Engine model in place: the dictation fails, the next one tries again
    /// instead of finding no model while the loader still counts it as loaded.
    func testFailedCPUReloadLeavesTheModelUsable() async throws {
        let engines = FakeEngines(), lines = Lines()
        let t = make(engines, AppState(background: true), lines)
        try await t.load()
        engines.failNeuralEngineRun = true
        engines.failCPULoad = true
        do { _ = try await t.transcribe([0]); XCTFail("expected the CPU load error") } catch is CPULoadFailed {}
        XCTAssertEqual(t.compute, .neuralEngine)
        engines.failCPULoad = false
        let text = try await t.transcribe([0])
        XCTAssertEqual(text, "text on CPU")
        XCTAssertEqual(engines.loads, [.neuralEngine, .cpu, .cpu])
        XCTAssertEqual(t.compute, .cpu)
    }

    /// Two dictations the Neural Engine refuses at once share one CPU load and each gets its own result.
    func testConcurrentFailuresShareOneCPULoad() async throws {
        let engines = FakeEngines(), lines = Lines()
        let t = make(engines, AppState(background: true), lines)
        try await t.load()
        engines.failNeuralEngineRun = true
        engines.cpuLoadDelay = .milliseconds(100)
        async let a = t.transcribe([0])
        async let b = t.transcribe([0])
        let texts = try await [a, b]
        XCTAssertEqual(texts, ["text on CPU", "text on CPU"])
        XCTAssertEqual(engines.loads, [.neuralEngine, .cpu])
        XCTAssertEqual(lines.all.filter { $0.hasPrefix("speech model: loaded on CPU") }.count, 1, "\(lines.all)")
    }

    /// A CPU failure is a real failure: it is not retried and reaches the pipeline.
    func testCPUFailureIsNotRetried() async throws {
        let engines = FakeEngines(), lines = Lines()
        engines.failNeuralEngineLoad = true
        let failing = ParakeetTranscriber(cache: .assumedWarm, loadEngine: { compute in
            _ = try await engines.load(compute)
            return { _ in throw ANEDenied() }
        }, isBackground: { false }, log: lines.add)
        try await failing.load()
        do { _ = try await failing.transcribe([0]); XCTFail("expected the CPU error") } catch is ANEDenied {}
        XCTAssertEqual(engines.loads, [.neuralEngine, .cpu])
    }

    func testTranscribeBeforeLoadThrows() async {
        let t = make(FakeEngines(), AppState(background: false), Lines())
        do { _ = try await t.transcribe([0]); XCTFail("expected notLoaded") } catch ParakeetTranscriber.EngineError.notLoaded {} catch { XCTFail("\(error)") }
    }

    func testUnloadForgetsTheCompute() async throws {
        let engines = FakeEngines()
        let t = make(engines, AppState(background: true), Lines())
        try await t.load()
        t.unload()
        XCTAssertNil(t.compute)
    }

    // MARK: The first load of an install

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "ParakeetTranscriberTests-\(UUID().uuidString)")! }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The first Neural Engine load after an install takes 23 s: a dictation finished meanwhile gets its text from the
    /// CPU before that load ends, and the next one runs on the Neural Engine.
    @MainActor
    func testADictationDuringTheFirstLoadGetsItsTextBeforeTheNeuralEngineIsReady() async throws {
        let engines = FakeEngines(), lines = Lines(), defaults = defaults()
        engines.neuralEngineLoadHeld = true
        let cache = NeuralEngineCache.stored(defaults, install: "build 2")
        let t = make(engines, AppState(background: false), lines, cache: cache)
        let speech = SpeechModel(loader: SpeechModelLoader(transcriber: t), filesPresent: { true }, downloader: { _ in })
        let pipeline = LocalDictationPipeline(speech: speech, cleanup: DictationCleanup(cleaner: LlamaCleaner(), modelURL: { nil }))

        let firstText = try await pipeline.run(samples: [Float](repeating: 0, count: 32_000), style: .tidy).raw
        XCTAssertEqual(firstText, "text on CPU", "the dictation waited for the Neural Engine load")
        XCTAssertEqual(speech.state, .ready, "a loaded CPU model is ready")
        XCTAssertFalse(cache.isWarm(), "the Neural Engine load has not finished")

        engines.neuralEngineLoadHeld = false
        await waitUntil { t.compute == .neuralEngine }
        let secondText = try await pipeline.run(samples: [0.1], style: .tidy).raw
        XCTAssertEqual(secondText, "text on Neural Engine")
        XCTAssertEqual(engines.loads, [.cpu, .neuralEngine])
        XCTAssertEqual(engines.runs, [.cpu, .neuralEngine], "each dictation ran once")
        XCTAssertTrue(cache.isWarm())
        for start in ["speech model: loaded on CPU in ", "speech model: transcribed 2.0 s of audio on CPU in ",
                      "speech model: loaded on Neural Engine in ", "speech model: transcribed 0.0 s of audio on Neural Engine in "] {
            XCTAssertEqual(lines.all.filter { $0.hasPrefix(start) }.count, 1, "\(start): \(lines.all)")
        }
    }

    /// Later loads of the same install go straight to the Neural Engine; an update or an iOS update starts over.
    func testOnlyTheFirstLoadOfAnInstallUsesTheCPU() async throws {
        let defaults = defaults()
        let first = FakeEngines()
        let t = make(first, AppState(background: false), Lines(), cache: .stored(defaults, install: "build 1"))
        try await t.load()
        await waitUntil { t.compute == .neuralEngine }

        let relaunched = FakeEngines()
        try await make(relaunched, AppState(background: false), Lines(), cache: .stored(defaults, install: "build 1")).load()
        XCTAssertEqual(relaunched.loads, [.neuralEngine])

        XCTAssertFalse(NeuralEngineCache.stored(defaults, install: "build 2").isWarm())
    }

    /// Memory pressure frees the CPU model during the first Neural Engine load: that load does not bring a model back,
    /// and a dictation started meanwhile waits for it instead of starting another one.
    func testUnloadDuringTheFirstNeuralEngineLoad() async throws {
        let engines = FakeEngines(), lines = Lines()
        engines.neuralEngineLoadHeld = true
        let t = make(engines, AppState(background: false), lines, cache: .stored(defaults(), install: "build 1"))
        try await t.load()
        await waitUntil { engines.loads == [.cpu, .neuralEngine] }
        t.unload()
        engines.neuralEngineLoadHeld = false
        await waitUntil { lines.all.contains { $0.hasSuffix("after the model was freed") } }
        XCTAssertNil(t.compute, "the late load put a freed model back")

        let other = FakeEngines()
        other.neuralEngineLoadHeld = true
        let u = make(other, AppState(background: false), Lines(), cache: .stored(defaults(), install: "build 1"))
        try await u.load()
        await waitUntil { other.loads.count == 2 }
        u.unload()
        async let reload: Void = u.load()
        try await Task.sleep(for: .milliseconds(500))
        other.neuralEngineLoadHeld = false
        try await reload
        XCTAssertEqual(u.compute, .neuralEngine)
        XCTAssertEqual(other.loads, [.cpu, .neuralEngine], "the reload started another load")
    }

    /// The Neural Engine is refused on the first load: dictations stay on the CPU and the next launch tries again.
    func testFailedFirstNeuralEngineLoadStaysOnTheCPU() async throws {
        let engines = FakeEngines(), lines = Lines()
        engines.failNeuralEngineLoad = true
        let cache = NeuralEngineCache.stored(defaults(), install: "build 1")
        let t = make(engines, AppState(background: true), lines, cache: cache)
        try await t.load()
        await waitUntil { lines.all.contains { $0.hasPrefix("speech model: Neural Engine load failed (app background): ") && $0.hasSuffix("; staying on CPU") } }
        let text = try await t.transcribe([0])
        XCTAssertEqual(text, "text on CPU")
        XCTAssertFalse(cache.isWarm())
    }

    /// The app's own Neural Engine load on files Core ML refuses. FluidAudio's `downloadAndLoad` answers that by deleting
    /// the folder and downloading it again, so the CPU had nothing left to load. Both on the first load of an install
    /// (the CPU is already transcribing) and on a later one (the CPU takes over).
    @MainActor
    func testAFailedNeuralEngineLoadKeepsTheFilesAndTheCPUTranscribes() async throws {
        for firstLoad in [true, false] {
            // FluidAudio finds the files by the folder's name.
            let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
            let folder = root.appending(path: AsrModels.defaultCacheDirectory().lastPathComponent)
            defer { try? FileManager.default.removeItem(at: root) }
            for model in ModelNames.ASR.requiredModelsV3() {
                let bundle = folder.appending(path: model)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
                try Data("not a model".utf8).write(to: bundle.appending(path: "coremldata.bin"))
            }
            let words = Dictionary(uniqueKeysWithValues: (0..<AsrModelVersion.v3.blankId).map { (String($0), "w\($0)") })
            try JSONEncoder().encode(words).write(to: folder.appending(path: ModelNames.ASR.vocabularyFile))
            let before = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()

            let lines = Lines(), filesPresent = { AsrModels.modelsExist(at: folder) }
            XCTAssertTrue(filesPresent())
            let t = ParakeetTranscriber(cache: firstLoad ? .stored(defaults(), install: "build 1") : .assumedWarm, loadEngine: { compute in
                if compute == .neuralEngine { return try await ParakeetTranscriber.loadParakeet(.neuralEngine, from: folder) }
                guard filesPresent() else { throw CPULoadFailed() }
                return { _ in "text on CPU" }
            }, isBackground: { false }, log: lines.add)
            let speech = SpeechModel(loader: SpeechModelLoader(transcriber: t), filesPresent: filesPresent,
                                     removeFiles: { XCTFail("deleted the files") }, downloader: { _ in XCTFail("downloaded") })

            let first = try await speech.transcribe([0])
            XCTAssertEqual(first, "text on CPU")
            await waitUntil { lines.all.contains { $0.hasPrefix("speech model: Neural Engine load failed") } }
            XCTAssertEqual(try? FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted(), before, "the failed load touched the files")
            let second = try await speech.transcribe([0])
            XCTAssertEqual(second, "text on CPU")
            XCTAssertEqual(speech.state, .ready)
        }
    }

    /// The CPU cannot load or cannot transcribe on the first load: the dictation still gets its text, from the Neural Engine.
    func testCPUFailureDuringTheFirstLoadWaitsForTheNeuralEngine() async throws {
        let noLoad = FakeEngines()
        noLoad.failCPULoad = true
        let t = make(noLoad, AppState(background: false), Lines(), cache: .stored(defaults(), install: "build 1"))
        try await t.load()
        XCTAssertEqual(noLoad.loads, [.cpu, .neuralEngine])
        XCTAssertEqual(t.compute, .neuralEngine)

        let noRun = FakeEngines()
        noRun.failCPURun = true
        noRun.neuralEngineLoadHeld = true
        let u = make(noRun, AppState(background: false), Lines(), cache: .stored(defaults(), install: "build 1"))
        try await u.load()
        async let text = u.transcribe([0])
        await waitUntil { noRun.runs == [.cpu] }
        noRun.neuralEngineLoadHeld = false
        let result = try await text
        XCTAssertEqual(result, "text on Neural Engine")
        XCTAssertEqual(noRun.runs, [.cpu, .neuralEngine])
    }
}
