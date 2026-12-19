import XCTest
@testable import Murmur

private final class NoSpeech: Transcriber, @unchecked Sendable {
    func load() async throws {}
    func transcribe(_ samples16k: [Float]) async throws -> String { "never transcribed" }
    func unload() {}
}

@MainActor private final class FakeGuideRecording: GuideRecording {
    var activates = 0, deactivates = 0, starts = 0, stops = 0, begins = 0, ends = 0
    var startError: Error?
    var samples: [Float] = [0.25]

    func activate() throws { activates += 1 }
    func deactivate() { deactivates += 1 }
    func start() throws { if let startError { throw startError }; starts += 1 }
    func beginCapture() { begins += 1 }
    func endCapture() -> [Float] { ends += 1; return samples }
    func stop() { stops += 1 }
}

private struct FakeMicError: Error {}

@MainActor
final class GuideRecorderTests: XCTestCase {
    private func makeRecorder(_ audio: FakeGuideRecording) -> GuideRecorder {
        GuideRecorder(speech: SpeechModel(loader: SpeechModelLoader(transcriber: NoSpeech()), filesPresent: { true }), audio: audio)
    }

    /// Regression: tapping "Use a Sample Sentence" (or any other route off the recording page) while recording
    /// stopped the page without stopping GuideRecorder, so the mic kept running. Leaving stops it and discards the audio.
    func testLeavingTheRecordingPageStopsTheMicAndDiscardsTheRecording() throws {
        let audio = FakeGuideRecording()
        let recorder = makeRecorder(audio)
        var guide = GuidePreviewState()
        try recorder.start()
        guide.startRecording()
        XCTAssertTrue(recorder.isRecording)
        XCTAssertEqual([audio.activates, audio.starts, audio.begins], [1, 1, 1])

        leaveGuideRecording(guide: &guide, recorder: recorder)
        XCTAssertFalse(recorder.isRecording, "the mic kept running after leaving the page")
        XCTAssertEqual(audio.ends, 1, "the captured audio was not ended")
        XCTAssertEqual(audio.stops, 1, "the mic was not stopped")
        XCTAssertEqual(audio.deactivates, 1, "the record-only audio session stayed active")
        XCTAssertEqual(guide.capture, .idle)
        XCTAssertFalse(guide.isBusy)

        // A second leave (the button's own leave, then the page's onDisappear) does nothing.
        leaveGuideRecording(guide: &guide, recorder: recorder)
        XCTAssertEqual([audio.ends, audio.stops, audio.deactivates], [1, 1, 1])
    }

    /// Leaving while transcribing discards the guide state; cancel does not touch the mic the stop already ended.
    func testLeavingWhileTranscribingDiscardsTheGuideState() async throws {
        let audio = FakeGuideRecording()
        let recorder = makeRecorder(audio)
        var guide = GuidePreviewState()
        try recorder.start()
        guide.startRecording()
        guide.stopRecording()
        _ = try await recorder.stop()
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(audio.stops, 1)

        leaveGuideRecording(guide: &guide, recorder: recorder)
        XCTAssertEqual(guide.capture, .idle)
        XCTAssertEqual(audio.stops, 1)
    }

    func testCancelBeforeStartDoesNothing() {
        let audio = FakeGuideRecording()
        let recorder = makeRecorder(audio)
        recorder.cancel()
        XCTAssertEqual([audio.ends, audio.stops, audio.deactivates], [0, 0, 0])
    }

    func testFailedMicStartReleasesTheAudioSession() {
        let audio = FakeGuideRecording()
        audio.startError = FakeMicError()
        let recorder = makeRecorder(audio)
        var guide = GuidePreviewState()
        XCTAssertThrowsError(try recorder.start())
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(audio.deactivates, 1, "the record-only session stayed active after the mic failed to start")
        leaveGuideRecording(guide: &guide, recorder: recorder)
        XCTAssertEqual(audio.stops, 0)
    }
}
