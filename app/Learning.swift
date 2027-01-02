import Foundation

// Correction ledger: provisional evidence from attributed post-insertion edits, a conservative
// candidate filter, and promotion of consistent mappings into learned dictionary entries.
// Stores only short source/target strings, at most one unchanged word beside the fix, never other document text.

/// One attributed replacement from the observation layer (`DictationObservation`).
struct ObservedCorrection: Codable, Equatable {
    let sessionID: UUID
    let source: String
    let target: String
    let observedAt: Date
}

enum CandidateRejection: String, Codable, Error {
    case empty, identical, caseOnly, punctuationOnly, unsupportedCharacters, tooManyWords
    case deletion, insertion, negation, number, antonym, contextualWord, tooShort, inflection, ordinaryWords, notRespelling
}

enum CandidateVerdict: Equatable {
    /// The reduced replacement (shared leading/trailing words removed), original casing kept.
    case accepted(source: String, target: String)
    case rejected(CandidateRejection)
}

/// A replacement is a learning candidate only when the target is a plausible respelling of the
/// source, i.e. the kind of error a transcriber makes on a name or term, not a change in meaning:
///
/// 1. Structure: after removing shared leading/trailing words, both sides hold 1...3 words made of
///    letters/digits (apostrophe/hyphen inside words only). Case-only and punctuation-only changes,
///    deletions, insertions/appends and longer rewrites are rejected. Joined/split spellings require
///    a lexicon, at least two characters per separated word (unless a one-letter component was
///    explicitly capitalized), and a joined spelling the lexicon does not recognize (except acronyms).
/// 2. Meaning guards (reject): a negation word or negating prefix differs (not, never, n't, un-,
///    dis-, ...); either side contains a digit or a number word; the pair is a listed antonym;
///    either side contains a common function word or a listed homophone (their/there, to/too,
///    affect/effect, accept/except ...) because those corrections depend on context; an
///    inflection-only change (report/reports, walk/walked; not finishing a half-typed learned word) or a vowel-only change in a short word
///    (ran/run, sing/sang). Optional lexicon guard: when an `isCommonWord` lookup is supplied
///    (the app supplies the shipped English word list), reject when every word on both sides is an ordinary word,
///    since swapping one real word for another (casual/causal, lunch/launch) is usually a
///    meaning edit, not a transcription respelling. Acme -> Akme passes because "Akme" is not,
///    but "acme" is a word too, so an ordinary heard word, or a heard phrase with a function word in
///    it, is accepted only together with the word beside it (cloud code -> Claude Code).
/// 3. Respelling: both sides have at least 4 letters, and either the normalized edit similarity
///    is >= 0.75, or the consonant-class phonetic keys are equal and similarity is >= 0.5.
///    (Acme -> Akme: similarity 0.75, passes. accept -> decline: antonym and dissimilar, fails.)
///    With a lexicon, one word of 5+ letters to one word, neither of them ordinary, needs only
///    similarity >= 0.5 (ChadJuT -> ChatGPT). A shared possessive ending is dropped from the pair.
/// 4. Known term: when the target is already the preferred spelling of an enabled manual entry,
///    rule 3 is waived (rules 1 and 2, including the lexicon guard, still apply).
///
/// When unsure, skip: every rejection drops the observation without asking the user.
enum CorrectionFilter {
    static let maxWords = 3
    static let minLetters = 4
    /// With a lexicon, short names and acronyms (Jon -> John, sequel -> SQL) are allowed.
    static let minLettersWithLexicon = 2
    static let directSimilarity = 0.75
    static let phoneticSimilarity = 0.5

    static let negations: Set<String> = CleanupText.negationCore.union(CleanupText.apostropheNegations).union(["without"])
    static let negatingPrefixes = ["un", "in", "im", "il", "ir", "dis", "non", "non-", "mis", "anti", "anti-"]

    static let numberWords: Set<String> = Set(CleanupText.cardinals.keys).union([
        "trillion", "dozen", "half", "quarter", "first", "second", "third", "fourth", "fifth", "once", "twice", "single", "double", "triple",
    ])

    static let antonyms: [(String, String)] = [
        ("accept", "decline"), ("accept", "reject"), ("accept", "refuse"), ("approve", "deny"),
        ("approve", "reject"), ("allow", "block"), ("allow", "deny"), ("yes", "no"), ("true", "false"),
        ("open", "close"), ("open", "closed"), ("start", "stop"), ("start", "end"), ("begin", "end"),
        ("increase", "decrease"), ("enable", "disable"), ("include", "exclude"), ("add", "remove"),
        ("always", "never"), ("before", "after"), ("more", "less"), ("most", "least"), ("up", "down"),
        ("left", "right"), ("buy", "sell"), ("win", "lose"), ("push", "pull"), ("hot", "cold"),
        ("high", "low"), ("minimum", "maximum"), ("min", "max"), ("inside", "outside"),
        ("import", "export"), ("input", "output"), ("arrive", "depart"), ("send", "receive"),
        ("confirm", "cancel"), ("pass", "fail"), ("success", "failure"), ("agree", "refuse"),
        ("early", "late"), ("earlier", "later"), ("above", "below"), ("over", "under"),
        ("first", "last"), ("love", "hate"), ("like", "dislike"), ("good", "bad"), ("better", "worse"),
        ("best", "worst"), ("happy", "sad"), ("easy", "hard"), ("safe", "unsafe"), ("legal", "illegal"),
        ("public", "private"), ("present", "absent"), ("online", "offline"), ("on", "off"), ("in", "out"),
    ]
    private static let antonymSet: Set<String> = Set(antonyms.flatMap { ["\($0.0)|\($0.1)", "\($0.1)|\($0.0)"] })

    /// Context-dependent words: never learned as a global substitution.
    static let contextualWords: Set<String> = CleanupText.functionWords.union([
        "accept", "ad", "add", "advice", "advise", "affect", "allowed", "aloud", "bare", "bear", "brake", "break",
        "buy", "bye", "can", "cent", "cite", "complement", "compliment", "could", "dear", "deer", "die", "dye",
        "effect", "except", "fair", "fare", "farther", "fewer", "flour", "flower", "fore", "form", "four", "further",
        "hear", "here", "hers", "hi", "high", "hole", "hour", "how", "knew", "know", "lay", "lead", "led", "less",
        "lie", "loose", "lose", "made", "maid", "mail", "male", "may", "meat", "meet", "might", "mine", "must", "new",
        "no", "not", "now", "one", "pair", "pare", "passed", "past", "peace", "pear", "piece", "plain", "plane",
        "principal", "principle", "quiet", "quite", "rain", "reign", "rein", "right", "rite", "role", "roll", "sail",
        "sale", "scent", "sea", "see", "sent", "sew", "shall", "should", "sight", "site", "son", "sow", "stationary",
        "stationery", "steal", "steel", "suite", "sun", "sweet", "tail", "tale", "threw", "through", "thru", "two",
        "vary", "waist", "wait", "ware", "waste", "way", "we're", "weak", "wear", "weather", "week", "weigh",
        "weight", "what", "when", "where", "where's", "whether", "which", "who", "who's", "whole", "whom", "whose",
        "why", "will", "witch", "won", "wood", "would", "write", "yes",
    ])

    /// Words that say nothing about the word next to them, so a fix is not learned together with one.
    static let weakNeighbours: Set<String> = contextualWords.union(numberWords).union(negations).union([
        "about", "after", "again", "all", "also", "any", "as", "because", "before", "down", "into", "just", "like", "only", "out",
        "over", "some", "still", "under", "until", "up", "while",
    ])

    private static let inflectionSuffixes = ["s", "es", "ed", "d", "ing", "er", "ers", "est", "ly", "'s", "s'", "ies", "ied"]

    /// `isCommonWord` receives one folded word and returns true for an ordinary dictionary word.
    /// `learned`: learned spellings with their misheard forms, all folded (`DictionaryStore.learnedForms`), as they were when the text was written.
    static func evaluate(source: String, target: String, manualPreferred: Set<String> = [], learned: [String: [String]] = [:],
                         isCommonWord: ((String) -> Bool)? = nil) -> CandidateVerdict {
        let s = TermText.collapseWhitespace(source)
        let t = TermText.collapseWhitespace(target)
        if s.isEmpty && t.isEmpty { return .rejected(.empty) }
        if t.isEmpty { return .rejected(.deletion) }
        if s.isEmpty { return .rejected(.insertion) }
        if s == t { return .rejected(.identical) }
        // Case (jira -> Jira), spacing (git hub -> GitHub) and short-word (Jon -> John) fixes are
        // learned only when the lexicon can tell names and terms from ordinary words.
        let caseOnly = TermText.fold(s) == TermText.fold(t)
        if caseOnly, isCommonWord == nil { return .rejected(.caseOnly) }
        let spacing = !caseOnly && letters(TermText.fold(s)) == letters(TermText.fold(t))
        if spacing, isCommonWord == nil || TermText.tokens(s).count == TermText.tokens(t).count { return .rejected(.punctuationOnly) }

        var sw = TermText.tokens(s), tw = TermText.tokens(t)
        if sw.isEmpty { return .rejected(.insertion) }
        if tw.isEmpty { return .rejected(.deletion) }
        guard wordsOnly(s, sw), wordsOnly(t, tw) else { return .rejected(.unsupportedCharacters) }

        // Shared surrounding words are context, not part of the replacement.
        func same(_ a: TermText.Token, _ b: TermText.Token) -> Bool { caseOnly ? a.text == b.text : a.folded == b.folded }
        var left: (heard: String, fixed: String)?, right: (heard: String, fixed: String)?   // the nearest word on each side
        while let a = sw.first, let b = tw.first, same(a, b) { left = (a.text, b.text); sw.removeFirst(); tw.removeFirst() }
        while let a = sw.last, let b = tw.last, same(a, b) { right = (a.text, b.text); sw.removeLast(); tw.removeLast() }
        if tw.isEmpty { return .rejected(.deletion) }
        if sw.isEmpty { return .rejected(.insertion) }
        guard sw.count <= maxWords, tw.count <= maxWords else { return .rejected(.tooManyWords) }

        let heardWords = sw.map(\.text).joined(separator: " "), fixedWords = tw.map(\.text).joined(separator: " ")
        let withRight = right.map { (source: "\(heardWords) \($0.heard)", target: "\(fixedWords) \($0.fixed)") }
        let withLeft = left.map { (source: "\($0.heard) \(heardWords)", target: "\($0.fixed) \(fixedWords)") }
        // The learned spelling the text shows, alone or with the word it was learned with.
        let shown = [withRight, withLeft, (source: heardWords, target: fixedWords)].compactMap { $0 }.filter { learned[TermText.fold($0.source)] != nil }
        // Changed back.
        if let pair = shown.first(where: { learned[TermText.fold($0.source)]!.contains(TermText.fold($0.target)) }) {
            return .accepted(source: pair.source, target: pair.target)
        }
        // New capitals for the last word of a learned phrase ("Claude code" -> "Claude Code").
        if caseOnly, let withLeft, learned[TermText.fold(withLeft.source)] != nil { return .accepted(source: withLeft.source, target: withLeft.target) }

        let sf = sw.map(\.folded), tf = tw.map(\.folded)
        let spacingFix = letters(TermText.fold(source)) == letters(TermText.fold(target)) &&
            TermText.tokens(source).count != TermText.tokens(target).count
        let separated = sf.count == 1 ? tf : sf
        let joined = (sf.count == 1 ? sf : tf).joined()
        let joinedAcronym = tw.allSatisfy { $0.text.count >= 2 && $0.text.allSatisfy { !$0.isLetter || $0.isUppercase } }
        let separatedTokens = sf.count == 1 ? tw : sw
        let separatedWordsAreTerms = joinedAcronym || separatedTokens.allSatisfy { token in
            token.text.count >= 2 || (token.text.count == 1 && token.text.first?.isUppercase == true &&
                                      !contextualWords.contains(token.folded))
        }
        if isSubsequence(tf, of: sf) { return .rejected(.deletion) }
        if isSubsequence(sf, of: tf) { return .rejected(.insertion) }
        if negationFlip(sf, tf) { return .rejected(.negation) }
        if (sf + tf).contains(where: { $0.contains(where: \.isNumber) || numberWords.contains($0) }) {
            return .rejected(.number)
        }
        for a in sf { for b in tf where antonymSet.contains("\(a)|\(b)") { return .rejected(.antonym) } }
        // Spelled-out letters ("a p i" -> API) are not the function words they look like.
        // A joined/split spelling can contain an ordinary word such as "boy". Allow that
        // word only for lexicon-verified spacing fixes; other multiword respellings keep
        // the contextual-word guard because their meaning may depend on the sentence.
        var heardAsPhrase = false
        if (spacingFix ? separated : sf + tf).contains(where: { contextualWords.contains($0) }) {
            let verifiedSpacing = spacingFix && isCommonWord.map { common in
                separatedWordsAreTerms && (!common(joined) || joinedAcronym)
            } == true
            // A name heard as ordinary words ("are bit rum" -> Arbitrum) is learned with the word next to it,
            // below. Not when it is as close without the function word: that one was deleted ("a crystal" -> Krystl).
            var inner = sf
            while let word = inner.first, contextualWords.contains(word) { inner.removeFirst() }
            while let word = inner.last, contextualWords.contains(word) { inner.removeLast() }
            let fixed = letters(tf.joined())
            heardAsPhrase = !spacingFix && sf.count > 1 && !tf.contains(where: contextualWords.contains) &&
                isCommonWord.map { common in sf.allSatisfy(common) && !tf.contains(where: common) } == true &&
                CleanupText.similarity(letters(sf.joined()), fixed) > CleanupText.similarity(letters(inner.joined()), fixed)
            if !verifiedSpacing && !heardAsPhrase { return .rejected(.contextualWord) }
        }

        let sLetters = letters(sf.joined()), tLetters = letters(tf.joined())
        let floor = isCommonWord == nil ? minLetters : minLettersWithLexicon
        guard sLetters.count >= floor, tLetters.count >= floor else { return .rejected(.tooShort) }
        if !caseOnly, sf.count == 1, tf.count == 1, inflectionOnly(sf[0], tf[0]) {
            // A learned half-typed word can be finished: what was heard is closer to the longer spelling
            // ("Kubernettes": Kubernete -> Kubernetes), unlike a plural (Acme: Akme -> Akmes).
            let halfTyped = isCommonWord?(sf[0]) == false && tLetters.count > sLetters.count && shown.contains { pair in
                learned[TermText.fold(pair.source)]!.contains {
                    CleanupText.similarity(letters($0), letters(pair.target)) > CleanupText.similarity(letters($0), letters(pair.source))
                }
            }
            if !halfTyped { return .rejected(.inflection) }
        }

        var reducedSource = heardWords, reducedTarget = fixedWords
        // A shared possessive ending is not part of the respelling ("Buzari's" -> "Buzzati's").
        if TermText.fold(reducedSource).hasSuffix("'s"), TermText.fold(reducedTarget).hasSuffix("'s") {
            reducedSource.removeLast(2); reducedTarget.removeLast(2)
        }
        // An all-capitals target (API, SQL, JSON) is a deliberate acronym, not an ordinary word.
        let acronym = joinedAcronym
        if let isCommonWord, spacingFix {
            guard separated.count > 1,
                  separatedWordsAreTerms,
                  !isCommonWord(joined) || acronym else {
                return .rejected(.ordinaryWords)
            }
        } else if let isCommonWord, !acronym, (sf + tf).allSatisfy(isCommonWord) {
            return .rejected(.ordinaryWords)
        }
        // An ordinary word extended into a coined term ("Cloud" -> "clouddev") is a one-off context fix, and a
        // manual preferred spelling does not make an ordinary source word a universal replacement.
        let ordinarySource = isCommonWord.map { common in !acronym && !spacingFix && sf.allSatisfy(common) } == true
        if ordinarySource, embedsOrdinary(sf.joined(), tf.joined()) { return .rejected(.ordinaryWords) }
        // An ordinary word keeps its own meaning elsewhere ("the cloud"), so it is learned only together
        // with the word next to it ("cloud code" -> "Claude Code"), never beside a word like "the" or "is".
        // The same for a word of a learned phrase, changed to an ordinary one where Murmur did not write
        // the phrase ("the Claude team" -> "the cloud team").
        let correctElsewhere = sf.count == 1 && learned[sf[0]] == nil && isCommonWord.map { tf.allSatisfy($0) } == true &&
            learned.keys.contains { $0.contains(" ") && $0.split(separator: " ").contains { $0 == sf[0] } }
        if let phrase = shown.first(where: { $0.source.contains(" ") }) {
            // The text shows a learned phrase, so the whole phrase is respelled.
            (reducedSource, reducedTarget) = phrase
        } else if heardAsPhrase || correctElsewhere || ordinarySource && (sf.count == 1 || sf.contains(where: contextualWords.contains)) {
            func usable(_ word: (heard: String, fixed: String)?) -> Bool {
                word.map { !weakNeighbours.contains(TermText.fold($0.heard)) && !$0.heard.contains(where: \.isNumber) } ?? false
            }
            guard let phrase = usable(right) ? withRight : usable(left) ? withLeft : nil else { return .rejected(.ordinaryWords) }
            (reducedSource, reducedTarget) = phrase
        }
        let reduced = CandidateVerdict.accepted(source: reducedSource, target: reducedTarget)
        if !ordinarySource, manualPreferred.contains(tf.joined(separator: " ")) { return reduced }
        let similarity = CleanupText.similarity(sLetters, tLetters)
        if similarity >= directSimilarity { return reduced }
        if similarity >= phoneticSimilarity, phoneticKey(sLetters) == phoneticKey(tLetters) { return reduced }
        // With a lexicon, one unfamiliar word retyped as another is a garbled name or product even
        // when its consonants shift ("ChadJuT" -> ChatGPT, "Buzari" -> Buzzati, History October 2026).
        // Folded, so a mixed-case garble the spell checker waves through still counts as unfamiliar.
        if let isCommonWord, sf.count == 1, tf.count == 1, sLetters.count >= 5, similarity >= phoneticSimilarity,
           !isCommonWord(sf[0]), !isCommonWord(tf[0]) { return reduced }
        return .rejected(.notRespelling)
    }

    /// The words a fix changes, without the unchanged ones at its ends ("cloud code" -> "Claude Code": cloud,
    /// Claude). A fix of capitals alone stays whole.
    static func changedWords(_ source: String, _ target: String) -> (source: String, target: String) {
        var s = source.split(separator: " "), t = target.split(separator: " ")
        func same(_ a: Substring?, _ b: Substring?) -> Bool { a.map { TermText.fold(String($0)) } == b.map { TermText.fold(String($0)) } }
        while !s.isEmpty, !t.isEmpty, same(s.first, t.first) { s.removeFirst(); t.removeFirst() }
        while !s.isEmpty, !t.isEmpty, same(s.last, t.last) { s.removeLast(); t.removeLast() }
        return s.isEmpty || t.isEmpty ? (source, target) : (s.joined(separator: " "), t.joined(separator: " "))
    }

    /// True when a folded target merely extends (or is a fragment of) an ordinary source ("cloud" -> "clouddev").
    /// Shared by learning and `DictionaryStore.apply`, so a pair is learnable exactly when it would apply.
    static func embedsOrdinary(_ source: String, _ target: String) -> Bool {
        let s = letters(source), t = letters(target)
        return s != t && (t.contains(s) || s.contains(t))
    }

    struct Change: Equatable {
        /// The original words, as dictated.
        let source: String
        /// Readings of the new words, tried in order. Usually one; a run at the end of the span
        /// that grew may be a fix followed by more typing, so its first 1...3 words come first.
        let targets: [String]
        /// The unchanged words beside the run, when only spaces separate them from it.
        var before: String? = nil, after: String? = nil

        /// The heard run, and `target` in its place, with the words beside them.
        func inContext(_ target: String) -> (source: String, target: String) {
            func joined(_ run: String) -> String { [before, run, after].compactMap { $0 }.joined(separator: " ") }
            return (joined(source), joined(target))
        }
    }

    /// The replaced word runs from `original` to `current`, aligned by longest common
    /// subsequence of words (case-sensitive, so jira -> Jira is a change) (the helper's BoostFilter aligns the same way, in another
    /// target). Words added after the span, or anywhere with nothing replaced, are ignored, so a
    /// fix followed by more typing still counts, and two fixes in one dictation are two changes.
    /// Fails for an edit that deletes words, or replaces more than half of a long span (a rewrite).
    static func replacements(_ original: String, _ current: String) -> Result<[Change], CandidateRejection> {
        let aChars = Array(original), bChars = Array(current)
        let a = TermText.tokens(aChars), b = TermText.tokens(bChars)
        /// Word `i` follows word `i - 1` with only spaces between them.
        func spaced(_ words: [TermText.Token], _ chars: [Character], _ i: Int) -> Bool {
            i > 0 && i < words.count && chars[words[i - 1].end..<words[i].start].allSatisfy { $0 == " " || $0 == "\t" }
        }
        var dp = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                dp[i][j] = a[i].text == b[j].text ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var changes: [Change] = []
        var replaced = 0
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i].text == b[j].text { i += 1; j += 1; continue }
            let i0 = i, j0 = j
            while (i < a.count || j < b.count) && !(i < a.count && j < b.count && a[i].text == b[j].text) {
                if j < b.count && (i == a.count || dp[i][j + 1] >= dp[i + 1][j]) { j += 1 } else { i += 1 }
            }
            if i == i0 { continue }                      // words added: not a correction
            if j == j0 { return .failure(.deletion) }
            replaced += i - i0
            let words = b[j0..<j].map(\.text)
            let whole = words.joined(separator: " ")
            let targets = i == a.count && words.count > i - i0
                ? (1..<words.count).prefix(maxWords).map { words.prefix($0).joined(separator: " ") } + [whole]
                : [whole]
            changes.append(Change(source: a[i0..<i].map(\.text).joined(separator: " "), targets: targets,
                                  before: spaced(a, aChars, i0) && spaced(b, bChars, j0) ? a[i0 - 1].text : nil,
                                  after: spaced(a, aChars, i) && spaced(b, bChars, j) ? a[i].text : nil))
        }
        // ponytail: half-the-span rewrite cut-off is a guess; tune with real correction logs.
        if replaced > max(maxWords, a.count / 2) { return .failure(.tooManyWords) }
        if !changes.isEmpty { return .success(changes) }
        if b.count > a.count { return .failure(.insertion) }
        // Same words: name the case, punctuation or spacing change.
        if case .rejected(let reason) = evaluate(source: original, target: current) { return .failure(reason) }
        return .failure(.identical)
    }

    /// Of `candidates` (what a span might now read, when the caret position is unknown), the one
    /// reading whose every replaced run is an accepted respelling of the original, preferring the
    /// reading that changes the fewest words (a retyped word over one merged with its neighbour).
    /// Readings that imply the same fix (one of several identical words retyped) count as one.
    /// Nil when none, or several equally small but different fixes, qualify.
    static func plausibleEdit(original: String, candidates: [String], learned: [String: [String]] = [:], isCommonWord: ((String) -> Bool)? = nil) -> String? {
        /// What each run would teach, or nil when one of them is not a respelling.
        func accepted(_ changes: [Change], _ lexicon: ((String) -> Bool)?) -> [CandidateVerdict]? {
            let verdicts = changes.map { change in
                let (source, target) = change.inContext(change.targets.last!)
                return evaluate(source: source, target: target, learned: learned, isCommonWord: lexicon)
            }
            return verdicts.allSatisfy { if case .accepted = $0 { true } else { false } } ? verdicts : nil
        }
        // The lexicon only sees readings that pass every other rule.
        var passing: [(cost: Int, reading: String, changes: [Change], fix: [CandidateVerdict])] = []
        let a = Array(original)
        for candidate in Set(candidates) where candidate != original {
            // Each guess differs only around its caret: diff just that stretch, widened to whole words
            // and the word on each side, which a fix of an ordinary word is learned with.
            let b = Array(candidate)
            var start = 0, tail = 0
            while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
            while tail < min(a.count, b.count) - start, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
            func inWord(_ c: Character) -> Bool { TermText.isCore(c) || TermText.isJoiner(c) }
            func isSpace(_ c: Character) -> Bool { c == " " }
            for include in [inWord, isSpace, inWord] {
                while start > 0, include(a[start - 1]) { start -= 1 }
                while tail > 0, include(a[a.count - tail]) { tail -= 1 }
            }
            guard case .success(let changes) = replacements(String(a[start..<(a.count - tail)]), String(b[start..<(b.count - tail)])),
                  // "Nothing is an ordinary word" accepts a superset of what the real lexicon does
                  // (it only adds rejections), so case and spacing fixes survive to the real check.
                  let fix = accepted(changes, isCommonWord == nil ? nil : { _ in false }) else { continue }
            passing.append((changes.reduce(0) { $0 + max(TermText.tokens($1.source).count, TermText.tokens($1.targets.last!).count) }, candidate, changes, fix))
        }
        var best: (cost: Int, fix: [CandidateVerdict], reading: String?)?
        for item in passing.sorted(by: { ($0.cost, $0.reading) < ($1.cost, $1.reading) }) {
            if let best, item.cost > best.cost { break }
            guard let fix = isCommonWord == nil ? item.fix : accepted(item.changes, isCommonWord) else { continue }
            if best == nil { best = (item.cost, fix, item.reading) }
            else if best!.fix != fix { best!.reading = nil }
        }
        return best?.reading
    }

    /// Lowercased letters and digits only.
    static func letters(_ text: String) -> String { String(text.filter(TermText.isCore)).lowercased() }

    /// Soundex-style consonant classes over the whole word (no truncation), with c/k/q/s/z in one
    /// class so Acme/Akme and Kubernetes/Coopernetties share a key. Vowels only separate repeats;
    /// a leading vowel is marked "V".
    static func phoneticKey(_ word: String) -> String {
        let text = letters(word).replacingOccurrences(of: "ph", with: "f")
        func code(_ c: Character) -> Character {
            switch c {
            case "b", "f", "p", "v": return "1"
            case "c", "g", "j", "k", "q", "s", "x", "z": return "2"
            case "d", "t": return "3"
            case "l": return "4"
            case "m", "n": return "5"
            case "r": return "6"
            default: return "0"
            }
        }
        var key = ""
        var last: Character = " "
        for (index, c) in text.enumerated() {
            let value = code(c)
            if index == 0 && value == "0" { key.append("V") }
            if value != last && value != "0" { key.append(value) }
            last = value
        }
        return key
    }

    private static func wordsOnly(_ text: String, _ words: [TermText.Token]) -> Bool {
        words.map(\.folded).joined(separator: " ") == TermText.fold(text)
    }

    private static func isSubsequence(_ needle: [String], of haystack: [String]) -> Bool {
        guard needle.count < haystack.count else { return false }
        var i = 0
        for word in haystack where i < needle.count && word == needle[i] { i += 1 }
        return i == needle.count
    }

    private static func negationFlip(_ a: [String], _ b: [String]) -> Bool {
        func negated(_ words: [String]) -> Set<String> {
            Set(words.filter { negations.contains($0) || $0.hasSuffix("n't") })
        }
        if negated(a) != negated(b) { return true }
        for x in a {
            for y in b {
                for prefix in negatingPrefixes where y == prefix + x || x == prefix + y { return true }
            }
        }
        return false
    }

    private static func inflectionOnly(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        if long.hasPrefix(short), inflectionSuffixes.contains(String(long.dropFirst(short.count))) { return true }
        // y -> ies/ied (party/parties)
        if short.hasSuffix("y"), long.hasPrefix(short.dropLast()),
           ["ies", "ied"].contains(String(long.dropFirst(short.count - 1))) { return true }
        // A vowel-only change in a short word is usually tense/number (ran/run), not a respelling.
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        if a.count <= 5, b.count <= 5, a.count == b.count,
           a.filter({ !vowels.contains($0) }) == b.filter({ !vowels.contains($0) }) { return true }
        return false
    }
}

/// Persists `ledger.json` in `directory`. Lifecycle per dictation session:
/// `record` (provisional, replaces that session's earlier evidence) while the observation window
/// is open, then `settle` when it closes; `revert` removes the session's evidence at any time
/// (and withdraws a promotion it supported). One settled fix is enough (user decision, October 16,
/// 2026, superseding the October 4 two-tier rule): it adds the target with the source as a variant,
/// so the source is replaced from the next dictation on, or adds the source as another variant of
/// the learned entry for that spelling. Hint-only entries left by the old first tier upgrade the
/// same way at their next fix; nothing is promoted at load.
/// The newest fix counts (user decision, January 2, 2027): a second fix of a misheard form, or of the
/// spelling learned for it, replaces the first. Undo blocks nothing. Changing a learned word back
/// suppresses that misheard form until it is unblocked. A learned entry the user deletes is
/// tombstoned with its evidence cleared, and a tombstoned target is never learned again from any
/// source until it is unblocked.
final class CorrectionLedger {
    static let fileName = "ledger.json"

    enum RecordOutcome: Equatable {
        case learningDisabled, sessionClosed, provisional, suppressed, tombstoned
        case rejected(CandidateRejection)
    }

    /// Folded source and the target as typed: two fixes that differ only in capitals are two fixes.
    /// Ledgers written before January 2027 hold folded targets.
    struct Pair: Codable, Hashable {
        let source: String
        let target: String
        init(source: String, target: String) { self.source = source; self.target = target }
        init(of source: String, _ target: String) { self.init(source: TermText.fold(source), target: target) }
        /// The target as other keys see it (preferred spellings and tombstones compare folded).
        var folded: String { TermText.fold(target) }
        /// The fix without the word it was learned with, which can change while the fix stays the same.
        var changed: Pair { let words = CorrectionFilter.changedWords(source, target); return Pair(source: words.source, target: words.target) }
    }

    private struct Evidence: Codable {
        var correction: ObservedCorrection
        var settled: Bool
        var pair: Pair { Pair(of: correction.source, correction.target) }
    }

    private struct Promotion: Codable {
        enum Kind: String, Codable { case variant }
        let entryID: UUID
        let pair: Pair
        let sessions: [UUID]
        /// nil: created the entry with `pair.source` as its variant. `.variant`: added `pair.source` to an entry
        /// another promotion created. An unrecognised value (a retired tier) reads as nil rather than failing the whole ledger.
        var kind: Kind?
        /// The entry's spelling before this fix respelled it; withdrawing the fix restores it.
        var was: String?

        init(entryID: UUID, pair: Pair, sessions: [UUID], kind: Kind? = nil, was: String? = nil) {
            self.entryID = entryID; self.pair = pair; self.sessions = sessions; self.kind = kind; self.was = was
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            entryID = try c.decode(UUID.self, forKey: .entryID); pair = try c.decode(Pair.self, forKey: .pair); sessions = try c.decode([UUID].self, forKey: .sessions)
            kind = try? c.decodeIfPresent(Kind.self, forKey: .kind)
            was = try c.decodeIfPresent(String.self, forKey: .was)
        }
        /// `kind` can change while the entry loses other misheard forms.
        func isSame(as other: Promotion) -> Bool { entryID == other.entryID && pair == other.pair && sessions == other.sessions }
        private enum CodingKeys: String, CodingKey { case entryID, pair, sessions, kind, was }
    }

    private struct State: VersionedFormat {
        var version = 1
        var learningEnabled = true
        var evidence: [Evidence] = []
        var suppressed: Set<String> = []
        var tombstones: Set<Pair> = []
        var promotions: [Promotion] = []
    }

    let directory: URL
    let dictionary: DictionaryStore
    private var state = State()
    /// A learned word the session's text changed back, as it was before: later typing in the same watch
    /// can show that the misheard form was only a half-typed word.
    private struct ChangedBack { let pair: Pair, heard: String, entry: DictionaryEntry, promotions: [Promotion]; var entryID: UUID }
    // In memory, like the watch and the notice.
    private var changedBack: [UUID: [ChangedBack]] = [:]
    /// Fixes a session's text still shows but that no longer count there: undone, or replaced by a
    /// newer one. Later edits in the same watch do not add them again.
    private var passedOver: [UUID: Set<Pair>] = [:]
    /// The dictionary at a session's first reading, which wrote the text: what the session itself teaches
    /// must not change how its later readings are judged.
    private var writtenWith: [UUID: [DictionaryEntry]] = [:]
    /// The fix the learned notice announced last, the only one its Undo takes away.
    private var announced: Promotion?
    private var file: URL { directory.appendingPathComponent(Self.fileName) }

    init(directory: URL, dictionary: DictionaryStore) throws {
        self.directory = directory
        self.dictionary = dictionary
        try reload()
    }

    func reload() throws {
        state = try PrivateFiles.readVersioned(State.self, in: directory, file: file, unsupported: "Unsupported ledger version") ?? State()
        changedBack = [:]; passedOver = [:]; writtenWith = [:]; announced = nil
    }

    private func save() throws {
        try PrivateFiles.writeVersioned(state, to: file)
    }


    var learningEnabled: Bool { state.learningEnabled }
    var evidence: [ObservedCorrection] { state.evidence.map(\.correction) }
    var provisionalSessions: Set<UUID> { Set(state.evidence.filter { !$0.settled }.map(\.correction.sessionID)) }
    var suppressedSources: Set<String> { state.suppressed }
    var tombstones: Set<Pair> { state.tombstones }

    /// What learning will not touch, for Settings: a misheard form whose learned word the user
    /// changed back (`heard`), and a spelling the user deleted (`spelling`). Older ledgers also hold
    /// conflicting and undone fixes here.
    enum Blocked: Hashable { case heard(String), spelling(String) }
    var blocked: [Blocked] {
        var seen = Set<String>()
        let spellings = state.tombstones.map(\.target).sorted().filter { seen.insert(TermText.fold($0)).inserted }
        return state.suppressed.sorted().map(Blocked.heard) + spellings.map(Blocked.spelling)
    }

    /// Lets learning use a blocked form or spelling again (old evidence for it was already cleared).
    func unblock(_ item: Blocked) throws {
        switch item {
        case .heard(let source): state.suppressed.remove(source)
        case .spelling(let target): state.tombstones = state.tombstones.filter { $0.folded != TermText.fold(target) }
        }
        try save()
    }


    /// Off records nothing and drops in-flight provisional evidence. Existing learned entries keep
    /// applying until the user deletes or resets them.
    func setLearningEnabled(_ enabled: Bool) throws {
        state.learningEnabled = enabled
        if !enabled { state.evidence.removeAll { !$0.settled } }
        try save()
    }

    /// Feed the latest attributed replacement for a session while its window is open. A session
    /// that already settled early (stable text) is reconciled pair by pair: a settled pair
    /// missing from the new reading is withdrawn with whatever it promoted, a settled pair still
    /// present stays as it is (so one session never counts twice), and only new pairs are recorded.
    @discardableResult
    func record(_ observed: ObservedCorrection) throws -> RecordOutcome {
        guard state.learningEnabled else { return .learningDisabled }
        try reconcile()
        let session = observed.sessionID
        if writtenWith[session] == nil { writtenWith[session] = dictionary.entries }
        var (fresh, outcome) = candidates(observed)
        // A promotion consumes its evidence, so its session list also marks a settled pair.
        let settled = Set(state.evidence.filter { $0.correction.sessionID == session && $0.settled }.map(\.pair))
            .union(state.promotions.filter { $0.sessions.contains(session) }.map(\.pair))
            .union((changedBack[session] ?? []).map(\.pair))
        let gone = settled.subtracting(fresh.map { Pair(of: $0.source, $0.target) })
        // ponytail: withdrawing a promotion that several old (two-tier) sessions supported loses the
        // others' consumed evidence (as `revert` always has); keep promotion evidence if that proves common.
        for promotion in state.promotions.reversed() where promotion.sessions.contains(session) && gone.contains(promotion.pair) {
            try withdraw(promotion)
        }
        try restore(in: session) { gone.contains($0) }
        // A form that was blocked a moment ago can be fixed again.
        if !gone.isEmpty { (fresh, outcome) = candidates(observed) }
        // The fix that replaced another one is gone, so the other one counts again.
        passedOver[session] = passedOver[session]?.filter { pair in !gone.contains { $0.source == pair.source } }
        state.evidence.removeAll { $0.correction.sessionID == session && (!$0.settled || gone.contains($0.pair)) }
        let passed = Set((passedOver[session] ?? []).map(\.changed))
        let added = fresh.filter { let pair = Pair(of: $0.source, $0.target); return !settled.contains(pair) && !passed.contains(pair.changed) }
        state.evidence += added.map { Evidence(correction: $0, settled: false) }
        try save()
        return !fresh.isEmpty && gone.isEmpty && added.isEmpty ? .sessionClosed : outcome
    }

    /// The filter's accepted, reduced replacements for one snapshot, and the outcome to report.
    private func candidates(_ observed: ObservedCorrection) -> ([ObservedCorrection], RecordOutcome) {
        var fresh: [ObservedCorrection] = []
        var outcome: RecordOutcome?
        var rejection = CandidateRejection.identical
        switch CorrectionFilter.replacements(observed.source, observed.target) {
        case .failure(let reason):
            rejection = reason
        case .success(let changes):
            for change in changes {
                // A run that grew past the end of the span may hold the fix plus typing after it:
                // the shortest accepted reading wins.
                var verdict = CandidateVerdict.rejected(.notRespelling)
                for target in change.targets {
                    let (source, target) = change.inContext(target)
                    verdict = evaluate(source, target, in: observed.sessionID)
                    if case .accepted = verdict { break }
                }
                switch verdict {
                case .rejected(let reason):
                    if outcome == nil, rejection == .identical { rejection = reason }
                case .accepted(let source, let target):
                    let pair = Pair(of: source, target)
                    if state.tombstones.contains(where: { $0.folded == pair.folded }) { if outcome == nil { outcome = .tombstoned } }
                    else if state.suppressed.contains(pair.source), changedBack[observed.sessionID]?.contains(where: { $0.pair == pair }) != true { if outcome == nil { outcome = .suppressed } }
                    else {
                        fresh.append(ObservedCorrection(sessionID: observed.sessionID, source: source, target: target, observedAt: observed.observedAt))
                        outcome = .provisional
                    }
                }
            }
        }
        return (fresh, outcome ?? .rejected(rejection))
    }

    /// The session's observation window closed, or its text has been stable long enough:
    /// commit its evidence and promote it. Settling again without new evidence does nothing.
    /// Returns the entries that gained a replacement: new ones, and existing ones given a variant.
    @discardableResult
    func settle(sessionID: UUID) throws -> [DictionaryEntry] {
        try reconcile()
        guard state.learningEnabled else {
            state.evidence.removeAll { $0.correction.sessionID == sessionID && !$0.settled }
            try save()
            return []
        }
        var pairs: [Pair] = []
        for index in state.evidence.indices where state.evidence[index].correction.sessionID == sessionID && !state.evidence[index].settled {
            state.evidence[index].settled = true
            let pair = state.evidence[index].pair
            // One text can fix the same misheard word in two ways: the last one counts.
            if let other = pairs.firstIndex(where: { $0.source == pair.source && $0 != pair }) { passOver(pairs.remove(at: other), in: [sessionID]) }
            if !pairs.contains(pair) { pairs.append(pair) }
        }
        guard !pairs.isEmpty else { return [] }
        var promoted: [DictionaryEntry] = []

        for pair in pairs {
            guard let fix = state.evidence.last(where: { $0.correction.sessionID == sessionID && $0.pair == pair })?.correction else { continue }
            // Evidence is consumed; a promotion keeps only session IDs for revert.
            state.evidence.removeAll { $0.settled && $0.pair.source == pair.source }
            if let (reversed, entry) = reversal(pair) {
                // The user changed a learned word back: stop replacing that misheard form and leave it alone.
                let heard = reversed.pair.source
                changedBack[sessionID, default: []].append(ChangedBack(pair: pair, heard: heard, entry: entry, promotions: state.promotions.filter { $0.entryID == entry.id }, entryID: entry.id))
                try release(heard, from: entry)
                state.suppressed.insert(heard)
                state.evidence.removeAll { $0.pair.source == heard }
                continue
            }
            if case .rejected = evaluate(fix.source, fix.target, in: sessionID) { continue }
            let heard = dictionary.entry(forVariant: fix.source)
            // A learned spelling fixed in turn: the text showed it because Murmur put it there, so the
            // entry itself is respelled. Not one this same text just confirmed.
            let confirmed = Set(state.promotions.filter { $0.sessions.contains(sessionID) }.map(\.pair.target))
            let misspelled = dictionary.entries.first {
                $0.source == .learned && $0.enabled && TermText.fold($0.preferred) == pair.source && $0.preferred != fix.target && !confirmed.contains($0.preferred)
            }
            // The newest fix counts: take the misheard form from the learned entry that has it under another
            // spelling. A respelling takes nothing: that entry did not put this word in the text.
            if misspelled == nil, let heard, heard.source == .learned, TermText.fold(heard.preferred) != pair.folded {
                for older in state.promotions where older.entryID == heard.id && older.pair.source == pair.source { passOver(older.pair, in: older.sessions) }
                try release(pair.source, from: heard)
            }
            // Already replaced, or an entry added by hand owns this form: nothing to add.
            if misspelled == nil, let heard, heard.source == .manual || heard.preferred == fix.target { continue }
            // shortcut: respelling to a word another learned entry has leaves two entries with that spelling (apply and deleteLearned treat them as one), merge them if the double row in Settings bothers people.
            if var owner = misspelled ?? dictionary.entries.first(where: { $0.source == .learned && TermText.fold($0.preferred) == pair.folded }) {
                // Another misheard form joins the entry and keeps its capitals.
                let respell = misspelled != nil || owner.id == heard?.id
                let was = respell ? owner.preferred : nil
                if respell { owner.preferred = fix.target }
                if dictionary.entry(forVariant: fix.source) == nil { owner.variants.append(fix.source) }
                try dictionary.update(owner)
                announced = Promotion(entryID: owner.id, pair: pair, sessions: [sessionID], kind: .variant, was: was)
                promoted.append(owner)
            } else {
                let entry = try dictionary.add(preferred: fix.target, variants: [fix.source], source: .learned)
                announced = Promotion(entryID: entry.id, pair: pair, sessions: [sessionID])
                promoted.append(entry)
            }
            if let announced { state.promotions.append(announced) }
        }
        try save()
        return promoted
    }

    /// The fix `pair` turns back into the misheard form it replaces, with its entry. Only the form as
    /// it was heard counts: other capitals (heard aakash, fixed to Aakash) are a new fix, and so is a
    /// spelling the entry had before. Capitals do not count for ordinary words ("Cloud" heard, "cloud"
    /// typed), nor for the unchanged word of a phrase.
    private func reversal(_ pair: Pair) -> (Promotion, DictionaryEntry)? {
        for promotion in state.promotions.reversed() where promotion.pair.source == pair.folded && promotion.was.map(TermText.fold) != pair.folded {
            if let entry = dictionary.entries.first(where: { $0.id == promotion.entryID }), TermText.fold(entry.preferred) == pair.source,
               entry.variants.contains(where: { isHeard($0, pair.target, as: entry.preferred) }),
               !state.promotions.contains(where: { $0.entryID == entry.id && $0.was == pair.target }) { return (promotion, entry) }
        }
        return nil
    }

    private func isHeard(_ variant: String, _ typed: String, as preferred: String) -> Bool {
        let a = CorrectionFilter.changedWords(preferred, variant).target, b = CorrectionFilter.changedWords(preferred, typed).target
        guard let common = dictionary.isCommonWord, TermText.fold(a) == TermText.fold(b) else { return a == b }
        return a == b || TermText.tokens(a).allSatisfy { common($0.folded) }
    }

    /// Takes back what changing a word back did, for the pairs the session's text no longer shows.
    /// A word deleted since then stays deleted.
    private func restore(in session: UUID, where gone: (Pair) -> Bool) throws {
        for index in (changedBack[session] ?? []).indices.reversed() {
            guard let item = changedBack[session]?[index], gone(item.pair) else { continue }
            state.suppressed.remove(item.heard)
            guard !state.tombstones.contains(where: { $0.folded == TermText.fold(item.entry.preferred) }) else { continue }
            // Another form changed back in the same text stays away.
            func isBack(_ source: String) -> Bool { !state.suppressed.contains(source) }
            var id = item.entryID
            if var kept = dictionary.entries.first(where: { $0.id == id }) {
                kept.variants += item.entry.variants.filter { TermText.fold($0) == item.heard }
                try dictionary.update(kept)
            } else {
                id = try dictionary.add(preferred: item.entry.preferred, variants: item.entry.variants.filter { isBack(TermText.fold($0)) },
                                        source: .learned, enabled: item.entry.enabled, now: item.entry.createdAt).id
                // The entry has a new ID, also for the other forms it lost.
                for other in changedBack[session]!.indices where changedBack[session]![other].entryID == item.entryID { changedBack[session]![other].entryID = id }
            }
            let restored = item.promotions.filter { isBack($0.pair.source) }
                .map { Promotion(entryID: id, pair: $0.pair, sessions: $0.sessions, kind: $0.kind, was: $0.was) }
            state.promotions += restored.filter { old in !state.promotions.contains { $0.isSame(as: old) } }
        }
        changedBack[session]?.removeAll { gone($0.pair) }
    }

    private func passOver(_ pair: Pair, in sessions: [UUID]) {
        for session in sessions { passedOver[session, default: []].insert(pair) }
    }

    /// The user corrected a dictation's final text in History. The edit is one more
    /// observation (a fresh session, settled at once) through the same filter, ledger and
    /// tombstones; it adds to automatic learning and never replaces it.
    /// Returns the entries that gained a replacement.
    @discardableResult
    func learnFromEdit(original: String, edited: String, at date: Date = Date()) throws -> [DictionaryEntry] {
        guard original != edited else { return [] }
        let session = UUID()
        try record(ObservedCorrection(sessionID: session, source: original, target: edited, observedAt: date))
        return try settle(sessionID: session)
    }

    /// Undo/reversion: removes the session's evidence. If a promotion relied on this session, its
    /// learned entry is withdrawn (not tombstoned; fresh evidence may promote it again).
    func revert(sessionID: UUID) throws {
        try reconcile()
        state.evidence.removeAll { $0.correction.sessionID == sessionID }
        passedOver[sessionID] = nil
        for promotion in state.promotions.reversed() where promotion.sessions.contains(sessionID) { try withdraw(promotion) }
        try restore(in: sessionID) { _ in true }
        try save()
    }

    /// The notice's Undo: withdraws the fix it announced on the entry (its variant, its
    /// respelling, or the entry it created). Nothing is blocked; only the same watch does not add the
    /// same fix again by itself. Does nothing if that was already withdrawn or deleted.
    func undoLearned(entryID: UUID) throws {
        try reconcile()
        guard let promotion = announced, promotion.entryID == entryID, state.promotions.contains(where: { $0.isSame(as: promotion) }) else { return }
        try withdraw(promotion)
        passOver(promotion.pair, in: promotion.sessions)
        try save()
    }

    /// Delete a learned entry: it stops applying and is tombstoned so old evidence cannot
    /// re-promote it. Deleting through `DictionaryStore.delete` directly has the same effect at
    /// the ledger's next operation (see `reconcile`).
    func deleteLearned(id: UUID) throws {
        guard let entry = dictionary.entries.first(where: { $0.id == id }), entry.source == .learned else {
            throw StoreError("Not a learned entry")
        }
        // The word goes as a whole, also when a fix gave a second learned entry its spelling.
        let same = dictionary.entries.filter { $0.source == .learned && TermText.fold($0.preferred) == TermText.fold(entry.preferred) }
        for entry in same {
            try dictionary.delete(id: entry.id)
            // Only the spelling it had is blocked, not ones a newer fix replaced; an entry without a
            // ledger promotion (e.g. ledger file lost) is blocked too.
            state.promotions.removeAll { $0.entryID == entry.id }
        }
        try reconcile()
        for variant in same.flatMap(\.variants) + [entry.preferred] {
            state.tombstones.insert(Pair(source: TermText.fold(variant), target: TermText.fold(entry.preferred)))
            state.evidence.removeAll { $0.pair.source == TermText.fold(variant) }
        }
        try save()
    }

    /// Forget all evidence, suppressions and tombstones, and remove all learned entries.
    /// Manual entries and the learning toggle are kept.
    func reset() throws {
        let enabled = state.learningEnabled
        state = State()
        state.learningEnabled = enabled
        changedBack = [:]; writtenWith = [:]
        try dictionary.resetLearned()
        try save()
    }

    /// A learned entry missing from the dictionary was deleted by the user: tombstone its mapping.
    func reconcile() throws {
        var changed = false
        for promotion in state.promotions where !dictionary.entries.contains(where: { $0.id == promotion.entryID }) {
            state.promotions.removeAll { $0.entryID == promotion.entryID && $0.pair == promotion.pair }
            state.tombstones.insert(promotion.pair)
            state.evidence.removeAll { $0.pair.source == promotion.pair.source }
            changed = true
        }
        if changed { try save() }
    }

    /// Undoes one fix: its respelling, and its variant unless an earlier fix on the entry has it too.
    /// Throws when the dictionary cannot be saved: the promotion is then kept, so the word is never left applying with no record of why.
    private func withdraw(_ promotion: Promotion) throws {
        guard var entry = dictionary.entries.first(where: { $0.id == promotion.entryID }) else { return state.promotions.removeAll { $0.isSame(as: promotion) } }
        if let was = promotion.was, entry.preferred == promotion.pair.target { entry.preferred = was }
        if !state.promotions.contains(where: { $0.entryID == entry.id && $0.pair.source == promotion.pair.source && !$0.isSame(as: promotion) }) {
            entry.variants.removeAll { TermText.fold($0) == promotion.pair.source }
        }
        try keep(entry, without: state.promotions.filter { $0.isSame(as: promotion) })
    }

    /// Stops replacing one misheard form; the entry keeps its spelling for the others.
    private func release(_ source: String, from entry: DictionaryEntry) throws {
        var entry = entry
        entry.variants.removeAll { TermText.fold($0) == source }
        try keep(entry, without: state.promotions.filter { $0.entryID == entry.id && $0.pair.source == source })
    }

    /// Saves an entry that lost `removed`. It goes when learning created it and no misheard form is
    /// left, only spellings it had before.
    private func keep(_ entry: DictionaryEntry, without removed: [Promotion]) throws {
        let created = removed.isEmpty || removed.contains { $0.kind != .variant }
        let left = state.promotions.filter { old in old.entryID == entry.id && !removed.contains { $0.isSame(as: old) } }
        let misheard = entry.variants.contains { variant in
            let fixes = left.filter { $0.pair.source == TermText.fold(variant) }
            return fixes.isEmpty || fixes.contains { $0.was.map(TermText.fold) != $0.pair.source }
        }
        if created, !misheard {
            try dictionary.delete(id: entry.id)
            state.promotions.removeAll { $0.entryID == entry.id }
        } else {
            try dictionary.update(entry)
            state.promotions.removeAll { old in removed.contains { $0.isSame(as: old) } }
            // The entry lives on for its other misheard forms; the last of them takes it along.
            if created { for index in state.promotions.indices where state.promotions[index].entryID == entry.id { state.promotions[index].kind = nil } }
        }
    }

    private func evaluate(_ source: String, _ target: String, in session: UUID) -> CandidateVerdict {
        CorrectionFilter.evaluate(source: source, target: target, manualPreferred: manualPreferredKeys(),
                                  learned: DictionaryStore.learnedForms(writtenWith[session] ?? dictionary.entries), isCommonWord: dictionary.isCommonWord)
    }

    private func manualPreferredKeys() -> Set<String> {
        Set(dictionary.entries.filter { $0.enabled && $0.source == .manual }
            .compactMap { entry -> String? in
                let words = TermText.tokens(entry.preferred)
                return words.isEmpty ? nil : words.map(\.folded).joined(separator: " ")
            })
    }
}
