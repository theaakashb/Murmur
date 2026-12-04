import AVFoundation
import Combine
import UIKit

enum DictationSource { case app, keyboard }

/// Owns the microphone while "listening" is on. The keyboard extension cannot record, so it signals this object over Darwin notes.
@MainActor
final class ListeningSession: ObservableObject {
    enum State: Equatable { case off, listening, dictating, processing }

    static let shared = ListeningSession(store: SharedStore(), history: HistoryManager.shared)

    @Published private(set) var state: State = .off
    @Published private(set) var remaining: TimeInterval?     // keep-listening countdown; nil unless idle-listening
    @Published private(set) var level: Float = 0
    @Published private(set) var lastResult: DictationResult?
    @Published private(set) var lastError: String?
    /// Set when the keyboard opened the app: the UI shows how to get back to the app the user was typing in.
    @Published var cameFromKeyboard = false
    @Published var style: Style = .polish {
        didSet { var s = store.session; s.style = style; store.session = s }
    }

    private var store: SharedStore
    private let copy: (String) -> Void
    private let pipeline: () -> DictationPipeline?
    private let mic = MicCapture()
    private let archive: RecordingArchive
    private let history: HistoryManager
    private var recordingID: UUID?
    private(set) var volatileRecording: (id: UUID, samples: [Float])?
    private var recoveryWasOff = false
    private var epoch = 0                    // bumped by stop() so a cancelled task cannot touch the next dictation
    private var requestID: UUID?
    @Published private(set) var recoverable: [UUID] = []
    private let live = LiveActivityController()
    private var expiresAt: Date?
    private var source = DictationSource.app
    private var timer: Timer?
    private var work: Task<Void, Never>?
    private var starting = false
    private var lastLevelWrite = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    init(store: SharedStore,
         archive: RecordingArchive = RecordingArchive(),
         history: HistoryManager? = nil,
         copy: @escaping (String) -> Void = { UIPasteboard.general.string = $0 },
         pipeline: @escaping () -> DictationPipeline? = { DictationPipelines.current }) {
        self.store = store
        self.archive = archive
        self.history = history ?? HistoryManager(store: store)
        self.copy = copy
        self.pipeline = pipeline
        style = store.session.style
        refreshRecovery()
        acknowledgeDeliveries()
        expirePending()
        persist()   // a previous run may have died while "listening"
        Darwin.observe(Murmur.Note.startDictation) { [weak self] in Task { @MainActor in await self?.keyboardStart() } }
        Darwin.observe(Murmur.Note.finishDictation) { [weak self] in Task { @MainActor in if self?.keyboardOwnsDictation == true { self?.finishDictation() } } }
        Darwin.observe(Murmur.Note.cancelDictation) { [weak self] in Task { @MainActor in if self?.keyboardOwnsDictation == true { self?.cancelDictation() } } }
        Darwin.observe(Murmur.Note.resultDelivered) { [weak self] in Task { @MainActor in self?.acknowledgeDeliveries() } }
        mic.onWriteFailure = { [weak self] in Task { @MainActor in self?.recordingWriteFailed() } }
        mic.onLevel = { [weak self] v in Task { @MainActor in self?.micLevel(v) } }
        mic.onLimit = { [weak self] in Task { @MainActor in self?.finishDictation() } }
        mic.onConfigChange = { [weak self] in Task { @MainActor in self?.routeChanged() } }
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.interrupted() }
        })
    }

    // MARK: API

    /// Starts the real recording session (visible mic indicator, audio background mode). Call while the app is in the foreground.
    func start() async throws {
        guard state == .off, !starting else { return }
        starting = true; defer { starting = false }
        lastError = nil
        guard await AVAudioApplication.requestRecordPermission() else { throw SessionError.micDenied }
        let a = AVAudioSession.sharedInstance()
        try Self.mixable(a)
        try a.setActive(true)
        do { try mic.start() } catch { try? a.setActive(false, options: .notifyOthersOnDeactivation); throw error }
        AudioLog.add("start: listening, mixing with other audio")
        state = .listening
        rearm()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        persist()
        live.begin(liveState)
        // The first speech-model load after an install took 23 s on an iPhone 16 Pro: do it now, not at the first tap.
        if let p = pipeline() { let style = store.session.style; Task { await p.warm(style: style) } }
    }

    /// Ends the session and discards any dictation in progress.
    func stop() {
        epoch += 1   // any task still running belongs to the old dictation
        guard state != .off else { return }
        recoveryWasOff = false
        if source == .keyboard, state != .listening, let r = requestID { tellKeyboard(request: r, "Listening stopped.") }
        work?.cancel(); work = nil
        timer?.invalidate(); timer = nil
        if state == .dictating {
            let captured = mic.endCapture()
            if !captured.writeFailed, let id = recordingID {
                do { try archive.markComplete(id) } catch { lastError = error.localizedDescription }
            }
            if captured.writeFailed, let id = recordingID {
                retainFailedRecording(id: id, samples: captured.samples)
                lastError = "Recording could not be saved. Recover it before closing Murmur; the saved file may be incomplete."
            }
            recordingID = nil
        }
        mic.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        pausedOthers = false; AudioLog.add("stop: session off")
        state = .off; expiresAt = nil; remaining = nil; level = 0
        persist()
        live.end()
    }

    /// Starts capturing. Starts the session first when it is off (app / Action Button path).
    func beginDictation(source: DictationSource = .app) async {
        if state == .off {
            do { try await start() } catch { lastError = error.localizedDescription; return }
        }
        guard state == .listening else { return }
        guard volatileRecording == nil else { lastError = "Recover or discard the unsaved recording first."; return }
        style = store.session.style
        self.source = source
        lastError = nil
        pauseOthers()
        if micLost { micLost = false; lastError = "The microphone could not restart."; stop(); return }
        do {
            let (id, file) = try archive.create()
            recordingID = id
            mic.beginCapture(file: file)
            refreshRecovery()
        } catch { lastError = "Could not save recording: \(error.localizedDescription)"; return }
        requestID = source == .keyboard ? store.request?.id : nil
        state = .dictating; expiresAt = nil; remaining = nil
        persist(); live.update(liveState)
        if let p = pipeline() { let style = style; Task { await p.warm(style: style) } }
    }

    /// Handles murmur://listen from the keyboard hop: start the session; the UI shows "Listening is on. Swipe back."
    func handle(url: URL) async {
        guard url.scheme == Murmur.urlScheme, url.host == "listen" else { return }
        do { try await start(); cameFromKeyboard = true } catch { lastError = error.localizedDescription }
    }

    /// Stops capturing and runs the pipeline in the background of the session.
    func finishDictation() {
        guard state == .dictating else { return }
        let captured = mic.endCapture()
        if let id = recordingID {
            if captured.writeFailed { retainFailedRecording(id: id, samples: captured.samples) }
            else { do { try archive.markComplete(id) } catch { lastError = error.localizedDescription } }
        }
        let samples = captured.samples
        resumeOthers()
        state = .processing; level = 0
        persist(); live.update(liveState)
        let src = source, req = requestID
        let id = recordingID
        recordingID = nil
        work = Task { await process(samples: samples, source: src, recording: id, request: req) }
    }

    func cancelDictation() {
        guard state == .dictating else { return }
        _ = mic.endCapture()
        if let id = recordingID { try? archive.discard(id); recordingID = nil; refreshRecovery() }
        resumeOthers()
        state = .listening; level = 0
        if micLost { micLost = false; stop(); return }
        rearm(); persist(); live.end()
    }

    // MARK: Pipeline and delivery

    /// Runs the engines and delivers the result. Internal so tests can drive it without audio.
    func process(samples: [Float], source: DictationSource, recording: UUID? = nil, request: UUID? = nil) async {
        let mine = epoch
        defer { if mine == epoch { settle() } }
        func fail(_ message: String) {
            lastError = message
            if source == .keyboard, let request { tellKeyboard(request: request, message) }
        }
        guard samples.count >= 4_800 else { fail("Nothing heard. Try again."); return }
        guard let p = pipeline() else { fail("The dictation engine is not ready."); return }
        do {
            var r = try await p.run(samples: samples, style: style)
            guard mine == epoch else { return }   // stopped meanwhile: the audio stays in the archive
            if let recording { r.id = recording }
            r.request = request
            guard !r.cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { fail("Nothing heard. Try again."); return }
            deliver(r, source: source)
            if let recording {   // the text is in History now, so the audio is not kept
                if volatileRecording?.id == recording { volatileRecording = nil }
                try archive.discard(recording); refreshRecovery()
            }
        } catch is CancellationError {
        } catch { if mine == epoch { fail(error.localizedDescription) } }
    }

    /// Tells the waiting keyboard that its request produced no text, so it can stop spinning.
    private func tellKeyboard(request: UUID, _ message: String) {
        var r = DictationResult(raw: "", cleaned: "", style: style)
        r.request = request; r.failure = message
        store.pending = r; Darwin.post(Murmur.Note.resultReady)
    }

    func deliver(_ r: DictationResult, source: DictationSource) {
        history.append(r)
        lastResult = r
        switch source {
        case .app: copy(r.cleaned)
        case .keyboard: store.pending = r; Darwin.post(Murmur.Note.resultReady)
        }
    }

    func refreshRecovery() {
        // Failed recordings follow the History retention rule, so audio never lingers forever.
        if let cutoff = history.retention.cutoff(now: Date()) { try? archive.purge(olderThan: cutoff) }
        do { recoverable = try archive.recordings() } catch { lastError = error.localizedDescription }
    }

    func retryRecording(_ id: UUID) {
        guard state != .processing, state != .dictating else { return }
        do {
            let samples: [Float]
            if let volatileRecording, volatileRecording.id == id { samples = volatileRecording.samples }
            else { samples = try archive.samples(id) }
            recoveryWasOff = state == .off
            state = .processing; persist()   // the keyboard must see "listening", not hop
            work = Task { await process(samples: samples, source: .app, recording: id) }
        } catch { lastError = error.localizedDescription }
    }

    func isRecordingIncomplete(_ id: UUID) -> Bool { archive.isIncomplete(id) }

    func discardRecording(_ id: UUID) {
        do { try archive.discard(id); if volatileRecording?.id == id { volatileRecording = nil }; refreshRecovery() } catch { lastError = error.localizedDescription }
    }

    func acknowledgeDeliveries() {
        for id in recoverable {
            let name = "delivered-\(id.uuidString).json"
            guard store.read(String.self, name) == id.uuidString else { continue }
            do { try archive.discard(id); if volatileRecording?.id == id { volatileRecording = nil }; try FileManager.default.removeItem(at: store.dir.appendingPathComponent(name)) }
            catch { lastError = error.localizedDescription }
        }
        refreshRecovery()
    }

    private func settle() {
        guard state == .processing else { return }
        if recoveryWasOff { recoveryWasOff = false; state = .off; persist(); return }
        if ListeningPace.endsAfterDictation(KeepListening.stored()) { stop(); return }
        state = .listening
        if micLost { micLost = false; stop(); return }   // music got its turn back and iOS refused the microphone: the next mic tap opens Murmur
        // The recording is done: the Live Activity goes, listening stays on quietly for the next mic tap.
        rearm(); persist(); live.end()
    }

    // MARK: Internals

    private var liveState: ListeningActivityAttributes.ContentState { .init(expiresAt: expiresAt, dictating: state == .dictating) }

    private func rearm() {
        let e = ListeningPace.expiry(keep: KeepListening.stored(), lastActivity: Date())
        expiresAt = e; remaining = e.map { ListeningPace.remaining(expiresAt: $0, now: Date()) }
    }

    /// Result text nobody picked up must not sit in the shared container.
    func expirePending(now: Date = Date()) {
        if let p = store.pending, now.timeIntervalSince(p.at) > 300 { store.pending = nil }
    }

    private func tick() {
        expirePending()
        guard state == .listening, let e = expiresAt else { return }
        if ListeningPace.isExpired(expiresAt: e, now: Date()) { stop() } else { remaining = ListeningPace.remaining(expiresAt: e, now: Date()) }
    }

    // MARK: Other apps' audio

    private var pausedOthers = false, micLost = false

    /// Idle listening mixes with other audio, so turning listening on never stops the user's music. Speaker and A2DP keep that music where it was playing.
    private static func mixable(_ a: AVAudioSession) throws {
        try a.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
    }

    /// Music stops for the dictation, and only when something was playing.
    private func pauseOthers() {
        let a = AVAudioSession.sharedInstance()
        guard a.isOtherAudioPlaying else { return }
        mic.stop()
        do { try a.setCategory(.record, mode: .default, options: []); try a.setActive(true); pausedOthers = true; AudioLog.add("dictation: paused other audio") }
        catch { AudioLog.add("dictation: could not pause other audio: \(error)"); try? Self.mixable(a) }
        do { try mic.start() } catch { AudioLog.add("dictation: mic restart failed: \(error)"); micLost = true }
    }

    /// Hands audio back to whatever this dictation paused. iOS resumes only apps it interrupted, so nothing starts that was not playing.
    private func resumeOthers() {
        guard pausedOthers else { return }
        pausedOthers = false
        mic.stop()
        let a = AVAudioSession.sharedInstance()
        do {
            try a.setActive(false, options: .notifyOthersOnDeactivation)
            try Self.mixable(a); try a.setActive(true); try mic.start()
            AudioLog.add("dictation done: resumed other audio, still listening")
        } catch { AudioLog.add("dictation done: resumed other audio, listening lost: \(error)"); micLost = true }
    }

    /// The keyboard opened the app and the user chose to talk here: record for the keyboard, which adopts the request when the user is back in their field.
    func beginForKeyboard() async {
        store.request = KeyboardRequest(id: UUID(), field: nil)
        await beginDictation(source: .keyboard)
    }

    private var keyboardOwnsDictation: Bool { source == .keyboard && requestID != nil && requestID == store.request?.id }

    private func keyboardStart() async {
        // Darwin notes carry no sender: only a request the keyboard wrote a moment ago counts.
        guard let r = store.request, Date().timeIntervalSince(r.at) < 5 else { return }
        guard state == .listening else {   // nothing launches from the keyboard
            if state != .off { tellKeyboard(request: r.id, "Murmur is busy. Try again in a moment.") }
            return
        }
        await beginDictation(source: .keyboard)
    }

    private func micLevel(_ v: Float) {
        guard state == .dictating else { return }
        level = v
        if Date().timeIntervalSince(lastLevelWrite) >= 0.1 { lastLevelWrite = Date(); persist() }
    }

    func retainFailedRecording(id: UUID, samples: [Float]) {
        volatileRecording = (id, samples)
    }

    private func recordingWriteFailed() {
        guard state == .dictating, let id = recordingID else { return }
        let captured = mic.endCapture()
        retainFailedRecording(id: id, samples: captured.samples)
        recordingID = nil
        stop()
        lastError = "Recording could not be saved. Recover it before closing Murmur; the saved file may be incomplete."
    }

    private func routeChanged() {
        guard state != .off else { return }
        do { try mic.start() } catch { lastError = error.localizedDescription; stop() }
    }

    private func interrupted() {
        guard state != .off else { return }
        AudioLog.add("interrupted by another app")
        lastError = "Listening stopped: another app took the microphone."
        stop()
    }

    private func persist() {
        var s = store.session   // keep the style the keyboard may have just set
        s.listening = state != .off
        s.dictating = state == .dictating
        s.request = state == .listening || state == .off ? nil : requestID
        s.expiresAt = expiresAt
        s.level = level
        store.session = s
        Darwin.post(Murmur.Note.stateChanged)
    }
}

/// Audio-session trace for tuning on a real phone, read from the Mac. Session events only: no speech, no text.
enum AudioLog {
    static func add(_ s: String) {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("audio-log.txt")
        let line = Data("\(Date().formatted(.iso8601)) \(s)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() } else { try? line.write(to: url) }
    }
}
