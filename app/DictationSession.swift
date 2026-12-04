// What one dictation holds from the key press to its insertion. `handle(.start)` builds it; a canceled recording keeps it for Undo.
import AppKit

struct DictationSession {
    var languages = DictationLanguages.english
    /// This session's Custom Provider transcriber, chosen at start; nil means local Parakeet.
    var transcriber: TranscriptionProvider?
    /// What this session's cleanup runs on, chosen at start; the default is local rules.
    var providers = CleanupProviders()
    /// The field focused when recording started. Clearing it ends the session's mode and context too.
    var destination: FocusSnapshot? { didSet { if destination == nil { mode = nil; context = nil } } }
    /// The app or website mode matched when recording started (a trigger word can still override it).
    /// Only the mode is kept: the page URL is read once at start and never stored or logged.
    var mode: WritingMode?
    /// Screen text captured at start, in memory only, for AI cleanup when the resolved mode allows it.
    var context: ScreenContext?
    var screen: NSScreen?
    var insert = true
    var leadingSpace = false
    var modelDirectory = ""
    var started = Date()
    var recordingFailed = false
    /// Started while the guide was open and Murmur frontmost: the only dictation the guide may cancel when it closes.
    var fromGuide = false
    /// This dictation's recording length, kept with its History entry for Insights.
    var seconds: Double?
    // Uptime marks for timing logs only: when the key was released, when transcription began, and when cleanup began.
    var finishedAt = 0.0, transcribeStartedAt = 0.0, cleanupStartedAt = 0.0
}
