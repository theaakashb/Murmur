import Foundation

// The cleanup style, cleanup switch labels and permission list that Settings, the controller and the welcome guide share (no view code).

/// How much cleanup does: Faithful leaves the words, Strict runs rules on this Mac, Polish and Professional need an AI model.
enum CleanupStyle: CaseIterable {
    case faithful, strict, polish, professional
    var label: String {
        switch self { case .faithful: "Faithful"; case .strict: "Natural"; case .polish: "Polish"; case .professional: "Professional" }
    }
    var needsModel: Bool { self == .polish || self == .professional }
    init(_ o: CleanupOptions) { self = !o.anyEnabled ? .faithful : o.professional ? .professional : o.polish ? .polish : .strict }
    var help: String {
        switch self {
        case .faithful: "Keeps the words as dictated, apart from dictionary spellings: “Um, let’s meet Tuesday, no, I mean, Thursday, at the cafe.”"
        case .strict: "Removes fillers and applies clear spoken corrections, otherwise keeping your wording: “Let’s meet Thursday at the cafe.”"
        case .polish: "Also resolves backtracks and false starts, and fixes small grammar slips, keeping your voice: “Let’s meet Thursday at the cafe.”"
        case .professional: "Rewrites into clear, professional writing of what you meant: “Let’s meet on Thursday at the café.”"
        }
    }
}

/// The cleanup switches' labels; the five `toggles` are shown in Settings → Cleanup and in each writing mode's editor.
extension CleanupOptions.Flag {
    var title: String {
        switch self {
        case .fillers: "Remove filler words"
        case .corrections: "Apply spoken corrections"
        case .lists: "Format spoken lists"
        case .punctuation: "Fix punctuation and capitalization"
        case .spoken: "Spoken commands and numbers"
        case .polish: CleanupStyle.polish.label
        case .professional: CleanupStyle.professional.label
        }
    }
    /// The mode editor words the last one more briefly.
    func help(inMode: Bool) -> String {
        switch self {
        case .fillers: "Takes out “um”, “uh” and similar."
        case .corrections: "Uses your final wording for clear corrections, including “Monday. Actually, Thursday.” Ambiguous corrections stay."
        case .lists: "Turns “one, two, three” into a numbered list."
        case .punctuation: "Adds commas, periods and capitals."
        case .spoken: inMode ? "“comma”, “new paragraph”, numbers as digits, “at the rate” → @."
            : "“comma”, “new paragraph”, “two hundred thousand” → 200,000, “at the rate” → @, and “write an email to…” layout."
        case .polish: CleanupStyle.polish.help
        case .professional: CleanupStyle.professional.help
        }
    }
}

/// The three macOS permissions dictation needs; Settings, Home and the welcome guide list them the same way.
enum Permission: CaseIterable {
    case microphone, accessibility, inputMonitoring
    var title: String {
        switch self { case .microphone: "Microphone"; case .accessibility: "Accessibility"; case .inputMonitoring: "Input Monitoring" }
    }
}

