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
        var cpuLoadDelay: Duration = .zero
        var loads: [SpeechCompute] { lock.lock(); defer { lock.unlock() }; return _loads }
        var runs: [SpeechCompute] { lock.lock(); defer { lock.unlock() }; return _runs }

        func load(_ compute: SpeechCompute) async throws -> ParakeetTranscriber.Recognize {
            lock.lock(); _loads.append(compute); lock.unlock()
            if compute == .neuralEngine, failNeuralEngineLoad { throw ANEDenied() }
            if compute == .cpu {
                try await Task.sleep(for: cpuLoadDelay)
                if failCPULoad { throw CPULoadFailed() }
            }
            return { [self] _ in
                lock.lock(); _runs.append(compute); lock.unlock()
                if compute == .neuralEngine, stallNeuralEngineRun { try await Task.sleep(for: .seconds(3600)) }
                if compute == .neuralEngine, failNeuralEngineRun { throw ANEDenied() }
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

    private func make(_ engines: FakeEngines, _ app: AppState, _ lines: Lines, deadline: Double = 60) -> ParakeetTranscriber {
        ParakeetTranscriber(loadEngine: engines.load, isBackground: { app.background }, log: lines.add, deadline: { _ in deadline })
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
        let failing = ParakeetTranscriber(loadEngine: { compute in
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
}
