import Combine
import XCTest
@testable import Murmur

private final class FakeTranscriber: Transcriber, @unchecked Sendable {
    private let lock = NSLock()
    private var _loads = 0, _transcribes = 0, _unloads = 0, _loadError: Error?
    var gate: Gate?
    var loadError: Error? {
        get { lock.lock(); defer { lock.unlock() }; return _loadError }
        set { lock.lock(); _loadError = newValue; lock.unlock() }
    }
    var loads: Int { lock.lock(); defer { lock.unlock() }; return _loads }
    var transcribes: Int { lock.lock(); defer { lock.unlock() }; return _transcribes }
    var unloads: Int { lock.lock(); defer { lock.unlock() }; return _unloads }
    var text = "word for word stays as spoken"

    func load() async throws {
        lock.lock(); _loads += 1; let gate = self.gate; lock.unlock()
        if let gate { await gate.wait() }
        if let error = loadError { throw error }
    }
    func transcribe(_ samples16k: [Float]) async throws -> String {
        lock.lock(); _transcribes += 1; lock.unlock()
        return text
    }
    func unload() { lock.lock(); _unloads += 1; lock.unlock() }
}

private final class Gate: @unchecked Sendable {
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

private struct FakeError: Error {}
private let stubModel = URL(fileURLWithPath: "/tmp/stub.gguf")

private final class SpyCleaner: CleanupEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var _loads = 0, _cleans = 0
    var loads: Int { lock.lock(); defer { lock.unlock() }; return _loads }
    var cleans: Int { lock.lock(); defer { lock.unlock() }; return _cleans }
    func load(model: URL, gpuLayers: Int) async throws { lock.lock(); _loads += 1; lock.unlock() }
    func clean(_ text: String, style: Style) async throws -> (String, CleanupStats) {
        lock.lock(); _cleans += 1; lock.unlock()
        return ("cleaned", CleanupStats())
    }
    func unload() {}
}

@MainActor
final class SpeechModelTests: XCTestCase {
    private func makeModel(_ fake: FakeTranscriber, filesPresent: @escaping () -> Bool = { true }, downloader: @escaping @MainActor (@escaping @MainActor (Double?) -> Void) async throws -> Void = { _ in }) -> SpeechModel {
        SpeechModel(loader: SpeechModelLoader(transcriber: fake), filesPresent: filesPresent, downloader: downloader)
    }

    /// The guide and the live pipeline use the same loader; concurrent prepare and transcribe share one load.
    func testGuideAndLivePipelineShareOneSpeechLoader() async throws {
        let fake = FakeTranscriber()
        let shared = makeModel(fake)
        let guide = GuideRecorder(speech: shared)
        let pipeline = LocalDictationPipeline(speech: shared, cleanup: DictationCleanup(cleaner: SpyCleaner(), modelURL: { nil }))
        XCTAssertTrue(guide.speech === shared)
        let pipelineSpeech = await pipeline.speech
        XCTAssertTrue(pipelineSpeech === shared)
        let defaultPipelineSpeech = await LocalDictationPipeline().speech
        XCTAssertTrue(defaultPipelineSpeech === SpeechModel.shared)
        XCTAssertTrue(GuideRecorder().speech === SpeechModel.shared)

        async let first: Void = shared.prepare()
        async let second: Void = shared.prepare()
        let text = try await shared.transcribe([0.1])
        try await first
        try await second
        XCTAssertEqual(fake.loads, 1, "one load for the guide, the pipeline and the direct calls")
        XCTAssertEqual(fake.transcribes, 1)
        XCTAssertEqual(text, fake.text)
        XCTAssertEqual(shared.state, .ready)
    }

    func testReadinessGoesFromDownloadingToPreparingToReady() async throws {
        let gate = Gate()
        let fake = FakeTranscriber()
        fake.gate = gate
        var files = false
        let model = makeModel(fake, filesPresent: { files }) { progress in
            progress(0.25)
            progress(0.75)
            files = true
        }
        var states: [SpeechModelState] = []
        let sink = model.$state.sink { states.append($0) }
        XCTAssertEqual(model.state, .notDownloaded)

        try await model.downloadIfNeeded()
        XCTAssertEqual(model.state, .preparing, "files on disk are not ready until the model is loaded")
        gate.open()
        try await model.prepare()
        XCTAssertEqual(model.state, .ready)
        sink.cancel()
        XCTAssertEqual(states, [.notDownloaded, .downloading(progress: 0), .downloading(progress: 0.25), .downloading(progress: 0.75), .preparing, .ready])
    }

    /// Partial files during a download are not a model: prepare neither loads them nor leaves downloading.
    func testPrepareDuringDownloadKeepsDownloading() async throws {
        let gate = Gate()
        let fake = FakeTranscriber()
        var files = false
        let model = makeModel(fake, filesPresent: { files }) { progress in
            files = true   // the first files have landed; the rest are still downloading
            progress(0.5)
            await gate.wait()
        }
        let download = Task { try await model.downloadIfNeeded() }
        while model.state != .downloading(progress: 0.5) { await Task.yield() }

        do { try await model.prepare(); XCTFail("prepared a partial download") } catch SpeechModelError.notDownloaded {} catch { XCTFail("unexpected \(error)") }
        XCTAssertEqual(model.state, .downloading(progress: 0.5), "a load flipped downloading to preparing")
        XCTAssertEqual(fake.loads, 0, "partial files were loaded")

        gate.open()
        try await download.value
        try await model.prepare()
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(fake.loads, 1)
    }

    func testDownloadFailureAndCancellationAreExposed() async {
        let fake = FakeTranscriber()
        let failing = makeModel(fake, filesPresent: { false }) { _ in throw FakeError() }
        do { try await failing.downloadIfNeeded(); XCTFail("expected the download to throw") } catch {}
        if case .failed = failing.state {} else { XCTFail("a failed download shows as failed, got \(failing.state)") }

        let cancelled = SpeechModel(loader: SpeechModelLoader(transcriber: fake), filesPresent: { false }, downloader: { _ in throw CancellationError() })
        do { try await cancelled.downloadIfNeeded(); XCTFail("expected cancellation") } catch is CancellationError {} catch { XCTFail("expected CancellationError, got \(error)") }
        XCTAssertEqual(cancelled.state, .notDownloaded)
    }

    func testPrepareFailureIsExposedAndCanBeRetried() async throws {
        let fake = FakeTranscriber()
        fake.loadError = FakeError()
        var files = false
        let model = makeModel(fake, filesPresent: { files })
        files = true
        do { try await model.prepare(); XCTFail("expected load failure") } catch {}
        if case .failed = model.state {} else { XCTFail("a failed load shows as failed, got \(model.state)") }
        XCTAssertEqual(fake.loads, 1)

        fake.loadError = nil
        try await model.prepare()
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(fake.loads, 2, "a failed load is retried, not stuck")
    }

    /// Damaged files: only the user's retry replaces them, and only after one more load has failed.
    func testRetryDownloadReplacesFilesThatStillDoNotLoad() async throws {
        let fake = FakeTranscriber()
        fake.loadError = FakeError()
        var files = true, removed = 0, downloads = 0
        let model = SpeechModel(loader: SpeechModelLoader(transcriber: fake), filesPresent: { files },
                                removeFiles: { removed += 1; files = false },
                                downloader: { _ in
                                    downloads += 1
                                    try await Task.sleep(for: .milliseconds(50))
                                    files = true
                                    fake.loadError = nil
                                })
        do { try await model.prepare(); XCTFail("expected load failure") } catch {}
        try await model.downloadIfNeeded()   // what the guide's page does by itself
        do { try await model.prepare(); XCTFail("expected load failure") } catch {}
        XCTAssertEqual(removed, 0, "a failed load deleted the files")
        XCTAssertEqual(downloads, 0)

        // Two taps replace the files once.
        async let first: Void = model.retryDownload()
        async let second: Void = model.retryDownload()
        _ = try? await first
        _ = try? await second
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(downloads, 1)
        try await model.prepare()
        XCTAssertEqual(model.state, .ready)
    }

    /// The files count as missing until the last one lands. A dictation or Turn on meanwhile must not show the running
    /// download as not downloaded, which would offer a second one that writes the same files.
    func testPrepareAndRetryDuringADownloadDoNotStartAnother() async throws {
        let gate = Gate()
        var files = false, downloads = 0
        let model = makeModel(FakeTranscriber(), filesPresent: { files }) { progress in
            downloads += 1
            progress(0.5)
            await gate.wait()
            files = true
        }
        let download = Task { try await model.downloadIfNeeded() }
        while model.state != .downloading(progress: 0.5) { await Task.yield() }
        do { try await model.prepare(); XCTFail("prepared a missing model") } catch SpeechModelError.notDownloaded {}
        XCTAssertEqual(model.state, .downloading(progress: 0.5))
        gate.open()
        try await model.retryDownload()
        try await download.value
        XCTAssertEqual(downloads, 1)
        try await model.prepare()
        XCTAssertEqual(model.state, .ready)
    }

    func testRetryDownloadKeepsFilesThatLoadNow() async throws {
        let fake = FakeTranscriber()
        fake.loadError = FakeError()
        let model = SpeechModel(loader: SpeechModelLoader(transcriber: fake), filesPresent: { true },
                                removeFiles: { XCTFail("deleted good files") }, downloader: { _ in XCTFail("downloaded again") })
        do { try await model.prepare(); XCTFail("expected load failure") } catch {}
        fake.loadError = nil
        try await model.retryDownload()
        XCTAssertEqual(model.state, .ready)
    }

    func testNotDownloadedCannotPrepare() async {
        let fake = FakeTranscriber()
        let model = makeModel(fake, filesPresent: { false })
        do { try await model.prepare(); XCTFail("expected notDownloaded") } catch SpeechModelError.notDownloaded {} catch { XCTFail("unexpected \(error)") }
        XCTAssertEqual(model.state, .notDownloaded)
        XCTAssertEqual(fake.loads, 0)
    }

    /// Regression (follow-up 1): after a memory-pressure unload, readiness says unloaded instead of ready,
    /// and the next use loads the model again.
    func testUnloadShowsUnloadedAndReloadsOnTheNextUse() async throws {
        let fake = FakeTranscriber()
        let model = makeModel(fake)
        try await model.prepare()
        XCTAssertEqual(model.state, .ready)
        await model.unload()
        XCTAssertEqual(fake.unloads, 1)
        XCTAssertEqual(model.state, .unloaded, "readiness still said ready after the model was freed")
        try await model.prepare()
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(fake.loads, 2, "the next use did not reload the model")
    }

    /// Regression (follow-up 1): the pipeline's warm-up (listening begins, a dictation starts) reloads an unloaded
    /// model, so the reload happens while the user talks rather than after they stop.
    func testWarmReloadsAnUnloadedSpeechModel() async throws {
        let fake = FakeTranscriber()
        let speech = makeModel(fake)
        let pipeline = LocalDictationPipeline(speech: speech, cleanup: DictationCleanup(cleaner: SpyCleaner(), modelURL: { nil }))
        await pipeline.warm(style: .polish)
        XCTAssertEqual(fake.loads, 1)
        await speech.unload()
        XCTAssertEqual(fake.unloads, 1)
        await pipeline.warm(style: .polish)
        XCTAssertEqual(fake.loads, 2, "warm after an unload left the model unloaded until the user stopped talking")
        XCTAssertEqual(speech.state, .ready)
    }

    /// Regression (review N2): after a memory-pressure unload the guide's "Start dictating" stays available, and
    /// starting warms the model back to ready.
    func testGuideCanStartAfterAnUnloadAndItsWarmReloads() async throws {
        let fake = FakeTranscriber()
        let speech = makeModel(fake)
        try await speech.prepare()
        await speech.unload()
        XCTAssertEqual(speech.state, .unloaded)
        XCTAssertTrue(GuideRecorder.canStart(speech.state), "the guide's Start dictating stayed disabled after an unload")
        GuideRecorder(speech: speech).warm()
        let deadline = Date().addingTimeInterval(5)
        while speech.state != .ready && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(speech.state, .ready)
        XCTAssertEqual(fake.loads, 2, "starting the guide's recording did not reload the model")
        for state: SpeechModelState in [.notDownloaded, .preparing, .downloading(progress: 0.5), .failed("x")] {
            XCTAssertFalse(GuideRecorder.canStart(state), "\(state) must keep Start dictating disabled")
        }
        XCTAssertTrue(GuideRecorder.canStart(.ready))
    }

    /// Regression (review B2): after an unload, Start warms the model; while the reload is in flight and after it
    /// fails, Finish dictation stays enabled so the mic can be stopped, and stopping leaves the guide out of recording.
    func testGuideFinishStaysEnabledWhileTheModelReloadsAndAfterAReloadFailure() async throws {
        let gate = Gate()
        let fake = FakeTranscriber()
        let speech = makeModel(fake)
        try await speech.prepare()
        await speech.unload()
        XCTAssertEqual(speech.state, .unloaded)

        let recorder = GuideRecorder(speech: speech)
        var guide = GuidePreviewState()
        guide.startRecording()
        fake.gate = gate
        recorder.warm()   // what start() does once the mic is running
        let deadline = Date().addingTimeInterval(5)
        while speech.state != .preparing && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(speech.state, .preparing, "starting did not reload the unloaded model")
        XCTAssertTrue(GuideRecorder.buttonEnabled(capture: guide.capture, micGranted: true, state: speech.state),
                      "Finish dictation was disabled while the model reloaded")
        XCTAssertFalse(GuideRecorder.buttonEnabled(capture: .idle, micGranted: true, state: speech.state),
                       "Start dictating must stay disabled while the model prepares")

        fake.loadError = FakeError()
        gate.open()
        do { try await speech.prepare(); XCTFail("expected the reload to fail") } catch {}
        if case .failed = speech.state {} else { XCTFail("a failed reload shows as failed, got \(speech.state)") }
        XCTAssertTrue(GuideRecorder.buttonEnabled(capture: guide.capture, micGranted: true, state: speech.state),
                      "Finish dictation was disabled after a failed reload")
        XCTAssertFalse(GuideRecorder.buttonEnabled(capture: .idle, micGranted: true, state: speech.state),
                       "Start dictating must stay disabled after a failed reload")

        // Tapping Finish stops recording; the failed reload fails the transcription and the guide leaves recording.
        guide.stopRecording()
        XCTAssertEqual(guide.capture, .transcribing)
        XCTAssertFalse(GuideRecorder.buttonEnabled(capture: guide.capture, micGranted: true, state: speech.state))
        do { _ = try await recorder.stop(); XCTFail("expected the failed reload to fail the transcription") }
        catch { guide.failTranscription() }
        XCTAssertEqual(guide.capture, .nothingHeard)
        XCTAssertFalse(guide.isBusy, "the guide stayed busy after Finish")
    }

    /// The model reports whether its files are on disk, for the cold-start gate (follow-up 3).
    func testHasFilesFollowsTheFilesOnDisk() {
        var files = false
        let model = makeModel(FakeTranscriber(), filesPresent: { files })
        XCTAssertFalse(model.hasFiles)
        files = true
        XCTAssertTrue(model.hasFiles)
    }

    /// Tidy through the live pipeline transcribes with the shared loader and never touches the cleanup model.
    func testTidyPipelineSkipsTheCleanupModel() async throws {
        let fake = FakeTranscriber()
        let speech = makeModel(fake)
        let spy = SpyCleaner()
        var modelLookups = 0
        let cleanup = DictationCleanup(cleaner: spy, modelURL: { modelLookups += 1; return stubModel })
        let pipeline = LocalDictationPipeline(speech: speech, cleanup: cleanup)

        await pipeline.warm(style: .tidy)
        let result = try await pipeline.run(samples: [0.1], style: .tidy)
        XCTAssertEqual(result.raw, fake.text)
        XCTAssertEqual(result.cleaned, DictationCleanup.localRules(fake.text, terms: [], options: .standard).text,
                       "Tidy did not run the local rules with every rule on")
        XCTAssertEqual(fake.loads, 1, "warm and run share the one load")
        XCTAssertEqual(spy.loads, 0)
        XCTAssertEqual(spy.cleans, 0)
        XCTAssertEqual(modelLookups, 0, "Tidy never even looks up the cleanup model")
    }
}
