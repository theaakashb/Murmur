import Foundation

// Custom dictionary: manual and learned term preferences, applied to dictated text.
// Foundation only, so it builds on Linux checks and on macOS.

enum EntrySource: String, Codable { case manual, learned }

struct DictionaryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    /// The spelling written into dictated text, exactly as stored (e.g. "Akme", "iPhone").
    var preferred: String
    /// Spoken variants or commonly mistaken forms. Matched exactly (case-insensitive, whole words).
    var variants: [String]
    let source: EntrySource
    let createdAt: Date
    var enabled: Bool
}

/// Word tokenizer shared by dictionary matching and the learning filter.
/// A word is a run of letters/digits (including combining marks); an apostrophe or hyphen
/// joins two word characters ("don't", "e-mail"), so "Acme" never matches inside
/// "Acmeville", "Acme's" or "Acme-based".
enum TermText {
    struct Token {
        let start: Int   // index into the Character array
        let end: Int     // exclusive
        let text: String
        var folded: String { TermText.fold(text) }
    }

    static func fold(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
    }

    static func isCore(_ c: Character) -> Bool { c.isLetter || c.isNumber }
    static func isJoiner(_ c: Character) -> Bool { c == "'" || c == "\u{2019}" || c == "-" }

    static func tokens(_ chars: [Character]) -> [Token] {
        var result: [Token] = []
        var i = 0
        while i < chars.count {
            guard isCore(chars[i]) else { i += 1; continue }
            var j = i + 1
            while j < chars.count {
                if isCore(chars[j]) { j += 1; continue }
                if isJoiner(chars[j]), j + 1 < chars.count, isCore(chars[j + 1]) { j += 2; continue }
                break
            }
            result.append(Token(start: i, end: j, text: String(chars[i..<j])))
            i = j
        }
        return result
    }

    static func tokens(_ text: String) -> [Token] { tokens(Array(text)) }

    static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Folded word key for a phrase, or nil when the phrase holds anything besides words and
    /// single spaces (punctuation is not part of a match key).
    static func phraseKey(_ phrase: String) -> String? {
        let normalized = collapseWhitespace(phrase)
        let words = tokens(normalized)
        guard !words.isEmpty else { return nil }
        let key = words.map(\.folded).joined(separator: " ")
        return key == fold(normalized) ? key : nil
    }
}

/// Persists entries as `dictionary.json` in `directory`. Every mutation writes through.
///
/// Case policy for `apply(to:)`: the preferred spelling is inserted exactly as stored,
/// because it is the user's chosen form ("iPhone", "Akme", "kubectl"). The only exception:
/// when the matched words start a sentence (text start, or after . ! ? or a newline,
/// ignoring opening quotes/brackets), the original began with an uppercase letter, and the
/// preferred spelling contains no uppercase letters at all, its first letter is capitalized.
/// A learned phrase keeps the text's own capitals for the word it does not change.
/// So "kubectl" stays "kubectl" mid-sentence and becomes "Kubectl" at a sentence start,
/// while "iPhone" is never altered.
final class DictionaryStore {
    static let fileName = "dictionary.json"
    static let maxVariantWords = 6
    static let maxLength = 100

    let directory: URL
    private(set) var entries: [DictionaryEntry] = []
    private var file: URL { directory.appendingPathComponent(Self.fileName) }

    private struct FileFormat: VersionedFormat {
        var version = 1
        var entries: [DictionaryEntry]
    }

    /// The lexicon for lexicon-gated respelling and learned-variant skipping; nil disables both. Set once where the store is built (VOCABULARY.md).
    var isCommonWord: ((String) -> Bool)?

    /// Says a Capitalized word is already a known name, so only a doubled letter may respell it. Without it, the lexicon is asked about the capitalized word.
    var isKnownName: ((String) -> Bool)?

    init(directory: URL, isCommonWord: ((String) -> Bool)? = nil, isKnownName: ((String) -> Bool)? = nil) throws {
        self.directory = directory
        self.isCommonWord = isCommonWord
        self.isKnownName = isKnownName
        try reload()
    }

    /// Re-reads from disk; an absent file means an empty dictionary (e.g. after Delete all data).
    func reload() throws {
        entries = try PrivateFiles.readVersioned(FileFormat.self, in: directory, file: file, unsupported: "Unsupported dictionary version")?.entries ?? []
    }

    private func save() throws {
        try PrivateFiles.writeVersioned(FileFormat(entries: entries), to: file)
    }

    @discardableResult
    func add(preferred: String, variants: [String], source: EntrySource = .manual,
             enabled: Bool = true, now: Date = Date()) throws -> DictionaryEntry {
        let entry = DictionaryEntry(id: UUID(), preferred: preferred, variants: variants,
                                    source: source, createdAt: now, enabled: enabled)
        let validated = try validate(entry)
        entries.append(validated)
        try save()
        return validated
    }

    /// Replaces the entry with the same id. `source` and `createdAt` are kept from the stored entry.
    func update(_ entry: DictionaryEntry) throws {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else {
            throw StoreError("Dictionary entry not found")
        }
        let stored = entries[index]
        let merged = DictionaryEntry(id: stored.id, preferred: entry.preferred, variants: entry.variants,
                                     source: stored.source, createdAt: stored.createdAt, enabled: entry.enabled)
        entries[index] = try validate(merged)
        do { try save() } catch { entries[index] = stored; throw error }   // memory keeps matching the file
    }

    func delete(id: UUID) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw StoreError("Dictionary entry not found")
        }
        let removed = entries.remove(at: index)
        do { try save() } catch { entries.insert(removed, at: index); throw error }   // memory keeps matching the file
    }

    /// Removes every learned entry and keeps manual ones. Returns what was removed.
    /// To also forget evidence and tombstones, call `CorrectionLedger.reset()`, which calls this.
    @discardableResult
    func resetLearned() throws -> [DictionaryEntry] {
        let removed = entries.filter { $0.source == .learned }
        entries.removeAll { $0.source == .learned }
        try save()
        return removed
    }

    /// Spoken commands a dictionary entry may target ("Kocia Mark" -> "question mark").
    /// Derived from `CleanupLexicon.markCommands` (plus `CleanupLexicon.atPhrases`) so the two never drift. Dictionary
    /// application runs before cleanup (`ProcessingCoordinator.prepare`), so these entries apply first.
    static let commandPhrases: Set<String> = Set((CleanupLexicon.markCommands.map(\.0) + CleanupLexicon.atPhrases).map { $0.joined(separator: " ") })
    /// An entry whose preferred form is a spoken command: applied ahead of other entries and kept
    /// out of every transcription boost and cleanup hint (it is not a word to bias toward).
    static func isCommandTarget(_ entry: DictionaryEntry) -> Bool {
        TermText.phraseKey(entry.preferred).map(commandPhrases.contains) ?? false
    }

    /// The enabled entry whose variant matches `phrase` (folded, whole words), if any.
    func entry(forVariant phrase: String) -> DictionaryEntry? {
        guard let key = TermText.phraseKey(phrase) else { return nil }
        return variantTable(isCommonWord: nil)[key]  // no lexicon: stored learned variants must stay findable
    }

    private func validate(_ entry: DictionaryEntry) throws -> DictionaryEntry {
        let preferred = TermText.collapseWhitespace(entry.preferred)
        guard !preferred.isEmpty, preferred.count <= Self.maxLength,
              !TermText.tokens(preferred).isEmpty else {
            throw StoreError("Preferred spelling must contain a word")
        }
        var seen = Set<String>()
        var variants: [String] = []
        for raw in entry.variants {
            let variant = TermText.collapseWhitespace(raw)
            if variant.isEmpty { continue }
            guard variant.count <= Self.maxLength, let key = TermText.phraseKey(variant) else {
                throw StoreError("Variants may contain only words separated by spaces")
            }
            guard key.split(separator: " ").count <= Self.maxVariantWords else {
                throw StoreError("Variants are limited to \(Self.maxVariantWords) words")
            }
            if seen.insert(key).inserted { variants.append(variant) }
        }
        if entry.enabled {
            for other in entries where other.enabled && other.id != entry.id {
                for variant in other.variants where seen.contains(TermText.phraseKey(variant) ?? "") {
                    throw StoreError("“\(variant)” already belongs to “\(other.preferred)”")
                }
            }
        }
        return DictionaryEntry(id: entry.id, preferred: preferred, variants: variants,
                               source: entry.source, createdAt: entry.createdAt, enabled: entry.enabled)
    }

    /// Folded variant key -> entry. Command targets win, then manual entries over learned ones,
    /// then older entries.
    private func variantTable(isCommonWord: ((String) -> Bool)?, manualOnly: Bool = false) -> [String: DictionaryEntry] {
        var table: [String: DictionaryEntry] = [:]
        let ordered = entries.filter { $0.enabled && (!manualOnly || ($0.source == .manual && !Self.isCommandTarget($0))) }.sorted {
            let command0 = Self.isCommandTarget($0), command1 = Self.isCommandTarget($1)
            if command0 != command1 { return command0 }
            if $0.source != $1.source { return $0.source == .manual }
            return $0.createdAt < $1.createdAt
        }
        for entry in ordered {
            for variant in entry.variants {
                guard let key = TermText.phraseKey(variant), table[key] == nil else { continue }
                if Self.skipLearnedVariant(variant, entry: entry, isCommonWord: isCommonWord) { continue }
                table[key] = entry
            }
        }
        return table
    }

    /// Keep unsafe learned aliases stored, but omit them from both replacement and model biasing.
    static func skipLearnedVariant(_ variant: String, entry: DictionaryEntry, isCommonWord: ((String) -> Bool)?) -> Bool {
        guard entry.source == .learned, let common = isCommonWord,
              let key = TermText.phraseKey(variant), key.split(separator: " ").allSatisfy({ common(String($0)) }) else { return false }
        let targetWords = TermText.tokens(entry.preferred)
        let acronym = targetWords.allSatisfy { $0.text.count >= 2 && $0.text.allSatisfy { !$0.isLetter || $0.isUppercase } }
        return !acronym && CorrectionFilter.embedsOrdinary(key, TermText.fold(entry.preferred))
    }

    /// Replaces whole-word variant phrases with preferred spellings. Explicit variants match
    /// exactly after case folding. With a lexicon, an unfamiliar single word may also use one
    /// unique phonetic term; names allow only a single doubled letter, and ordinary words stay
    /// unchanged. Punctuation or a line break ends a phrase. At each position a command-target
    /// phrase wins, then the longest phrase; replaced text is never matched again, so
    /// another entry cannot rewrite words inside an inserted command ("question mark" stays).
    func apply(to text: String, isCommonWord override: ((String) -> Bool)? = nil, manualVariantsOnly: Bool = false) -> String {
        let isCommonWord = manualVariantsOnly ? nil : override ?? self.isCommonWord
        let table = variantTable(isCommonWord: isCommonWord, manualOnly: manualVariantsOnly)
        let terms = isCommonWord == nil ? [] : entries.filter { $0.enabled && !Self.isCommandTarget($0) && $0.preferred.count >= 6 && $0.preferred.allSatisfy(\.isLetter) }
        guard !table.isEmpty || !terms.isEmpty else { return text }
        let maxWords = table.keys.map { $0.split(separator: " ").count }.max() ?? 1
        let chars = Array(text)
        let words = TermText.tokens(chars)
        var output = ""
        var cursor = 0
        var i = 0
        while i < words.count {
            let spans = stride(from: min(maxWords, words.count - i), through: 1, by: -1).compactMap { length -> (Int, DictionaryEntry)? in
                let span = words[i..<(i + length)]
                guard Self.spacedPhrase(span, chars) else { return nil }
                let key = span.map(\.folded).joined(separator: " ")
                if let entry = table[key] { return (length, entry) }
                guard length == 1, key.count >= 5, key.allSatisfy(\.isLetter), let common = isCommonWord, !common(key) else { return nil }
                // Recognized names allow only one doubled letter, not broader phonetic swaps.
                let unfamiliar = key.count >= 6 && !(isKnownName ?? common)(key.capitalized)
                let exact = terms.filter { TermText.fold($0.preferred) == key }
                let candidates = exact.isEmpty ? terms.filter { term in
                    (unfamiliar || Self.addsDoubledLetter(to: key, spelling: TermText.fold(term.preferred))) &&
                    CorrectionFilter.phoneticKey(key) == CorrectionFilter.phoneticKey(term.preferred) &&
                    CorrectionFilter.evaluate(source: words[i].text, target: term.preferred, isCommonWord: common)
                        == .accepted(source: words[i].text, target: term.preferred)
                } : exact
                // Two learned entries can have one spelling after a fix; that is still one answer.
                return Set(candidates.map(\.preferred)).count == 1 ? (length, candidates[0]) : nil
            }
            guard let (length, entry) = spans.first(where: { Self.isCommandTarget($0.1) }) ?? spans.first else { i += 1; continue }
            let start = words[i].start, end = words[i + length - 1].end
            output += String(chars[cursor..<start])
            output += Self.isCommandTarget(entry) ? entry.preferred
                : Self.cased(Self.keepingUnchanged(entry, words[i..<(i + length)].map(\.text)), original: String(chars[start..<end]), sentenceStart: Self.atSentenceStart(start, chars))
            cursor = end
            i += length
        }
        output += String(chars[cursor...])
        return output
    }

    private static func addsDoubledLetter(to source: String, spelling: String) -> Bool {
        guard spelling.count == source.count + 1 else { return false }
        let chars = Array(spelling)
        for i in 1..<chars.count where chars[i] == chars[i - 1] {
            var shorter = chars
            shorter.remove(at: i)
            if String(shorter) == source { return true }
        }
        return false
    }

    /// Enabled learned spellings with their misheard forms, all folded, for the learning filter.
    static func learnedForms(_ entries: [DictionaryEntry]) -> [String: [String]] {
        Dictionary(entries.filter { $0.enabled && $0.source == .learned }.map { (TermText.fold($0.preferred), $0.variants.map(TermText.fold)) }, uniquingKeysWith: +)
    }

    static let maxNearMatches = 10

    /// The helper's vocabulary: every enabled, non-command-target entry, each with its
    /// "heard as" aliases minus learned variants that are ordinary words.
    var helperVocabulary: [[String: Any]] {
        entries.filter { $0.enabled && !Self.isCommandTarget($0) }.map { entry in
            let variants = entry.variants.filter { !Self.skipLearnedVariant($0, entry: entry, isCommonWord: isCommonWord) }
            return variants.isEmpty ? ["text": entry.preferred] : ["text": entry.preferred, "aliases": variants]
        }
    }

    /// Preferred spellings only, never variants, of enabled entries that are not command targets: the
    /// words a cloud transcriber with a documented vocabulary field may receive with the audio.
    var transcriptionTerms: [String] {
        entries.filter { $0.enabled && !Self.isCommandTarget($0) }.map(\.preferred)
    }

    /// Entries a cloud stage may receive for this text: enabled entries whose preferred spelling
    /// or a variant occurs in the text as whole words, then up to `maxNearMatches` entries whose
    /// preferred spelling sounds like a 1–3 word span of the text (the learning filter's
    /// similarity rules), so a misheard term can still be corrected by cleanup. Never the whole
    /// dictionary. These broader phrase matches feed cleanup; local respelling is narrower.
    func relevantEntries(for text: String) -> [DictionaryEntry] {
        let exact = exactEntries(for: text).filter { !Self.isCommandTarget($0) }
        let exactIDs = Set(exact.map(\.id))
        let candidates = entries.filter { $0.enabled && !exactIDs.contains($0.id) && !Self.isCommandTarget($0) }
        guard !candidates.isEmpty else { return exact }
        let chars = Array(text)
        let words = TermText.tokens(chars)
        var spans = Set<String>()
        for i in words.indices {
            for length in 1...min(CorrectionFilter.maxWords, words.count - i) {
                let span = words[i..<(i + length)]
                guard Self.spacedPhrase(span, chars) else { break }
                spans.insert(CorrectionFilter.letters(span.map(\.text).joined()))
            }
        }
        var near: [DictionaryEntry] = []
        for entry in candidates where near.count < Self.maxNearMatches {
            let target = CorrectionFilter.letters(entry.preferred)
            if spans.contains(where: { Self.soundsLike($0, target) }) { near.append(entry) }
        }
        return exact + near
    }

    /// The learning filter's respelling test on letters only: at least 4 letters each, and either
    /// matching phonetic keys with similarity >= 0.5, or similarity >= 0.75 for terms of 6+ letters.
    static func soundsLike(_ heard: String, _ term: String) -> Bool {
        guard heard.count >= CorrectionFilter.minLetters, term.count >= CorrectionFilter.minLetters,
              Double(min(heard.count, term.count)) >= Double(max(heard.count, term.count)) * CorrectionFilter.phoneticSimilarity
        else { return false }
        let similarity = CleanupText.similarity(heard, term)
        // Edit similarity alone is too loose for short terms ("mean" is 0.75 from "Sean").
        if similarity >= CorrectionFilter.directSimilarity && term.count >= 6 { return true }
        return similarity >= CorrectionFilter.phoneticSimilarity && CorrectionFilter.phoneticKey(heard) == CorrectionFilter.phoneticKey(term)
    }

    private func exactEntries(for text: String) -> [DictionaryEntry] {
        let chars = Array(text)
        let words = TermText.tokens(chars)
        var present = Set<String>()
        let phrases = entries.filter(\.enabled).flatMap { [$0.preferred] + $0.variants }
        let maxWords = phrases.compactMap { TermText.phraseKey($0)?.split(separator: " ").count }.max() ?? 0
        for i in words.indices {
            for length in 1...max(1, min(maxWords, words.count - i)) where i + length <= words.count {
                let span = words[i..<(i + length)]
                guard Self.spacedPhrase(span, chars) else { break }
                present.insert(span.map(\.folded).joined(separator: " "))
            }
        }
        return entries.filter { entry in
            entry.enabled && ([entry.preferred] + entry.variants).contains { phrase in
                guard let key = TermText.phraseKey(phrase) ?? Self.wordKey(phrase) else { return false }
                return present.contains(key)
            }
        }
    }

    /// Key for a preferred spelling that contains punctuation ("Node.js" -> "node js").
    private static func wordKey(_ phrase: String) -> String? {
        let words = TermText.tokens(phrase)
        return words.isEmpty ? nil : words.map(\.folded).joined(separator: " ")
    }

    private static func spacedPhrase(_ span: ArraySlice<TermText.Token>, _ chars: [Character]) -> Bool {
        var previous: TermText.Token?
        for token in span {
            if let previous {
                let gap = chars[previous.end..<token.start]
                guard !gap.isEmpty, gap.allSatisfy({ $0 == " " || $0 == "\t" }) else { return false }
            }
            previous = token
        }
        return true
    }

    private static func atSentenceStart(_ index: Int, _ chars: [Character]) -> Bool {
        var j = index - 1
        while j >= 0 {
            let c = chars[j]
            if c.isNewline { return true }
            if c.isWhitespace || "\"'“‘([{".contains(c) { j -= 1; continue }
            return ".!?".contains(c)
        }
        return true
    }

    /// The spelling of a learned phrase, with the word that is only there beside the fix as the text has it:
    /// "Open Claude" (heard "Open cloud") gives "open Claude" for "open cloud".
    private static func keepingUnchanged(_ entry: DictionaryEntry, _ said: [String]) -> String {
        var words = entry.preferred.split(separator: " ").map(String.init)
        let key = said.map(TermText.fold).joined(separator: " ")
        guard entry.source == .learned, words.count > 1, said.count > 1,
              let heard = entry.variants.first(where: { TermText.phraseKey($0) == key })?.split(separator: " ").map(String.init), heard.count == said.count else { return entry.preferred }
        // A lowercase word is a fix of its capitals ("Kube Ctl" -> "kube ctl"), unless another misheard form has it too.
        func unchanged(_ word: String, _ heard: String, _ place: (String) -> String) -> Bool {
            word == heard || word == TermText.fold(heard) && entry.variants.contains { place($0) == word }
        }
        func first(_ phrase: String) -> String { String(phrase.prefix { $0 != " " }) }
        func last(_ phrase: String) -> String { String(phrase.reversed().prefix { $0 != " " }.reversed()) }
        if unchanged(words[0], heard[0], first) { words[0] = said[0] }
        if unchanged(words.last!, heard.last!, last) { words[words.count - 1] = said.last! }
        return words.joined(separator: " ")
    }

    private static func cased(_ preferred: String, original: String, sentenceStart: Bool) -> String {
        guard sentenceStart, original.first?.isUppercase == true,
              !preferred.contains(where: { $0.isUppercase }), let first = preferred.first else { return preferred }
        return first.uppercased() + preferred.dropFirst()
    }
}

/// A word Murmur keeps hearing that is neither ordinary English nor in the dictionary, offered for
/// one-tap approval. `heard` are the transcript spellings, most frequent first; `preferred` is a guess.
struct DictionarySuggestion: Equatable, Identifiable {
    var preferred: String
    var heard: [String]
    var dictations: Int
    var id: String { TermText.fold(heard[0]) }
}

/// Learning from corrections needs a fix made after pasting, which some people never make; this needs
/// only what was said. A group of similar spellings qualifies when it spans `minDictations` dictations
/// and Whisper spelled it more than one way, or when one spelling spans `minSingle` dictations.
/// `preferred` is the spelling cleanup wrote most often in the final text, else the most heard one.
enum DictionarySuggestions {
    /// The heard-as words an accepted suggestion stores: a known name spelled unlike the entry ("Robert" for
    /// "Zorvix") is dropped, since the model already hears that name right and a variant would rewrite it.
    /// Only the accept path calls this; variants the user types are never filtered.
    static func storedHeard(_ heard: [String], preferred: String, isKnownName: (String) -> Bool) -> [String] {
        heard.filter { word in
            let key = TermText.fold(word)
            return key.contains(" ") || CorrectionFilter.letters(key) == CorrectionFilter.letters(preferred) || !isKnownName(key.capitalized)
        }
    }
    // ponytail: greedy grouping of single words by spelling; two-word forms ("True Naz") are not found.
    static func find(_ dictations: [(raw: String, final: String)], entries: [DictionaryEntry], dismissed: Set<String>,
                     isCommonWord: (String) -> Bool, minDictations: Int = 2, minSingle: Int = 4, limit: Int = 12) -> [DictionarySuggestion] {
        var known = Set<String>()
        for entry in entries { known.insert(TermText.fold(entry.preferred)); entry.variants.forEach { known.insert(TermText.fold($0)) } }
        var common: [String: Bool] = [:]
        func candidate(_ token: TermText.Token) -> (word: String, key: String)? {
            var word = token.text
            for suffix in ["'s", "\u{2019}s"] where word.hasSuffix(suffix) { word.removeLast(2) }
            let key = TermText.fold(word)
            guard key.count >= 4, key.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }), !known.contains(key) else { return nil }
            if common[key] == nil { common[key] = isCommonWord(word) || isCommonWord(key) }
            return common[key]! ? nil : (word, key)
        }
        var seenIn: [String: Set<Int>] = [:], spelled: [String: [String: Int]] = [:], written: [String: [String: Int]] = [:]
        for (index, dictation) in dictations.enumerated() {
            for token in TermText.tokens(dictation.raw) {
                guard let (word, key) = candidate(token), !dismissed.contains(key) else { continue }
                seenIn[key, default: []].insert(index); spelled[key, default: [:]][word, default: 0] += 1
            }
            for token in TermText.tokens(dictation.final) {
                guard let (word, key) = candidate(token) else { continue }
                written[key, default: [:]][word, default: 0] += 1
            }
        }
        func top(_ counts: [String: Int]) -> String { counts.max { ($0.value, $1.key) < ($1.value, $0.key) }!.key }
        func alike(_ a: String, _ b: String) -> Bool {
            a == b || CleanupText.similarity(a, b) >= 0.7 || DictionaryStore.soundsLike(CorrectionFilter.letters(a), CorrectionFilter.letters(b))
        }
        let keys = seenIn.keys.sorted { (seenIn[$0]!.count, $1) > (seenIn[$1]!.count, $0) }
        var used = Set<String>(), found: [DictionarySuggestion] = []
        for key in keys where !used.contains(key) {
            let group = keys.filter { !used.contains($0) && alike($0, key) }
            used.formUnion(group)
            let count = group.reduce(into: Set<Int>()) { $0.formUnion(seenIn[$1]!) }.count
            guard group.count > 1 ? count >= minDictations : count >= minSingle else { continue }
            let heard = group.map { top(spelled[$0]!) }
            // A spelling cleanup wrote but Whisper never heard is cleanup's correction, so it ranks first.
            func rank(_ item: (key: String, value: [String: Int])) -> (Int, Int, String) { (group.contains(item.key) ? 0 : 1, item.value.values.reduce(0, +), item.key) }
            let cleaned = written.filter { written in group.contains { alike(written.key, $0) } }.max { rank($0) < rank($1) }
            found.append(DictionarySuggestion(preferred: cleaned.map { top($0.value) } ?? heard[0], heard: heard, dictations: count))
        }
        return Array(found.sorted { ($0.dictations, $1.id) > ($1.dictations, $0.id) }.prefix(limit))
    }
}
