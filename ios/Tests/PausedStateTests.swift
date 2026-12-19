import AVFoundation
import XCTest
@testable import Murmur

private struct PausedPipeline: DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        DictationResult(raw: "hello there", cleaned: "Hello there.", style: style)
    }
}

/// Follow-up 5: during an interruption (a call, another recorder) Home and the Live Activity say paused
/// instead of overstating "listening" or "recording", until the interruption ends.
@MainActor
final class PausedStateTests: XCTestCase {
    private struct Rig {
        let store: SharedStore
        let audio: SpySessionAudio
        let session: ListeningSession
        let live: RecordingLiveActivity
    }

    private func rig() -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.always.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = SpySessionAudio()
        let live = RecordingLiveActivity()
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { PausedPipeline() },
                                       audio: audio, defaults: defaults, live: live)
        addTeardownBlock { @MainActor in session.stop() }
        return Rig(store: store, audio: audio, session: session, live: live)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func interrupt(_ type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions = []) {
        var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if type == .ended { info[AVAudioSessionInterruptionOptionKey] = options.rawValue }
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: info)
    }

    func testInterruptionShowsPausedUntilItEnds() async throws {
        let r = rig()
        try await r.session.start()
        XCTAssertEqual(r.live.last?.paused, false)

        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }
        XCTAssertTrue(r.session.interrupted, "Home still said listening while another app held the microphone")
        XCTAssertEqual(r.live.last?.paused, true, "the Live Activity still said listening during a call")
        let p = ListeningActivityPresentation(state: try XCTUnwrap(r.live.last), coldStart: false)
        XCTAssertEqual(p.title, "Murmur is paused")
        XCTAssertEqual(p.symbol, "pause.circle")
        XCTAssertEqual(p.detail, .paused)
        XCTAssertEqual(p.action, .stop, "Stop stays available while paused")
        let on = ListeningActivityPresentation(state: .init(expiresAt: nil, dictating: true, paused: true), coldStart: true)
        XCTAssertEqual(on.title, "Murmur is paused", "a paused recording says paused with the flag on too")
        XCTAssertEqual(on.detail, .paused)

        interrupt(.ended, options: [.shouldResume])
        await waitUntil { r.audio.restartCount == 1 }
        XCTAssertFalse(r.session.interrupted, "the paused state outlived the interruption")
        XCTAssertEqual(r.live.last?.paused, false)
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertNil(r.session.lastError)
    }

    func testDictationInFlightDuringAnInterruptionAlsoShowsPaused() async throws {
        let r = rig()
        try await r.session.start()
        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        r.audio.samples = [Float](repeating: 0.1, count: 8_000)
        await r.session.beginDictation(source: .keyboard)
        XCTAssertEqual(r.live.last?.dictating, true)

        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }
        XCTAssertEqual(r.session.state, .dictating, "the recording in flight is kept")
        XCTAssertTrue(r.session.interrupted)
        XCTAssertEqual(r.live.last?.paused, true, "the Live Activity said recording during the call")
        XCTAssertEqual(r.live.last?.dictating, true, "the dictation state is kept for the keyboard")
        XCTAssertTrue(ListeningActivityPresentation(state: try XCTUnwrap(r.live.last), coldStart: false).title == "Murmur is paused")

        interrupt(.ended, options: [.shouldResume])
        await waitUntil { r.audio.restartCount == 1 }
        XCTAssertFalse(r.session.interrupted)
        XCTAssertEqual(r.session.state, .dictating)
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }
        XCTAssertEqual(r.store.pending?.cleaned, "Hello there.")
    }

    /// An interruption that ends without a resume still stops listening; no paused state survives it.
    func testInterruptionEndWithoutResumeStillStopsUnpaused() async throws {
        let r = rig()
        try await r.session.start()
        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }
        XCTAssertTrue(r.session.interrupted)

        interrupt(.ended)
        await waitUntil { r.session.state == .off }
        XCTAssertEqual(r.session.lastError, "Listening stopped: another app took the microphone.")
        XCTAssertNil(r.live.active)
    }
}
