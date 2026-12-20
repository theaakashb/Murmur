import XCTest
@testable import Murmur

/// The speech model's compute fallback: iOS 27 refuses the Neural Engine to a backgrounded app without the
/// Background Inference entitlement, so loads and transcriptions fall back to the CPU and the event log says so.
final class ParakeetTranscriberTests: XCTestCase {
    private struct ANEDenied: Error {}

    /// Records which compute each load asked for and fails the Neural Engine on demand.
    private final class FakeEngines: @unchecked Sendable {
        private let lock = NSLock()
        private var _loads: [SpeechCompute] = []
        private var _runs: [SpeechCompute] = []
        var failNeuralEngineLoad = false
        var failNeuralEngineRun = false
        var loads: [SpeechCompute] { lock.lock(); defer { lock.unlock() }; return _loads }
        var runs: [SpeechCompute] { lock.lock(); defer { lock.unlock() }; return _runs }

        func load(_ compute: SpeechCompute) async throws -> ParakeetTranscriber.Recognize {
            lock.lock(); _loads.append(compute); lock.unlock()
            if compute == .neuralEngine, failNeuralEngineLoad { throw ANEDenied() }
            return { [self] _ in
                lock.lock(); _runs.append(compute); lock.unlock()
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

    private func make(_ engines: FakeEngines, _ app: AppState, _ lines: Lines) -> ParakeetTranscriber {
        ParakeetTranscriber(loadEngine: engines.load, isBackground: { app.background }, log: lines.add)
    }

    func testComputeUnitsPerProcessor() {
        XCTAssertEqual(SpeechCompute.neuralEngine.units, .cpuAndNeuralEngine)
        XCTAssertEqual(SpeechCompute.cpu.units, .cpuOnly)
        XCTAssertEqual(SpeechCompute.preferred(background: false), .neuralEngine)
        XCTAssertEqual(SpeechCompute.preferred(background: true), .cpu)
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

    /// A Control Center cold start launches the app in the background: it never asks for the Neural Engine.
    func testBackgroundLoadGoesStraightToTheCPU() async throws {
        let engines = FakeEngines(), lines = Lines()
        let t = make(engines, AppState(background: true), lines)
        try await t.load()
        XCTAssertEqual(engines.loads, [.cpu])
        XCTAssertEqual(t.compute, .cpu)
        XCTAssertTrue(lines.all[0].hasPrefix("speech model: loaded on CPU in "), lines.all[0])
        XCTAssertTrue(lines.all[0].hasSuffix("(app background)"), lines.all[0])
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
