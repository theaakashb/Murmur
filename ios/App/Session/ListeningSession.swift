import AVFoundation
import Combine
import UIKit
import WidgetKit

enum DictationSource { case app, keyboard }

/// Background execution time for a dictation being processed. A Control Center cold start runs entirely in the
/// background: if iOS stops the microphone that otherwise keeps the app running, the pipeline must still be able to
/// finish and deliver instead of being suspended between Finish and the answer. A seam so tests can see it held.
struct BackgroundActivity {
    var begin: @MainActor (_ name: String, _ expired: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier
    var end: @MainActor (UIBackgroundTaskIdentifier) -> Void

    static let app = BackgroundActivity(
        begin: { name, expired in
            UIApplication.shared.beginBackgroundTask(withName: name) { MainActor.assumeIsolated { expired() } }
        },
        end: { UIApplication.shared.endBackgroundTask($0) })
}

/// One background-time assertion, ended exactly once: by the work finishing or by iOS running out of time.
@MainActor
final class BackgroundHold {
    private let background: BackgroundActivity
    private var task = UIBackgroundTaskIdentifier.invalid
    init(_ background: BackgroundActivity) { self.background = background }

    func begin(_ name: String, expired: @escaping @MainActor () -> Void) {
        task = background.begin(name) { [weak self] in expired(); self?.end() }
    }

    func end() {
        guard task != .invalid else { return }
        background.end(task); task = .invalid
    }
}

/// A recording without text, or one whose text is missing from History, as Home lists it.
struct SavedRecording: Identifiable {
    let id: UUID, at: Date, seconds: Double, incomplete: Bool, notInHistory: Bool
}

/// Owns the microphone while "listening" is on. The keyboard extension cannot record, so it signals this object over Darwin notes.
@MainActor
final class ListeningSession: ObservableObject {
    enum State: Equatable { case off, listening, dictating, processing }

    static let shared = ListeningSession(store: SharedStore(), archive: RecordingArchive(directory: AppEnv.recordings), history: HistoryManager.shared, live: LiveActivityController(), speech: .shared)
    /// 0.3 seconds. A recording with fewer samples is too short to turn into text.
    static let minimumSamples = 4_800

    @Published private(set) var state: State = .off
    @Published private(set) var level: Float = 0
    @Published private(set) var lastResult: DictationResult?
    @Published private(set) var lastError: String?
    /// Set when the keyboard opened the app: the UI shows how to get back to the app the user was typing in.
    @Published var cameFromKeyboard = false
    /// The cleanup style, read and written through the shared session: the one source the keyboard and `VoicePreference` use too.
    var style: Style {
        get { store.session.style }
        set { var s = store.session; if s.style != newValue { s.style = newValue; store.session = s } }
    }

    private var store: SharedStore
    private let copy: (String) -> Void
    private let pipeline: () -> DictationPipeline?
    private let audio: any SessionAudio
    private let archive: RecordingArchive
    private let defaults: UserDefaults
    private let history: HistoryManager
    private var recordingID: UUID?
    private(set) var volatileRecording: (id: UUID, samples: [Float])?
    private var recoveryWasOff = false
    private var epoch = 0                    // bumped by stop() so a cancelled task cannot touch the next dictation
    private var requestID: UUID?
    private var coldStartRequest: UUID?      // the request a Control cold start recorded for; only its failure goes to the Live Activity
    private var coldStartStarting = false    // a Control start is between its gates and capture: a second one must not race it
    private var startedByColdStart = false   // the running session was opened by a Control start (was off), not by the user
    private let coldStartEnabled: () -> Bool
    /// Reloads the Murmur Recording control when recording starts or ends, so the toggle matches the session.
    private let reloadControl: () -> Void
    private var lastControlOn = false        // what the control was last reloaded to show
    /// iOS checks as soon as a Control intent's `perform()` returns: audio active with no Live Activity ends the app.
    /// Until then the activity stays up, however fast the recording settled ("Nothing heard" comes back at once).
    private var keepActivityUntil = Date.distantPast
    private let controlCheckGrace: TimeInterval
    private var retiring: Task<Void, Never>?
    private var settledRequest: UUID?        // the last keyboard request answered; a late start note for it is not a new tap
    private var processingRecording: UUID?   // the recording the pipeline is working on; never offered for recovery meanwhile
    @Published private(set) var recoverable: [UUID] = []
    /// Those of `recoverable` that did give their text; only their History entry is missing.
    @Published private(set) var notInHistory: Set<UUID> = []
    private let live: any LiveActivityDriving
    private var expiresAt: Date?
    private var armedKeep: KeepListening?        // the Keep listening choice the current expiry was computed from
    private var stopWhenDone = false             // the keyboard asked to stop while a dictation was in flight
    private var source = DictationSource.app
    private var timer: Timer?
    private var expiryTask: Task<Void, Never>?   // releases retained keyboard audio on its own clock, independent of listening
    private let deliveryLifetime: TimeInterval
    private var work: Task<Void, Never>?
    private var starting = false
    private var lastLevelWrite = Date.distantPast
    /// Another app took the microphone (call, another recorder); listening resumes on interruption end. Published so
    /// Home and the Live Activity show a paused state instead of overstating "listening" or "recording".
    @Published private(set) var interrupted = false
    private var restartScheduled = false         // coalesces the route-change and engine-configuration notifications
    private let postNote: (String) -> Void
    private var observers: [NSObjectProtocol] = []
    /// Recovery scans run here, off the main thread, in the order they were asked for.
    private let recoveryQueue = DispatchQueue(label: "cc.clouddev.murmur.recovery", qos: .userInitiated)
    private var recoveryGeneration = 0
    private let background: BackgroundActivity
    private var lastTick: Date?                  // spots a heartbeat gap (suspended or blocked) for the phone trace
    /// The speech model's readiness as last written to the shared session and Live Activity: only a loaded model is "ready".
    private var speechReadiness: SpeechReadiness = .unavailable
    private var speechCancellable: AnyCancellable?
    private let speech: SpeechModel?

    init(store: SharedStore,
         archive: RecordingArchive = RecordingArchive(),
         history: HistoryManager? = nil,
         copy: @escaping (String) -> Void = { UIPasteboard.general.string = $0 },
         pipeline: @escaping () -> DictationPipeline? = { DictationPipelines.current },
         audio: (any SessionAudio)? = nil,
         defaults: UserDefaults = .standard,
         deliveryLifetime: TimeInterval = DeliveryContract.pendingLifetime,
         live: any LiveActivityDriving,   // no default: a test that forgets its double would wait on ActivityKit
         coldStartEnabled: @escaping () -> Bool = { ColdStartFeature.isEnabled() },
         postNote: @escaping (String) -> Void = Darwin.post,
         background: BackgroundActivity = .app,
         speech: SpeechModel? = nil,
         controlCheckGrace: TimeInterval = 1,
         reloadControl: @escaping () -> Void = { ControlCenter.shared.reloadControls(ofKind: ColdStartFeature.controlKind) }) {
        self.store = store
        self.background = background
        self.coldStartEnabled = coldStartEnabled
        self.reloadControl = reloadControl
        self.controlCheckGrace = controlCheckGrace
        let wasRecording = store.session.dictating
        self.archive = archive
        self.live = live
        self.speech = speech
        self.speechReadiness = speech?.state.readiness ?? .unavailable
        self.defaults = defaults
        self.deliveryLifetime = deliveryLifetime
        self.history = history ?? HistoryManager(store: store, defaults: defaults)
        self.copy = copy
        self.pipeline = pipeline
        self.audio = audio ?? LiveSessionAudio()
        self.postNote = postNote
        expirePending()
        acknowledgeDeliveries()   // one scan off the main thread: releases acknowledged audio, then lists what is recoverable
        persist()   // a previous run may have died while "listening"
        // A file left saying "recording" by a killed app is off now: put the control back to off.
        if wasRecording { reloadControl() }
        Darwin.observe(Murmur.Note.startDictation) { [weak self] in Task { @MainActor in await self?.keyboardStart() } }
        Darwin.observe(Murmur.Note.finishDictation) { [weak self] in Task { @MainActor in self?.keyboardCommand(finish: true) } }
        Darwin.observe(Murmur.Note.cancelDictation) { [weak self] in Task { @MainActor in self?.keyboardCommand(finish: false) } }
        Darwin.observe(Murmur.Note.resultDelivered) { [weak self] in Task { @MainActor in self?.acknowledgeDeliveries() } }
        Darwin.observe(Murmur.Note.stopListening) { [weak self] in Task { @MainActor in self?.keyboardStopListening() } }
        Darwin.observe(Murmur.Note.ping) { [weak self] in Task { @MainActor in self?.answerPing() } }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            // Synchronous: a Task may not run before the process exits, and a stale "Ready" must not outlive the app.
            MainActor.assumeIsolated { self?.terminate() }
        })
        self.audio.onWriteFailure = { [weak self] in Task { @MainActor in self?.recordingWriteFailed() } }
        self.audio.onLevel = { [weak self] v in Task { @MainActor in self?.micLevel(v) } }
        self.audio.onLimit = { [weak self] in Task { @MainActor in self?.finishDictation() } }
        self.audio.onConfigChange = { [weak self] in Task { @MainActor in self?.captureRouteChanged() } }
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let rawType = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            let type = rawType.flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = rawOptions.map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            Task { @MainActor in
                switch type {
                case .began: self?.interruptionBegan()
                case .ended: self?.interruptionEnded(shouldResume: options.contains(.shouldResume))
                default: break
                }
            }
        })
        if let speech {
            speechCancellable = speech.$state.sink { [weak self] state in
                MainActor.assumeIsolated { self?.speechModelChanged(state) }
            }
        }
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let rawReason = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = rawReason.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor in self?.routeChanged(reason: reason) }
        })
    }

    // MARK: API

    /// Starts the real recording session (visible mic indicator, audio background mode). Call while the app is in the foreground.
    /// `beginActivity: false` is for a Control start, which has already put its own Live Activity on screen.
    func start(beginActivity: Bool = true) async throws {
        guard state == .off, !starting else { return }
        stopWhenDone = false   // a Stop from an earlier session must never carry over
        starting = true; defer { starting = false }
        lastError = nil
        try await audio.start()
        interrupted = false
        AudioLog.add("start: listening, mixing with other audio")
        state = .listening
        rearm()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        persist()
        if beginActivity { live.begin(liveState) }
        // The first speech-model load after an install took 23 s on an iPhone 16 Pro: do it now, not at the first tap.
        if let p = pipeline() { let style = store.session.style; Task { await p.warm(style: style) } }
    }

    /// Home's Start listening: the same session the keyboard hop starts, without leaving Murmur.
    func startListening() async {
        do { try await start() } catch { lastError = error.localizedDescription }
    }

    /// A changed Keep listening choice applies now: the idle window restarts from this moment with the new limit
    /// (Off waits its one minute; "Until I turn it off" drops the deadline). A dictation in flight picks it up when it settles.
    func applyKeepListening() {
        guard state == .listening else { return }
        rearm(); persist(); live.update(liveState)
    }

    /// Ends the session and aborts any dictation in progress. A dictation that already delivered its result has
    /// released its request in settle(), so ending the session after success never tells the keyboard it stopped.
    func stop() {
        epoch += 1   // any task still running belongs to the old dictation
        stopWhenDone = false
        startedByColdStart = false
        guard state != .off else { return }
        recoveryWasOff = false
        let aborted = source == .keyboard && state != .listening ? requestID : nil
        requestID = nil
        if let r = aborted { tellKeyboard(request: r, "Murmur stopped.") }
        work?.cancel(); work = nil
        timer?.invalidate(); timer = nil
        if state == .dictating {
            // The dictation delivered no text, whatever the source: keep the audio recoverable.
            let captured = audio.endCapture()
            if let id = recordingID, !discardedTooShort(id, samples: captured.samples) {
                if captured.writeFailed {
                    retainFailedRecording(id: id, samples: captured.samples)
                    lastError = Self.unsavedMessage
                } else {
                    do { try archive.markComplete(id) } catch { lastError = error.localizedDescription }
                }
            }
            recordingID = nil
            refreshRecovery()   // the aborted recording is no longer being captured: offer it on Home
        }
        audio.stop()
        AudioLog.add("stop: session off (was \(state)\(aborted.map { ", request \(Self.short($0)) unanswered" } ?? ""))")
        interrupted = false; restartScheduled = false; lastLevelWrite = .distantPast; lastTick = nil
        state = .off; expiresAt = nil; armedKeep = nil; level = 0
        persist()
        live.end()
    }

    /// The Stop action (the Live Activity's Stop): an idle session stops at once; a recording finishes and delivers
    /// its text first, then the session stops; a dictation already processing is left to finish and deliver, then
    /// the session stops. It never throws a dictation in flight away.
    func stopStayingReady() {
        switch state {
        case .off: return
        case .listening: stop()
        case .dictating:
            stopWhenDone = true
            AudioLog.add("stop: finishing the recording to deliver it first")
            finishDictation()
        case .processing:
            stopWhenDone = true
            AudioLog.add("stop: waiting for the dictation to deliver before stopping")
        }
    }

    /// The Control toggle's off tap: a recording in progress finishes and delivers its text; a dictation already
    /// processing is left alone to deliver. Nothing is aborted, so repeated taps never lose a dictation.
    ///
    /// The intent conforms to `AudioRecordingIntent`, so it must not return with an active audio session and no Live
    /// Activity: iOS ends the app then. The audio session stays active while listening or processing, so a Live
    /// Activity is made sure to be on screen before this returns (this runs inside a `LiveActivityIntent`, the one
    /// place a background app may start one). If iOS refuses, the recording still finishes and this throws instead of
    /// returning: a thrown error skips the check and the dictation still delivers.
    func finishControlRecording() async throws {
        holdActivity(); defer { releaseActivity() }
        switch state {
        case .off:
            AudioLog.add("cold start: toggle off, nothing recording")
        case .listening:
            AudioLog.add("cold start: toggle off, not recording; keeping the session ready")
            try await ensureActivityForAudio()
        case .dictating:
            AudioLog.add("cold start: toggle off, finishing the recording to deliver it")
            try await ensureActivityForAudio(finishing: true)
        case .processing:
            AudioLog.add("cold start: toggle off, dictation already processing; left to deliver")
            try await ensureActivityForAudio()
        }
    }

    /// The Control toggle's on tap during a recording: it carries on, with a Live Activity up. A keyboard recording in
    /// the listening window has none of its own.
    func keepControlRecording() async throws {
        holdActivity(); defer { releaseActivity() }
        try await ensureActivityForAudio()
    }

    /// Makes sure a Live Activity is up before an `AudioRecordingIntent` returns with the audio session still active.
    /// When iOS refuses and there is a dictation to keep, it throws: a thrown error skips the iOS check and the
    /// dictation still delivers. When nothing is recording or processing, it stops listening so the audio is off.
    private func ensureActivityForAudio(finishing: Bool = false) async throws {
        let shown = await live.ensureActive(liveState)
        if finishing, state == .dictating { finishDictation() }
        if shown { return }
        switch state {
        case .off: return
        case .listening:
            AudioLog.add("cold start: no Live Activity to show; stopping listening")
            stop()
        case .dictating, .processing:
            AudioLog.add("cold start: no Live Activity; audio kept, returning the refusal")
            throw ColdStartError.liveActivityHidden
        }
    }

    private func holdActivity() { keepActivityUntil = .distantFuture }
    private func releaseActivity() { keepActivityUntil = Date().addingTimeInterval(controlCheckGrace) }

    /// A recording is over and listening stays on quietly: its Live Activity goes, but never while a Control intent is
    /// running or iOS may still be checking it.
    private func retireActivity() {
        retiring?.cancel(); retiring = nil
        guard keepActivityUntil > Date() else { live.end(); return }
        live.update(liveState)
        let mine = epoch
        retiring = Task { [weak self] in
            while let self, self.keepActivityUntil > Date(), !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
            // A new recording took the activity over, or a stop already ended it.
            guard let self, !Task.isCancelled, mine == self.epoch, self.state == .listening else { return }
            self.live.end()
        }
    }

    /// Starts capturing. Starts the session first when it is off (app / Action Button path).
    func beginDictation(source: DictationSource = .app) async {
        if state == .off {
            do { try await start() } catch { lastError = error.localizedDescription; return }
        }
        guard state == .listening else { return }
        guard volatileRecording == nil else { lastError = "Recover or discard the unsaved recording first."; return }
        if interrupted {   // the microphone was taken by another app: try to get it back rather than record into a stopped engine
            do { try audio.restart(); interrupted = false }
            catch {
                let message = "Murmur stopped: another app took the microphone."
                lastError = message
                if source == .keyboard, let r = store.request?.id { tellKeyboard(request: r, message) }
                stop()
                return
            }
        }
        self.source = source
        lastError = nil
        lastLevelWrite = .distantPast
        do {
            let (id, file) = try archive.create()
            recordingID = id
            audio.beginCapture(file: file)
            refreshRecovery()
        } catch { lastError = "Could not save recording: \(error.localizedDescription)"; return }
        requestID = source == .keyboard ? store.request?.id : nil
        state = .dictating; expiresAt = nil
        persist(); live.update(liveState)
        if let p = pipeline() { let style = style; Task { await p.warm(style: style) } }
    }

    /// Starts a recording for a system Control (Control Center / Action button) with no field known yet:
    /// the keyboard adopts it and asks before inserting. Throws a user-facing `ColdStartError` when capture cannot start.
    ///
    /// Order matters. Apple: an `AudioRecordingIntent` must start a Live Activity when it begins recording, or the
    /// recording stops, and a background app may start one only inside the intent's `perform()`. So the activity is
    /// requested and awaited before the microphone opens, and this returns (letting `perform()` return) only once it
    /// is on screen. Build 1121 enqueued the request and returned first; the app died right after every Control tap:
    /// App Intents stops the process when such an intent returns with an active audio session and no Live Activity.
    func beginColdStart() async throws {
        guard state == .off || state == .listening, !coldStartStarting else { throw ColdStartError.alreadyRecording }
        guard volatileRecording == nil else { throw ColdStartError.startFailed("Recover or discard the unsaved recording first.") }
        coldStartStarting = true
        holdActivity()
        defer { coldStartStarting = false; releaseActivity() }
        // A previous dictation ends the activity when it settles, even while listening stays on, so this usually
        // starts a new one; an activity still on screen is switched to Recording.
        let recording = ListeningActivityAttributes.ContentState(expiresAt: nil, dictating: true, processing: false, paused: interrupted, speechReadiness: speechReadiness)
        let mine = epoch
        guard await live.ensureActive(recording) else {
            AudioLog.add("cold start: no Live Activity, not recording")
            throw ColdStartError.liveActivityRefused
        }
        // The session may have moved on while the activity was requested. A stop() also queued the end of that
        // activity, so going on would record without one.
        guard mine == epoch else { throw ColdStartError.startFailed("Murmur stopped.") }
        guard state == .off || state == .listening else { throw ColdStartError.alreadyRecording }
        let wasOff = state == .off
        if wasOff {
            do { try await start(beginActivity: false) } catch {
                lastError = error.localizedDescription
                live.end()
                throw ColdStartError.startFailed(error.localizedDescription)
            }
        }
        guard state == .listening else { throw ColdStartError.alreadyRecording }
        style = store.session.style
        let req = KeyboardRequest(id: UUID(), field: nil)
        store.request = req
        coldStartRequest = req.id
        await beginDictation(source: .keyboard)
        guard state == .dictating, requestID == req.id else {
            coldStartRequest = nil
            let message = lastError ?? "Murmur could not start recording."
            if store.request?.id == req.id { store.request = nil }
            if wasOff { stop() } else { live.end() }
            throw ColdStartError.startFailed(message)
        }
        startedByColdStart = wasOff
        AudioLog.add("cold start: recording for request \(Self.short(req.id))\(wasOff ? "" : " (was ready)")")
    }

    /// Shows the short failure notice for a Control start that could not begin. Sent through this session's
    /// controller so it runs after any `end()` this session already queued and is not dismissed right away.
    /// A dictation in flight keeps its own activity: the switched-off control can be tapped during one.
    func showFailureNotice(_ message: String) async {
        guard state == .off || state == .listening else { return }
        await live.fail(message)
    }

    /// Records a failure that happened before the session could start, so Home shows it when the app opens.
    func noteError(_ message: String) { lastError = message }

    /// Handles murmur://listen from the keyboard hop: start the session; the UI shows the go-back screen.
    func handle(url: URL) async {
        guard url.scheme == Murmur.urlScheme, url.host == "listen" else { return }
        do { try await start(); cameFromKeyboard = true } catch { lastError = error.localizedDescription }
    }

    /// Stops capturing and runs the pipeline in the background of the session.
    func finishDictation() {
        guard state == .dictating else { return }
        let captured = audio.endCapture()
        if let id = recordingID, !discardedTooShort(id, samples: captured.samples) {
            if captured.writeFailed { retainFailedRecording(id: id, samples: captured.samples) }
            else { do { try archive.markComplete(id) } catch { lastError = error.localizedDescription } }
        }
        let samples = captured.samples
        state = .processing; level = 0; lastLevelWrite = .distantPast
        persist(); live.update(liveState)
        let src = source, req = requestID
        let id = recordingID
        recordingID = nil
        processingRecording = id
        AudioLog.add("finish: \(String(format: "%.1f", Double(samples.count) / MicCapture.sampleRate))s audio, request \(req.map(Self.short) ?? "none")\(req != nil && req == coldStartRequest ? " (cold start)" : "")")
        // Held until the answer is delivered (or the failure reported), so a suspension cannot strand the request.
        let hold = BackgroundHold(background)
        hold.begin("Murmur dictation") { AudioLog.add("processing: background time ran out before the answer") }
        work = Task {
            await process(samples: samples, source: src, recording: id, request: req)
            hold.end()
        }
    }

    static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    func cancelDictation(byKeyboard: Bool = false) {
        guard state == .dictating else { return }
        // Canceled in the app: a keyboard showing this recording is told, instead of concluding that Murmur stopped.
        if !byKeyboard, source == .keyboard, let r = requestID {
            if store.request?.id == r, store.request?.field == nil { store.request = nil }   // no keyboard took it
            else { tellKeyboard(request: r, "Recording canceled.") }
        }
        _ = audio.endCapture()
        if let id = recordingID { recordingID = nil; releaseRecording(id) }
        // A Control start that opened the session itself ends with its canceled recording: audio off, no activity.
        // Leaving it "ready" would keep an active audio session with no Live Activity right after the start intent
        // returned, which iOS ends the app for.
        if let r = requestID, r == coldStartRequest, startedByColdStart {
            requestID = nil
            AudioLog.add("cancel: cold-start recording canceled, ending the session it started")
            stop()
            return
        }
        requestID = nil
        if stopWhenDone { stop(); return }
        state = .listening; level = 0; lastLevelWrite = .distantPast
        rearm(); persist(); retireActivity()
    }

    // MARK: Pipeline and delivery

    /// Runs the engines and delivers the result. Internal so tests can drive it without audio.
    func process(samples: [Float], source: DictationSource, recording: UUID? = nil, request: UUID? = nil) async {
        let mine = epoch
        processingRecording = recording
        let began = Date()
        let failure = await run(samples: samples, source: source, recording: recording, request: request, epoch: mine)
        let took = String(format: "%.1fs", Date().timeIntervalSince(began))
        let tag = request.map(Self.short) ?? "app"
        AudioLog.add(mine != epoch ? "processing \(tag): stopped after \(took)" : failure.map { "processing \(tag): failed after \(took): \($0)" } ?? "processing \(tag): delivered after \(took)")
        // Settles in the same main-thread turn as the delivery, so a Stop can never land between the two
        // and replace a delivered result with "Murmur stopped.".
        if mine == epoch { settle() }
        if processingRecording == recording { processingRecording = nil }
        // A keyboard recording that delivered no text is a recovery candidate like an app dictation:
        // it stays in the archive until the user recovers or discards it or History retention removes it.
        // A delivered one is kept only while its result awaits acknowledgement or expiry.
        refreshRecovery()
        await recoveryScanned()
        armExpiry()
        // A Control cold-start dictation that failed while no keyboard field had adopted it: the user is not in the
        // keyboard, so the Live Activity carries the failure instead of vanishing. Only with the cold-start switch on:
        // "Start recording now" and every other start keep the original behaviour (the activity just ends).
        // Sent after settle()'s end() so the notice is queued behind it and stays up.
        let wasColdStart = request != nil && request == coldStartRequest
        if wasColdStart { coldStartRequest = nil }
        if let failure, mine == epoch, wasColdStart, coldStartEnabled(), unadoptedFieldless(request: request) {
            await retiring?.value   // the notice replaces the activity: not before iOS has checked a Control tap
            if mine == epoch { await showFailureNotice(failure) }
        }
    }

    /// Whether the request this dictation answered is still in the shared store with no field: no keyboard ever
    /// adopted it, so its own panel cannot show the failure.
    private func unadoptedFieldless(request: UUID?) -> Bool {
        guard let request, let r = store.request, r.id == request else { return false }
        return r.field == nil
    }

    /// Returns the failure message when the dictation produced no text, so `process` can surface it after settling.
    private func run(samples: [Float], source: DictationSource, recording: UUID?, request: UUID?, epoch mine: Int) async -> String? {
        func fail(_ message: String) -> String? {
            lastError = message
            if source == .keyboard, let request { tellKeyboard(request: request, message) }
            return message
        }
        guard samples.count >= Self.minimumSamples else { return fail("Nothing heard. Try again.") }
        guard let p = pipeline() else { return fail("The dictation engine is not ready.") }
        do {
            let began = Date()
            var r = try await p.run(samples: samples, style: style)
            AudioLog.add(String(format: "processing: text ready after %.1fs", Date().timeIntervalSince(began)))
            guard mine == epoch else { return nil }   // stopped meanwhile: the audio stays in the archive
            if let recording { r.id = recording }
            r.request = request
            guard !r.cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fail("Nothing heard. Try again.") }
            // History is written off the main thread and is on disk before anyone is told or any audio is released.
            // An entry keeps the recording's ID, so a second run of the same audio never adds a second entry.
            let saved = await history.append(r)
            // Stopped during the write: nothing is delivered and the audio stays recoverable, as if stopped a moment earlier.
            guard mine == epoch else { return nil }
            if source == .keyboard, let request, let recording, saved {
                // Tie the retained recording to the request: only that request's acknowledgement releases the recovery copy.
                // Without a saved History entry there is no record, so the audio stays on Home for Recover instead.
                store.writeDeliveryRecord(DeliveryAck(request: request, result: recording))
            }
            // Only the wording on Home depends on this mark, so failing to write it must not fail the delivery.
            if let recording, !saved { try? archive.markNotInHistory(recording) }
            deliver(r, source: source)
            if let recording {
                if volatileRecording?.id == recording { volatileRecording = nil }
                // In-app dictation is on the clipboard now. A keyboard result keeps its audio until the keyboard acknowledges delivery or the user discards it.
                // History that could not be saved keeps the audio too, so Recover can still add the entry.
                if (source == .app || request == nil) && saved {
                    removeDeliveryFiles(for: recording)
                    try archive.discard(recording)
                }
            }
            return nil
        } catch {
            // A Stop moves the epoch on and keeps the audio; anything else, a cancelled load included, is reported.
            guard mine == epoch else { return nil }
            return fail(error is CancellationError ? Self.interruptedMessage : error.localizedDescription)
        }
    }

    static let interruptedMessage = "Murmur could not finish this dictation. Recover it on Home."

    /// Tells the waiting keyboard that its request produced no text, so it can stop spinning.
    private func tellKeyboard(request: UUID, _ message: String) {
        var r = DictationResult(raw: "", cleaned: "", style: style)
        r.request = request; r.failure = message
        if let p = store.pending, p.failure == nil, p.request != request {
            // An older delivered result is still waiting for its field: only a newer delivered result may replace it.
            store.failure = r
        } else {
            setPending(r)
        }
        Darwin.post(Murmur.Note.resultReady)
    }

    /// Replaces pending.json. A previous result nobody can claim any more gives up its retained recording now.
    private func setPending(_ r: DictationResult) {
        let previous = store.pending
        store.pending = r
        if let old = previous, old.id != r.id, store.readDeliveryRecord(recording: old.id) != nil {
            releaseRecording(old.id)
        }
    }

    /// Hands a result over. History already holds it (see `run`).
    func deliver(_ r: DictationResult, source: DictationSource) {
        lastResult = r
        switch source {
        case .app: copy(r.cleaned)
        case .keyboard: setPending(r); Darwin.post(Murmur.Note.resultReady)
        }
    }

    private var recoveryScan: RecoveryScan { RecoveryScan(store: store, archive: archive) }

    /// Lists recordings Home offers to recover. The scan runs off the main thread; its result is published
    /// only when no newer scan was asked for meanwhile. `recoveryScanned()` waits for it.
    func refreshRecovery() {
        recoveryGeneration += 1
        let generation = recoveryGeneration, scan = recoveryScan
        // Failed and unacknowledged recordings follow the History retention rule, so audio never lingers forever.
        let cutoff = history.retention.cutoff(now: Date())
        recoveryQueue.async { [weak self] in
            let result = scan.run(retentionCutoff: cutoff)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, generation == self.recoveryGeneration else { return }
                    // Recordings kept only for a keyboard delivery acknowledgement already produced their text:
                    // they must not be counted on Home as recordings without text or be re-run by Recover into a duplicate History entry.
                    // Nor do the recording being captured and the one being processed.
                    let busy = [self.recordingID, self.processingRecording].compactMap { $0 }
                    self.notInHistory = result.notInHistory
                    self.recoverable = result.recoverable.filter { !busy.contains($0) }
                    if let error = result.error { self.lastError = error }
                }
            }
        }
    }

    /// Waits until every recovery scan asked for so far has run and published.
    func recoveryScanned() async {
        var seen = -1
        // A scan's follow-up (acknowledged audio released, then a new scan) can ask for another: wait for that too.
        while seen != recoveryGeneration {
            seen = recoveryGeneration
            await withCheckedContinuation { c in recoveryQueue.async { DispatchQueue.main.async { c.resume() } } }
        }
    }

    private func removeDeliveryFiles(for id: UUID) {
        guard let record = store.readDeliveryRecord(recording: id) else { return }
        try? FileManager.default.removeItem(at: store.dir.appendingPathComponent(DeliveryContract.ackName(record.request)))
        try? FileManager.default.removeItem(at: store.dir.appendingPathComponent(DeliveryContract.recordName(id)))
    }

    /// Deletes a recording and the delivery/acknowledgement files tied to it.
    private func releaseRecording(_ id: UUID, refresh: Bool = true) {
        if FileManager.default.fileExists(atPath: archive.path(id).path) {
            do { try archive.discard(id) } catch { lastError = error.localizedDescription }
        } else { try? archive.markComplete(id) }
        if volatileRecording?.id == id { volatileRecording = nil }
        removeDeliveryFiles(for: id)
        if refresh { refreshRecovery() }
    }

    func retryRecording(_ id: UUID) {
        guard state != .processing, state != .dictating else { return }
        // Checked again at the tap, not only from the last scan: audio that already produced keyboard text, or that
        // is already gone, is never re-run.
        let present = volatileRecording?.id == id || FileManager.default.fileExists(atPath: archive.path(id).path)
        guard present, store.readDeliveryRecord(recording: id) == nil else { refreshRecovery(); return }
        do {
            let samples: [Float]
            if let volatileRecording, volatileRecording.id == id { samples = volatileRecording.samples }
            else { samples = try archive.samples(id) }
            recoveryWasOff = state == .off
            recoverable.removeAll { $0 == id }   // listed again after processing only if it still has no text
            state = .processing; persist()   // the keyboard must see "listening", not hop
            work = Task { await process(samples: samples, source: .app, recording: id) }
        } catch { lastError = error.localizedDescription }
    }

    /// What Home's list says about each recording it offers to recover, newest first.
    func savedRecordings() -> [SavedRecording] {
        recoverable.compactMap { id in
            guard let file = archive.info(id) else { return nil }
            let samples = volatileRecording.flatMap { $0.id == id ? $0.samples.count : nil } ?? file.samples
            return SavedRecording(id: id, at: file.at, seconds: Double(samples) / MicCapture.sampleRate, incomplete: archive.isIncomplete(id),
                                  notInHistory: notInHistory.contains(id))
        }.sorted { $0.at > $1.at }
    }

    func discardRecording(_ id: UUID) {
        do {
            try archive.discard(id)
            if volatileRecording?.id == id { volatileRecording = nil }
            removeDeliveryFiles(for: id)
            refreshRecovery()
        } catch { lastError = error.localizedDescription }
    }

    /// Releases a retained keyboard recording when the keyboard acknowledged inserting, or discarding,
    /// this exact request and result.
    /// The matching runs off the main thread; the release and one recovery scan follow.
    func acknowledgeDeliveries() {
        let scan = recoveryScan
        recoveryQueue.async { [weak self] in
            let acknowledged = scan.acknowledged()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for id in acknowledged { self.releaseRecording(id, refresh: false) }
                    self.refreshRecovery()
                }
            }
        }
    }

    private func settle() {
        guard state == .processing else { return }
        startedByColdStart = false
        // The result is delivered (or the failure was reported): this request is no longer in flight,
        // so ending the session now is a successful shutdown, not an abort.
        if let requestID { settledRequest = requestID }
        requestID = nil
        if recoveryWasOff { recoveryWasOff = false; stopWhenDone = false; state = .off; persist(); return }
        if stopWhenDone { stop(); return }
        if ListeningPace.endsAfterDictation(KeepListening.stored(defaults)) { stop(); return }
        state = .listening
        // The recording is done: the Live Activity goes, listening stays on quietly for the next record-button tap.
        rearm(); persist(); retireActivity()
    }

    // MARK: Internals

    private var liveState: ListeningActivityAttributes.ContentState {
        .init(expiresAt: expiresAt, dictating: state == .dictating, processing: state == .processing, paused: interrupted,
              speechReadiness: speechReadiness)
    }

    /// The shared speech model changed (loaded, started loading, unloaded under memory pressure, or failed): the
    /// keyboard and Live Activity must stop saying "Ready" (or start) now, not on the next tick. One write per change.
    private func speechModelChanged(_ modelState: SpeechModelState) {
        let readiness = modelState.readiness
        guard readiness != speechReadiness else { return }
        speechReadiness = readiness
        guard state != .off else { return }
        persist()
        live.update(liveState)
    }

    /// Answers the keyboard's liveness ping while this process is running, even with the session off. The Murmur keyboard
    /// only records, so its appearance is also the moment to reload a model that memory pressure freed or that failed to
    /// load: "Not ready" clears by itself instead of lasting until the next dictation. One attempt per appearance.
    func answerPing(now: Date = Date()) {
        guard let ping = store.ping, now.timeIntervalSince(ping.at) < 5 else { return }
        store.pong = AppPong(id: ping.id, at: now)
        postNote(Murmur.Note.pong)
        if state != .off { speech?.startPreparing() }
    }

    /// The app is terminating: persist the session off (never "ready") and end the Live Activity so a stale file
    /// cannot keep "Ready" showing after the process is gone. A kill that skips this is caught by the keyboard's ping.
    func terminate() {
        speechReadiness = .unavailable
        let wasOn = state != .off
        if wasOn { stop() }
        var s = store.session
        if s.listening || s.dictating || s.request != nil || s.expiresAt != nil || s.speechReadiness != .unavailable {
            s.listening = false; s.dictating = false; s.request = nil; s.expiresAt = nil
            s.speechReadiness = .unavailable; s.updatedAt = Date()
            store.session = s
            postNote(Murmur.Note.stateChanged)
        }
        live.endBeforeExit()
        AudioLog.add("terminate: session off")
    }

    private func rearm() {
        let keep = KeepListening.stored(defaults)
        let e = ListeningPace.expiry(keep: keep, lastActivity: Date())
        armedKeep = keep
        expiresAt = e
    }

    /// Result text nobody picked up must not sit in the shared container, and a retained keyboard recording
    /// is bounded by its delivery record's own age, whether or not pending.json still names it.
    func expirePending(now: Date = Date()) {
        if let p = store.pending, now.timeIntervalSince(p.at) > deliveryLifetime {
            store.pending = nil
            if let r = store.request, r.id == p.request { store.request = nil }
        }
        if let f = store.failure, now.timeIntervalSince(f.at) > deliveryLifetime { store.failure = nil }
        for id in deliveryRecordIDs() {
            guard let written = deliveryRecordDate(id), now.timeIntervalSince(written) > deliveryLifetime else { continue }
            releaseRecording(id)
        }
        armExpiry()
    }

    private func deliveryRecordIDs() -> [UUID] {
        let files = (try? FileManager.default.contentsOfDirectory(at: store.dir, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            let name = url.lastPathComponent
            guard name.hasPrefix("delivery-"), url.pathExtension == "json" else { return nil }
            return UUID(uuidString: String(name.dropFirst("delivery-".count).dropLast(".json".count)))
        }
    }

    private func deliveryRecordDate(_ id: UUID) -> Date? {
        let url = store.dir.appendingPathComponent(DeliveryContract.recordName(id))
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return attrs[.modificationDate] as? Date
    }

    /// One-shot expiry for retained keyboard audio. Runs on its own clock so it still fires with Keep listening = Off.
    private func armExpiry() {
        expiryTask?.cancel()
        let soonest = deliveryRecordIDs().compactMap { deliveryRecordDate($0) }.min()
        guard let soonest else { expiryTask = nil; return }
        let delay = max(0.05, deliveryLifetime - Date().timeIntervalSince(soonest))
        expiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.expirePending()
        }
    }

    func tick(now: Date = Date()) {
        // The keyboard gives up when this heartbeat is more than a few seconds old: record any gap while it is watched.
        if let last = lastTick, now.timeIntervalSince(last) > 3, state == .dictating || state == .processing {
            AudioLog.add(String(format: "heartbeat gap %.1fs while %@", now.timeIntervalSince(last), state == .dictating ? "recording" : "processing"))
            // The control may have been read as off meanwhile: its value needs a fresh heartbeat.
            if state == .dictating { touch(); reloadControl() }
        }
        lastTick = now
        expirePending()
        touch()
        // Any writer of the preference (Settings, a restore) counts, not only the Settings screen's own call.
        if state == .listening, KeepListening.stored(defaults) != armedKeep { applyKeepListening() }
        // Only ends the session on time: nothing on screen counts down, so an idle tick publishes nothing.
        guard state == .listening, let e = expiresAt else { return }
        if ListeningPace.isExpired(expiresAt: e, now: now) { stop() }
    }

    /// Refreshes the session heartbeat without broadcasting a state change. Only a dictation or its
    /// processing writes a request the keyboard checks against updatedAt; idle listening leaves session.json alone.
    private func touch() {
        guard state == .dictating || state == .processing else { return }
        var s = store.session
        s.updatedAt = Date()
        store.session = s
    }

    /// The keyboard opened the app and the user chose to talk here: record for the keyboard, which adopts the request when the user is back in their field.
    func beginForKeyboard() async {
        store.request = KeyboardRequest(id: UUID(), field: nil, goBack: true)
        await beginDictation(source: .keyboard)
    }

    private var keyboardOwnsDictation: Bool { source == .keyboard && requestID != nil && requestID == store.request?.id }

    /// A finish or cancel note counts only when its command names the request this session is recording for the keyboard.
    func keyboardCommand(finish: Bool) {
        guard keyboardOwnsDictation, let c = store.command, c.finish == finish, c.request == requestID else { return }
        store.command = nil
        if finish { finishDictation() } else { cancelDictation(byKeyboard: true) }
    }

    /// The keyboard's Stop listening. Idle: stop now. A dictation in flight finishes and delivers first.
    func keyboardStopListening() {
        guard let c = store.stopCommand else { return }
        store.stopCommand = nil
        guard Date().timeIntervalSince(c.at) < 5 else { return }   // Darwin notes carry no sender: only a fresh command counts
        switch state {
        case .off: return
        case .listening: stop()
        case .dictating, .processing: stopWhenDone = true
        }
    }

    private func keyboardStart() async {
        // Darwin notes carry no sender: only a request the keyboard wrote a moment ago counts.
        guard let r = store.request, Date().timeIntervalSince(r.at) < 5 else { return }
        // A late or repeated note for the request being recorded or processed, or just answered, is not a second start:
        // answering it "busy" would fail that request's own dictation, and starting again would record it twice.
        guard r.id != requestID, r.id != settledRequest else { return }
        guard state == .listening else {   // nothing launches from the keyboard
            if state != .off { tellKeyboard(request: r.id, "Murmur is busy. Try again in a moment.") }
            return
        }
        await beginDictation(source: .keyboard)
    }

    /// Waveform samples go over their own throttled channel (`waveform.json` + `levelChanged`). Control state
    /// (`session.json` + `stateChanged`) is written only by `persist()`, so waveform traffic can never delay,
    /// coalesce or drop a control message. Internal so tests can drive the throttle clock.
    func micLevel(_ v: Float, now: Date = Date()) {
        guard state == .dictating else { return }
        level = v
        guard now.timeIntervalSince(lastLevelWrite) >= 0.1 else { return }
        lastLevelWrite = now
        store.waveform = WaveformLevel(level: v, at: now)
        postNote(Murmur.Note.levelChanged)
    }

    func retainFailedRecording(id: UUID, samples: [Float]) {
        volatileRecording = (id, samples)
    }

    private func recordingWriteFailed() {
        guard state == .dictating, let id = recordingID else { return }
        let captured = audio.endCapture()
        let discarded = discardedTooShort(id, samples: captured.samples)
        if !discarded { retainFailedRecording(id: id, samples: captured.samples) }
        recordingID = nil
        stop()
        lastError = discarded ? "Recording could not be saved." : Self.unsavedMessage   // nothing is left to recover
    }

    private static let unsavedMessage = "Recording could not be saved. Recover it before closing Murmur; the saved file may be incomplete."

    /// Deletes a recording that just ended with too little audio to turn into text; true when it did.
    /// Only for a recording that ends now, never for files found by a scan: one that has just begun is short too.
    private func discardedTooShort(_ id: UUID, samples: [Float]) -> Bool {
        guard samples.count < Self.minimumSamples else { return false }
        do { try archive.discard(id) } catch { lastError = error.localizedDescription }
        return true
    }

    /// A route change restarts capture only when the input could have moved: a device appearing or disappearing, or
    /// the route configuration changing. Our own `setCategory` arrives as `.categoryChange` and output-only changes
    /// leave the microphone alone, and every restart clears the pre-roll ring — so on a cold start those restarts
    /// dropped the first half second of the recording. The engine's own configuration-change callback is not
    /// filtered: it always signals an input the engine must rebuild for.
    private func routeChanged(reason: AVAudioSession.RouteChangeReason?) {
        guard Self.restartsCapture(for: reason) else { return }
        scheduleCaptureRestart()
    }

    private func captureRouteChanged() { scheduleCaptureRestart() }

    static func restartsCapture(for reason: AVAudioSession.RouteChangeReason?) -> Bool {
        switch reason {
        case nil, .newDeviceAvailable, .oldDeviceUnavailable, .routeConfigurationChange, .unknown: return true   // nil: no reason given, as before the filter
        default: return false   // .categoryChange (our own setCategory), .override and wake-from-sleep do not move the input
        }
    }

    /// A route change (headphones, Bluetooth, speaker) arrives as an audio-session route change and/or an engine
    /// configuration change. Coalesce them into one capture restart; a failed restart ends listening instead of
    /// leaving a dead session marked as listening.
    private func scheduleCaptureRestart() {
        guard state != .off, !interrupted, !restartScheduled else { return }
        restartScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let self else { return }
            self.restartScheduled = false
            guard self.state != .off, !self.interrupted else { return }
            do {
                try self.audio.restart()
                AudioLog.add("restarted after route change")
            } catch {
                self.lastError = error.localizedDescription
                self.stop()
            }
        }
    }

    /// Another app took the microphone (call, another recorder). Keep the listening session and any recording in
    /// progress; the interruption end event decides whether to resume. Home and the Live Activity say paused.
    private func interruptionBegan() {
        guard state != .off, !interrupted else { return }
        interrupted = true
        AudioLog.add("interrupted by another app")
        level = 0
        audio.suspend()
        live.update(liveState)
    }

    /// The system says the interruption is over. With `.shouldResume`, reactivate the audio session and restart
    /// capture, restoring listening (or the dictation in flight). Without it, end listening with the old message.
    private func interruptionEnded(shouldResume: Bool) {
        guard state != .off, interrupted else { return }
        interrupted = false
        guard shouldResume else {
            lastError = "Murmur stopped: another app took the microphone."
            stop()
            return
        }
        do {
            try audio.restart()
            AudioLog.add("resumed after interruption")
            live.update(liveState)
        } catch {
            lastError = "Murmur stopped: another app took the microphone."
            stop()
        }
    }

    #if DEBUG
    /// UI-test only (`-uitest -homestate recording|processing|listening|off`): puts the real session into a state
    /// so Home can be checked in it without audio or models.
    func debugUITestEnter(_ target: State) {
        switch target {
        case .dictating: requestID = UUID(); state = .dictating
        case .processing: requestID = nil; state = .processing
        case .listening: requestID = nil; state = .listening; rearm()
        case .off: requestID = nil; state = .off; expiresAt = nil
        }
        persist()
    }
    #endif

    private func persist() {
        var s = store.session   // keep the style the keyboard may have just set
        s.listening = state != .off
        s.dictating = state == .dictating
        s.request = state == .listening || state == .off ? nil : requestID
        s.expiresAt = expiresAt
        s.level = level
        s.updatedAt = Date()
        s.speechReadiness = speechReadiness
        store.session = s
        postNote(Murmur.Note.stateChanged)
        // The Murmur Recording control is on exactly while a recording is running, whoever started it.
        let recording = state == .dictating
        if recording != lastControlOn {
            lastControlOn = recording
            reloadControl()
            AudioLog.add("control: reloaded \(recording ? "on" : "off")")
        }
    }
}

/// Audio-session trace for tuning on a real phone, read from the Mac or shared from Diagnostics.
/// Session events only: no speech, no text.
enum AudioLog {
    static var url: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("audio-log.txt") }
    static func add(_ s: String) {
        let line = Data("\(Date().formatted(.iso8601)) \(s)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() } else { try? line.write(to: url) }
    }
    /// The newest part of the app's trace and the keyboard's, for Diagnostics to share from a TestFlight build.
    static func report(store: SharedStore, limit: Int = 32_768) -> String {
        let app = (try? Data(contentsOf: url)).map { String(decoding: $0.suffix(limit), as: UTF8.self) } ?? ""
        return "App (audio-log.txt)\n\(app)\nKeyboard (\(SharedStore.keyboardLogName))\n\(store.keyboardLog)"
    }
}

/// Process lifecycle lines in the trace: a relaunch or a suspension between Finish and the answer shows up here.
@MainActor
enum AppLifecycleLog {
    static var state: String {
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }
    private static var observers: [NSObjectProtocol] = []
    static func install() {
        guard observers.isEmpty else { return }
        AudioLog.add("launch: process \(ProcessInfo.processInfo.processIdentifier)")
        let events: [(Notification.Name, String)] = [
            (UIApplication.didEnterBackgroundNotification, "app entered background"),
            (UIApplication.willEnterForegroundNotification, "app entering foreground"),
            (UIApplication.didReceiveMemoryWarningNotification, "memory warning"),
            (UIApplication.willTerminateNotification, "app terminating"),
        ]
        observers = events.map { name, line in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in AudioLog.add(line) }
        }
    }
}
