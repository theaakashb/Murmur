import AVFoundation
import XCTest
@testable import Murmur

private struct AudioFakePipeline: DictationPipeline {
    var cleaned = "Hello there."
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        DictationResult(raw: "hello there", cleaned: cleaned, style: style)
    }
}

/// Audio double that records lifecycle calls and can fail a restart, for interruption and route-change tests.
@MainActor
final class SpySessionAudio: SessionAudio {
    var onWriteFailure: (@Sendable () -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var onLimit: (@Sendable () -> Void)?
    var onConfigChange: (@Sendable () -> Void)?
    var samples: [Float] = []
    private(set) var startCount = 0, restartCount = 0, suspendCount = 0, stopCount = 0
    private(set) var capturing = false
    var failRestart = false

    func start() async throws { startCount += 1 }
    func restart() throws {
        if failRestart { throw SessionError.noInput }
        restartCount += 1
    }
    func suspend() { suspendCount += 1 }
    func stop() { stopCount += 1; capturing = false }
    func beginCapture(file: FileHandle) { capturing = true }
    func endCapture() -> (samples: [Float], writeFailed: Bool) {
        capturing = false
        let s = samples; samples = []
        return (s, false)
    }
}

@MainActor
final class WaveformIPCTests: XCTestCase {
    private struct Rig {
        let store: SharedStore
        let audio: SpySessionAudio
        let session: ListeningSession
        var notes: [String] { noteBox.notes }
        let noteBox: NoteBox
    }
    private final class NoteBox { var notes: [String] = [] }

    private func rig() -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.always.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = SpySessionAudio()
        let box = NoteBox()
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { AudioFakePipeline() },
                                       audio: audio, defaults: defaults, live: RecordingLiveActivity(), postNote: { box.notes.append($0) })
        addTeardownBlock { @MainActor in session.stop() }
        return Rig(store: store, audio: audio, session: session, noteBox: box)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// Waveform samples are throttled onto their own file and note; session.json is not touched by them.
    func testWaveformUsesItsOwnThrottledChannel() async throws {
        let r = rig()
        try await r.session.start()
        await r.session.beginDictation(source: .app)
        XCTAssertEqual(r.session.state, .dictating)
        let sessionURL = r.store.dir.appendingPathComponent("session.json")
        let sessionBefore = try Data(contentsOf: sessionURL)
        r.noteBox.notes.removeAll()

        let t0 = Date()
        r.session.micLevel(0.2, now: t0)
        XCTAssertEqual(r.store.waveform?.level, 0.2)
        XCTAssertEqual(try Data(contentsOf: sessionURL), sessionBefore, "waveform rewrote control state")
        XCTAssertEqual(r.notes, [Murmur.Note.levelChanged])

        // Inside the 0.1 s window: throttled, no write and no note.
        r.noteBox.notes.removeAll()
        r.session.micLevel(0.4, now: t0.addingTimeInterval(0.05))
        XCTAssertEqual(r.store.waveform?.level, 0.2, "waveform was not throttled")
        XCTAssertTrue(r.notes.isEmpty)
        XCTAssertEqual(r.session.level, 0.4, "the local level still follows every sample")

        r.session.micLevel(0.6, now: t0.addingTimeInterval(0.11))
        XCTAssertEqual(r.store.waveform?.level, 0.6)
        XCTAssertEqual(r.notes, [Murmur.Note.levelChanged])
        XCTAssertEqual(try Data(contentsOf: sessionURL), sessionBefore)
    }

    /// A control change writes session.json and posts stateChanged at once, even inside the waveform throttle window;
    /// waveform samples while processing are ignored.
    func testControlMessagesAreImmediateAndNeverDroppedByWaveformThrottling() async throws {
        let r = rig()
        try await r.session.start()
        await r.session.beginDictation(source: .app)
        let t0 = Date()
        r.session.micLevel(0.3, now: t0)   // just used the waveform window
        r.noteBox.notes.removeAll()

        r.session.finishDictation()        // control change inside the same throttle window
        XCTAssertEqual(r.session.state, .processing)
        XCTAssertEqual(r.store.session.dictating, false)
        XCTAssertEqual(r.store.session.listening, true)
        XCTAssertEqual(r.notes, [Murmur.Note.stateChanged], "control message delayed or replaced by waveform traffic")

        r.session.micLevel(0.9, now: t0.addingTimeInterval(0.01))
        XCTAssertEqual(r.store.waveform?.level, 0.3, "waveform written while processing")

        await waitUntil { r.session.state == .listening }
        r.session.micLevel(0.4, now: t0.addingTimeInterval(0.2))
        XCTAssertEqual(r.store.waveform?.level, 0.3, "waveform written outside a dictation")

        // A fresh dictation resets the waveform window; a waveform write inside it still never delays Stop.
        await r.session.beginDictation(source: .app)
        r.noteBox.notes.removeAll()
        let t1 = Date()
        r.session.micLevel(0.4, now: t1)
        XCTAssertEqual(r.notes, [Murmur.Note.levelChanged])
        r.session.stop()
        XCTAssertEqual(r.session.state, .off)
        XCTAssertEqual(r.store.session.listening, false)
        XCTAssertEqual(r.notes, [Murmur.Note.levelChanged, Murmur.Note.stateChanged], "stop message was dropped after waveform traffic")
    }

    /// The keyboard animates from the waveform note and file, not from control state changes.
    func testKeyboardFollowsWaveformChannel() async throws {
        let r = rig()
        try await r.session.start()
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        model.micTapped()
        XCTAssertNotNil(r.store.request)
        await r.session.beginDictation(source: .keyboard)
        model.sessionChanged()
        XCTAssertEqual(model.phase, .talking)

        r.store.waveform = WaveformLevel(level: 0.7)
        model.levelChanged()
        XCTAssertEqual(model.levels.last, 0.7)

        // A control state change does not append a stale level from session.json.
        var s = r.store.session; s.level = 0; r.store.session = s
        model.sessionChanged()
        XCTAssertEqual(model.levels.last, 0.7)
        r.session.cancelDictation()
    }

    /// A missing or stale waveform.json never moves the keyboard's waveform.
    func testKeyboardIgnoresMissingAndStaleWaveform() async throws {
        let r = rig()
        try await r.session.start()
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        model.micTapped()
        await r.session.beginDictation(source: .keyboard)
        model.sessionChanged()
        XCTAssertEqual(model.phase, .talking)
        let before = model.levels

        r.store.waveform = nil
        model.levelChanged()
        XCTAssertEqual(model.levels, before, "a missing waveform file changed the waveform")

        r.store.waveform = WaveformLevel(level: 0.8, at: Date().addingTimeInterval(-10))
        model.levelChanged()
        XCTAssertEqual(model.levels, before, "a stale level from a lost write was drawn")

        r.store.waveform = WaveformLevel(level: 0.6)
        model.levelChanged()
        XCTAssertEqual(model.levels.last, 0.6)
        r.session.cancelDictation()
    }
}

@MainActor
final class AudioRecoveryTests: XCTestCase {
    private let speech = [Float](repeating: 0.1, count: 8_000)

    private struct Rig {
        let store: SharedStore
        let archive: RecordingArchive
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
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { AudioFakePipeline() },
                                       audio: audio, defaults: defaults, live: live)
        addTeardownBlock { @MainActor in session.stop() }
        return Rig(store: store, archive: archive, audio: audio, session: session, live: live)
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

    private func routeChanged(reason: AVAudioSession.RouteChangeReason = .newDeviceAvailable) {
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
                                       userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue])
    }

    // MARK: Interruptions

    func testInterruptionEndWithShouldResumeKeepsListeningAndRestartsCapture() async throws {
        let r = rig()
        try await r.session.start()
        XCTAssertEqual(r.session.state, .listening)

        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }
        XCTAssertEqual(r.session.state, .listening, "interruption began ended the listening session")
        XCTAssertTrue(r.store.session.listening)
        XCTAssertNil(r.session.lastError)

        interrupt(.ended, options: [.shouldResume])
        await waitUntil { r.audio.restartCount == 1 }
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertTrue(r.store.session.listening)
        XCTAssertNil(r.session.lastError)

        // Capture works again after the resume: no stuck state.
        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        r.audio.samples = speech
        await r.session.beginDictation(source: .keyboard)
        XCTAssertEqual(r.session.state, .dictating)
        XCTAssertTrue(r.audio.capturing)
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }
        XCTAssertEqual(r.store.pending?.request, req)
        XCTAssertEqual(r.store.pending?.cleaned, "Hello there.")
        XCTAssertNil(r.store.pending?.failure)
    }

    func testInterruptionEndWithoutResumeStopsListeningAndCanStartAgain() async throws {
        let r = rig()
        try await r.session.start()
        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }

        interrupt(.ended)
        await waitUntil { r.session.state == .off }
        XCTAssertEqual(r.session.state, .off)
        XCTAssertEqual(r.session.lastError, "Murmur stopped: another app took the microphone.")
        XCTAssertFalse(r.store.session.listening)
        XCTAssertGreaterThanOrEqual(r.audio.stopCount, 1)

        try await r.session.start()
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertTrue(r.store.session.listening)
    }

    func testInterruptionEndResumeFailureStopsInsteadOfLeavingADeadSession() async throws {
        let r = rig()
        try await r.session.start()
        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }
        r.audio.failRestart = true

        interrupt(.ended, options: [.shouldResume])
        await waitUntil { r.session.state == .off }
        XCTAssertEqual(r.session.state, .off)
        XCTAssertEqual(r.session.lastError, "Murmur stopped: another app took the microphone.")
        XCTAssertFalse(r.store.session.listening)
    }

    func testInterruptionEndingWhileDictatingKeepsTheRecordingRecoverable() async throws {
        let r = rig()
        r.audio.samples = speech
        try await r.session.start()
        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        await r.session.beginDictation(source: .keyboard)
        let recording = try XCTUnwrap(try r.archive.recordings().first)

        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }
        XCTAssertEqual(r.session.state, .dictating, "interruption began aborted the dictation in flight")

        interrupt(.ended)   // no resume: listening ends and the undelivered audio stays recoverable
        await waitUntil { r.session.state == .off }
        XCTAssertEqual(try r.archive.recordings(), [recording])
        await r.session.recoveryScanned()
        XCTAssertEqual(r.session.recoverable, [recording])
    }

    func testKeyboardDictationDuringInterruptionResumesCapture() async throws {
        let r = rig()
        try await r.session.start()
        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }

        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        r.audio.samples = speech
        await r.session.beginDictation(source: .keyboard)
        XCTAssertEqual(r.audio.restartCount, 1, "capture was not resumed for the keyboard dictation")
        XCTAssertEqual(r.session.state, .dictating)
        XCTAssertEqual(r.store.session.request, req)
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }
        XCTAssertEqual(r.store.pending?.cleaned, "Hello there.")
    }

    func testKeyboardDictationDuringInterruptionFailsCleanlyWhenItCannotResume() async throws {
        let r = rig()
        try await r.session.start()
        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }
        r.audio.failRestart = true

        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        await r.session.beginDictation(source: .keyboard)
        XCTAssertEqual(r.session.state, .off, "session stuck listening with a dead engine")
        XCTAssertFalse(r.store.session.listening)
        XCTAssertEqual(r.store.pending?.request, req)
        XCTAssertEqual(r.store.pending?.failure, "Murmur stopped: another app took the microphone.")
    }

    // MARK: Cancel

    /// Audio that Cancel could not delete stays on the phone, so Home must say so.
    func testCancelSaysSoWhenTheRecordingCannotBeDeleted() async throws {
        let r = rig()
        try await r.session.start()
        await r.session.beginDictation(source: .app)
        let recording = try XCTUnwrap(try r.archive.recordings().first)
        // A read-only folder: its files can be listed but not removed.
        let folder = r.archive.directory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }

        r.session.cancelDictation()
        await r.session.recoveryScanned()
        XCTAssertEqual(try r.archive.recordings(), [recording], "the delete was expected to fail")
        XCTAssertNotNil(r.session.lastError, "the canceled audio was kept without a word")
        XCTAssertEqual(r.session.state, .listening)
    }

    func testCancelDeletesTheRecordingWithoutAnError() async throws {
        let r = rig()
        try await r.session.start()
        await r.session.beginDictation(source: .app)
        XCTAssertEqual(try r.archive.recordings().count, 1)

        r.session.cancelDictation()
        await r.session.recoveryScanned()
        XCTAssertEqual(try r.archive.recordings(), [])
        XCTAssertNil(r.session.lastError)
        XCTAssertEqual(r.session.state, .listening)
    }

    // MARK: Route changes

    func testRouteChangeRestartsCaptureOnceAndKeepsDictation() async throws {
        let r = rig()
        try await r.session.start()
        // Both notifications arrive for one route change: one restart.
        routeChanged()
        r.audio.onConfigChange?()
        await waitUntil { r.audio.restartCount == 1 }
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(r.audio.restartCount, 1, "one route change restarted capture more than once")
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertNil(r.session.lastError)

        // A route change while dictating keeps the recording in progress and its samples.
        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        r.audio.samples = speech
        await r.session.beginDictation(source: .keyboard)
        XCTAssertTrue(r.audio.capturing)
        routeChanged()
        await waitUntil { r.audio.restartCount == 2 }
        XCTAssertEqual(r.session.state, .dictating)
        XCTAssertTrue(r.audio.capturing, "restart dropped capture")
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }
        XCTAssertEqual(r.store.pending?.cleaned, "Hello there.")
        XCTAssertNil(r.store.pending?.failure)
    }

    func testRouteChangeRestartFailureStopsInsteadOfStuckListening() async throws {
        let r = rig()
        try await r.session.start()
        r.audio.failRestart = true
        routeChanged()
        await waitUntil { r.session.state == .off }
        XCTAssertEqual(r.session.state, .off)
        XCTAssertNotNil(r.session.lastError)
        XCTAssertFalse(r.store.session.listening)
    }

    func testRouteChangeIsIgnoredWhileInterruptedOrOff() async throws {
        let r = rig()
        routeChanged()
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(r.audio.restartCount, 0, "route change while off touched the audio")

        try await r.session.start()
        interrupt(.began)
        await waitUntil { r.audio.suspendCount == 1 }
        routeChanged()
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(r.audio.restartCount, 0, "route change while interrupted restarted capture")
        XCTAssertEqual(r.session.state, .listening)

        interrupt(.ended, options: [.shouldResume])
        await waitUntil { r.audio.restartCount == 1 }
        XCTAssertEqual(r.session.state, .listening)
    }

    /// Regression (follow-up 2): a route change that cannot move the input — our own `setCategory` arrives as
    /// `.categoryChange`, an output override as `.override` — must not restart capture, because every restart
    /// clears the pre-roll ring and drops the first half second of a cold-start recording.
    func testRouteChangeThatDoesNotMoveTheInputDoesNotRestartCapture() async throws {
        let r = rig()
        try await r.session.start()
        routeChanged(reason: .categoryChange)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(r.audio.restartCount, 0, "our own setCategory restarted capture and dropped the pre-roll")
        routeChanged(reason: .override)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(r.audio.restartCount, 0, "an output-only override restarted capture")
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertNil(r.session.lastError)

        // A device change still restarts capture once, coalesced as before.
        routeChanged(reason: .oldDeviceUnavailable)
        r.audio.onConfigChange?()
        await waitUntil { r.audio.restartCount == 1 }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(r.audio.restartCount, 1, "one device change restarted capture more than once")
        XCTAssertEqual(r.session.state, .listening)
    }

    /// A dictation in flight across a filtered route change keeps its capture and samples.
    func testDictationSurvivesACategoryChangeWithoutARestart() async throws {
        let r = rig()
        try await r.session.start()
        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        r.audio.samples = speech
        await r.session.beginDictation(source: .keyboard)
        XCTAssertTrue(r.audio.capturing)
        routeChanged(reason: .categoryChange)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(r.audio.restartCount, 0, "a category change restarted capture mid-dictation")
        XCTAssertEqual(r.session.state, .dictating)
        XCTAssertTrue(r.audio.capturing)
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }
        XCTAssertEqual(r.store.pending?.cleaned, "Hello there.")
        XCTAssertNil(r.store.pending?.failure)
    }
}
