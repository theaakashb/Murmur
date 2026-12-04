import AVFoundation

/// One try at the guide's first sentence: record, transcribe with Parakeet, keep nothing (no file, no History entry).
@MainActor final class GuideRecorder {
    private let mic = MicCapture()
    private let transcriber = ParakeetTranscriber()
    private var loading: Task<Void, Error>?
    private var startedAt = Date()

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
    func warm() { if loading == nil { loading = Task { try await transcriber.load() } } }

    func stop() async throws -> (text: String, seconds: Double) {
        let seconds = Date().timeIntervalSince(startedAt)
        let samples = mic.endCapture().samples
        mic.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        warm()
        do { try await loading?.value } catch { loading = nil; throw error }
        return (try await transcriber.transcribe(samples), seconds)
    }
}

/// The four styles of one sentence. Faithful and Natural are the local rules at once; Polish and Professional run the cleanup model through the
/// same guard as a dictation, and are nil when it cannot (model missing or the run failed).
enum GuidePreviews {
    static let rules = CleanupOptions(fillers: true, corrections: true, lists: true, punctuation: true, spoken: true)

    static func instant(_ raw: String) -> [Style: String] {
        [.faithful: raw, .strict: DictationCleanup.localRules(raw, terms: [], options: rules).text]
    }
    static func model(_ raw: String, style: Style) async -> String? {
        guard ModelStore.shared.localURL(.murmurCleanupQ8) != nil else { return nil }
        let text = try? await DictationCleanup.shared.cleanup(raw: raw, style: style)
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }
}
