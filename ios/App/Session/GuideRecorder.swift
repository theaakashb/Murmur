import AVFoundation

/// One try at the guide's first sentence: record, transcribe with the shared speech model, keep nothing (no file, no History entry).
@MainActor final class GuideRecorder {
    let speech: SpeechModel
    private let mic = MicCapture()
    private var startedAt = Date()

    init(speech: SpeechModel = .shared) { self.speech = speech }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [])
        try session.setActive(true)
        do { try mic.start() } catch { try? session.setActive(false, options: .notifyOthersOnDeactivation); throw error }
        // MicCapture writes through a file handle; the guide discards the audio.
        mic.beginCapture(file: FileHandle(forWritingAtPath: "/dev/null")!)
        startedAt = Date()
        warm()
    }

    /// Loads the speech model ahead of the first sentence; the first load after an install is slow.
    func warm() { speech.startPreparing() }

    func stop() async throws -> (text: String, seconds: Double) {
        let seconds = Date().timeIntervalSince(startedAt)
        let samples = mic.endCapture().samples
        mic.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return (try await speech.transcribe(samples), seconds)
    }
}

/// The three styles of one sentence. Natural is the local rules at once; Polish and Professional run the cleanup model through the
/// same guard as a dictation, and are nil when it cannot (model missing or the run failed). The guide always previews the standard switches.
enum GuidePreviews {
    static let rules = CleanupOptions.standard

    static func instant(_ raw: String) -> [Style: String] {
        [.strict: DictationCleanup.localRules(raw, terms: [], options: rules).text]
    }
    static func model(_ raw: String, style: Style) async -> String? {
        guard !Task.isCancelled, await DictationCleanup.shared.prepareModel() else { return nil }
        let text = try? await DictationCleanup.shared.cleanup(raw: raw, style: style, options: rules)
        guard !Task.isCancelled else { return nil }
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// When the cleanup model is neither ready nor downloading, the guide offers Word for word instead of model previews.
    static func offersWordForWord(cleanupReady: Bool, downloading: Bool) -> Bool { !cleanupReady && !downloading }

    /// Waits while the cleanup model downloads, so the guide's previews can run once it is ready. Cancellation ends the
    /// wait at once instead of spinning: the sleep throws CancellationError and it is not swallowed.
    static func waitForCleanupModel(ready: () -> Bool, downloading: () -> Bool,
                                    sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws {
        while !ready(), downloading() {
            try Task.checkCancellation()
            try await sleep(.milliseconds(500))
        }
        try Task.checkCancellation()
    }
}
