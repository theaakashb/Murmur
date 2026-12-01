import Foundation

// The word lists the rule engine, the cleanup guard, sectioning and the Professional hint share. Constants only:
// it reads `CleanupText` (tokenizer and the negation, hesitation and function-word lists) and nothing else.
// Lists that look alike but differ on purpose keep separate names.

enum CleanupLexicon {
    // MARK: Correction cues

    enum Cue { case sorry, no, iMean, actually, orRather, noWait, scratch }

    /// The rule engine's cue table. Order matters: `RuleCleaner.matchCue` takes the first match.
    static let cuePatterns: [([String], Cue)] = [
        (["scratch", "that"], .scratch), (["no", "wait"], .noWait), (["wait", "no"], .noWait),
        (["i", "mean"], .iMean), (["i", "meant"], .iMean), (["or", "rather"], .orRather),
        (["sorry"], .sorry), (["actually"], .actually), (["no"], .no),
    ]
    /// The rule engine's cues plus "actually no", which the rules reach through "actually" and "no" separately.
    static let correctionCues: [[String]] = cuePatterns.map(\.0) + [["actually", "no"]]
    /// The ordinary words that are corrections only after a comma (or dash).
    static let commaRequiredCues: Set<[String]> = [["sorry"], ["actually"], ["no"]]
    /// Cues professional accepts without a comma: unambiguous, unlike "sorry", "no" or "I mean".
    /// "I mean" only before a determiner ("by 5 I mean the quarterly one"), never "I mean business".
    static let looseCorrectionCues: [[String]] = correctionCues.filter { !commaRequiredCues.contains($0) }
    /// "No I mean" / "No I meant" prefix the ordinary cues; "actually no" and "scratch that" are shared; "let me start again" is its own.
    static let explicitRepairCues: [[String]] = [["i", "mean"], ["i", "meant"]].map { ["no"] + $0 }
        + correctionCues.filter { [["actually", "no"], ["scratch", "that"]].contains($0) } + [["let", "me", "start", "again"]]
    /// Cues that open a sentence correcting the one before it ("…on Tuesday. Actually, I mean Wednesday.").
    static let sentenceRepairCues: [[String]] = [["actually"], ["no"], ["wait"], ["sorry"], ["i", "mean"], ["i", "meant"], ["scratch", "that"], ["rather"], ["or", "rather"], ["let", "me", "rephrase"], ["let", "me", "start"]]

    /// The rule engine's cues, plus "wait" and "instead", which also open a sentence that repairs the one before it.
    static let correctionOpening = "^(" + (cuePatterns.map { $0.0.joined(separator: " ") } + ["wait", "instead"]).joined(separator: "|") + #")\b"#
    /// Every `cuePatterns` cue except "scratch that"; "wait no" may carry a comma, "actually" only before a one-word repair.
    static let splitCueAlternation: String = cuePatterns.filter { $0.1 != .scratch }.map { cue -> String in
        switch cue.0 {
        case ["wait", "no"]: return "wait,? no"
        case ["actually"]: return #"actually(?=[.,] +[\p{L}\p{N}]+[.!?](?:\s|$))"#
        default: return cue.0.joined(separator: " ")
        }
    }.joined(separator: "|")
    /// `TransformGuard`: a cue's "no" ("actually no, make it Monday") is not a negation a rewrite must keep.
    static let cueNegationPattern = #"(?i)\b(actually|oh|wait|sorry),? no\b|\bno,? (wait|sorry|i mean|i meant|actually|scratch that)\b"#
    /// `ProfessionalSignal`: phrases that show a spoken correction. Not the cue table: it adds "no i mean", "sorry i meant" and omits the bare cues.
    static let hintCorrectionPhrases = ["no i mean", "i mean", "scratch that", "or rather", "wait no", "no wait", "actually no", "sorry i meant"]

    /// Words that may sit between a cue and its repair. Three lists, one per guard check: they differ.
    static let bareIMeantLeaders: [String] = ["wait", "no", "know", "oh", "sorry", "actually", "um", "uh"]
    static let commaFreeInterregnum: [String] = ["wait", "no", "know", "oh", "ah", "sorry", "actually"]
    static let explicitRepairInterregnum: Set<String> = CleanupText.hesitations.union(["wait", "oh", "no", "actually", "sorry"])

    // MARK: Dates, times and colours

    static let weekdays: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    static let months: Set<String> = ["january", "february", "march", "april", "june", "july", "august", "september", "october", "november", "december"]
    /// "may" is a modal, so `months` omits it: `RuleCleaner.category` accepts only a capitalized "May", the guard's lowercase word lists accept it always.
    static let monthsAndMay: Set<String> = months.union(["may"])
    static let relativeTimes: Set<String> = ["today", "tomorrow", "tonight", "yesterday", "morning", "afternoon", "evening", "noon", "midnight"]
    static let colors: Set<String> = ["red", "blue", "green", "yellow", "black", "white", "orange", "purple", "pink", "gray", "grey", "brown", "silver", "gold"]

    // MARK: Lists and titles

    static let strongListCues: Set<String> = ["list", "checklist", "agenda", "steps", "to-do", "todo", "to-dos", "todos", "items", "groceries"]
    /// `RuleCleaner.capitalizeSentences`: a period after one of these does not end the sentence. `CleanupText.abbreviations` is the wider list.
    static let sentenceCapitalizationTitles: Set<String> = ["mr", "mrs", "ms", "dr", "st", "vs"]

    // MARK: Grammar, persons and modals

    /// Closed-class words a polish grammar fix may add or drop. Not negations, numbers or modals.
    static let grammarWords: Set<String> = CleanupText.functionWords.union([
        "as", "more", "most", "just", "really", "also", "up", "out", "about", "into", "i'm", "you", "going", "gonna",
    ])
    /// Grammar words polish may drop: not pronouns or the joins and, or, but, if ("salt and pepper").
    static let droppableGrammarWords = grammarWords.subtracting(persons.reduce(into: Set<String>()) { $0.formUnion($1) }).subtracting(["and", "or", "but", "if"])
    static let modals: Set<String> = ["can", "could", "should", "shall", "may", "might", "must", "will", "would"]
    /// A grammar fix may change a pronoun's case ("him" -> "he") but not whom it refers to.
    static let persons: [Set<String>] = [
        ["i", "me", "my", "mine", "i'm", "i've", "i'll", "i'd"], ["you", "your", "yours", "you're", "you've", "you'll", "you'd"],
        ["he", "him", "his", "he's"], ["she", "her", "hers", "she's"], ["it", "its", "it's"],
        ["we", "us", "our", "ours", "we're", "we've"], ["they", "them", "their", "theirs", "they're", "they've"],
    ]

    // MARK: Hesitations

    /// `ProfessionalSignal`'s hesitation count. `CleanupText.hesitations` is the cleanup guard's set; this one adds "ah" and omits "hm", "mm".
    static let hintFillers: Set<String> = ["um", "uh", "er", "erm", "ah", "hmm", "umm", "uhh"]

    // MARK: Assistant and command phrases

    /// Assistant-specific phrases that rarely occur in dictation.
    static let assistantPhrases = [
        "as an ai", "as a language model", "i'm an ai", "i am an ai", "i hope this helps", "hope this helps",
        "happy to help", "i'd be happy", "i would be happy", "i can't help", "i cannot help",
        "<transcript", "</transcript", "cleaned transcript",
    ]
    static let answerPhrases = [
        "sure,", "sure!", "sure.", "certainly", "of course", "here's", "here is", "here are",
        "i'm sorry, but", "great question", "absolutely", "the answer is", "let me know if", "transcript:",
    ] + assistantPhrases

    /// Dictated marks and layout. "dash" is an em dash between words; "hyphen" joins its neighbors.
    static let markCommands: [([String], String)] = [
        (["new", "paragraph"], "\n\n"), (["new", "line"], "\n"), (["question", "mark"], "?"), (["exclamation", "mark"], "!"),
        (["exclamation", "point"], "!"), (["full", "stop"], "."), (["period"], "."), (["comma"], ","), (["colon"], ":"),
        (["semicolon"], ";"), (["hyphen"], "-"), (["dash"], "\u{2014}"),
    ]
    /// Spoken forms of "@", before a handle; `Dictionary` targets them too.
    static let atPhrases: [[String]] = [["at", "the", "rate"], ["at", "sign"]]
}
