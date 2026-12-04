import AVFoundation
import Combine
import UIKit

enum DictationSource { case app, keyboard }

/// Owns the microphone while "listening" is on. The keyboard extension cannot record, so it signals this object over Darwin notes.
@MainActor
final class ListeningSession: ObservableObject {
    enum State: Equatable { case off, listening, dictating, processing }

    static let shared = ListeningSession(store: SharedStore())

    @Published private(set) var state: State = .off
    @Published private(set) var remaining: TimeInterval?     // keep-listening countdown; nil unless idle-listening
    @Published private(set) var level: Float = 0
    @Published private(set) var lastResult: DictationResult?
    @Published private(set) var lastError: String?
    @Published var style: Style = .polish {
        didSet { var s = store.session; s.style = style; store.session = s }
    }

    private var store: SharedStore
    private let copy: (String) -> Void
    private let pipeline: () -> DictationPipeline?
    private let mic = MicCapture()
    private let live = LiveActivityController()
    private var expiresAt: Date?
    private var source = DictationSource.app
    private var timer: Timer?
    private var work: Task<Void, Never>?
    private var starting = false
    private var lastLevelWrite = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    init(store: SharedStore,
         copy: @escaping (String) -> Void = { UIPasteboard.general.string = $0 },
         pipeline: @escaping () -> DictationPipeline? = { DictationPipelines.current }) {
        self.store = store
        self.copy = copy
        self.pipeline = pipeline
        style = store.session.style
        persist()   // a previous run may have died while "listening"
        Darwin.observe(Murmur.Note.startDictation) { [weak self] in Task { @MainActor in await self?.keyboardStart() } }
        Darwin.observe(Murmur.Note.finishDictation) { [weak self] in Task { @MainActor in self?.finishDictation() } }
        Darwin.observe(Murmur.Note.cancelDictation) { [weak self] in Task { @MainActor in self?.cancelDictation() } }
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
        try a.setCategory(.record, mode: .default, options: [])
        try a.setActive(true)
        do { try mic.start() } catch { try? a.setActive(false, options: .notifyOthersOnDeactivation); throw error }
        state = .listening
        rearm()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        persist()
        live.begin(liveState)
    }

    /// Ends the session and discards any dictation in progress.
    func stop() {
        guard state != .off else { return }
        work?.cancel(); work = nil
        timer?.invalidate(); timer = nil
        mic.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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
        style = store.session.style
        self.source = source
        lastError = nil
        mic.beginCapture()
        state = .dictating; expiresAt = nil; remaining = nil
        persist(); live.update(liveState)
    }

    /// Handles murmur://listen from the keyboard hop: start the session; the UI shows "Listening is on. Swipe back."
    func handle(url: URL) async {
        guard url.scheme == Murmur.urlScheme, url.host == "listen" else { return }
        do { try await start() } catch { lastError = error.localizedDescription }
    }

    /// Stops capturing and runs the pipeline in the background of the session.
    func finishDictation() {
        guard state == .dictating else { return }
        let samples = mic.endCapture()
        state = .processing; level = 0
        persist(); live.update(liveState)
        let src = source
        work = Task { await process(samples: samples, source: src) }
    }

    func cancelDictation() {
        guard state == .dictating else { return }
        _ = mic.endCapture()
        state = .listening; level = 0
        rearm(); persist(); live.update(liveState)
    }

    // MARK: Pipeline and delivery

    /// Runs the engines and delivers the result. Internal so tests can drive it without audio.
    func process(samples: [Float], source: DictationSource) async {
        defer { settle() }
        guard samples.count >= 4_800 else { lastError = "Nothing heard. Try again."; return }
        guard let p = pipeline() else { lastError = "The dictation engine is not ready."; return }
        do {
            let r = try await p.run(samples: samples, style: style)
            guard !r.cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { lastError = "Nothing heard. Try again."; return }
            deliver(r, source: source)
        } catch is CancellationError {
        } catch { lastError = error.localizedDescription }
    }

    func deliver(_ r: DictationResult, source: DictationSource) {
        store.append(r)
        lastResult = r
        switch source {
        case .app: copy(r.cleaned)
        case .keyboard: store.pending = r; Darwin.post(Murmur.Note.resultReady)
        }
    }

    private func settle() {
        guard state == .processing else { return }
        if ListeningPace.endsAfterDictation(KeepListening.stored()) { stop(); return }
        state = .listening
        rearm(); persist(); live.update(liveState)
    }

    // MARK: Internals

    private var liveState: ListeningActivityAttributes.ContentState { .init(expiresAt: expiresAt, dictating: state == .dictating) }

    private func rearm() {
        let e = ListeningPace.expiry(keep: KeepListening.stored(), lastActivity: Date())
        expiresAt = e; remaining = ListeningPace.remaining(expiresAt: e, now: Date())
    }

    private func tick() {
        guard state == .listening, let e = expiresAt else { return }
        if ListeningPace.isExpired(expiresAt: e, now: Date()) { stop() } else { remaining = ListeningPace.remaining(expiresAt: e, now: Date()) }
    }

    private func keyboardStart() async {
        guard state == .listening else { return }   // nothing launches from the keyboard
        await beginDictation(source: .keyboard)
    }

    private func micLevel(_ v: Float) {
        guard state == .dictating else { return }
        level = v
        if Date().timeIntervalSince(lastLevelWrite) >= 0.1 { lastLevelWrite = Date(); persist() }
    }

    private func routeChanged() {
        guard state != .off else { return }
        do { try mic.start() } catch { lastError = error.localizedDescription; stop() }
    }

    private func interrupted() {
        guard state != .off else { return }
        lastError = "Listening stopped: another app took the microphone."
        stop()
    }

    private func persist() {
        var s = store.session   // keep the style the keyboard may have just set
        s.listening = state != .off
        s.dictating = state == .dictating
        s.expiresAt = expiresAt
        s.level = level
        store.session = s
        Darwin.post(Murmur.Note.stateChanged)
    }
}
