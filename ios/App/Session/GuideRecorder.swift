import AVFoundation

/// The microphone and audio session the guide records through; tests pass a fake.
@MainActor protocol GuideRecording: AnyObject {
    func activate() throws
    func deactivate()
    func start() throws
    func beginCapture()
    func endCapture() -> [Float]
    func stop()
}

/// The real record-only audio session and microphone: MicCapture writes through a file handle and the guide discards the audio.
@MainActor final class SystemGuideRecording: GuideRecording {
    private let mic = MicCapture()
    private let session = AVAudioSession.sharedInstance()

    func activate() throws {
        try session.setCategory(.record, mode: .default, options: [])
        try session.setActive(true)
    }
    func deactivate() { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
    func start() throws { try mic.start() }
    func beginCapture() { mic.beginCapture(file: FileHandle(forWritingAtPath: "/dev/null")!) }
    func endCapture() -> [Float] { mic.endCapture().samples }
    func stop() { mic.stop() }
}

/// One try at the guide's first sentence: record, transcribe with the shared speech model, keep nothing (no file, no History entry).
@MainActor final class GuideRecorder {
    let speech: SpeechModel
    private let audio: GuideRecording
    private var startedAt = Date()
    /// True from `start()` until the recording is stopped or discarded.
    private(set) var isRecording = false

    init(speech: SpeechModel = .shared, audio: GuideRecording? = nil) {
        self.speech = speech
        self.audio = audio ?? SystemGuideRecording()
    }

    func start() throws {
        try audio.activate()
        do { try audio.start() } catch { audio.deactivate(); throw error }
        audio.beginCapture()
        startedAt = Date()
        isRecording = true
        warm()
    }

    /// Loads the speech model ahead of the first sentence; the first load after an install is slow.
    func warm() { speech.startPreparing() }

    /// Whether "Start dictating" can be tapped. A model freed under memory pressure counts: `start()` warms it,
    /// so it reloads while the user talks instead of leaving the button disabled with nothing to reload it.
    static func canStart(_ state: SpeechModelState) -> Bool { state == .ready || state == .unloaded }

    /// Whether the guide's one button ("Start dictating" / "Finish dictation") accepts a tap. Readiness gates only
    /// Start: while recording, Finish stays enabled even if the model is reloading or the reload failed, so the mic
    /// can always be stopped.
    static func buttonEnabled(capture: GuidePreviewState.Capture, micGranted: Bool, state: SpeechModelState) -> Bool {
        capture != .transcribing && micGranted && (capture == .recording || canStart(state))
    }

    func stop() async throws -> (text: String, seconds: Double) {
        let seconds = Date().timeIntervalSince(startedAt)
        isRecording = false
        let samples = audio.endCapture()
        audio.stop()
        audio.deactivate()
        return (try await speech.transcribe(samples), seconds)
    }

    /// Stops the mic and discards the recording without transcribing: leaving the guide's page while recording
    /// (Use a Sample Sentence, another page, or closing the guide). Does nothing when not recording.
    func cancel() {
        guard isRecording else { return }
        isRecording = false
        _ = audio.endCapture()
        audio.stop()
        audio.deactivate()
    }
}

/// Leaving the guide's recording page by any route (Use a Sample Sentence, another page, closing the guide): stops the
/// mic and discards a recording in progress. A second call does nothing.
@MainActor func leaveGuideRecording(guide: inout GuidePreviewState, recorder: GuideRecorder) {
    recorder.cancel()
    guide.cancelRecording()
}

/// The four styles of one sentence. Tidy is the local rules at once, as a Tidy dictation writes it; Natural, Polish and
/// Professional start from the prewritten samples and, when the cleanup model is ready, can be replaced by live output.
enum GuidePreviews {
    static let rules = CleanupOptions.standard

    /// `raw` as Tidy writes it: every local rule, no cleanup model.
    static func tidy(_ raw: String) -> String { DictationCleanup.localRules(raw, terms: [], options: rules).text }

    static func instant(_ raw: String) -> [Style: String] { [.tidy: tidy(raw)] }

    /// The sample sentence's styles, shown at once without waiting for the cleanup model: Tidy from the local rules
    /// and the written-out Natural, Polish and Professional samples.
    static func sample(_ use: GuideText.Use) -> [Style: String] {
        [.tidy: tidy(use.samples[0]), .strict: use.samples[1], .polish: use.samples[2], .professional: use.samples[3]]
    }
    /// Live cleanup-model output for one style, or nil when the model is missing, cannot load or the run failed.
    static func model(_ raw: String, style: Style) async -> String? {
        guard !Task.isCancelled, await DictationCleanup.shared.prepareModel() else { return nil }
        let text = try? await DictationCleanup.shared.cleanup(raw: raw, style: style, options: rules)
        guard !Task.isCancelled else { return nil }
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }
}
