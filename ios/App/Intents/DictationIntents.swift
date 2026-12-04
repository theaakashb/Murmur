import AppIntents

/// Action Button entry: opens Murmur (recording cannot start from the background), starts talking; the text lands on the clipboard and in History.
struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Start dictation"
    static let description = IntentDescription("Talk, and Murmur copies the tidied text to your clipboard.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        await ListeningSession.shared.beginDictation(source: .app)
        return .result()
    }
}

struct StopDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop dictation"
    static let description = IntentDescription("Finish talking and copy the text.")

    @MainActor func perform() async throws -> some IntentResult {
        ListeningSession.shared.finishDictation()
        return .result()
    }
}

struct MurmurShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartDictationIntent(), phrases: ["Start dictation with \(.applicationName)", "Dictate with \(.applicationName)"],
                    shortTitle: "Dictate", systemImageName: "mic")
        AppShortcut(intent: StopDictationIntent(), phrases: ["Stop dictation in \(.applicationName)"],
                    shortTitle: "Stop", systemImageName: "stop.circle")
    }
}
