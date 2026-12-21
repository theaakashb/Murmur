import ActivityKit
import Combine
import UIKit
import XCTest
@testable import Murmur

private final class ReadinessTranscriber: Transcriber, @unchecked Sendable {
    private let lock = NSLock()
    private var _loadError: Error?
    var gate: ReadinessGate?
    var loadError: Error? {
        get { lock.lock(); defer { lock.unlock() }; return _loadError }
        set { lock.lock(); _loadError = newValue; lock.unlock() }
    }
    private func currentLoad() -> (ReadinessGate?, Error?) {
        lock.lock(); defer { lock.unlock() }
        return (gate, _loadError)
    }
    func load() async throws {
        let (gate, error) = currentLoad()
        if let gate { await gate.wait() }
        if let error { throw error }
    }
    func transcribe(_ samples16k: [Float]) async throws -> String { "ready text" }
    func unload() {}
}

private final class ReadinessGate: @unchecked Sendable {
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

private struct ReadinessError: Error {}

private struct ReadyPipeline: DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        DictationResult(raw: "ready text", cleaned: "Ready text.", style: style)
    }
}

/// The keyboard, Home, the go-back screen and the Live Activity say "Ready" only when the session is alive and
/// the speech model is loaded: loading, failed loads, unloads, a killed app and termination all clear it.
@MainActor
final class HonestReadyTests: XCTestCase {
    private let speech = [Float](repeating: 0.1, count: 8_000)

    private struct Rig {
        let store: SharedStore
        let audio: FakeSessionAudio
        let live: RecordingLiveActivity
        let speech: SpeechModel
        let session: ListeningSession
        let defaults: UserDefaults
        let transcriber: ReadinessTranscriber
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeRig(gate: ReadinessGate? = nil, loadError: Error? = nil) -> Rig {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let audio = FakeSessionAudio()
        let live = RecordingLiveActivity()
        let transcriber = ReadinessTranscriber()
        transcriber.gate = gate
        transcriber.loadError = loadError
        // Files present: the model starts preparing at once, so a closed gate holds it in "loading".
        let model = SpeechModel(loader: SpeechModelLoader(transcriber: transcriber), filesPresent: { true })
        let session = ListeningSession(store: store, archive: RecordingArchive(directory: root.appendingPathComponent("audio")),
                                       copy: { _ in }, pipeline: { ReadyPipeline() }, audio: audio, defaults: defaults,
                                       live: live, postNote: Darwin.post, speech: model)
        addTeardownBlock { @MainActor in session.stop() }
        return Rig(store: store, audio: audio, live: live, speech: model, session: session, defaults: defaults, transcriber: transcriber)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// A keyboard whose app answers the ping at once (the pong file is written; the test calls `pongArrived`).
    private func liveKeyboard(_ store: SharedStore, pings: @escaping (Int) -> Void = { _ in }) -> (KeyboardModel, FakeKeyboardHost) {
        var count = 0
        let model = KeyboardModel(sendPing: { store, ping in
            count += 1; pings(count)
            store.pong = AppPong(id: ping.id)
        })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: store)
        model.pongArrived()
        return (model, host)
    }

    // MARK: Loading, loaded, failed, unloaded

    func testLoadingSessionIsGettingReadyThenReadyWhenTheModelLoads() async throws {
        let gate = ReadinessGate()
        let r = makeRig(gate: gate)
        try await r.session.start()
        XCTAssertEqual(r.store.session.speechReadiness, .loading, "session.json says loading while the model loads")
        XCTAssertEqual(r.live.begins.first?.speechReadiness, .loading)

        let (model, _) = liveKeyboard(r.store)
        XCTAssertTrue(model.listening)
        XCTAssertEqual(model.speechReadiness, .loading)
        let loading = ListeningActivityPresentation(state: try XCTUnwrap(r.live.last), coldStart: false)
        XCTAssertEqual(loading.title, "Murmur is getting ready")
        XCTAssertEqual(loading.detail, .loading)

        gate.open()
        await waitUntil { r.speech.state == .ready && r.store.session.speechReadiness == .ready }
        XCTAssertEqual(r.store.session.speechReadiness, .ready, "the session file turns ready when the load finishes")
        XCTAssertEqual(r.live.last?.speechReadiness, .ready, "the Live Activity is updated with it")
        model.sessionChanged()
        XCTAssertEqual(model.speechReadiness, .ready)
        let ready = ListeningActivityPresentation(state: try XCTUnwrap(r.live.last), coldStart: false)
        XCTAssertEqual(ready.title, "Murmur is ready")
        XCTAssertEqual(ready.detail, .listening)
        r.session.stop()
    }

    func testFailedLoadClearsReadyWhileListening() async throws {
        let gate = ReadinessGate()
        let r = makeRig(gate: gate, loadError: ReadinessError())
        try await r.session.start()
        XCTAssertEqual(r.store.session.speechReadiness, .loading)
        let (model, _) = liveKeyboard(r.store)
        XCTAssertEqual(model.speechReadiness, .loading)

        gate.open()
        await waitUntil { if case .failed = r.speech.state { return true }; return false }
        await waitUntil { r.store.session.speechReadiness == .unavailable }
        XCTAssertEqual(r.store.session.speechReadiness, .unavailable, "a failed load clears ready")
        XCTAssertEqual(r.live.last?.speechReadiness, .unavailable)
        model.sessionChanged()
        XCTAssertEqual(model.speechReadiness, .unavailable)
        let p = ListeningActivityPresentation(state: try XCTUnwrap(r.live.last), coldStart: false)
        XCTAssertEqual(p.title, "Murmur isn't ready")
        XCTAssertEqual(p.detail, .notReady)
        r.session.stop()
    }

    func testUnloadUnderMemoryPressureClearsReady() async throws {
        let r = makeRig()
        await waitUntil { r.speech.state == .ready }
        try await r.session.start()
        XCTAssertEqual(r.store.session.speechReadiness, .ready)
        let (model, _) = liveKeyboard(r.store)
        XCTAssertEqual(model.speechReadiness, .ready)

        await r.speech.unload()
        XCTAssertEqual(r.speech.state, .unloaded)
        XCTAssertEqual(r.store.session.speechReadiness, .unavailable, "an unloaded model is not ready")
        XCTAssertEqual(r.live.last?.speechReadiness, .unavailable, "the Live Activity stops saying ready")
        model.sessionChanged()
        XCTAssertEqual(model.speechReadiness, .unavailable)
        let p = ListeningActivityPresentation(state: try XCTUnwrap(r.live.last), coldStart: false)
        XCTAssertEqual(p.title, "Murmur isn't ready")
        r.session.stop()
    }

    /// "Not ready" must not last until the next dictation: the keyboard appearing reloads a freed or failed model.
    func testTheKeyboardAppearingReloadsAFreedOrFailedModel() async throws {
        let r = makeRig()
        await waitUntil { r.speech.state == .ready }
        try await r.session.start()
        await r.speech.unload()
        XCTAssertEqual(r.store.session.speechReadiness, .unavailable)
        let model = KeyboardModel()   // the real ping, answered by the session in this process
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        await waitUntil { model.listening && model.speechReadiness == .ready }
        XCTAssertTrue(model.listening)
        XCTAssertEqual(model.speechReadiness, .ready, "the chip recovers without a dictation")
        XCTAssertEqual(r.live.last?.speechReadiness, .ready)

        let failing = makeRig(loadError: ReadinessError())
        await waitUntil { failing.speech.state.readiness == .unavailable }
        try await failing.session.start()
        XCTAssertEqual(failing.store.session.speechReadiness, .unavailable)
        failing.transcriber.loadError = nil
        failing.store.ping = AppPing()
        failing.session.answerPing()
        await waitUntil { failing.store.session.speechReadiness == .ready }
        XCTAssertEqual(failing.store.session.speechReadiness, .ready, "a failed load is tried again")
    }

    func testAPingWithTheSessionOffLoadsNothing() async {
        let r = makeRig()
        await waitUntil { r.speech.state == .ready }
        await r.speech.unload()
        r.store.ping = AppPing()
        r.session.answerPing()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNotNil(r.store.pong, "the app is running, so it answers")
        XCTAssertEqual(r.speech.state, .unloaded)
    }

    // MARK: Killed app, termination, expiry, old file

    func testKilledAppWithoutCleanupCannotLeaveReadyShowing() {
        let store = SharedStore(dir: tempDir())
        var s = SessionState()
        s.listening = true; s.speechReadiness = .ready; s.expiresAt = Date().addingTimeInterval(600)
        s.updatedAt = Date().addingTimeInterval(-120)   // the app was killed while idle: no fresh heartbeat
        store.session = s

        var pings = 0
        let model = KeyboardModel(sendPing: { store, ping in pings += 1; store.ping = ping })   // nobody answers
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: store)
        XCTAssertEqual(pings, 1, "one liveness ping when the keyboard appears")
        XCTAssertFalse(model.listening, "nothing says Ready until the app answers")
        model.statusTapped()
        XCTAssertEqual(model.phase, .keys)

        let ping = store.ping
        XCTAssertNotNil(ping)
        model.pingMissed(ping!.id)
        XCTAssertFalse(model.listening, "a stale session file from a killed app must not show Ready")
        XCTAssertNil(model.listeningUntil)
        model.micTapped()
        XCTAssertEqual(model.phase, .starting)
        model.checkStart()
        XCTAssertEqual(host.opened, [URL(string: "murmur://listen")!], "a dead app opens Murmur instead of recording into nothing")
    }

    /// The app is alive but missed the 0.8 s window (busy, or loading the model): the tap must reach it, not open Murmur.
    func testATapAfterAMissedPingStillReachesASlowApp() async throws {
        let gate = ReadinessGate()
        defer { gate.open() }
        let r = makeRig(gate: gate)
        try await r.session.start()
        let model = KeyboardModel(sendPing: { store, ping in store.ping = ping })   // the answer is late
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: r.store)
        model.pingMissed(try XCTUnwrap(r.store.ping).id)
        XCTAssertFalse(model.listening)

        model.micTapped()   // the start note reaches the real session in this process
        XCTAssertEqual(model.phase, .starting)
        await waitUntil { model.phase == .talking }
        XCTAssertEqual(model.phase, .talking, "the slow app recorded")
        XCTAssertEqual(r.session.state, .dictating)
        XCTAssertTrue(host.opened.isEmpty, "a live session never hops to Murmur")
        XCTAssertEqual(model.speechReadiness, .loading, "and the keyboard says the text will wait for the model")

        r.audio.samples = speech
        model.finishTapped()
        await waitUntil { !host.inserted.isEmpty }
        XCTAssertEqual(host.inserted, ["Ready text."], "the dictation is not lost")
    }

    /// A tap before the answer goes to the app too, and a late answer brings the chip back.
    func testATapBeforeTheAnswerRecordsAndALateAnswerShowsTheChip() throws {
        let store = SharedStore(dir: tempDir())
        var s = SessionState()
        s.listening = true; s.speechReadiness = .ready; s.expiresAt = Date().addingTimeInterval(600)
        store.session = s
        let model = KeyboardModel(sendPing: { store, ping in store.ping = ping })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: store)
        let ping = try XCTUnwrap(store.ping)

        store.pong = AppPong(id: UUID())   // an answer to someone else's ping
        model.pongArrived()
        XCTAssertFalse(model.listening, "only the answer to this keyboard's ping counts")

        model.pingMissed(ping.id)
        XCTAssertFalse(model.listening)
        store.pong = AppPong(id: ping.id)
        model.pongArrived()
        XCTAssertTrue(model.listening, "a late answer still counts")

        model.detach(host: host)
        model.attach(host: host, store: store)
        XCTAssertFalse(model.listening, "the previous appearance's answer proves nothing about this one")
        model.pongArrived()
        XCTAssertFalse(model.listening)
        model.micTapped()
        XCTAssertEqual(model.phase, .starting, "a tap never waits for the ping")
        XCTAssertTrue(host.opened.isEmpty)
        model.cancelTapped()
    }

    /// The answer is on disk but its note was lost: the timeout reads it before calling the app gone.
    func testTheTimeoutReadsAnAnswerWhoseNoteWasLost() throws {
        let store = SharedStore(dir: tempDir())
        var s = SessionState(); s.listening = true; s.speechReadiness = .ready
        store.session = s
        let model = KeyboardModel(sendPing: { store, ping in store.ping = ping; store.pong = AppPong(id: ping.id) })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: store)
        XCTAssertFalse(model.listening)
        model.pingMissed(try XCTUnwrap(store.ping).id)
        XCTAssertTrue(model.listening)
    }

    /// iOS delivers a suspended keyboard's notes when it resumes: a state note from an app that has since been killed
    /// must not vouch for its session file.
    func testAReplayedStateNoteFromAKilledAppDoesNotShowReady() throws {
        let store = SharedStore(dir: tempDir())
        var s = SessionState()
        s.listening = true; s.speechReadiness = .ready; s.expiresAt = Date().addingTimeInterval(600)
        s.updatedAt = Date().addingTimeInterval(-60)
        store.session = s
        let model = KeyboardModel(sendPing: { store, ping in store.ping = ping })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: store)
        model.sessionChanged()
        XCTAssertFalse(model.listening, "the file is older than this appearance: the note proves nothing")
        model.pingMissed(try XCTUnwrap(store.ping).id)
        model.sessionChanged()
        XCTAssertFalse(model.listening)

        s.updatedAt = Date(); store.session = s   // the app came back and wrote the file
        model.sessionChanged()
        XCTAssertTrue(model.listening)
    }

    /// The status panel left open when the keyboard closed must not reopen saying "Ready" for an app that was killed.
    func testAStatusPanelLeftOpenDoesNotReopen() {
        let store = SharedStore(dir: tempDir())
        var s = SessionState(); s.listening = true; s.speechReadiness = .ready
        store.session = s
        let (model, host) = liveKeyboard(store)
        model.statusTapped()
        XCTAssertEqual(model.phase, .status)
        model.detach(host: host)
        model.attach(host: host, store: store)
        XCTAssertEqual(model.phase, .keys)
        XCTAssertFalse(model.listening)
    }

    func testAppAnsweringThePingShowsReady() {
        let store = SharedStore(dir: tempDir())
        var s = SessionState()
        s.listening = true; s.speechReadiness = .ready; s.expiresAt = Date().addingTimeInterval(600)
        store.session = s
        let (model, _) = liveKeyboard(store)
        XCTAssertTrue(model.listening)
        XCTAssertEqual(model.speechReadiness, .ready)
        XCTAssertNotNil(model.listeningUntil)
    }

    func testRunningAppAnswersTheKeyboardPing() async throws {
        let r = makeRig()
        await waitUntil { r.speech.state == .ready }
        try await r.session.start()
        // The default ping path: ping.json + Darwin note, answered by the listening session in this process.
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        await waitUntil { model.listening }
        XCTAssertTrue(model.listening)
        XCTAssertEqual(model.speechReadiness, .ready)
        XCTAssertEqual(r.store.pong?.id, r.store.ping?.id)
        r.session.stop()
    }

    func testTerminationPersistsOffAndEndsTheActivity() async throws {
        let r = makeRig()
        await waitUntil { r.speech.state == .ready }
        try await r.session.start()
        XCTAssertEqual(r.store.session.speechReadiness, .ready)
        XCTAssertNotNil(r.live.active)

        NotificationCenter.default.post(name: UIApplication.willTerminateNotification, object: nil)
        await waitUntil { !r.store.session.listening }
        XCTAssertEqual(r.session.state, .off)
        XCTAssertFalse(r.store.session.listening, "termination persists the session off")
        XCTAssertFalse(r.store.session.dictating)
        XCTAssertNil(r.store.session.request)
        XCTAssertNil(r.store.session.expiresAt)
        XCTAssertEqual(r.store.session.speechReadiness, .unavailable, "termination never leaves ready behind")
        XCTAssertNil(r.live.active, "the Live Activity ends with the app")

        XCTAssertEqual(r.live.endsBeforeExit, 1, "queued work never runs in an exiting process: the end must be waited for")
        let model = KeyboardModel(sendPing: { store, ping in store.ping = ping })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        XCTAssertFalse(model.listening)
        XCTAssertNil(r.store.ping, "no ping is sent for a session that is off")
    }

    /// Terminating mid-dictation keeps the recording for Recover, and an answer waiting for its field stays claimable.
    func testTerminationKeepsTheRecordingAndAPendingAnswer() async throws {
        let r = makeRig()
        await waitUntil { r.speech.state == .ready }
        let waiting = UUID()
        var answer = DictationResult(raw: "earlier", cleaned: "Earlier.", style: .tidy)
        answer.request = waiting
        r.store.pending = answer
        try await r.session.start()
        r.store.request = KeyboardRequest(id: UUID(), field: UUID())
        await r.session.beginDictation(source: .keyboard)
        XCTAssertEqual(r.session.state, .dictating)
        r.audio.samples = speech

        NotificationCenter.default.post(name: UIApplication.willTerminateNotification, object: nil)
        XCTAssertFalse(r.store.session.listening, "written before the notification returns")
        XCTAssertEqual(r.store.pending?.request, waiting, "the earlier answer is still there")
        XCTAssertEqual(r.store.pending?.cleaned, "Earlier.")
        await r.session.recoveryScanned()
        XCTAssertEqual(r.session.recoverable.count, 1, "the recording can be recovered on Home")
    }

    /// The real ActivityKit path: the activity is gone when the call returns, with the main thread never yielding.
    func testEndBeforeExitEndsARealLiveActivitySynchronously() async throws {
        try XCTSkipUnless(ActivityAuthorizationInfo().areActivitiesEnabled, "Live Activities are off on this simulator")
        let live = LiveActivityController()
        let up = await live.ensureActive(.init(expiresAt: nil, dictating: false, speechReadiness: .ready))
        try XCTSkipUnless(up, "iOS refused the activity")
        func open() -> Int { Activity<ListeningActivityAttributes>.activities.filter { $0.activityState == .active }.count }
        XCTAssertGreaterThan(open(), 0)
        live.endBeforeExit()
        XCTAssertEqual(open(), 0)
    }

    func testExpiredSessionIsNeverProbedOrShownReady() {
        let store = SharedStore(dir: tempDir())
        var s = SessionState()
        s.listening = true; s.expiresAt = Date().addingTimeInterval(-1); s.speechReadiness = .ready
        store.session = s
        let (model, _) = liveKeyboard(store)
        XCTAssertFalse(model.listening)
        XCTAssertNil(store.ping, "an expired session is not probed")
        model.statusTapped()
        XCTAssertEqual(model.phase, .keys)
    }

    func testOlderSessionFileWithoutTheReadinessFieldDecodesAndIsNotReady() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = #"{"listening":true,"dictating":false,"level":0,"style":"polish","expiresAt":"2099-01-01T00:00:00Z"}"#
        try Data(old.utf8).write(to: dir.appendingPathComponent("session.json"))
        let store = SharedStore(dir: dir)
        let s = store.session
        XCTAssertTrue(s.listening, "an older session file still decodes")
        XCTAssertNil(s.speechReadiness, "the missing field decodes as nil")

        let (model, _) = liveKeyboard(store)
        XCTAssertTrue(model.listening, "the app is alive")
        XCTAssertEqual(model.speechReadiness, .unavailable, "a file without the field is never treated as ready")
    }

    // MARK: Wording and writes

    func testLiveActivityShowsGettingReadyUntilTheModelIsLoaded() {
        let future = Date().addingTimeInterval(60)
        for coldStart in [false, true] {
            let loading = ListeningActivityPresentation(state: .init(expiresAt: future, dictating: false, speechReadiness: .loading), coldStart: coldStart)
            XCTAssertEqual(loading.title, "Murmur is getting ready")
            XCTAssertEqual(loading.detail, .loading)
            XCTAssertEqual(loading.action, .stop)
            let ready = ListeningActivityPresentation(state: .init(expiresAt: future, dictating: false, speechReadiness: .ready), coldStart: coldStart)
            XCTAssertEqual(ready.title, "Murmur is ready")
            XCTAssertEqual(ready.detail, .listening)
            let unloaded = ListeningActivityPresentation(state: .init(expiresAt: future, dictating: false, speechReadiness: .unavailable), coldStart: coldStart)
            XCTAssertEqual(unloaded.title, "Murmur isn't ready")
            XCTAssertEqual(unloaded.detail, .notReady)
            let old = ListeningActivityPresentation(state: .init(expiresAt: future, dictating: false), coldStart: coldStart)
            XCTAssertEqual(old.title, "Murmur isn't ready", "a state without the field never says ready")
            let recording = ListeningActivityPresentation(state: .init(expiresAt: nil, dictating: true, speechReadiness: .loading), coldStart: coldStart)
            XCTAssertEqual(recording.title, "Murmur is recording")
            XCTAssertEqual(recording.detail, .recordingLoading, "recording while loading says the text will take longer")
            let recordingReady = ListeningActivityPresentation(state: .init(expiresAt: nil, dictating: true, speechReadiness: .ready), coldStart: coldStart)
            XCTAssertEqual(recordingReady.detail, .recording)
        }
    }

    func testHomeAndGoBackNeverSayReadyUntilTheModelIsLoaded() {
        for speech: SpeechModelState in [.preparing, .downloading(progress: 0.5), .unloaded, .failed("x"), .notDownloaded] {
            let home = ReadyWording.homeTitle(state: .listening, interrupted: false, speech: speech)
            let goBack = ReadyWording.goBackTitle(recording: false, speech: speech)
            XCTAssertFalse(home.contains("Ready"), "\(speech): \(home)")
            XCTAssertFalse(goBack.contains("Ready"), "\(speech): \(goBack)")
        }
        XCTAssertEqual(ReadyWording.homeTitle(state: .listening, interrupted: false, speech: .ready), "Ready in the background")
        XCTAssertEqual(ReadyWording.goBackTitle(recording: false, speech: .ready), "Ready in the background.")
        XCTAssertEqual(ReadyWording.homeTitle(state: .listening, interrupted: false, speech: .preparing), "Getting ready…")
        XCTAssertEqual(ReadyWording.homeTitle(state: .listening, interrupted: false, speech: .unloaded), "Not ready yet")
        XCTAssertTrue(ReadyWording.homeDetail(state: .listening, interrupted: false, speech: .preparing).contains("longer"))
        XCTAssertTrue(ReadyWording.goBackBody(recording: false, speech: .preparing).contains("longer"))
        XCTAssertEqual(ReadyWording.homeTitle(state: .dictating, interrupted: false, speech: .preparing), "Recording")
        XCTAssertEqual(ReadyWording.goBackTitle(recording: true, speech: .preparing), "Recording.")
    }

    func testIdleListeningDoesNotRewriteTheSessionFileOrPingAgain() async throws {
        let r = makeRig()
        await waitUntil { r.speech.state == .ready }
        try await r.session.start()
        let url = r.store.dir.appendingPathComponent("session.json")
        let before = try Data(contentsOf: url)
        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        for _ in 0..<5 { r.session.tick(now: Date().addingTimeInterval(1)) }
        XCTAssertEqual(try Data(contentsOf: url), before, "idle ticks must not rewrite session.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, modified)

        var pings = 0
        let model = KeyboardModel(sendPing: { store, ping in pings += 1; store.pong = AppPong(id: ping.id) })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        model.pongArrived()
        model.sessionChanged()
        XCTAssertEqual(pings, 1, "one ping per keyboard appearance, not an idle heartbeat")
        r.session.stop()
    }

    // MARK: Control Center start while loading

    func testControlStartRecordsWhileTheModelLoadsWithItsActivityUpFirst() async throws {
        let gate = ReadinessGate()
        let r = makeRig(gate: gate)
        let controller = ColdStartController(dependencies: .init(
            enabled: { true }, micPermission: { .granted }, speechModelState: { r.speech.state }, liveActivitiesEnabled: { true },
            begin: { try await r.session.beginColdStart() }, showFailure: { await r.session.showFailureNotice($0) },
            noteError: { r.session.noteError($0) }))
        try await controller.start()
        XCTAssertEqual(r.session.state, .dictating, "a Control start may record while the model loads")
        let active = try XCTUnwrap(r.live.active, "the Live Activity is up before perform() returns")
        XCTAssertEqual(active.dictating, true)
        XCTAssertEqual(active.speechReadiness, .loading)
        XCTAssertEqual(r.store.session.speechReadiness, .loading)
        let p = ListeningActivityPresentation(state: active, coldStart: true)
        XCTAssertEqual(p.title, "Murmur is recording")
        XCTAssertEqual(p.detail, .recordingLoading)
        XCTAssertEqual(p.action, .finish)

        r.audio.samples = speech
        r.session.finishDictation()
        await waitUntil { r.store.pending != nil }
        XCTAssertEqual(r.store.pending?.cleaned, "Ready text.", "recording during loading still delivers")
        r.session.stop()
    }
}
