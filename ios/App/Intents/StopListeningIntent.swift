import AppIntents

/// Stop button of the Live Activity. Compiled into the app and the widget; it runs in the app process.
/// A recording finishes and delivers its text first, and a dictation already processing is left to deliver, then the
/// session stops: Stop never throws a dictation away.
struct StopListeningIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop staying ready"

    func perform() async throws -> some IntentResult {
        try NotInAppProcess.check()
        #if !WIDGET_EXTENSION
        await MainActor.run {
            AudioLog.add("stop tapped in the Live Activity (app \(AppLifecycleLog.state), session \(ListeningSession.shared.state))")
            ListeningSession.shared.stopStayingReady()
        }
        #endif
        return .result()
    }
}
