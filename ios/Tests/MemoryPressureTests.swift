import XCTest
@testable import Murmur

private final class UnloadSpyCleaner: CleanupEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var _loads = 0, _unloads = 0, _cleans = 0
    var loads: Int { lock.lock(); defer { lock.unlock() }; return _loads }
    var unloads: Int { lock.lock(); defer { lock.unlock() }; return _unloads }
    var cleans: Int { lock.lock(); defer { lock.unlock() }; return _cleans }

    func load(model: URL, gpuLayers: Int) async throws { lock.lock(); _loads += 1; lock.unlock() }
    func clean(_ text: String, style: Style) async throws -> (String, CleanupStats) {
        lock.lock(); _cleans += 1; lock.unlock()
        return ("Please send the report.", CleanupStats())
    }
    func unload() { lock.lock(); _unloads += 1; lock.unlock() }
}

/// A speech engine like Parakeet: a cancelled load keeps nothing, and transcribing after an unload fails.
private final class GatedTranscriber: Transcriber, @unchecked Sendable {
    struct NotLoaded: Error {}
    private let lock = NSLock()
    private var _loads = 0, _unloads = 0, _loaded = false, _transcribing = false
    let loadGate = OpenGate(), transcribeGate = OpenGate()
    var loads: Int { lock.lock(); defer { lock.unlock() }; return _loads }
    var unloads: Int { lock.lock(); defer { lock.unlock() }; return _unloads }
    var transcribing: Bool { lock.lock(); defer { lock.unlock() }; return _transcribing }

    init(gateLoad: Bool, gateTranscribe: Bool) {
        if !gateLoad { loadGate.open() }
        if !gateTranscribe { transcribeGate.open() }
    }
    func load() async throws {
        lock.lock(); _loads += 1; lock.unlock()
        await loadGate.wait()
        try Task.checkCancellation()
        lock.lock(); _loaded = true; lock.unlock()
    }
    func transcribe(_ samples16k: [Float]) async throws -> String {
        lock.lock(); _transcribing = true; lock.unlock()
        await transcribeGate.wait()
        lock.lock(); defer { lock.unlock() }
        guard _loaded else { throw NotLoaded() }
        return "please send the report"
    }
    func unload() { lock.lock(); _unloads += 1; _loaded = false; lock.unlock() }
}

private final class OpenGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    func wait() async {
        await withCheckedContinuation { c in
            lock.lock()
            if opened { lock.unlock(); c.resume() } else { continuation = c; lock.unlock() }
        }
    }
    func open() {
        lock.lock(); opened = true; let c = continuation; continuation = nil; lock.unlock()
        c?.resume()
    }
}

private struct CancelledLoadPipeline: DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult { throw CancellationError() }
}

@MainActor
final class MemoryPressureTests: XCTestCase {
    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// A warning frees only the cleanup model; the speech model stays loaded for the next dictation.
    func testWarningUnloadsOnlyTheCleanupModel() async {
        var order: [String] = []
        let relief = MemoryPressureRelief(unloadCleanup: { order.append("cleanup") }, unloadSpeech: { order.append("speech") })
        await relief.relieve(.warning)
        XCTAssertEqual(order, ["cleanup"])
    }

    /// Critical pressure unloads the cleanup model first, then the speech model.
    func testCriticalPressureUnloadsCleanupBeforeSpeech() async {
        var order: [String] = []
        let relief = MemoryPressureRelief(unloadCleanup: { order.append("cleanup") }, unloadSpeech: { order.append("speech") })
        await relief.relieve(.critical)
        XCTAssertEqual(order, ["cleanup", "speech"])
    }

    /// The speech model unload does not start until the cleanup unload has finished.
    func testSpeechUnloadWaitsForCleanup() async {
        let gate = UnloadGate()
        let order = OrderLog()
        let relief = MemoryPressureRelief(
            unloadCleanup: {
                order.append("cleanup-start")
                await gate.wait()
                order.append("cleanup-end")
            },
            unloadSpeech: { order.append("speech") }
        )
        let task = Task { await relief.relieve(.critical) }
        await waitUntil { order.values.contains("cleanup-start") }
        XCTAssertEqual(order.values, ["cleanup-start"], "speech unloaded before cleanup finished")
        await gate.open()
        await task.value
        XCTAssertEqual(order.values, ["cleanup-start", "cleanup-end", "speech"])
    }

    /// The UIKit memory warning notification is wired to the warning level.
    func testMemoryWarningNotificationUnloadsCleanup() async {
        let center = NotificationCenter()
        let order = OrderLog()
        let relief = MemoryPressureRelief(unloadCleanup: { order.append("cleanup") }, unloadSpeech: { order.append("speech") })
        relief.observe(center: center)
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await waitUntil { order.values == ["cleanup"] }
        XCTAssertEqual(order.values, ["cleanup"])
    }

    /// Through the real cleanup actor: unloading frees the engine and the next cleanup loads it again.
    func testCleanupModelUnloadsAndReloadsOnDemand() async throws {
        let cleaner = UnloadSpyCleaner()
        let model = URL(fileURLWithPath: "/tmp/stub.gguf")
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { model })
        _ = try await cleanup.cleanup(raw: "um please send the report", style: .polish)
        XCTAssertEqual(cleaner.loads, 1)
        XCTAssertEqual(cleaner.cleans, 1)

        await cleanup.unload()
        XCTAssertEqual(cleaner.unloads, 1)

        _ = try await cleanup.cleanup(raw: "um please send the report", style: .polish)
        XCTAssertEqual(cleaner.loads, 2, "cleanup model did not reload after being unloaded")
    }

    /// With the real cleanup actor behind the relief, the cleanup engine is unloaded before speech is touched.
    func testReliefUnloadsTheRealCleanupModelFirst() async throws {
        let cleaner = UnloadSpyCleaner()
        let model = URL(fileURLWithPath: "/tmp/stub.gguf")
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { model })
        _ = try await cleanup.cleanup(raw: "um please send the report", style: .polish)
        var order: [String] = []
        let relief = MemoryPressureRelief(
            unloadCleanup: { await cleanup.unload(); order.append("cleanup") },
            unloadSpeech: {
                XCTAssertEqual(cleaner.unloads, 1, "speech unloaded before the cleanup engine was freed")
                order.append("speech")
            }
        )
        await relief.relieve(.critical)
        XCTAssertEqual(order, ["cleanup", "speech"])
        XCTAssertEqual(cleaner.unloads, 1)
    }

    private func livePipeline(_ fake: GatedTranscriber) -> (SpeechModel, LocalDictationPipeline) {
        let speech = SpeechModel(loader: SpeechModelLoader(transcriber: fake), filesPresent: { true }, downloader: { _ in })
        let cleanup = DictationCleanup(cleaner: UnloadSpyCleaner(), modelURL: { nil }, options: { .allOff })
        return (speech, LocalDictationPipeline(speech: speech, cleanup: cleanup))
    }

    /// Critical pressure while a dictation waits on the speech load: the load is not cancelled, the dictation gets
    /// its text, and the model is freed only once the dictation is done.
    func testSpeechUnloadWaitsForADictationWaitingOnTheLoad() async throws {
        let fake = GatedTranscriber(gateLoad: true, gateTranscribe: false)
        let (speech, pipeline) = livePipeline(fake)
        await waitUntil { fake.loads == 1 }   // the launch warm-up started the load
        let run = Task { try await pipeline.run(samples: [0.1], style: .strict) }
        try await Task.sleep(nanoseconds: 50_000_000)   // the dictation is now waiting on that load
        await speech.unload()
        XCTAssertEqual(fake.unloads, 0, "speech unloaded under a dictation waiting on its load")
        fake.loadGate.open()
        let result = try await run.value
        XCTAssertEqual(result.raw, "please send the report")
        XCTAssertEqual(fake.loads, 1, "the load was cancelled and had to start again")
        XCTAssertEqual(fake.unloads, 1, "the deferred unload did not run after the dictation")
    }

    /// Critical pressure during a transcription: the model stays loaded until it returns, then is freed and reloads on demand.
    func testSpeechUnloadWaitsForATranscriptionInFlight() async throws {
        let fake = GatedTranscriber(gateLoad: false, gateTranscribe: true)
        let (speech, pipeline) = livePipeline(fake)
        try await speech.prepare()
        let run = Task { try await pipeline.run(samples: [0.1], style: .strict) }
        await waitUntil { fake.transcribing }
        await speech.unload()
        XCTAssertEqual(fake.unloads, 0, "speech unloaded under a transcription in flight")
        fake.transcribeGate.open()
        let result = try await run.value
        XCTAssertEqual(result.raw, "please send the report")
        XCTAssertEqual(fake.unloads, 1)
        XCTAssertEqual(speech.state, .unloaded, "the deferred unload ran but readiness still said ready")

        let again = try await pipeline.run(samples: [0.1], style: .strict)
        XCTAssertEqual(again.raw, "please send the report")
        XCTAssertEqual(fake.loads, 2, "an unloaded model loads again for the next dictation")
    }

    /// A cancelled load is never silent: the keyboard and Home get a message and the audio stays recoverable.
    func testCancelledLoadReportsAnErrorAndKeepsTheAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = [Float](repeating: 0.1, count: 8_000)
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { CancelledLoadPipeline() }, audio: audio, defaults: defaults, live: RecordingLiveActivity())
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        XCTAssertEqual(store.pending?.failure, ListeningSession.interruptedMessage, "the keyboard was not told")
        XCTAssertEqual(session.lastError, ListeningSession.interruptedMessage, "Home shows no error")
        let recording = try XCTUnwrap(try archive.recordings().first)
        await session.recoveryScanned()
        XCTAssertEqual(session.recoverable, [recording], "the audio is not recoverable")
        session.stop()
    }
}

/// Holds the cleanup unload open so the ordering of the speech unload can be observed.
@MainActor
private final class UnloadGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() { isOpen = true; continuation?.resume(); continuation = nil }
}

@MainActor
private final class OrderLog {
    var values: [String] = []
    func append(_ s: String) { values.append(s) }
}
