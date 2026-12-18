// Where the welcome guide is, what the user picked in it, and the sums behind its two wins. Foundation only.
import Foundation

/// The four-page first-run guide: its saved place, saved choices and the pace maths.
enum WelcomeGuide {
    /// Not raised for the four-page guide: the owner decides whether everyone sees it again.
    static let version = 1
    enum Page: Int, CaseIterable {
        case uses, firstWords, voice, everywhere
        var title: String { GuideText.steps[rawValue] }
        var phase: String { GuideText.phases[rawValue] }
    }
    /// What the guide remembers between launches. The details toggle carries across pages.
    struct Progress: Codable, Equatable {
        var uses: [String] = []
        var first: String?
        /// A `CleanupStyle` label.
        var style: String?
        var wpm: Double?
        var more = false
        /// The app the user chose on the last page. The only app name the guide keeps; the scan that finds installed apps is never stored.
        var app: String?
    }
    /// The four-page guide saves its page apart from the old guide's `welcomeGuideStep`, so an old saved step reopens at page 1.
    static let stepKey = "welcomeGuidePage", completedKey = "welcomeGuideCompletedVersion", progressKey = "welcomeGuideProgress"
    static let termsVersionKey = "termsAcceptedVersion", termsDateKey = "termsAcceptedDate"
    /// The version of the Terms the guide shows; raising it is a decision for the owner, not a re-prompt.
    static let termsVersion = 1

    /// The page to reopen at; a missing or out-of-range saved value (including the old guide's) starts at page 1.
    static func resumePage(_ defaults: UserDefaults = .standard) -> Page {
        guard defaults.object(forKey: stepKey) != nil, let page = Page(rawValue: defaults.integer(forKey: stepKey)) else { return .uses }
        return page
    }
    /// Where the guide opens. Nothing is kept of what was dictated, so the guide cannot start past page 1 without picks, and never
    /// without accepted terms (a reopen for permissions included).
    static func startPage(_ defaults: UserDefaults = .standard) -> Page {
        let page = resumePage(defaults)
        return page == .uses || (termsAccepted(defaults) && !progress(defaults).uses.isEmpty) ? page : .uses
    }
    /// A dictation is only a result when it has words and a measured length.
    static func isUsable(text: String, seconds: Double?) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (seconds ?? 0) > 0
    }
    /// A try too short to judge is not counted, so it does not use up the one coached retry.
    static func triesAfter(_ pace: GuidePace, tries: Int) -> Int { pace.hasEnoughWords ? tries + 1 : tries }
    /// A slow first counted try gets one coached retry.
    static func coaches(_ pace: GuidePace, tries: Int) -> Bool { pace.hasEnoughWords && !pace.isWin && tries < 2 }
    /// A preview as it reads for comparison: trimmed, lowercased, final punctuation dropped.
    static func readAlike(_ text: String) -> String {
        var read = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while let last = read.last, last.isPunctuation || last.isWhitespace { read.removeLast() }
        return read
    }
    /// Whether the styles' previews read the same on an already-clean sentence — any two of the offered previews matching counts — so
    /// page 3 shows the sample sentence instead, where the styles' difference is visible. A single preview is never a match.
    static func previewsMatch(_ previews: [String]) -> Bool {
        let read = previews.map(readAlike)
        for i in read.indices { for j in (i + 1)..<read.count where read[i] == read[j] { return true } }
        return false
    }
    /// What one preview pass on page 3 produced: the user's sentence in each offered style, and the sample sentence's when theirs reads
    /// the same in more than one style.
    struct PreviewOutcome<Style: Hashable>: Equatable {
        var previews: [Style: String] = [:]
        var samplePreviews: [Style: String] = [:]
        var same = false
        var failed = false
    }
    /// One preview pass: the user's sentence in each offered style, then — when their previews read alike — the sample sentence in
    /// each style, with `stored` standing in where `preview` returns nil or where the sample's own previews read alike too (a route
    /// that cannot style, e.g. `processing == nil`, returns the raw text for every style). Returns nil when `isCurrent` turns false
    /// between awaits or the task is cancelled, so a stale pass cannot land after a new dictation or picks change.
    static func previewPass<Style: Hashable>(
        raw: String, styles: [Style], sample: String, stored: [Style: String],
        preview: (String, Style) async -> String?, isCurrent: () -> Bool
    ) async -> PreviewOutcome<Style>? {
        var out = PreviewOutcome<Style>()
        for style in styles {
            guard isCurrent(), !Task.isCancelled else { return nil }
            if let text = await preview(raw, style) { out.previews[style] = text } else { out.failed = true }
            guard isCurrent(), !Task.isCancelled else { return nil }
        }
        guard !out.failed, previewsMatch(styles.compactMap { out.previews[$0] }) else { return out }
        out.same = true
        for style in styles {
            guard isCurrent(), !Task.isCancelled else { return nil }
            out.samplePreviews[style] = await preview(sample, style) ?? stored[style] ?? sample
            guard isCurrent(), !Task.isCancelled else { return nil }
        }
        if previewsMatch(styles.compactMap { out.samplePreviews[$0] }) {
            for style in styles { out.samplePreviews[style] = stored[style] ?? sample }
        }
        return out
    }
    /// Whether the footer's main button is enabled on a page.
    static func canContinue(page: Page, usesChosen: Bool, heard: Bool, tooShort: Bool, styleChosen: Bool, realDone: Bool) -> Bool {
        switch page {
        case .uses: usesChosen
        case .firstWords: heard && !tooShort
        case .voice: styleChosen
        case .everywhere: realDone
        }
    }
    static func save(_ page: Page, _ defaults: UserDefaults = .standard) { defaults.set(page.rawValue, forKey: stepKey) }
    static func progress(_ defaults: UserDefaults = .standard) -> Progress {
        defaults.data(forKey: progressKey).flatMap { try? JSONDecoder().decode(Progress.self, from: $0) } ?? Progress()
    }
    static func save(_ progress: Progress, _ defaults: UserDefaults = .standard) { defaults.set(try? JSONEncoder().encode(progress), forKey: progressKey) }
    /// Continuing past page 1 accepts the Terms and the model licences. Nothing downloads before this.
    static func acceptTerms(_ defaults: UserDefaults = .standard, now: Date = Date()) {
        // The first accepted date stays; a replay does not move it.
        if defaults.object(forKey: termsDateKey) == nil || !termsAccepted(defaults) { defaults.set(now, forKey: termsDateKey) }
        defaults.set(termsVersion, forKey: termsVersionKey)
    }
    static func termsAccepted(_ defaults: UserDefaults = .standard) -> Bool { defaults.integer(forKey: termsVersionKey) >= termsVersion }
    static func opensAtLaunch(_ defaults: UserDefaults = .standard) -> Bool { defaults.integer(forKey: completedKey) < version }
    static func complete(_ defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: completedKey); defaults.removeObject(forKey: stepKey); defaults.removeObject(forKey: progressKey)
    }
    /// After the bundle identifier changed, macOS has forgotten every permission. Reopen the guide at the page that asks for them.
    static func reopenForPermissions(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: completedKey); save(.everywhere, defaults)
    }
    /// Replay from the menu starts over; finishing it again records the version again.
    static func replay(_ defaults: UserDefaults = .standard) { defaults.removeObject(forKey: progressKey); save(.uses, defaults) }
}

/// The sums behind the first-dictation win and the final page. Same maths as Insights: five-character words,
/// typing at `Insights.typingWPM` unless the user gives their own speed.
struct GuidePace: Equatable {
    /// Dictation must be at least this many times faster than typing before the guide compares them.
    static let winRatio = 1.2
    /// Fewer spoken words than this is too short to compare speeds.
    static let minWords = 5
    /// Real words in the dictated text, not Insights' five-character words. Scripts written without spaces between words
    /// (Han, Hiragana, Katakana, Thai, Lao, Khmer, Myanmar, Tibetan) count one word per character; other runs count one
    /// word per whitespace-separated token that holds a letter or number. The ranges are listed identically in
    /// windows/src/Murmur.Core/OnboardingPace.cs.
    static func spokenWords(_ text: String) -> Int {
        var count = 0
        for token in Insights.words(text) {
            var otherHasWord = false
            for scalar in token.unicodeScalars {
                // shortcut: counts letters, not words, for Thai, Lao, Khmer, Myanmar and Tibetan (a single Thai word can pass); upgrade to real word segmentation if users of those scripts report a false win.
                if isUnspacedScript(scalar.value) {
                    if otherHasWord { count += 1; otherHasWord = false }
                    count += 1
                } else if Character(scalar).isLetter || Character(scalar).isNumber {
                    otherHasWord = true
                }
            }
            if otherHasWord { count += 1 }
        }
        return count
    }
    /// Unicode scalars of the scripts written without spaces between words.
    static func isUnspacedScript(_ value: UInt32) -> Bool {
        switch value {
        case 0x0E01...0x0E3A, 0x0E40...0x0E5B, // Thai
             0x0E81...0x0EBD, 0x0EC0...0x0EC6, 0x0EC8...0x0ECD, // Lao
             0x0F40...0x0F6C, 0x0F71...0x0FBC, // Tibetan
             0x1000...0x103F, 0xAA60...0xAA7F, 0xA9E0...0xA9FF, // Myanmar
             0x1780...0x17C5, 0x17C7...0x17C8, 0x17DC...0x17DD, // Khmer
             0x3040...0x309F, // Hiragana
             0x30A0...0x30FA, 0x30FD...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F, // Katakana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, // Han
             0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F, 0x2B820...0x2CEAF, 0x2CEB0...0x2EBEF, 0x2F800...0x2FA1F, 0x30000...0x3134F:
            return true
        default:
            return false
        }
    }
    /// Words typed in a day, for the final page. Murmur's own estimate (the owner's, not measured): never present it as measured or attribute it to a study.
    static let dailyWords = 3000.0

    let words: Double, said: Double, wpm: Double, typed: Double, ratio: Double, spoken: Int
    /// `seconds` is the measured recording length.
    init(text: String, seconds: Double, ownWPM: Double? = nil) {
        words = Insights.standardWords(text); said = seconds; spoken = Self.spokenWords(text)
        wpm = ownWPM.flatMap { $0 > 0 ? $0 : nil } ?? Insights.typingWPM
        typed = words / wpm * 60
        ratio = seconds > 0 ? typed / seconds : 0
    }
    /// Too short a dictation never gets a speed comparison.
    var isWin: Bool { ratio >= Self.winRatio && spoken >= Self.minWords }
    var hasEnoughWords: Bool { spoken >= Self.minWords }
    /// The sample sentence is canned: it never makes a personal time-saved claim.
    func isWin(sample: Bool) -> Bool { !sample && isWin }
    var saidSeconds: Int { max(1, Int(said.rounded())) }
    var typedSeconds: Int { Int(typed.rounded()) }
    /// The Said bar's width against the Typed bar, 0 to 1.
    var saidShare: Double { typed > 0 ? min(1, said / typed) : 0 }
    var wpmShown: Int { Int(wpm.rounded()) }
    var wordCount: Int { spoken }
    var dayTyped: Int { Int((Self.dailyWords / wpm).rounded()) }
    var daySaid: Int { words > 0 && said > 0 ? Int((Self.dailyWords / (words / said * 60)).rounded()) : 0 }
    var minutesBack: Int { dayTyped - daySaid }
    var daySaidShare: Double { dayTyped > 0 ? min(1, Double(daySaid) / Double(dayTyped)) : 0 }
    /// "2.4×"; one decimal, a trailing ".0" dropped.
    var times: String { Self.times(ratio) }
    static func times(_ ratio: Double) -> String {
        let text = String(format: "%.1f", (ratio * 10).rounded() / 10)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + "×"
    }
}
