import AppIntents

/// Control Center / Action button entry: starts a keyboard-adopted recording without opening Murmur.
/// `AudioRecordingIntent` marks the intent as starting microphone capture; `LiveActivityIntent` lets it run
/// in the app process (launched in the background when needed) and start the Live Activity.
struct ColdStartRecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Record for Murmur"
    static let description = IntentDescription("Starts a Murmur recording for the keyboard without opening the app.")
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        try await ColdStartController.shared.start()
        #endif
        return .result()
    }
}

/// Finish button of the Live Activity while recording. Runs in the app process.
struct FinishDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Finish recording"

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await MainActor.run { ListeningSession.shared.finishDictation() }
        #endif
        return .result()
    }
}
