// The settings pages and the settings search index. Foundation only.
import Foundation

/// A settings page. The raw values are stored (`settingsSection`), so they stay stable. Each page
/// belongs to a sidebar group (named by its first page); the group supplies title, icon and lede.
enum SettingsPane: Int, CaseIterable {
    case general = 0, transcription, cleanup, modes, dictionary, privacy, apiKeys, updates, meetings, recording, insertion, cues

    private struct Group {
        let pages: [(pane: SettingsPane, name: String)]
        let title: String, icon: String, lede: String
        var head: SettingsPane { pages[0].pane }
    }
    /// The sidebar, in order. A group's first page names it and is what its sidebar row selects.
    private static let sidebar: [Group] = [
        Group(pages: [(.general, "General")], title: "General", icon: "gearshape", lede: "Make Murmur feel at home on your Mac."),
        Group(pages: [(.recording, "Recording"), (.transcription, "Transcription"), (.insertion, "Insertion")], title: "Dictation", icon: "mic", lede: "Set up your voice-to-text workflow."),
        Group(pages: [(.cleanup, "Cleanup"), (.modes, "Modes"), (.dictionary, "Dictionary"), (.cues, "Cues")], title: "Writing", icon: "pencil", lede: "Shape your text and keep your own voice."),
        Group(pages: [(.meetings, "Meetings")], title: "Meetings", icon: "person.2", lede: "Where meeting audio is transcribed, apart from dictation, and how notes are written."),
        Group(pages: [(.privacy, "History & Privacy")], title: "Privacy & Storage", icon: "externaldrive", lede: "Choose what Murmur saves on this Mac, and for how long."),
        Group(pages: [(.apiKeys, "API Keys")], title: "Providers", icon: "key", lede: "Needed only for cloud routes. Stored in your Keychain."),
        Group(pages: [(.updates, "Updates")], title: "Updates", icon: "arrow.triangle.2.circlepath", lede: "Verified updates from GitHub. Choose when they install.")
    ]
    private var entry: Group { Self.sidebar.first { $0.pages.contains { $0.pane == self } }! }
    static let groups: [SettingsPane] = sidebar.map(\.head)
    var name: String { entry.pages.first { $0.pane == self }!.name }
    var group: SettingsPane { entry.head }
    var tabs: [SettingsPane] { entry.pages.count > 1 ? entry.pages.map(\.pane) : [] }
    var title: String { entry.title }
    var icon: String { entry.icon }
    var lede: String { entry.lede }
}

/// The ids of the settings rows search can scroll to, and which collapsed section each one sits in.
/// Views set `.id(...)` from these, so a search target cannot drift from its row.
enum SettingsAnchor {
    enum Reveal { case advanced, cleanupAdvanced, meetingAdvanced, liveModel }
    static let top = "top"
    static let liveWords = "live-words", detailedInfo = "detailed-info", tips = "tips", dictationIndicator = "dictation-indicator"
    static let transcriptionAdvanced = "transcription-advanced", modelFolder = "model-folder", cleanupAdvanced = "cleanup-advanced"
    static let screenContext = "screen-context", backupData = "backup-data", deleteData = "delete-data"
    static let meetingAdvanced = "meeting-advanced", meetingIndicator = "meeting-indicator", callDetection = "call-detection", speakerSeparation = "speaker-separation"
    static let all = [top, liveWords, detailedInfo, tips, dictationIndicator, transcriptionAdvanced, modelFolder, cleanupAdvanced, screenContext, backupData, deleteData, meetingAdvanced, meetingIndicator, callDetection, speakerSeparation]
    static let reveals: [String: Reveal] = [
        modelFolder: .advanced, transcriptionAdvanced: .advanced, cleanupAdvanced: .cleanupAdvanced,
        meetingAdvanced: .meetingAdvanced, liveWords: .liveModel
    ]
}

/// Search only authored setting labels and aliases; never user text or credentials.
enum SettingsSearch {
    struct Result: Identifiable {
        let title: String
        let section: SettingsPane
        let keywords: String
        let target: String
        var id: String { "\(section.rawValue):\(title)" }
        var sectionName: String { section.name }
        var reveal: SettingsAnchor.Reveal? { SettingsAnchor.reveals[target] }
        init(_ title: String, _ section: SettingsPane, _ keywords: String, target: String? = nil) {
            self.title = title; self.section = section; self.keywords = keywords; self.target = target ?? title
        }
    }
    static let all: [Result] = [
        .init("Shortcut", .recording, "hotkey keyboard fn globe right option hold record"),
        .init("Press once to start, again to stop", .recording, "toggle recording double press"),
        .init("Start and stop sounds", .recording, "sound audio chime feedback"),
        .init("Live words", .recording, "streaming preview real time", target: SettingsAnchor.liveWords),
        .init("Show live words on cloud routes", .recording, "preview streaming", target: SettingsAnchor.liveWords),
        .init("Insert at the cursor", .insertion, "automatic paste clipboard insertion"),
        .init("Add a leading space when needed", .insertion, "intelligent spacing whitespace"),
        .init("Show menu bar icon", .general, "status tray hide"),
        .init("Show in Dock", .general, "app switcher hide icon"),
        .init("Open at login", .general, "startup launch background"),
        .init("Microphone", .recording, "input device audio mic"),
        .init("Permissions", .privacy, "accessibility input monitoring microphone access"),
        .init("Show detailed info", .general, "help explanations tooltips", target: SettingsAnchor.detailedInfo),
        .init("Show tips", .general, "tips milestones hints suggestions dots", target: SettingsAnchor.tips),
        .init("Speech model", .transcription, "download parakeet local on device offline", target: SettingsAnchor.top),
        .init("Where transcription runs", .transcription, "dictation cloud local on device"),
        .init("Custom transcription provider", .transcription, "advanced custom provider openai compatible api endpoint base url model key", target: SettingsAnchor.transcriptionAdvanced),
        .init("Model folder", .transcription, "advanced storage location directory", target: SettingsAnchor.modelFolder),
        .init("AI model", .cleanup, "cleanup runs with location local model polish professional", target: "Cleanup runs on"),
        .init("Custom cleanup provider", .cleanup, "advanced openai compatible api endpoint base url model key reasoning effort", target: SettingsAnchor.cleanupAdvanced),
        .init("Cleanup style", .cleanup, "natural switches off polish professional tone rewrite"),
        .init("Remove filler words", .cleanup, "um uh cleanup"),
        .init("Apply spoken corrections", .cleanup, "backtrack no wait cleanup"),
        .init("Format spoken lists", .cleanup, "numbered bullets cleanup"),
        .init("Fix punctuation and capitalization", .cleanup, "commas periods capitals cleanup"),
        .init("Spoken commands and numbers", .cleanup, "email paragraph digits symbols cleanup"),
        .init("Use screen context", .cleanup, "clipboard selected text privacy cleanup"),
        .init("Writing modes", .modes, "apps websites trigger words custom instructions tone", target: SettingsAnchor.top),
        .init("Dictionary", .dictionary, "vocabulary preferred spelling aliases words", target: SettingsAnchor.top),
        .init("Learn from my corrections", .dictionary, "automatic learning spelling dictionary"),
        .init("Limit learning to readable fields", .dictionary, "keystroke learning privacy dictionary"),
        .init("Cues", .cues, "saved text expand insert paste email address link signature shortcut cue", target: SettingsAnchor.top),
        .init("Transcript history", .privacy, "save off privacy storage"),
        .init("Keep transcripts for", .privacy, "retention delete thirty 30 days six months forever"),
        .init("Backup and restore", .privacy, "backup export import restore save copy", target: SettingsAnchor.backupData),
        .init("Delete all data", .privacy, "erase wipe reset history recordings keys", target: SettingsAnchor.deleteData),
        .init("API Keys", .apiKeys, "credentials password keychain custom transcription cleanup", target: SettingsAnchor.top),
        .init("Updates", .updates, "version release download install", target: SettingsAnchor.top),
        .init("Meeting transcription", .meetings, "call audio local on device model languages multilingual whisper parakeet"),
        .init("Custom provider for meetings", .meetings, "advanced custom provider cloud meeting transcription notes api", target: SettingsAnchor.meetingAdvanced),
        .init("Meeting notes", .meetings, "summary transcript only none apple intelligence custom provider"),
        .init("Dictation indicator", .general, "notch bottom screen pill bubble position recording overlay", target: SettingsAnchor.dictationIndicator),
        .init("Minimized meeting indicator", .meetings, "recording timer pill notch menu bar minimize panel floating", target: SettingsAnchor.meetingIndicator),
        .init("Call detection", .meetings, "automatic meeting prompt offer take notes zoom teams browser", target: SettingsAnchor.callDetection),
        .init("Speaker separation", .meetings, "diarization diarizer speakers pyannote model", target: SettingsAnchor.speakerSeparation)
    ]
    static func matches(_ query: String) -> [Result] {
        let words = normalized(query).split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return [] }
        return all.filter { result in
            let text = normalized(result.title + " " + result.sectionName + " " + result.keywords)
            return words.allSatisfy { text.contains($0) }
        }
    }
    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).replacingOccurrences(of: "-", with: " ")
    }
}
