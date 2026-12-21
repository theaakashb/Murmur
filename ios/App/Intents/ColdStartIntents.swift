import AppIntents

/// These intents work only in the app process, which owns the microphone and the session. `LiveActivityIntent` makes iOS
/// run them there; should it ever run one in the widget extension, the tap fails visibly instead of doing nothing.
struct NotInAppProcess: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource = "Open Murmur and try again."
    static func check() throws {
        #if WIDGET_EXTENSION
        throw NotInAppProcess()
        #endif
    }
}

/// Control Center / Action button entry: starts a keyboard-adopted recording without opening Murmur.
/// `AudioRecordingIntent` marks the intent as starting microphone capture; `LiveActivityIntent` lets it run
/// in the app process (launched in the background when needed) and start the Live Activity.
/// Kept for Shortcuts ("Record for Murmur") and existing setups; the control itself uses `ColdStartToggleIntent`.
struct ColdStartRecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Record for Murmur"
    static let description = IntentDescription("Starts a Murmur recording for the keyboard without opening the app.")
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult {
        try NotInAppProcess.check()
        #if !WIDGET_EXTENSION
        try await ColdStartController.shared.start()
        #endif
        return .result()
    }
}

/// The Murmur Recording control toggle: `true` starts a recording, `false` finishes it and delivers the text.
/// `SetValueIntent` gives the toggle its value; `AudioRecordingIntent` marks it as recording audio, so the start
/// path must put its Live Activity up before the microphone opens and before `perform()` returns, and the stop path
/// must never return with an active audio session and no Live Activity; `LiveActivityIntent` runs the intent in the
/// app process (launched in the background when needed) and lets it start the Live Activity.
struct ColdStartToggleIntent: SetValueIntent, AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Murmur Recording"
    static let description = IntentDescription("Starts and finishes a Murmur recording for the keyboard without opening the app.")
    static let openAppWhenRun = false
    static let isDiscoverable = false   // the control's toggle action; Shortcuts keeps "Record for Murmur"

    @Parameter(title: "Recording")
    var value: Bool

    init() {}
    init(value: Bool) { self.value = value }

    @MainActor func perform() async throws -> some IntentResult {
        try NotInAppProcess.check()
        #if !WIDGET_EXTENSION
        try await ColdStartController.shared.setRecording(value)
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
        try NotInAppProcess.check()
        #if !WIDGET_EXTENSION
        guard ColdStartFeature.isEnabled() else { return .result() }
        await MainActor.run {
            AudioLog.add("finish tapped in the Live Activity (app \(AppLifecycleLog.state), session \(ListeningSession.shared.state))")
            ListeningSession.shared.finishDictation()
            AudioLog.add("finish: requested from the Live Activity, session \(ListeningSession.shared.state)")
        }
        #endif
        return .result()
    }
}
