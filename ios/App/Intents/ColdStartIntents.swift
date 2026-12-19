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
/// Part of the Control Center prototype: hidden from Shortcuts and inert while the setting is off.
struct FinishDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Finish recording"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        guard ColdStartFeature.isEnabled() else { return .result() }
        await MainActor.run {
            AudioLog.add("finish tapped in the Live Activity (app \(AppLifecycleLog.state), session \(ListeningSession.shared.state))")
            ListeningSession.shared.finishDictation()
        }
        #endif
        return .result()
    }
}
