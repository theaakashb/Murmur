import AppIntents

/// Stop button of the Live Activity. Compiled into the app and the widget; it runs in the app process.
struct StopListeningIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop staying ready"

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await MainActor.run { ListeningSession.shared.stop() }
        #endif
        return .result()
    }
}
