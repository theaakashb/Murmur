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
    /// Real words in the dictated text, not Insights' five-character words.
    static func spokenWords(_ text: String) -> Int {
        Insights.words(text).filter { $0.contains(where: \.isLetter) || $0.contains(where: \.isNumber) }.count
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
