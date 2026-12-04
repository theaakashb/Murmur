// Every word the welcome guide shows, in one table with the mock's wording. Foundation only.
import Foundation

enum GuideText {
    struct Use {
        let key: String, name: String, pain: String, sub: String, to: String, secs: Double, apps: [String]
        /// One synthetic sentence in Faithful, Natural, Polish and Professional: the sample the guide offers when nothing was dictated.
        let samples: [String]
    }
    static let uses = [
        Use(key: "messages", name: "Messages", pain: "Messages I answer all day", sub: "Slack, iMessage, WhatsApp", to: "Message to Sam", secs: 8, apps: ["Slack", "Messages", "WhatsApp"],
            samples: ["Um, hey Sam, so I’m running like ten minutes late, no wait, fifteen, uh, can you start without me?",
                      "Hey Sam, so I’m running like fifteen minutes late, can you start without me?",
                      "Hey Sam, I’m running fifteen minutes late. Can you start without me?",
                      "Hi Sam, I’m running about fifteen minutes late. Please start without me."]),
        Use(key: "email", name: "Email", pain: "Replies I keep putting off", sub: "Mail, Gmail, Outlook", to: "Reply to Priya", secs: 9, apps: ["Mail", "Gmail", "Outlook"],
            samples: ["Uh, thanks Priya, so I read the proposal and, um, I think it’s good, I mean mostly good, can we talk Thursday?",
                      "Thanks Priya, so I read the proposal and I think it’s mostly good, can we talk Thursday?",
                      "Thanks, Priya. I read the proposal and I think it’s mostly good. Can we talk Thursday?",
                      "Thank you, Priya. I have read the proposal and it looks mostly good. Could we discuss it on Thursday?"]),
        Use(key: "notes", name: "Notes", pain: "Ideas I lose before I write them down", sub: "Notes, Notion, Google Docs", to: "New note", secs: 8, apps: ["Notes", "Notion", "Google Docs"],
            samples: ["Okay so idea, um, what if the onboarding just, like, asks one question first, yeah, one question.",
                      "Okay, so idea: what if the onboarding just asks one question first?",
                      "Idea: what if the onboarding asks just one question first?",
                      "Idea: the onboarding could begin with a single question."]),
        Use(key: "prompts", name: "AI prompts", pain: "Long prompts for AI", sub: "Claude, ChatGPT, Cursor", to: "Prompt", secs: 9, apps: ["Claude", "ChatGPT", "Cursor"],
            samples: ["Um, can you look at the login bug, the one where, uh, the session expires early, and, like, find the cause.",
                      "Can you look at the login bug, the one where the session expires early, and find the cause.",
                      "Can you look at the login bug where the session expires early and find the cause?",
                      "Please investigate the login bug in which the session expires early, and identify the cause."]),
    ]
    static func use(_ key: String?) -> Use { uses.first { $0.key == key } ?? uses[0] }

    /// Best-effort launch targets for the first-app buttons; an app that is not installed is simply not opened.
    static let bundleIDs = ["Slack": "com.tinyspeck.slackmacgap", "Messages": "com.apple.MobileSMS", "WhatsApp": "net.whatsapp.WhatsApp", "Mail": "com.apple.mail",
                            "Outlook": "com.microsoft.Outlook", "Notes": "com.apple.Notes", "Notion": "notion.id", "Claude": "com.anthropic.claudefordesktop", "ChatGPT": "com.openai.chat"]

    static let steps = ["Your writing", "First words", "Your voice", "Everywhere"]
    static let phases = ["Welcome", "First words", "Your voice", "Everywhere"]
    /// In the order of `CleanupStyle.allCases`, like each use's samples.
    static let tone = ["Word for word", "You, minus the ums", "You, tidied up", "Rewritten for work"]
    static let anyApp = "Another app"
    static let settings = "Turn on Murmur in System Settings, then come back. Not listed? Press + and add it."

    static let pickTitle = "What would you rather say than type?"
    static let pickShort = "Pick as many as you like."
    static let pickMore = "Murmur works in any app. Your picks only choose the examples."
    static let sayTitle = "Say it out loud."
    static let sayShort = "Talk the way you normally do."
    static let sayMore = "macOS asks for the microphone once. Audio stays on this Mac."
    static let sayMoreDownloading = "The speech model downloads once."
    static let sampleShort = "That’s a sample. You can dictate your own later."
    static let coachTitle = "Got every word. Now try it a little faster."
    static let stayed = "Your audio stayed on this Mac."
    static let voiceTitle = "What do you want to sound like?"
    static let voiceMore = "Murmur rewords what you say before typing it. You can change this in Settings."
    static let micDenied = "Murmur can’t hear you yet. Turn on Microphone for Murmur in System Settings."
    static let modelFailed = "The speech model stopped downloading. Check your connection."
    static func modelWaiting(_ percent: Int?) -> String { "The speech model is still downloading" + (percent.map { " (\($0)%)." } ?? ".") }
    static func winTitle(_ times: String, own: Bool) -> String { "That was \(times) faster than \(own ? "you type" : "the average person types")." }
    static func winMore(wpm: Int, own: Bool) -> String { own ? "" : "An estimate. The average person types \(wpm) words a minute. " }
    static func slowTitle(_ words: Int) -> String { "You said \(words) words. Murmur typed them." }
    static func voiceShort(sample: Bool, styles: Int) -> String {
        "Here’s \(sample ? "a sample sentence" : "your sentence") \(["one", "two", "three", "four"][min(max(styles, 1), 4) - 1]) way\(styles == 1 ? "" : "s")."
    }
    static func modelLine(percent: Int?, ready: Bool, failed: Bool) -> String {
        failed ? "Speech model stopped at \(percent ?? 0)%" : ready ? "Speech model ready" : "Speech model, \(percent ?? 0)%"
    }
    static func cleanupLine(percent: Int?, ready: Bool) -> String { ready ? "Cleanup model ready" : "Cleanup model, \(percent ?? 0)%" }
    static func backTitle(_ minutes: Int) -> String { "That’s \(minutes) minutes back, every day." }
    static let backShort = "For the average person’s day of writing."
    static func backMore(wpm: Int) -> String { "An estimate, if you dictate everything you’d type. Averages: \(wpm) words a minute, 1,900 words a day. Insights tracks your real total." }
    static let youTitle = "That was you."
    static func youShort(app: String, style: String) -> String { "Typed into \(app), in \(style)." }
    static func nowTitle(_ app: String?) -> String { app == nil ? "Where will you use it first?" : app == anyApp ? "Now use it anywhere." : "Now put it in \(app!)." }
    static let nowShort = "Pick an app, then turn on two permissions."
    static let nowMore = "Until both are on, Murmur can’t type into other apps."
    static func sayInTitle(_ app: String) -> String { "Now say it in \(app)." }
    static func sayInShort(app: String, shortcut: String) -> String { "Open \(app), click where you type, then hold \(shortcut) and talk." }
    static let sayInMore = "This window stays open while you do it."
    static let axTitle = "Type where your cursor is", axName = "Accessibility", axWhy = "Murmur pastes your words and never presses Return."
    static let imTitle = "Use the shortcut in every app", imName = "Input Monitoring", imWhy = "Murmur listens only for the shortcut and Escape."
}
