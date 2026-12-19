// shortcut: copied from feat/onboarding-v2, reference app/ directly once it merges
// Every word the welcome guide shows, in one table with the mock's wording. Foundation only.
import Foundation

enum GuideText {
    struct Use {
        let key: String, name: String, pain: String, sub: String, to: String, secs: Double, apps: [String]
        /// The raw sentence the guide plays as dictated when nothing was, then the same sentence as each `CleanupStyle` writes it.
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

    /// Apps worth offering for each pick, in priority order, with the Mac bundle ID used to see whether one is installed.
    /// A nil ID is never detected (a website), so it is offered only as a fallback.
    static let candidates: [String: [(name: String, id: String?)]] = [
        "messages": [("Slack", "com.tinyspeck.slackmacgap"), ("Messages", "com.apple.MobileSMS"), ("WhatsApp", "net.whatsapp.WhatsApp"), ("Discord", "com.hnc.Discord"), ("Telegram", "ru.keepcoder.Telegram")],
        "email": [("Mail", "com.apple.mail"), ("Gmail", nil), ("Outlook", "com.microsoft.Outlook"), ("Spark", "com.readdle.SparkDesktop")],
        "notes": [("Notes", "com.apple.Notes"), ("Notion", "notion.id"), ("Obsidian", "md.obsidian"), ("Google Docs", nil)],
        "prompts": [("Claude", "com.anthropic.claudefordesktop"), ("ChatGPT", "com.openai.chat"), ("Cursor", "com.todesktop.230313mzl4w4u92"), ("VS Code", "com.microsoft.VSCode")],
    ]
    static let maxAppChips = 5
    /// The chips for the picked uses: installed candidates in order (`installed` says which are), deduped, at most five; fewer than two
    /// fills from each use's fixed list. "Another app" is added by the page, always last.
    static func appChips(uses: [String], installed: (String) -> Bool) -> [String] {
        var chips: [String] = []
        func add(_ name: String) { if !chips.contains(name), chips.count < maxAppChips { chips.append(name) } }
        let picks = uses.isEmpty ? ["messages"] : uses
        // Round-robin: one installed candidate per pick in turn, so every picked use shows an app if one is installed.
        let found = picks.map { key in (candidates[key] ?? []).filter { $0.id.map(installed) == true }.map(\.name) }
        for round in 0..<(found.map(\.count).max() ?? 0) { for list in found where round < list.count { add(list[round]) } }
        if chips.count < 2 { for key in picks { for name in use(key).apps { if chips.count < 2 { add(name) } } } }
        return chips
    }
    /// The bundle ID to open for an app name, if it has one.
    static func bundleID(_ name: String) -> String? { candidates.values.joined().first { $0.name == name }?.id }

    /// A saved style label survives only if page 3 still offers it.
    static func restoredStyle(_ label: String?, offered: [String]) -> String? { label.flatMap { offered.contains($0) ? $0 : nil } }

    static let steps = ["Your writing", "First words", "Your voice", "Everywhere"]
    static let phases = ["Welcome", "First words", "Your voice", "Everywhere"]
    /// In the order of `Style.allCases` (Tidy, Natural, Polish, Professional), as on the Mac.
    static let tone = ["Rules only, on this iPhone", "You, minus the ums", "You, tidied up", "Rewritten for work"]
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
    static func winTitle(_ times: String, own: Bool) -> String { "That was \(times) faster than \(own ? "you type" : "typing")." }
    static func winMore(wpm: Int, own: Bool) -> String { own ? "" : "An estimate. The study average for phone typing is 36.2 words a minute (Palin et al., MobileHCI 2019). " }
    static func slowTitle(_ words: Int) -> String { "You said \(words) words. Murmur typed them." }
    static func voiceShort(sample: Bool, styles: Int) -> String {
        "Here’s \(sample ? "a sample sentence" : "your sentence") \(["one", "two", "three", "four"][min(max(styles, 1), 4) - 1]) way\(styles == 1 ? "" : "s")."
    }
    static func sizeLine(_ size: String) -> String { "\(size) to download" }
    static let speechCancelled = "The speech model download was cancelled."
    static let cleanupCancelled = "The cleanup model download was cancelled."
    static func modelLine(percent: Int?, ready: Bool, failed: Bool, cancelled: Bool = false, preparing: Bool = false) -> String {
        cancelled ? "Speech model cancelled" : failed ? "Speech model stopped at \(percent ?? 0)%" : preparing ? "Speech model preparing…" : ready ? "Speech model ready" : "Speech model, \(percent ?? 0)%"
    }
    /// The guide's line for the shared speech model's readiness: downloading, preparing, or ready.
    static func speechLine(_ state: SpeechModelState) -> String {
        let size = " · 0.5 GB"
        switch state {
        case .notDownloaded: return modelLine(percent: 0, ready: false, failed: false) + size
        case .downloading(let progress): return modelLine(percent: progress.map { Int(($0 * 100).rounded()) } ?? 0, ready: false, failed: false) + size
        case .preparing, .unloaded: return modelLine(percent: nil, ready: false, failed: false, preparing: true) + size
        case .ready: return modelLine(percent: nil, ready: true, failed: false) + size
        case .failed: return "Speech model stopped" + size
        }
    }
    static func cleanupLine(percent: Int?, ready: Bool, failed: Bool = false, cancelled: Bool = false) -> String {
        cancelled ? "Cleanup model cancelled" : failed ? "Cleanup model stopped at \(percent ?? 0)%" : ready ? "Cleanup model ready" : "Cleanup model, \(percent ?? 0)%"
    }
    static func backTitle(_ minutes: Int) -> String { "That’s \(minutes) minutes back, every day." }
    static let backShort = "For the average person’s day of writing."
    static func backMore(wpm: Int, daily: Double) -> String { "An estimate, if you dictate everything you’d type: 36.2 words a minute is the phone typing study average (Palin et al., MobileHCI 2019), and \(Int(daily).formatted()) words a day is Murmur’s estimate. Insights tracks your real total." }
    static let youTitle = "That was you."
    static func youShort(app: String, style: String) -> String { "Typed into \(app), in \(style)." }
    static func nowTitle(_ app: String?) -> String { app == nil ? "Where will you use it first?" : app == anyApp ? "Now use it anywhere." : "Now put it in \(app!)." }
    static let nowShort = "Pick an app, then turn on two permissions."
    static let nowMore = "Until both are on, Murmur can’t type into other apps."
    static func sayInTitle(_ app: String) -> String { "Now say it in \(app)." }
    /// The line before and after the shortcut, which the page draws as a key chip. One line, so no "Open".
    static func sayInShort(app: String) -> (before: String, after: String) { ("In \(app), hold", "and talk.") }
    /// "Open <app>" only when pressing it really launches or focuses that app; otherwise the button just starts the wait.
    static func openLabel(app: String?, opens: Bool, another: Bool = false) -> String {
        if opens, let app { return "Open \(app)" }
        return another || app == nil ? "Go to My App" : "Ready in \(app!)"
    }
    static let sayInMore = "Click where you type first. This window stays open while you do it."
    static let axTitle = "Type where your cursor is", axName = "Accessibility", axWhy = "Murmur pastes your words and never presses Return."
    static let imTitle = "Use the shortcut in every app", imName = "Input Monitoring", imWhy = "Murmur listens only for the shortcut and Escape."

    // Terms, licences and sources.
    static let termsAccept = "By continuing, you accept the Terms and model licences."
    static let termsLink = "Terms", licencesLink = "model licences", licencesListLink = "list of model licences", sourcesLink = "Sources"
    static let termsTitle = "Terms of Use"
    static let termsBody = [
        ("", "Murmur is free, open-source software under the MIT licence."),
        ("As is.", "Murmur and the models are provided “as is”, without warranty of any kind. To the extent the law allows, the authors of Murmur are not liable for any loss or damage from using Murmur or the models, including models we fine-tuned and host. Nothing here limits rights you have by law that cannot be excluded."),
        ("Check your text.", "Transcripts and cleaned text can be wrong, incomplete or change your meaning. Check anything that matters before you send or rely on it. Do not rely on Murmur for medical, legal, safety or emergency use."),
        ("Other people.", "If you record meetings or calls, you are responsible for getting the consent the law requires from everyone recorded."),
        ("Models.", "Murmur downloads speech and cleanup models. Each is licensed by its maker, and by downloading or using it you accept its licence (list of model licences). Murmur Cleanup 1.2B is under the LFM Open License: free to use, but commercial use by an organisation with US$10 million or more in annual revenue is not licensed."),
        ("Cloud providers.", "If you connect your own cloud provider, your text goes to that provider under its terms."),
        ("Changes.", "We may update these terms. The current version is at murmurdictation.com/terms."),
        ("Contact.", "questions@clouddev.cc"),
    ]
    static let licencesTitle = "Model licences"
    static let licencesList = [
        "Parakeet: NVIDIA Open Model License / CC BY 4.0",
        "Whisper large-v3-turbo: MIT",
        "pyannote segmentation: CC BY 4.0 (credits below)",
        "WeSpeaker embeddings: CC BY 4.0 (credits below)",
        "Silero voice activity detection: MIT",
        "Murmur Cleanup 1.2B: LFM Open License v1.0",
    ]
    static let lfmNote = "Free to use. Companies with $10M+ revenue need a Liquid AI licence for commercial use."
    static let sourcesTitle = "Sources"
    static func sources(daily: Double) -> [String] { [
        "Typing speed: 51.56 words a minute, the average of 168,000 people. Dhakal, Feit, Kristensson and Oulasvirta, “Observations on Typing from 136 Million Keystrokes”, CHI 2018.",
        "\(Int(daily).formatted()) words a day is Murmur’s estimate.",
    ] }
    // The cleanup model on page 3.
    static func cleanupWaiting(_ percent: Int?) -> String { "The cleanup model is still downloading" + (percent.map { " (\($0)%)." } ?? ".") }
    static let nothingHeard = "Murmur did not catch that. Try again."
    static let previewFailed = "Some styles couldn’t run on this iPhone, so they aren’t shown."
    static let speechNotStarted = "The speech model has not been downloaded yet."
    static let cleanupNotStarted = "The cleanup model has not been downloaded yet."
    static let englishLine = "English", changeLink = "Change"
    static let cleanupFailed = "The cleanup model stopped downloading. Check your connection."

    // iPhone page 2: a sentence to read aloud, the speech model's readiness, and the first result in Tidy.
    static let readShort = "Read this sentence the way you’d say it."
    static let readLabel = "Read this out loud"
    static let tidyLabel = "Murmur wrote, in Tidy"
    static let micWaiting = "Allow the microphone when iOS asks. Audio stays on this iPhone."
    static let micDeniedPhone = "Murmur can’t hear you yet. Turn on Microphone for Murmur in Settings, or skip to the sample sentence."
    static let speechReady = "Ready. Tap Start dictating and read the sentence."
    static let speechPreparing = "Preparing the speech model. The first time takes up to half a minute."
    static func speechDownloading(_ percent: Int?) -> String { "Downloading the speech model: \(percent ?? 0)% of 0.5 GB. It downloads once." }
    static let speechStopped = "The speech model stopped downloading. Check your connection and retry, or skip to the sample sentence."
    static let speechNotYet = "The speech model hasn’t downloaded yet. Retry, or skip to the sample sentence."
    static let waitingButton = "Getting ready…"
    static let skipToSample = "Skip. Use the sample sentence."

    // iPhone page 3 when only Tidy can run.
    static let tidyOnly = "Tidy works without the cleanup model. Natural, Polish and Professional appear here once it’s downloaded."
    static let tidyOnlyFailed = "The cleanup model couldn’t run on this iPhone, so Tidy is the style that works."
    /// Page 3 and Settings on a phone that cannot run the cleanup model at all.
    static let tidyOnlyDevice = "This iPhone doesn’t have enough memory for the cleanup model, so Tidy is the style here. Tidy removes fillers and fixes punctuation without it."

    // iPhone page 5: the first message, step by step.
    static let sendTitle = "Send your first message."
    static let sendShort = "Murmur is ready in the background, so it won’t open this time."
    static let sendSteps = [
        "Open any app and tap where you type.",
        "Switch to the Murmur keyboard: touch and hold the globe key, then pick Murmur.",
        "Tap the mic on the Murmur keyboard. When Murmur isn’t ready in the background, it opens instead.",
        "In Murmur, start recording and say your message.",
        "Go back with the back control at the top left of the screen.",
        "Tap the checkmark on the keyboard to finish. Your text appears.",
    ]
    static let sendMore = "While Murmur is ready in the background, the mic records from the keyboard, so Murmur doesn’t open: tap the mic, talk, then tap the checkmark, skipping steps 4 and 5. Murmur stays ready for the time set in Stay ready for. Nothing is recorded until you tap the mic. Your words never leave this iPhone."
}
