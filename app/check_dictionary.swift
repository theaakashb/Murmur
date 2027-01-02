import Foundation

// Deterministic checks for Dictionary.swift, Learning.swift, HistoryCap.swift and DataLocations.swift over a temp directory.

private var failures = 0
private var passes = 0

private func check(_ condition: @autoclosure () throws -> Bool, _ label: String, line: Int = #line) rethrows {
    if try condition() { passes += 1 } else { failures += 1; print("FAIL [line \(line)]: \(label)") }
}

private struct Item: RetainedHistoryItem { let id: String; let recordedAt: Date }

@main struct DictionaryChecks {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-dictionary-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try dictionaryChecks(root.appendingPathComponent("dict"))
        try filterChecks()
        try suggestionChecks()
        try phraseChecks(root.appendingPathComponent("phrases"))
        try learningChecks(root.appendingPathComponent("learn"))
        try retentionChecks(root.appendingPathComponent("retention"))
        print("\(passes) checks passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func dictionaryChecks(_ dir: URL) throws {
        let store = try DictionaryStore(directory: dir)
        let acme = try store.add(preferred: "Akme", variants: ["Acme", "ack me"])
        try store.add(preferred: "New York City", variants: ["new york city", "nyc"])
        try store.add(preferred: "New Yorker", variants: ["new york"])
        try store.add(preferred: "kubectl", variants: ["cube cuddle"])
        try store.add(preferred: "iPhone", variants: ["i phone"])

        // Word boundaries: never inside other words, hyphenated or possessive forms.
        check(store.apply(to: "Acme and Acmeville") == "Akme and Acmeville", "Acme not inside Acmeville")
        check(store.apply(to: "Acme's plan, Acme-based, MyAcme, acme.") == "Acme's plan, Acme-based, MyAcme, Akme.", "boundaries")
        check(store.apply(to: "call ACME now") == "call Akme now", "case-insensitive match, preferred as stored")
        check(store.apply(to: "please ack me later") == "please Akme later", "multiword variant")
        check(store.apply(to: "ack\nme") == "ack\nme", "line break ends a phrase")
        check(store.apply(to: "ack, me") == "ack, me", "punctuation ends a phrase")
        // Longest match wins.
        check(store.apply(to: "I love new york city.") == "I love New York City.", "longest match")
        check(store.apply(to: "I love new york.") == "I love New Yorker.", "shorter phrase when longer absent")
        // Case policy.
        check(store.apply(to: "Cube cuddle is installed. cube cuddle again") == "Kubectl is installed. kubectl again", "sentence-initial capitalization of lowercase preferred")
        check(store.apply(to: "I phone you. My i phone") == "iPhone you. My iPhone", "mixed-case preferred never altered")
        // No fuzzy matching.
        check(store.apply(to: "Acne and Akmee and acmes") == "Acne and Akmee and acmes", "similar words untouched")
        check(store.apply(to: "café ☕ Acme 🙂") == "café ☕ Akme 🙂", "unicode neighbours")
        check(store.apply(to: "") == "", "empty text")
        let multilingual = try DictionaryStore(directory: dir.appendingPathComponent("multilingual"))
        try multilingual.add(preferred: "Akme", variants: ["Acme"])
        try multilingual.add(preferred: "WidgetCo", variants: ["widget company"], source: .learned)
        check(multilingual.apply(to: "नमस्ते Acme widget company مرحبًا", manualVariantsOnly: true) == "नमस्ते Akme widget company مرحبًا",
              "multilingual correction preserves scripts and skips learned variants")

        // An entry whose target is a spoken command applies first and is never a hint.
        do {
            let d = dir.appendingPathComponent("commands")
            let commands = try DictionaryStore(directory: d)
            let command = try commands.add(preferred: "question mark", variants: ["Kocia Mark"])
            try commands.add(preferred: "Marc", variants: ["mark"])
            try commands.add(preferred: "Kocia Inc", variants: ["kocia mark please"])
            check(commands.apply(to: "Is it done kocia mark") == "Is it done question mark", "misheard command replaced")
            check(commands.apply(to: "Kocia Mark", manualVariantsOnly: true) != "question mark", "multilingual correction skips spoken commands")
            check(commands.apply(to: "Kocia Mark") == "question mark", "command target keeps its form at a sentence start")
            check(commands.apply(to: "kocia mark please") == "question mark please", "command target wins over a longer entry")
            check(commands.apply(to: "ask mark") == "ask Marc", "other entries still apply")
            check(!commands.relevantEntries(for: "kocia mark").contains { $0.id == command.id }
                  && !commands.relevantEntries(for: "question mark").contains { $0.id == command.id }, "command target excluded from cleanup hints")
        }

        // relevantEntries minimality.
        let relevant = store.relevantEntries(for: "Ask Acme about it")
        check(relevant.map(\.id) == [acme.id], "only the matching entry is relevant")
        check(store.relevantEntries(for: "nothing here").isEmpty, "no entries for unrelated text")
        check(store.relevantEntries(for: "Akme already right").map(\.id) == [acme.id], "preferred spelling counts")
        check(store.relevantEntries(for: "Acmeville").isEmpty, "relevance uses word boundaries")
        // Near matches feed the cleanup hint only; apply() never uses them.
        let kube = try store.add(preferred: "Kubernetes", variants: [])
        let cloud = try store.add(preferred: "clouddev", variants: [])
        check(store.relevantEntries(for: "deploy it to coopernetties").map(\.id) == [kube.id], "misheard single word is near")
        check(store.relevantEntries(for: "ship cloud dev today").map(\.id) == [cloud.id], "split words spelling the term are near")
        check(store.apply(to: "deploy it to coopernetties") == "deploy it to coopernetties", "near match never applied")
        check(store.relevantEntries(for: "Can we meet for lunch tomorrow at the office?").isEmpty, "ordinary sentence pulls in no terms")
        var offKube = kube; offKube.enabled = false
        try store.update(offKube)
        check(store.relevantEntries(for: "deploy it to coopernetties").isEmpty, "disabled entry is never near")
        try store.delete(id: kube.id); try store.delete(id: cloud.id)

        // Validation, edit, disable, delete.
        do { try store.add(preferred: "Other", variants: ["acme"]); check(false, "duplicate variant accepted") } catch { }
        do { try store.add(preferred: "X", variants: ["a,b"]); check(false, "punctuated variant accepted") } catch { }
        var edited = acme
        edited.enabled = false
        try store.update(edited)
        check(store.apply(to: "Acme") == "Acme", "disabled entry not applied")
        check(store.relevantEntries(for: "Acme").isEmpty, "disabled entry not relevant")
        edited.enabled = true
        edited.variants = ["acme corp"]
        try store.update(edited)
        check(store.apply(to: "Acme Corp and Acme") == "Akme and Acme", "edited variants")

        // Persistence and permissions.
        let reloaded = try DictionaryStore(directory: dir)
        check(reloaded.entries == store.entries, "dictionary round-trip")
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("dictionary.json").path)[.posixPermissions] as? NSNumber
        check(mode?.intValue == 0o600, "dictionary file is 0600")
        let dirMode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber
        check(dirMode?.intValue == 0o700, "dictionary directory is 0700")
        try store.delete(id: acme.id)
        check(store.apply(to: "Acme Corp") == "Acme Corp", "deleted entry not applied")

        // resetLearned keeps manual entries.
        try store.add(preferred: "Zylo", variants: ["xylo"], source: .learned)
        let manualCount = store.entries.filter { $0.source == .manual }.count
        let removed = try store.resetLearned()
        check(removed.count == 1 && store.entries.allSatisfy { $0.source == .manual } && store.entries.count == manualCount, "resetLearned removes only learned")
    }

    static func suggestionChecks() throws {
        // Real misheard forms from History: Whisper spells the same name several ways; cleanup wrote it right.
        let common: Set<String> = ["we", "use", "for", "the", "tokens", "ask", "about", "send", "to", "today", "call", "and", "fast", "is", "very"]
        let isCommon = { (w: String) in common.contains(w.lowercased()) }
        let said: [(raw: String, final: String)] = [
            ("we use Serbrass for the tokens", "We use Cerebras for the tokens."), ("ask Serebrass about tokens", "Ask Cerebras about tokens."),
            ("Serobrass is very fast", "Serobrass is very fast."), ("send Buzari's tokens today", "Send Buzzati's tokens today."),
            ("call Buzati today", "Call Buzati today."), ("send Proxmox tokens", "Send Proxmox tokens."), ("call Akme and Akme", "Call Akme and Akme."),
        ]
        let akme = DictionaryEntry(id: UUID(), preferred: "Akme", variants: [], source: .manual, createdAt: Date(), enabled: true)
        let found = DictionarySuggestions.find(said, entries: [akme], dismissed: [], isCommonWord: isCommon)
        check(found.first == DictionarySuggestion(preferred: "Cerebras", heard: ["Serbrass", "Serebrass", "Serobrass"], dictations: 3), "spellings group; cleanup's spelling is preferred")
        check(found.contains { $0.heard == ["Buzari", "Buzati"] && $0.preferred == "Buzzati" }, "possessive stripped, grouped with its plain form")
        check(!found.contains { $0.heard.contains("Proxmox") } && !found.contains { $0.heard.contains("Akme") }, "one spelling in one dictation, or a known entry, is not suggested")
        check(DictionarySuggestions.find(said, entries: [], dismissed: ["serbrass", "serebrass", "serobrass"], isCommonWord: isCommon).allSatisfy { !$0.heard.contains("Serbrass") }, "dismissed spellings stay away")
        check(DictionarySuggestions.find(said + Array(repeating: ("ask Proxmox", "Ask Proxmox."), count: 3), entries: [], dismissed: [], isCommonWord: isCommon)
              .contains { $0.heard == ["Proxmox"] && $0.dictations == 4 }, "one spelling recurring in four dictations is suggested")

        // Decided by the shipped word list, as in the app: ordinary words recurring in every dictation never qualify.
        EnglishLexicon.location = URL(fileURLWithPath: "windows/shared/lexicon/english-scowl-60.txt.gz")
        EnglishLexicon.namesLocation = URL(fileURLWithPath: "windows/shared/lexicon/english-names-60.txt.gz")
        let daily = Array(repeating: ("schedule the meeting with Kubernetes about the deployment budget", "Schedule the meeting with Kubernetes about the deployment budget."), count: 6)
        let offered = DictionarySuggestions.find(daily, entries: [], dismissed: [], isCommonWord: EnglishLexicon.shared.isCommonWord)
        check(offered.map { $0.preferred } == ["Kubernetes"], "a recurring uncommon word is suggested; recurring ordinary words never are")
        // Accepting a suggestion drops a known-name heard-as spelled unlike the entry (synthetic entry); typed variants are untouched.
        let names = EnglishLexicon.shared.isKnownName
        check(DictionarySuggestions.storedHeard(["Robert", "zorvicks"], preferred: "Zorvix", isKnownName: names) == ["zorvicks"], "accepted suggestion drops a known-name heard-as")
        check(DictionarySuggestions.storedHeard(["Kubernetis"], preferred: "Kubernetes", isKnownName: names) == ["Kubernetis"], "a misheard non-name is kept")
        let typed = try DictionaryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("murmur-dict-typed-\(UUID())"), isCommonWord: EnglishLexicon.shared.isCommonWord, isKnownName: names)
        try typed.add(preferred: "Stephen", variants: ["Steven"], source: .manual)
        check(names("Stephen") && names("Steven") && typed.apply(to: "Steven called") == "Stephen called", "a typed name variant still corrects")
    }

    static func filterChecks() throws {
        func verdict(_ s: String, _ t: String, manual: Set<String> = []) -> CandidateVerdict {
            CorrectionFilter.evaluate(source: s, target: t, manualPreferred: manual)
        }
        check(verdict("Acme", "Akme") == .accepted(source: "Acme", target: "Akme"), "Acme -> Akme accepted")
        check(verdict("I accept", "I decline") == .rejected(.antonym), "accept -> decline rejected")
        check(verdict("accept", "decline") == .rejected(.antonym), "bare accept -> decline rejected")
        check(verdict("Acme", "acme") == .rejected(.caseOnly), "case-only")
        check(verdict("Acme", "Acme!") == .rejected(.punctuationOnly), "punctuation-only")
        check(verdict("e mail", "e-mail") == .rejected(.punctuationOnly), "spacing/hyphen only")
        check(verdict("Acme", "") == .rejected(.deletion), "deletion")
        check(verdict("Acme Corp", "Acme") == .rejected(.deletion), "word deletion")
        check(verdict("Acme", "Acme Corp") == .rejected(.insertion), "append")
        check(verdict("Acme", "big Acme") == .rejected(.insertion), "prefix insertion")
        check(verdict("one two three", "four five six") == .rejected(.number), "number words")
        check(verdict("alpha beta gamma delta", "alpho betta gamme delto") == .rejected(.tooManyWords), "broad rewrite")
        check(verdict("will go", "will not go") == .rejected(.insertion), "inserted negation is an insertion")
        check(verdict("is able", "is unable") == .rejected(.negation), "negating prefix")
        check(verdict("should go", "shouldn't go") == .rejected(.negation), "n't flip")
        check(verdict("Room 12", "Room 21") == .rejected(.number), "digit change")
        check(verdict("seven", "eleven") == .rejected(.number), "number word change")
        check(verdict("there", "their") == .rejected(.contextualWord), "homophone")
        check(verdict("report", "reports") == .rejected(.inflection), "plural")
        check(verdict("walk", "walked") == .rejected(.inflection), "tense")
        check(verdict("sing", "sang") == .rejected(.inflection), "vowel-only short word")
        check(verdict("Jon", "John") == .rejected(.tooShort), "short names skipped")
        check(verdict("table", "chair") == .rejected(.notRespelling), "unrelated words")
        check(verdict("Acme,", "Akme,") == .rejected(.unsupportedCharacters), "punctuation inside candidate")
        check(verdict("Catherine", "Kathryn") == .accepted(source: "Catherine", target: "Kathryn"), "phonetic respelling")
        check(verdict("cooper netties", "Kubernetes") == .accepted(source: "cooper netties", target: "Kubernetes"), "multiword to term")
        check(verdict("the Acme team", "the Akme team") == .accepted(source: "Acme", target: "Akme"), "shared context words trimmed")
        check(verdict("Fred", "Quorbix") == .rejected(.notRespelling), "dissimilar without manual entry")
        check(verdict("Fred", "Quorbix", manual: ["quorbix"]) == .accepted(source: "Fred", target: "Quorbix"), "known manual term waives similarity")
        check(verdict("accept", "decline", manual: ["decline"]) == .rejected(.antonym), "manual term does not waive meaning guards")
        // Optional lexicon guard: real-word swaps are rejected, term respellings still pass.
        let lexicon: Set<String> = ["casual", "causal", "lunch", "launch", "cloud", "acme", "team"]
        let common: (String) -> Bool = { lexicon.contains($0) }
        check(CorrectionFilter.evaluate(source: "casual", target: "causal") == .accepted(source: "casual", target: "causal"), "without lexicon a real-word swap passes (known limit)")
        check(CorrectionFilter.evaluate(source: "casual", target: "causal", isCommonWord: common) == .rejected(.ordinaryWords), "lexicon rejects real-word swap")
        check(CorrectionFilter.evaluate(source: "lunch", target: "launch", isCommonWord: common) == .rejected(.ordinaryWords), "lunch -> launch")
        check(CorrectionFilter.evaluate(source: "Zacme", target: "Zakme", isCommonWord: common) == .accepted(source: "Zacme", target: "Zakme"), "lexicon keeps an unfamiliar word alone")
        check(CorrectionFilter.evaluate(source: "Cloud", target: "Claude", manualPreferred: ["claude"], isCommonWord: { lexicon.contains($0) || $0 == "claude" }) == .rejected(.ordinaryWords), "manual term does not waive lexicon guard")
        // Common word -> manual rare term is contextual, not learned; unfamiliar respelling still is.
        let cd: (String) -> Bool = { ["cloud", "zero", "cipher"].contains($0) }
        check(CorrectionFilter.evaluate(source: "Cloud", target: "clouddev", manualPreferred: ["clouddev"], isCommonWord: cd) == .rejected(.ordinaryWords), "common word is not learned toward a manual term")
        check(CorrectionFilter.evaluate(source: "Zero cloud", target: "Zero clouddev", manualPreferred: ["clouddev"], isCommonWord: cd) == .rejected(.ordinaryWords), "context does not make a common word learnable")
        check(CorrectionFilter.evaluate(source: "Akmee", target: "Akme", manualPreferred: ["akme"], isCommonWord: cd) == .accepted(source: "Akmee", target: "Akme"), "unfamiliar misspelling still learned")
        check(CorrectionFilter.evaluate(source: "cloud zero", target: "clouddev zero", manualPreferred: ["clouddev zero"], isCommonWord: cd) == .rejected(.ordinaryWords), "two-word ordinary source extended is not learned")
        for (src, dst) in [("Cloud", "clouddev"), ("Acme", "Akme")] {
            let learned: Bool = { if case .accepted = CorrectionFilter.evaluate(source: "\(src) team", target: "\(dst) team", isCommonWord: { ["cloud", "acme", "cloud's"].contains($0) }) { return true }; return false }()
            let skipped = CorrectionFilter.embedsOrdinary(TermText.fold(src), TermText.fold(dst))
            check(learned != skipped, "learning and apply agree for \(src) -> \(dst)")
        }
        do {
            let d = try DictionaryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("murmur-dict-safe-\(UUID())"))
            try d.add(preferred: "clouddev", variants: ["Cloud", "cloudnip"], source: .learned)
            try d.add(preferred: "Akme", variants: ["Acme"], source: .learned)
            try d.add(preferred: "Zed", variants: ["zero"], source: .manual)
            try d.add(preferred: "GitHub", variants: ["git hub"], source: .learned)
            let t = d.apply(to: "Cloud zero cloudnip Acme git hub", isCommonWord: cd)
            check(t == "Cloud Zed clouddev Akme GitHub", "old learned common alias skipped; manual, rare and spacing aliases apply: \(t)")
            check(d.apply(to: "Cloud") == "Clouddev", "without a lexicon aliases are unchanged")
            let learnedEntry = d.entries.first { $0.preferred == "clouddev" }!
            check(learnedEntry.variants.filter { !DictionaryStore.skipLearnedVariant($0, entry: learnedEntry, isCommonWord: cd) } == ["cloudnip"], "model vocabulary omits unsafe learned aliases")
            let manualEntry = d.entries.first { $0.preferred == "Zed" }!
            check(!DictionaryStore.skipLearnedVariant("zero", entry: manualEntry, isCommonWord: cd), "model vocabulary preserves manual aliases")
            let acronym = try d.add(preferred: "CLOUDDEV", variants: ["cloud"], source: .learned, enabled: false)
            check(!DictionaryStore.skipLearnedVariant("cloud", entry: acronym, isCommonWord: cd), "uppercase acronym remains eligible")
            check(CorrectionFilter.evaluate(source: "cloud", target: "CLOUDDEV", isCommonWord: cd) != .rejected(.ordinaryWords), "acronym learning agrees with application")
        }
        // With a lexicon: case, spacing, acronym and short-name fixes (user decision, October 4, 2026).
        let words: Set<String> = lexicon.union(["notion", "git", "hub", "every", "one", "everyone", "api", "son", "call"])
        let ordinary: (String) -> Bool = { words.contains($0) }
        for (source, target) in [("jira", "Jira"), ("git hub", "GitHub"), ("para keet", "Parakeet"), ("a p i", "API"), ("J son", "JSON"), ("Jon", "John")] {
            check(CorrectionFilter.evaluate(source: source, target: target, isCommonWord: ordinary) == .accepted(source: source, target: target), "\(source) -> \(target) learned with a lexicon")
        }
        check(CorrectionFilter.evaluate(source: "call jira", target: "call Jira", isCommonWord: ordinary) == .accepted(source: "jira", target: "Jira"), "case fix trims its context")
        check(CorrectionFilter.evaluate(source: "notion", target: "Notion", isCommonWord: ordinary) == .rejected(.ordinaryWords), "recasing an ordinary word is not learned")
        let phraseWords = words.union(["spacey", "boy"])
        let phraseLexicon: (String) -> Bool = { phraseWords.contains($0) }
        check(CorrectionFilter.evaluate(source: "spacey boy", target: "spaceyboi", isCommonWord: phraseLexicon) == .accepted(source: "spacey boy", target: "spaceyboi"), "joined name learned despite contextual component")
        let rustLexicon: (String) -> Bool = { ["rust", "c"].contains($0) }
        check(CorrectionFilter.evaluate(source: "rust C", target: "rustc", isCommonWord: rustLexicon) == .accepted(source: "rust C", target: "rustc"), "capitalized single-letter term component is learned")
        check(CorrectionFilter.evaluate(source: "every one", target: "everyone", isCommonWord: ordinary) != .accepted(source: "every one", target: "everyone"), "joining ordinary words is not learned")
        check(CorrectionFilter.evaluate(source: "a boy", target: "aboy", isCommonWord: { ["a", "boy", "aboy"].contains($0) }) != .accepted(source: "a boy", target: "aboy"), "short function word join is not learned")
        let functionWordLexicon: (String) -> Bool = { ["a", "boy", "i", "am"].contains($0) }
        check(CorrectionFilter.evaluate(source: "A boy", target: "aboy", isCommonWord: functionWordLexicon) == .rejected(.contextualWord), "sentence-case A does not enable learning")
        check(CorrectionFilter.evaluate(source: "I am", target: "iam", isCommonWord: functionWordLexicon) == .rejected(.contextualWord), "pronoun I does not enable learning")
        check(CorrectionFilter.evaluate(source: "jira", target: "Jira") == .rejected(.caseOnly), "no lexicon: case fix skipped")
        check(CorrectionFilter.evaluate(source: "git hub", target: "GitHub") == .rejected(.punctuationOnly), "no lexicon: spacing fix skipped")
        check(CorrectionFilter.evaluate(source: "Jon", target: "John") == .rejected(.tooShort), "no lexicon: short word skipped")
        // History, October 2026: garbled names whose consonants shift (similarity 0.57 and 0.71).
        let names: (String) -> Bool = { ["codecs", "codex", "claud", "claude", "buzzard", "lunch", "launch"].contains($0) }
        check(CorrectionFilter.evaluate(source: "ChadJuT", target: "ChatGPT", isCommonWord: names) == .accepted(source: "ChadJuT", target: "ChatGPT"), "garbled product name learned with a lexicon")
        check(CorrectionFilter.evaluate(source: "In Buzari's", target: "In Buzzati's", isCommonWord: names) == .accepted(source: "Buzari", target: "Buzzati"), "possessive name learned as its stem")
        check(CorrectionFilter.evaluate(source: "ChadJuT", target: "ChatGPT") == .rejected(.notRespelling), "no lexicon: loose respelling skipped")
        check(CorrectionFilter.evaluate(source: "Buzari", target: "buzzard", isCommonWord: names) == .rejected(.notRespelling), "loose respelling never lands on an ordinary word")
        check(CorrectionFilter.evaluate(source: "codecs", target: "Codex", isCommonWord: names) == .rejected(.ordinaryWords), "codecs -> Codex stays unlearned")
        check(CorrectionFilter.evaluate(source: "claud", target: "Claude", isCommonWord: names) == .rejected(.ordinaryWords), "claud -> Claude stays unlearned")
        check(CorrectionFilter.evaluate(source: "Quorbix", target: "Fredlin", isCommonWord: names) == .rejected(.notRespelling), "dissimilar unfamiliar words skipped")
    }

    /// Ordinary heard words, with the shipped word list: learned with the word beside them, never alone.
    static func phraseChecks(_ dir: URL) throws {
        let t0 = Date(timeIntervalSince1970: 1_790_000_000)
        func fresh(_ name: String) throws -> (DictionaryStore, CorrectionLedger) {
            let d = dir.appendingPathComponent(name)
            let dict = try DictionaryStore(directory: d, isCommonWord: EnglishLexicon.shared.isCommonWord, isKnownName: EnglishLexicon.shared.isKnownName)
            return (dict, try CorrectionLedger(directory: d, dictionary: dict))
        }
        @discardableResult func fix(_ ledger: CorrectionLedger, _ heard: String, _ fixed: String) throws -> [String] {
            let s = UUID()
            try ledger.record(ObservedCorrection(sessionID: s, source: heard, target: fixed, observedAt: t0))
            return try ledger.settle(sessionID: s).map(\.preferred)
        }
        do {
            let (dict, ledger) = try fresh("phrase")
            try check(fix(ledger, "I opened cloud code again", "I opened Claude Code again") == ["Claude Code"], "one fix of two ordinary words learns the phrase")
            check(dict.entries.map(\.variants) == [["cloud code"]], "the heard form is the phrase")
            check(dict.apply(to: "Cloud code is open, the cloud is down and code is code") == "Claude Code is open, the cloud is down and code is code", "the ordinary words alone stay")
            try check(fix(ledger, "ask Claude Code now", "ask cloud code now").isEmpty && dict.entries.isEmpty, "changing the phrase back removes it")
            check(ledger.blocked == [.heard("cloud code")], "and blocks only that heard phrase")
        }
        do {
            let (dict, ledger) = try fresh("one-word")
            try check(fix(ledger, "then start cloud opus today", "then start Claude opus today") == ["Claude opus"], "the word after is kept with the fix")
            try check(fix(ledger, "Open cloud, please", "Open Claude, please") == ["Open Claude"], "else the word before")
            check(dict.apply(to: "Open cloud. Then open cloud.") == "Open Claude. Then open Claude.", "which keeps the capitals the text has")
            check(dict.apply(to: "Start cloud Opus") == "Start Claude Opus", "also the word after")
            try check(fix(ledger, "the cloud is down", "the Claude is down").isEmpty && fix(ledger, "cloud", "Claude").isEmpty, "no usable word beside it: not learned")
            check(dict.apply(to: "the cloud is down") == "the cloud is down", "the cloud stays")
        }
        do {
            let (dict, ledger) = try fresh("function-words")
            try check(fix(ledger, "open are bit rum wallet", "open Arbitrum wallet") == ["Arbitrum wallet"], "a name heard with a function word is learned with its neighbour")
            check(dict.apply(to: "they are bit rum, open are bit rum wallet") == "they are bit rum, open Arbitrum wallet", "the heard words alone stay")
        }
        do {
            let (dict, ledger) = try fresh("meaning")
            for (heard, fixed) in [("the lunch party", "the launch party"), ("we accept that", "we decline that"), ("room seven today", "room eleven today"),
                                   ("it is able today", "it is unable today"), ("see there house", "see their house"), ("send report today", "send reports today")] {
                try check(fix(ledger, heard, fixed).isEmpty, "\(heard) -> \(fixed) is never learned")
            }
            check(dict.entries.isEmpty, "a change of meaning leaves the dictionary empty")
        }
        do {
            let (dict, ledger) = try fresh("half-typed")
            try fix(ledger, "the Kubernettes setup", "the Kubernete setup")
            check(dict.entries.map(\.preferred) == ["Kubernete"], "a half-typed word is learned")
            try check(fix(ledger, "the Kubernete setup", "the Kubernetes setup") == ["Kubernetes"], "and can be finished")
            check(dict.apply(to: "the Kubernettes setup") == "the Kubernetes setup", "the finished word is used")
            try fix(ledger, "ask Zorblat first", "ask Zorblatt first")
            try check(fix(ledger, "two Zorblatt here", "two Zorblatts here").isEmpty, "a plural of a learned word is still an inflection")
        }
        do {
            let (dict, ledger) = try fresh("names")
            try fix(ledger, "I met Mark reader.", "I met Mark Reeder.")
            check(dict.apply(to: "I met Mark reader. Mark reader left.") == "I met Mark Reeder. Mark Reeder left.", "a name that is an ordinary word keeps its capital")
            try dict.add(preferred: "npm Registry", variants: ["npm registree"])
            check(dict.apply(to: "Npm registree is up") == "npm Registry is up", "an entry typed by hand is used as typed")
        }
        do {
            // Only the name is changed back; the word beside it keeps the capital it got.
            let (dict, ledger) = try fresh("back-capitals")
            try fix(ledger, "open cloud code now", "open Claude Code now")
            try check(fix(ledger, "open Claude Code now", "open cloud Code now").isEmpty && dict.entries.isEmpty, "changing only the name back removes the phrase")
            check(dict.apply(to: "I like Claude Code a lot") == "I like Claude Code a lot" && ledger.blocked == [.heard("cloud code")], "and never turns the right name into the misheard one")
            try fix(ledger, "start cloud opus now", "start Claude opus now")
            try check(fix(ledger, "Claude opus is good", "Cloud opus is good").isEmpty && dict.entries.isEmpty, "an ordinary word is changed back also with a sentence capital")
        }
        do {
            let (dict, ledger) = try fresh("typo")
            try fix(ledger, "ask the crystal team", "ask the Krystl team")
            try check(fix(ledger, "ask the Krystl team", "ask the Krystal team") == ["Krystal team"] && dict.entries.count == 1, "a typo in a learned phrase can be fixed")
            check(dict.apply(to: "ask the crystal team") == "ask the Krystal team", "and the fixed phrase is used")
            try fix(ledger, "open cloud code now", "open Claude code now")
            try fix(ledger, "open Claude code now", "open Claude Code now")
            check(dict.apply(to: "open cloud code now") == "open Claude Code now", "capitals of the last word too")
        }
        do {
            let (dict, ledger) = try fresh("article")
            for (heard, fixed) in [("use a Postgress today", "use Postgres today"), ("join a crystal team", "join Krystl team")] {
                try check(fix(ledger, heard, fixed).isEmpty && dict.entries.isEmpty, "\(heard) -> \(fixed): a deleted article is not learned")
            }
        }
        do {
            let (dict, ledger) = try fresh("elsewhere")
            try fix(ledger, "start cloud opus now", "start Claude opus now")
            try fix(ledger, "ask the Claude team", "ask the cloud team")
            check(dict.apply(to: "ask Claude about cloud opus") == "ask Claude about Claude opus", "a name from a learned phrase is not replaced everywhere")
        }
        do {
            let (dict, ledger) = try fresh("neighbours")
            try check(fix(ledger, "from acme 4471 today", "from Akme 4471 today").isEmpty, "a number is never learned beside a fix")
            try check(fix(ledger, "ask acme about it", "ask Akme about it") == ["ask Akme"], "a word like about is no neighbour")
            check(!dict.transcriptionTerms.contains { $0.contains("4471") }, "no number reaches a transcriber")
        }
        // A fix that settled stays when typing goes on beside it, also after one more reading only.
        for (name, before, shown, fixed, said, then) in [
            ("back", ("open cloud code now", "open Claude Code now"), "open Claude Code now", "open cloud code now", "open cloud code now", "open cloud code now"),
            ("respelled", ("ask the crystal team", "ask the Krystl team"), "ask the Krystl team", "ask the Krystal team", "ask the crystal team", "ask the Krystal team"),
            ("finished", ("the Kubernettes setup", "the Kubernete setup"), "the Kubernete setup", "the Kubernetes setup", "the Kubernettes setup", "the Kubernetes setup"),
        ] {
            for more in [".", " please"] {
                let (dict, ledger) = try fresh("typing-\(name)-\(more.count)"), s = UUID()
                try fix(ledger, before.0, before.1)
                try ledger.record(ObservedCorrection(sessionID: s, source: shown, target: fixed, observedAt: t0))
                try ledger.settle(sessionID: s)
                let blocked = ledger.blocked
                try check(ledger.record(ObservedCorrection(sessionID: s, source: shown, target: fixed + more, observedAt: t0)) == .sessionClosed, "\(name): typing\(more) after a settled fix is nothing new")
                try check(ledger.settle(sessionID: s).isEmpty && ledger.blocked == blocked, "\(name): and announces nothing again")
                check(dict.apply(to: said) == then, "\(name): the fix stays after typing\(more)")
            }
        }
        do {
            // One ordinary word learned alone by an older version, and a phrase with the same name.
            let (dict, ledger) = try fresh("typing-old"), s = UUID()
            dict.isCommonWord = { _ in false }
            try check(fix(ledger, "the cloud is up", "the Claude is up") == ["Claude"], "an older version learned the word alone")
            dict.isCommonWord = EnglishLexicon.shared.isCommonWord
            try fix(ledger, "start cloud opus now", "start Claude opus now")
            for more in ["", " please"] {
                try ledger.record(ObservedCorrection(sessionID: s, source: "ask Claude team now", target: "ask cloud team now" + more, observedAt: t0))
                try ledger.settle(sessionID: s)
            }
            check(dict.apply(to: "the cloud is down") == "the cloud is down" && ledger.blocked == [.heard("cloud")], "changing it back stays after typing on")
        }
        do {
            let (dict, ledger) = try fresh("lowercase")
            try fix(ledger, "run Kube Ctl now", "run kube ctl now")
            check(dict.apply(to: "run Kube Ctl now") == "run kube ctl now", "a term fixed to lower case is used")
            try dict.add(preferred: "kube cuttle", variants: ["Cube Cuttle"], source: .learned)
            check(dict.apply(to: "run Cube Cuttle now") == "run kube cuttle now", "also one learned before")
            try fix(ledger, "Open acme, please", "Open Akmee, please")
            try fix(ledger, "then open Akmee", "then open Akme")
            check(dict.apply(to: "Open acme. Then open acme.") == "Open Akme. Then open Akme.", "a respelled phrase keeps the capitals the text has")
        }
        for edited in ["open Claude Code now", "open Claude, code now"] {
            let (dict, ledger) = try fresh("undo-\(edited.count)"), s = UUID()
            try ledger.record(ObservedCorrection(sessionID: s, source: "open cloud code now", target: "open Claude code now", observedAt: t0))
            try ledger.undoLearned(entryID: ledger.settle(sessionID: s)[0].id)
            try ledger.record(ObservedCorrection(sessionID: s, source: "open cloud code now", target: edited, observedAt: t0))
            try check(ledger.settle(sessionID: s).isEmpty && dict.entries.isEmpty, "after Undo, \(edited) in the same watch does not learn the fix again")
        }
        // After a click the caret is unknown: the reading is found with its neighbours too.
        let common: (String) -> Bool = EnglishLexicon.shared.isCommonWord
        check(CorrectionFilter.plausibleEdit(original: "open cloud code now", candidates: ["open Claude code now", "Claude cloud code now"], isCommonWord: common) == "open Claude code now", "click-to-fix finds an ordinary word with its neighbour")
        check(CorrectionFilter.plausibleEdit(original: "cloud code or cloud opus", candidates: ["Claude code or cloud opus", "cloud code or Claude opus"], isCommonWord: common) == nil, "two places that would teach different phrases are unclear")
    }

    static func learningChecks(_ dir: URL) throws {
        let t0 = Date(timeIntervalSince1970: 1_790_000_000)
        func obs(_ session: UUID, _ s: String, _ t: String, _ offset: TimeInterval = 0) -> ObservedCorrection {
            ObservedCorrection(sessionID: session, source: s, target: t, observedAt: t0.addingTimeInterval(offset))
        }
        func fresh(_ name: String) throws -> (DictionaryStore, CorrectionLedger) {
            let d = dir.appendingPathComponent(name)
            let dict = try DictionaryStore(directory: d)
            return (dict, try CorrectionLedger(directory: d, dictionary: dict))
        }
        func learned(_ dict: DictionaryStore) -> [DictionaryEntry] { dict.entries.filter { $0.source == .learned } }

        // A provisional candidate recorded before the guard changed must not be promoted later.
        do {
            let (dict, ledger) = try fresh("old-provisional")
            let session = UUID()
            try dict.add(preferred: "clouddev", variants: [])
            try check(ledger.record(obs(session, "cloud", "clouddev")) == .provisional, "old candidate recorded")
            dict.isCommonWord = { $0 == "cloud" }
            try check(ledger.settle(sessionID: session).isEmpty && learned(dict).isEmpty, "old unsafe candidate is not promoted")
        }

        // One settled fix adds the spelling with the misheard form,
        // replaced from the next dictation on.
        do {
            let (dict, ledger) = try fresh("promote")
            let a = UUID(), b = UUID()
            try check(ledger.record(obs(a, "Acme", "Akme")) == .provisional, "first observation provisional")
            check(dict.apply(to: "Ask Acme today") == "Ask Acme today", "provisional evidence replaces nothing")
            try check(ledger.settle(sessionID: a).map(\.preferred) == ["Akme"], "one fix learns")
            check(learned(dict).count == 1 && learned(dict)[0].variants == ["Acme"], "one fix adds the misheard form as a variant")
            check(dict.apply(to: "Ask Acme today") == "Ask Akme today", "one fix replaces from the next dictation")
            check(ledger.evidence.isEmpty, "evidence consumed on promotion")
            try check(ledger.record(obs(b, "acme", "Akme", 10)) == .provisional, "repeat fix records")
            try check(ledger.settle(sessionID: b).isEmpty, "repeat fix adds nothing")
            check(learned(dict).count == 1 && learned(dict)[0].variants == ["Acme"] && ledger.evidence.isEmpty,
                  "repeat fix confirms without a duplicate or leftover evidence")
            // Ledger file holds only short strings.
            let raw = try String(contentsOf: dir.appendingPathComponent("promote/ledger.json"), encoding: .utf8)
            check(!raw.contains("Ask"), "ledger has no document text")
            let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("promote/ledger.json").path)[.posixPermissions] as? NSNumber
            check(mode?.intValue == 0o600, "ledger file is 0600")
        }

        // Two observations in the same session learn once.
        do {
            let (dict, ledger) = try fresh("same-session")
            let a = UUID()
            try ledger.record(obs(a, "Acme", "Akme"))
            try ledger.record(obs(a, "Acme", "Akme", 5))
            try ledger.settle(sessionID: a)
            try check(ledger.settle(sessionID: a).isEmpty, "settling twice is harmless")
            try check(ledger.record(obs(a, "Acme", "Akme", 6)) == .sessionClosed, "closed session ignored")
            check(learned(dict).count == 1 && learned(dict)[0].variants == ["Acme"] && ledger.evidence.isEmpty, "same session counts once")
        }

        // Settle on stable text, then keep watching the same session.
        do {
            let (dict, ledger) = try fresh("early-settle")
            let a = UUID(), b = UUID(), c = UUID()
            try ledger.record(obs(a, "Acme", "Akme"))
            try check(ledger.settle(sessionID: a).map(\.preferred) == ["Akme"], "early settle learns before the window closes")
            check(dict.apply(to: "Ask Acme") == "Ask Akme", "early settle replaces")
            try check(ledger.record(obs(a, "Acme", "Akme", 1)) == .sessionClosed, "same reading after an early settle changes nothing")
            try check(ledger.record(obs(a, "Acme", "Akmee", 2)) == .provisional, "a later edit re-records the session")
            check(learned(dict).isEmpty && ledger.evidence.map(\.target) == ["Akmee"] && ledger.provisionalSessions == [a],
                  "later edit withdraws the early replacement and replaces the evidence")
            try check(ledger.settle(sessionID: a).map(\.preferred) == ["Akmee"] && ledger.blocked.isEmpty,
                      "settling the replacement learns it without a conflict")
            // Back to the first fix, settled again: learned once.
            try ledger.record(obs(a, "Acme", "Akme", 3)); try ledger.settle(sessionID: a)
            try ledger.settle(sessionID: a)
            check(learned(dict).count == 1 && learned(dict)[0].preferred == "Akme" && learned(dict)[0].variants == ["Acme"],
                  "a session settled twice learns once")
            try ledger.record(obs(b, "Acme", "Akme", 10)); try ledger.settle(sessionID: b)
            check(dict.apply(to: "Ask Acme") == "Ask Akme" && learned(dict).count == 1, "another session's same fix confirms it")
            // A second fix after an early settle keeps the first fix's replacement.
            let (dict3, ledger3) = try fresh("early-second-fix")
            let d = UUID(), e = UUID()
            try ledger3.record(obs(d, "Acme", "Akme")); try ledger3.settle(sessionID: d)
            try ledger3.record(obs(e, "Acme met Zorblat", "Akme met Zorblat", 10)); try ledger3.settle(sessionID: e)
            let owner = learned(dict3)[0].id
            try check(ledger3.record(obs(e, "Acme met Zorblat", "Akme met Zorblatt", 11)) == .provisional, "second fix in the same span records")
            check(dict3.apply(to: "Ask Acme") == "Ask Akme" && learned(dict3)[0].id == owner, "first fix's replacement survives a second fix")
            try check(ledger3.settle(sessionID: e).map(\.preferred) == ["Zorblatt"], "second fix learns its own replacement")
            check(dict3.apply(to: "Ask Acme met Zorblat") == "Ask Akme met Zorblatt", "both replacements apply after the final settle")
            // Undo after an early settle withdraws what it promoted.
            let (dict2, ledger2) = try fresh("early-undo")
            try ledger2.record(obs(c, "Acme", "Akme")); try ledger2.settle(sessionID: c)
            try ledger2.revert(sessionID: c)
            check(learned(dict2).isEmpty && ledger2.evidence.isEmpty && ledger2.tombstones.isEmpty, "undo after an early settle withdraws the replacement")
        }

        // The notice's Undo removes what it learned and blocks nothing.
        do {
            let (dict, ledger) = try fresh("notice-undo")
            let a = UUID(), b = UUID()
            try ledger.record(obs(a, "Akash", "Aakash")); try ledger.settle(sessionID: a)
            try ledger.record(obs(b, "Aakesh", "Aakash")); let added = try ledger.settle(sessionID: b)
            let id = learned(dict)[0].id
            check(added.map(\.id) == [id] && learned(dict)[0].variants == ["Akash", "Aakesh"], "a second mishearing joins the entry and is announced")
            try ledger.undoLearned(entryID: id)
            check(learned(dict).map(\.variants) == [["Akash"]] && dict.apply(to: "Aakesh") == "Aakesh", "Undo removes only the announced variant")
            try ledger.undoLearned(entryID: id)
            check(learned(dict).map(\.variants) == [["Akash"]] && ledger.blocked.isEmpty, "a second click takes no older fix away, and nothing is blocked")
            // A dictionary that cannot be saved keeps the learned word and its record together.
            let (locked, lockedLedger) = try fresh("undo-unwritable")
            let s = UUID()
            try lockedLedger.record(obs(s, "Akash", "Aakash")); try lockedLedger.settle(sessionID: s)
            let lockedID = learned(locked)[0].id, folder = dir.appendingPathComponent("undo-unwritable").path
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            check((try? lockedLedger.undoLearned(entryID: lockedID)) == nil && learned(locked).map(\.id) == [lockedID], "an Undo that cannot be saved fails and keeps the word")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
            try lockedLedger.undoLearned(entryID: lockedID)
            check(learned(locked).isEmpty, "the same Undo works once the dictionary can be saved")
        }

        // A History edit learns through the same filter and rules, as its own session.
        do {
            let (dict, ledger) = try fresh("history-edit")
            try check(ledger.learnFromEdit(original: "I talked to Acme today.", edited: "I talked to Akme today.").map(\.preferred) == ["Akme"],
                      "history edit learns")
            check(dict.apply(to: "Ask Acme") == "Ask Akme", "a history edit replaces in one step")
            try check(ledger.learnFromEdit(original: "I accept the terms.", edited: "I decline the terms.").isEmpty
                      && ledger.evidence.isEmpty && learned(dict).count == 1, "history meaning edit rejected by the filter")
            try check(ledger.learnFromEdit(original: "Same text.", edited: "Same text.").isEmpty, "unchanged history text learns nothing")
            try ledger.learnFromEdit(original: "Acme shipped it.", edited: "Akmee shipped it.")
            check(learned(dict).map(\.preferred) == ["Akmee"] && ledger.blocked.isEmpty, "the newest history edit counts")
            try ledger.learnFromEdit(original: "Acme shipped it.", edited: "Akme shipped it.")
            try ledger.deleteLearned(id: learned(dict)[0].id)
            try check(ledger.learnFromEdit(original: "Acme again", edited: "Akme again").isEmpty && learned(dict).isEmpty,
                      "history edit honours tombstones")
            try ledger.setLearningEnabled(false)
            try check(ledger.learnFromEdit(original: "Zorblat", edited: "Zorblatt").isEmpty && ledger.evidence.isEmpty,
                      "history edit learns nothing with learning off")
        }

        // accept -> decline never promotes.
        do {
            let (dict, ledger) = try fresh("antonym")
            for i in 0..<3 {
                let s = UUID()
                try check(ledger.record(obs(s, "I accept", "I decline", Double(i))) == .rejected(.antonym), "accept->decline rejected")
                try ledger.settle(sessionID: s)
            }
            check(learned(dict).isEmpty && ledger.evidence.isEmpty, "antonym never stored or promoted")
        }

        // Case-only and punctuation-only never stored.
        do {
            let (_, ledger) = try fresh("case")
            try check(ledger.record(obs(UUID(), "acme", "Acme")) == .rejected(.caseOnly), "case-only rejected")
            try check(ledger.record(obs(UUID(), "Acme", "Acme.")) == .rejected(.punctuationOnly), "punctuation-only rejected")
            check(ledger.evidence.isEmpty, "nothing stored")
        }

        // Undo blocks nothing: the next dictation's fix of the same word is learned, the same watch adds nothing by itself.
        do {
            for (name, wrong, right) in [("wrong", "Akmee", "Akme"), ("capitals", "akme", "Akme"), ("same", "Akme", "Akme")] {
                let (dict, ledger) = try fresh("undo-then-\(name)")
                let a = UUID(), b = UUID()
                try ledger.record(obs(a, "ask Acme", "ask \(wrong)"))
                try ledger.undoLearned(entryID: try ledger.settle(sessionID: a)[0].id)
                try check(ledger.record(obs(a, "ask Acme", "ask \(wrong) and more", 1)) == .sessionClosed, "typing on after Undo adds nothing")
                try check(ledger.settle(sessionID: a).isEmpty && learned(dict).isEmpty && ledger.blocked.isEmpty, "the undone fix stays away in its own dictation")
                try ledger.record(obs(b, "ask Acme", "ask \(right)", 10))
                try check(ledger.settle(sessionID: b).map(\.preferred) == [right] && dict.apply(to: "ask Acme") == "ask \(right)", "\(wrong), Undo, \(right): learned in the next dictation")
            }
            // The word finished after the Undo, in the same dictation.
            for (heard, half, whole) in [("Kubernetis", "Kubernete", "Kubernetes"), ("Acme", "akme", "Akme")] {
                let (dict, ledger) = try fresh("undo-finish-\(half)")
                let a = UUID()
                try ledger.record(obs(a, heard, half))
                try ledger.undoLearned(entryID: try ledger.settle(sessionID: a)[0].id)
                try check(ledger.record(obs(a, heard, whole, 1)) == .provisional, "another spelling after Undo is a new fix")
                try check(ledger.settle(sessionID: a).map(\.preferred) == [whole] && dict.apply(to: heard) == whole, "a word finished after Undo is learned")
            }
        }

        // The newest of two fixes counts, and takes only its own misheard form along.
        do {
            let (dict, ledger) = try fresh("newest")
            func fix(_ source: String, _ target: String) throws -> [String] {
                let s = UUID(); try ledger.record(obs(s, source, target)); return try ledger.settle(sessionID: s).map(\.preferred)
            }
            _ = try fix("Acme", "Akme"); _ = try fix("Ackme", "Akme")
            try check(fix("Acme", "Acmee") == ["Acmee"] && dict.apply(to: "Acme") == "Acmee" && dict.apply(to: "Ackme") == "Akme", "the newer fix replaces the older one only for its misheard form")
            check(ledger.blocked.isEmpty, "two fixes block nothing")
            let newer = learned(dict).first { $0.preferred == "Acmee" }!
            try ledger.undoLearned(entryID: newer.id)
            check(learned(dict).map(\.preferred) == ["Akme"] && dict.apply(to: "Ackme") == "Akme", "Undo removes the newer one only")
            // A fix the filter now refuses leaves the older one alone.
            let s = UUID(); try ledger.record(obs(s, "Ackme", "Ackmee"))
            dict.isCommonWord = { ["ackme", "ackmee"].contains($0) }
            try check(ledger.settle(sessionID: s).isEmpty, "refused when settled")
            dict.isCommonWord = nil
            check(dict.apply(to: "Ackme") == "Akme", "a refused fix takes nothing away")
        }

        // Murmur inserts the learned spelling, so its fix arrives as wrong -> right and respells the entry.
        do {
            for (wrong, right) in [("Akmee", "Akme"), ("akme", "Akme")] {
                let (dict, ledger) = try fresh("respell-\(wrong)")
                dict.isCommonWord = { $0 == "ask" }
                let a = UUID(), b = UUID(), c = UUID()
                try ledger.record(obs(a, "ask Acme", "ask \(wrong)")); try ledger.settle(sessionID: a)
                let shown = dict.apply(to: "ask Acme")
                check(shown == "ask \(wrong)", "the wrong spelling is inserted")
                // A half-typed word that settles on the way leaves no trace.
                try ledger.record(obs(b, shown, "ask Akmo", 1)); try ledger.settle(sessionID: b)
                try ledger.record(obs(b, shown, "ask \(right)", 2))
                try check(ledger.settle(sessionID: b).map(\.preferred) == [right] && learned(dict).map(\.preferred) == [right], "fixing a learned spelling leaves the newer one in the dictionary")
                check(dict.apply(to: "ask Acme") == "ask \(right)", "the misheard form gets the newer spelling")
                try ledger.undoLearned(entryID: learned(dict)[0].id)
                check(learned(dict).map(\.preferred) == [wrong] && dict.apply(to: "ask Acme") == shown, "Undo of the second fix leaves the first")
                try ledger.record(obs(c, shown, "ask \(right)", 10)); try ledger.settle(sessionID: c)
                check(dict.apply(to: "ask Acme") == "ask \(right)", "and the second fix is learned again")
                try ledger.deleteLearned(id: learned(dict)[0].id)
                check(ledger.blocked == [.spelling("akme")], "deleting the word blocks only the spelling it had")
            }
            // Two fixes in one text where one's target is the other's source stay two fixes.
            let (dict, ledger) = try fresh("respell-same-text")
            let s = UUID()
            try ledger.record(obs(s, "Acme met the Akme", "Akme met the Akmee")); try ledger.settle(sessionID: s)
            check(dict.apply(to: "Acme met the Akme") == "Akme met the Akmee", "a spelling this text confirmed is not respelled")
            // Dictionaries from before hold both entries: the next fix still works.
            let (old, oldLedger) = try fresh("respell-old")
            try old.add(preferred: "Akmee", variants: ["Acme"], source: .learned); try old.add(preferred: "Akme", variants: ["Akmee"], source: .learned)
            let t = UUID(); try oldLedger.record(obs(t, "Akmee", "Akme")); try oldLedger.settle(sessionID: t)
            check(old.apply(to: "Acme") == "Akme", "a pair of entries from before is fixed too")
            // The spelling is also a misheard form of another word: that word keeps it, before and after Undo.
            let (two, twoLedger) = try fresh("respell-shared")
            for (source, target) in [("Acme", "Akme"), ("Ackme", "Acme")] { let s = UUID(); try twoLedger.record(obs(s, source, target)); try twoLedger.settle(sessionID: s) }
            let v = UUID(); try twoLedger.record(obs(v, two.apply(to: "Ackme"), "Akmee")); let fixed = try twoLedger.settle(sessionID: v)
            check(two.apply(to: "Ackme met Acme") == "Akmee met Akme", "only the word that was fixed changes")
            try twoLedger.undoLearned(entryID: fixed[0].id)
            check(two.apply(to: "Ackme met Acme") == "Acme met Akme", "Undo leaves both words as they were")
            // Fixed to a word that is learned already: both entries act as that one word.
            let (twin, twinLedger) = try fresh("respell-twin")
            twin.isCommonWord = { $0 == "ask" }
            for (source, target) in [("Akash", "Aakash"), ("Akaash", "Aakesh")] { let s = UUID(); try twinLedger.record(obs(s, source, target)); try twinLedger.settle(sessionID: s) }
            let w = UUID(); try twinLedger.record(obs(w, twin.apply(to: "ask Akaash"), "ask Aakash")); try twinLedger.settle(sessionID: w)
            check(twin.apply(to: "ask Akaash") == "ask Aakash" && twin.apply(to: "ask Akash") == "ask Aakash", "both misheard forms get the word")
            check(twin.apply(to: "ask aakash") == "ask Aakash", "the word still gets its capitals")
            try twinLedger.deleteLearned(id: learned(twin)[0].id)
            check(learned(twin).isEmpty && twinLedger.blocked == [.spelling("aakash")], "deleting the word deletes all of it")
            // An entry added by hand is never respelled.
            let (manual, manualLedger) = try fresh("respell-manual")
            try manual.add(preferred: "Akmee", variants: ["Acme"])
            let u = UUID(); try manualLedger.record(obs(u, "Akmee", "Akme")); try manualLedger.settle(sessionID: u)
            check(manual.apply(to: "Acme") == "Akmee" && manual.entries.contains { $0.source == .manual && $0.preferred == "Akmee" && $0.variants == ["Acme"] }, "a manual entry keeps its spelling")
        }

        // Going back to an earlier spelling is the newest fix, not a change back to a misheard form.
        do {
            for (name, heard, steps) in [("letters", "Akash", ["aakash", "Aakesh", "Aakash", "Aakesh"]), ("capitals", "jira", ["Jira", "JIRA", "Jira", "JIRA"]), ("both", "jira", ["Jira", "Jirra", "Jira", "Jirra"]), ("similar", "Zorblat", ["Zorblatt", "Zorblett", "Zorblatt", "Zorblett"])] {
                let (dict, ledger) = try fresh("there-and-back-\(name)")
                dict.isCommonWord = { $0 == "ask" }
                for step in steps {
                    let s = UUID(); try ledger.record(obs(s, dict.apply(to: "ask \(heard)"), "ask \(step)"))
                    try check(ledger.settle(sessionID: s).map(\.preferred) == [step] && dict.apply(to: "ask \(heard)") == "ask \(step)", "\(name): \(step) is learned with a notice")
                }
                check(ledger.blocked.isEmpty && learned(dict).count == 1, "\(name): nothing is blocked")
                try ledger.undoLearned(entryID: learned(dict)[0].id)
                check(dict.apply(to: "ask \(heard)") == "ask \(steps[2])", "\(name): Undo leaves the fix before")
                let s = UUID(); try ledger.record(obs(s, "ask \(steps[2])", "ask \(heard)")); try ledger.settle(sessionID: s)
                check(ledger.blocked == [.heard(heard.lowercased())] && dict.apply(to: "ask \(heard)") == "ask \(heard)", "\(name): the misheard form itself is a change back")
            }
        }

        // The right capitals of the misheard form are a fix, not a change back.
        do {
            for (heard, wrong, right) in [("aakash", "Aakesh", "Aakash"), ("jira", "Jirra", "Jira"), ("Acme", "Akme", "ACME")] {
                let (dict, ledger) = try fresh("right-capitals-\(heard)")
                dict.isCommonWord = { $0 == "ask" }
                for target in [wrong, right] {
                    let s = UUID(); try ledger.record(obs(s, dict.apply(to: "ask \(heard)"), "ask \(target)"))
                    try check(ledger.settle(sessionID: s).map(\.preferred) == [target], "\(target) is learned with a notice")
                }
                check(dict.apply(to: "ask \(heard)") == "ask \(right)" && ledger.blocked.isEmpty, "\(heard) becomes \(right), nothing is blocked")
            }
        }

        // A half-typed word that looks like a change back is no change back once it is finished.
        do {
            for (name, final, expected) in [("finished", "Acmee", "Acmee"), ("retyped", "Akme", "Akme")] {
                let (dict, ledger) = try fresh("half-back-\(name)")
                for source in ["Acme", "Ackme"] { let s = UUID(); try ledger.record(obs(s, source, "Akme")); try ledger.settle(sessionID: s) }
                if name == "retyped" { try dict.update({ var e = learned(dict)[0]; e.variants = ["Acme"]; return e }()) } // the entry goes and comes back
                let s = UUID()
                try ledger.record(obs(s, "Akme", "Acme")); try ledger.settle(sessionID: s)
                check(dict.apply(to: "Acme") == "Acme" && ledger.blocked == [.heard("acme")], "a change back counts at once")
                if final == "Akme" { try ledger.revert(sessionID: s) } else { try ledger.record(obs(s, "Akme", final, 1)); try ledger.settle(sessionID: s) }
                check(dict.apply(to: "Acme") == expected && ledger.blocked.isEmpty && learned(dict).count == 1, "\(name): the word is learned and nothing is blocked")
            }
            // Finished in other capitals: the fix is not refused because its form was blocked a moment ago.
            let (caps, capsLedger) = try fresh("half-back-capitals")
            caps.isCommonWord = { $0 == "ask" }
            let c = UUID(), e = UUID()
            try capsLedger.record(obs(c, "ask akme", "ask AKME")); try capsLedger.settle(sessionID: c)
            try capsLedger.record(obs(e, "ask AKME", "ask akme")); try capsLedger.settle(sessionID: e)
            check(capsLedger.blocked == [.heard("akme")], "changed back to what was heard")
            try check(capsLedger.record(obs(e, "ask AKME", "ask akme and more")) == .sessionClosed && capsLedger.blocked == [.heard("akme")], "typing on keeps the change back")
            try capsLedger.record(obs(e, "ask AKME", "ask Akme", 1)); try capsLedger.settle(sessionID: e)
            check(caps.apply(to: "ask akme") == "ask Akme" && capsLedger.blocked.isEmpty, "the finished capitals are learned")
            // Two forms of one word changed back in one text come back together, or one of them alone.
            for (name, last, blocked) in [("both", "Akme met Akme", []), ("one", "Acme met Akme", [CorrectionLedger.Blocked.heard("acme")])] {
                let (dict, ledger) = try fresh("half-back-two-\(name)")
                for source in ["Acme", "Ackme"] { let s = UUID(); try ledger.record(obs(s, source, "Akme")); try ledger.settle(sessionID: s) }
                let s = UUID()
                for (n, text) in ["Acme met Akme", "Acme met Ackme"].enumerated() { try ledger.record(obs(s, "Akme met Akme", text, Double(n))); try ledger.settle(sessionID: s) }
                check(learned(dict).isEmpty && ledger.blocked.count == 2, "both forms are changed back")
                if name == "both" { try ledger.revert(sessionID: s) } else { try ledger.record(obs(s, "Akme met Akme", last, 3)); try ledger.settle(sessionID: s) }
                check(ledger.blocked == blocked && learned(dict).count == 1 && dict.apply(to: "Ackme") == "Akme" && dict.apply(to: "Acme") == (blocked.isEmpty ? "Akme" : "Acme"), "\(name): the word is back for the forms that are")
            }
            // A word deleted in Settings meanwhile stays deleted.
            let (dict, ledger) = try fresh("half-back-deleted")
            for source in ["Acme", "Ackme"] { let s = UUID(); try ledger.record(obs(s, source, "Akme")); try ledger.settle(sessionID: s) }
            let s = UUID(); try ledger.record(obs(s, "Akme", "Acme")); try ledger.settle(sessionID: s)
            try ledger.deleteLearned(id: learned(dict)[0].id); try ledger.revert(sessionID: s)
            check(learned(dict).isEmpty && ledger.blocked == [.spelling("akme")], "a deleted word does not come back")
        }

        // The notice of a half-typed word outlives its fix: its Undo takes nothing older away.
        do {
            let (dict, ledger) = try fresh("late-undo")
            let a = UUID(), b = UUID()
            try ledger.record(obs(a, "Acme", "Akmee")); try ledger.settle(sessionID: a)
            try ledger.record(obs(b, "Akmee", "Akmer")); let half = try ledger.settle(sessionID: b)
            check(half.map(\.preferred) == ["Akmer"], "the half-typed word is announced")
            try ledger.record(obs(b, "Akmee", "Akme", 1))
            try ledger.undoLearned(entryID: half[0].id)
            check(dict.apply(to: "Acme") == "Akmee", "a late Undo keeps the older fix")
            try ledger.settle(sessionID: b)
            check(dict.apply(to: "Acme") == "Akme", "and the finished word is learned")
        }

        // Reset clears what is blocked.
        do {
            let (dict, ledger) = try fresh("reset")
            for (source, target) in [("Acme", "Akme"), ("Akme", "Acme")] { let s = UUID(); try ledger.record(obs(s, source, target)); try ledger.settle(sessionID: s) }
            check(ledger.blocked == [.heard("acme")], "blocked before the reset")
            try ledger.reset()
            let s = UUID(); try ledger.record(obs(s, "Acme", "Akme")); try ledger.settle(sessionID: s)
            check(ledger.blocked.isEmpty && dict.apply(to: "Acme") == "Akme", "learnable again after the reset")
        }

        // One text that fixes the same misheard word two ways: the last one counts, and typing on does not flip it.
        do {
            let (dict, ledger) = try fresh("two-ways")
            let s = UUID()
            try ledger.record(obs(s, "Acme met Acme", "Akme met Akmee"))
            try check(ledger.settle(sessionID: s).map(\.preferred) == ["Akmee"], "the last fix in the text counts")
            try check(ledger.record(obs(s, "Acme met Acme", "Akme met Akmee today", 1)) == .sessionClosed, "typing on changes nothing")
            try ledger.record(obs(s, "Acme met Acme", "Akme met Akme", 2)); try ledger.settle(sessionID: s)
            check(learned(dict).map(\.preferred) == ["Akme"], "once both agree, that one is learned")
        }

        // Revert removes evidence and withdraws the promotion it supported.
        do {
            let (dict, ledger) = try fresh("revert")
            let a = UUID(), b = UUID()
            try ledger.record(obs(a, "Acme", "Akme"))
            try ledger.revert(sessionID: a)
            check(ledger.evidence.isEmpty, "revert removes provisional evidence")
            try ledger.settle(sessionID: a)
            check(learned(dict).isEmpty, "reverted evidence does not count")
            try ledger.record(obs(b, "Acme", "Akme")); try ledger.settle(sessionID: b)
            check(learned(dict).count == 1, "promoted by b")
            try ledger.revert(sessionID: b)
            check(learned(dict).isEmpty && dict.apply(to: "Acme") == "Acme", "revert after promotion withdraws the replacement")
            check(ledger.tombstones.isEmpty, "revert does not tombstone")
        }

        // Rejected later snapshot replaces earlier provisional evidence for that session.
        do {
            let (_, ledger) = try fresh("replace")
            let a = UUID()
            try ledger.record(obs(a, "Acme", "Akme"))
            try check(ledger.record(obs(a, "Acme", "Acme!")) == .rejected(.punctuationOnly), "rejected snapshot")
            check(ledger.evidence.isEmpty, "rejected snapshot clears session evidence")
        }

        // Deleted learned entry is not re-promoted from old evidence.
        do {
            let (dict, ledger) = try fresh("delete")
            let a = UUID(), b = UUID(), c = UUID()
            try ledger.record(obs(a, "Acme", "Akme")); try ledger.settle(sessionID: a)
            try ledger.record(obs(b, "Acme", "Akme")); try ledger.settle(sessionID: b)
            // Unsettled third observation in flight while the user deletes the entry.
            try ledger.record(obs(c, "Acme", "Akme"))
            let entry = learned(dict)[0]
            try ledger.deleteLearned(id: entry.id)
            check(dict.apply(to: "Acme") == "Acme", "deleted learned entry stops applying")
            try check(ledger.settle(sessionID: c).isEmpty && learned(dict).isEmpty, "not re-promoted from old evidence")
            let d = UUID()
            try check(ledger.record(obs(d, "Acme", "Akme")) == .tombstoned, "tombstoned pair not recorded")
            // Deleting through the dictionary directly is detected too.
            let x = UUID(), y = UUID()
            try ledger.record(obs(x, "Zorblat", "Zorblatt")); try ledger.settle(sessionID: x)
            try ledger.record(obs(y, "Zorblat", "Zorblatt")); try ledger.settle(sessionID: y)
            let zor = learned(dict).first { $0.preferred == "Zorblatt" }
            check(zor != nil, "second learned entry")
            if let zor { try dict.delete(id: zor.id) }
            let z = UUID()
            try check(ledger.record(obs(z, "Zorblat", "Zorblatt")) == .tombstoned, "direct dictionary delete tombstones")
        }

        // Changing a learned word back withdraws it and blocks that misheard form, not the spelling.
        do {
            let (dict, ledger) = try fresh("reverse")
            for source in ["Acme", "Ackme"] { let s = UUID(); try ledger.record(obs(s, source, "Akme")); try ledger.settle(sessionID: s) }
            let r = UUID()
            try ledger.record(obs(r, "Akme", "Acme")); try ledger.settle(sessionID: r)
            check(dict.apply(to: "Acme") == "Acme" && dict.apply(to: "Ackme") == "Akme", "only the form changed back stops being replaced")
            check(ledger.blocked == [.heard("acme")], "only the misheard form is blocked")
            try check(ledger.record(obs(r, "Akme", "Acme and more", 1)) == .sessionClosed, "typing on does not learn the change back as a fix")
            try check(ledger.record(obs(UUID(), "Acme", "Akme")) == .suppressed, "the blocked form is not learned")
            let s = UUID(); try ledger.record(obs(s, "Akhme", "Akme")); try ledger.settle(sessionID: s)
            check(dict.apply(to: "Akhme") == "Akme", "the spelling is still learned for another misheard form")
            try ledger.unblock(.heard("acme"))
            let t = UUID(); try ledger.record(obs(t, "Acme", "Akme")); try ledger.settle(sessionID: t)
            check(dict.apply(to: "Acme") == "Akme", "learnable again after unblocking")
        }

        // Word diff: separate fixes, a fix followed by typing, rewrites and deletions.
        do {
            typealias C = CorrectionFilter.Change
            try check(CorrectionFilter.replacements("call ACME about Gira", "call Akme about Jira").get() == [C(source: "ACME", targets: ["Akme"], before: "call", after: "about"), C(source: "Gira", targets: ["Jira"], before: "about")], "two fixes are two changes")
            try check(CorrectionFilter.replacements("pay Acme", "pay Akme and more").get() == [C(source: "Acme", targets: ["Akme", "Akme and", "Akme and more"], before: "pay")], "fix then typing: shortest reading first")
            try check(CorrectionFilter.replacements("call Acme today", "call Akme today and more").get() == [C(source: "Acme", targets: ["Akme"], before: "call", after: "today")], "words added after the span are ignored")
            check(CorrectionFilter.replacements("call Acme today", "call today") == .failure(.deletion), "deletion")
            check(CorrectionFilter.replacements("maybe the team wants a new plan", "I think we should ship old stuff") == .failure(.tooManyWords), "rewrite")
            try check(CorrectionFilter.replacements("well, Acme. Today", "well, Akme. Today").get() == [C(source: "Acme", targets: ["Akme"])], "a word past punctuation is no neighbour")
            try check(CorrectionFilter.replacements("acme", "Acme").get() == [C(source: "acme", targets: ["Acme"])], "a case change is a change")
        }

        // A case fix is learned from one fix and its reversal withdraws it.
        do {
            let d = dir.appendingPathComponent("case-tiers")
            let dict = try DictionaryStore(directory: d)
            let ledger = try CorrectionLedger(directory: d, dictionary: dict)
            dict.isCommonWord = { ["call", "the"].contains($0) }
            let first = UUID(); try ledger.record(obs(first, "call jira", "call Jira")); try ledger.settle(sessionID: first)
            check(learned(dict).map(\.preferred) == ["Jira"] && learned(dict)[0].variants == ["jira"], "case fix: one fix adds the variant")
            check(dict.apply(to: "open jira now") == "open Jira now", "case fix applies")
            let r = UUID(); try ledger.record(obs(r, "Jira", "jira")); try ledger.settle(sessionID: r)
            check(learned(dict).isEmpty, "lowercasing it again withdraws it")
            check(ledger.blocked == [.heard("jira")], "reversal blocks the heard form")
            try ledger.unblock(.heard("jira"))
            check(ledger.blocked.isEmpty, "unblocked")
            let s = UUID()
            try check(ledger.record(obs(s, "call jira", "call Jira")) == .provisional, "learnable again after unblocking")
            try ledger.settle(sessionID: s)
            let u = UUID(); try ledger.record(obs(u, "call Jira", "call JIRA")); try ledger.settle(sessionID: u)
            check(dict.apply(to: "open jira now") == "open JIRA now" && ledger.blocked.isEmpty, "other capitals are a new fix, not a change back")
        }

        // Words an older version blocked stay blocked until Unblock.
        do {
            let d = dir.appendingPathComponent("old-blocks")
            let dict = try DictionaryStore(directory: d)
            try dict.add(preferred: "Siobhan", variants: [])
            let old = #"{"evidence":[],"learningEnabled":true,"promotions":[],"suppressed":["acme"],"tombstones":[{"source":"akash","target":"aakash"}],"version":1}"#
            try PrivateFiles.write(Data(old.utf8), to: d.appendingPathComponent(CorrectionLedger.fileName))
            let ledger = try CorrectionLedger(directory: d, dictionary: dict)
            try check(ledger.record(obs(UUID(), "Acme", "Akme")) == .suppressed, "an old blocked form stays blocked")
            try check(ledger.record(obs(UUID(), "Akash", "Aakash")) == .tombstoned, "an old blocked spelling stays blocked")
        }

        // Two mishearings of one spelling share one entry; a deleted word is never re-learned.
        do {
            let (dict, ledger) = try fresh("tiers")
            for source in ["Akash", "Akash", "Aakesh", "Aakesh"] {
                let s = UUID(); try ledger.record(obs(s, source, "Aakash")); try ledger.settle(sessionID: s)
            }
            check(learned(dict).count == 1 && learned(dict)[0].variants == ["Akash", "Aakesh"], "one entry gathers both mishearings")
            try ledger.deleteLearned(id: learned(dict)[0].id)
            let s = UUID()
            try check(ledger.record(obs(s, "Akesh", "Aakash")) == .tombstoned, "deleted word not re-learned from a new mishearing")
        }

        // A version-1 ledger written before tiers (promotion without kind) still withdraws its entry.
        do {
            let d = dir.appendingPathComponent("legacy")
            let dict = try DictionaryStore(directory: d)
            let entry = try dict.add(preferred: "Akme", variants: ["Acme"], source: .learned)
            let legacy = #"{"evidence":[],"learningEnabled":true,"promotions":[{"entryID":"\#(entry.id.uuidString)","pair":{"source":"acme","target":"akme"},"sessions":[]}],"suppressed":[],"tombstones":[],"version":1}"#
            try PrivateFiles.write(Data(legacy.utf8), to: d.appendingPathComponent(CorrectionLedger.fileName))
            let ledger = try CorrectionLedger(directory: d, dictionary: dict)
            let r = UUID(); try ledger.record(obs(r, "Akme", "Acme")); try ledger.settle(sessionID: r)
            check(learned(dict).isEmpty, "legacy promotion decodes and reversal withdraws it")
        }

        // A retired promotion kind in a saved ledger must not make the whole ledger unreadable.
        do {
            let d = dir.appendingPathComponent("retired-kind")
            let dict = try DictionaryStore(directory: d)
            let entry = try dict.add(preferred: "Akme", variants: [], source: .learned)
            let old = UUID()
            let legacy = #"{"evidence":[{"correction":{"observedAt":0,"sessionID":"\#(old.uuidString)","source":"Acme","target":"Akme"},"settled":true}],"learningEnabled":true,"promotions":[{"entryID":"\#(entry.id.uuidString)","kind":"hint","pair":{"source":"acme","target":"akme"},"sessions":["\#(old.uuidString)"]}],"suppressed":[],"tombstones":[],"version":1}"#
            try PrivateFiles.write(Data(legacy.utf8), to: d.appendingPathComponent(CorrectionLedger.fileName))
            let ledger = try CorrectionLedger(directory: d, dictionary: dict)
            check(ledger.evidence.count == 1, "a ledger with a retired promotion kind still loads")
        }

        // Manual entry already owns the source: no duplicate learned entry.
        do {
            let (dict, ledger) = try fresh("manual")
            try dict.add(preferred: "Akme", variants: ["Acme"])
            let s = UUID(); try ledger.record(obs(s, "Acme", "Akme")); try ledger.settle(sessionID: s)
            check(learned(dict).isEmpty && ledger.evidence.isEmpty, "manual entry not duplicated")
        }

        // The ledger passes its lexicon to the filter: an ordinary-word swap is still never learned.
        do {
            let (dict, ledger) = try fresh("lexicon")
            dict.isCommonWord = { ["lunch", "launch"].contains($0) }
            let s = UUID()
            try check(try ledger.record(obs(s, "lunch", "launch")) == .rejected(.ordinaryWords), "ledger uses lexicon")
            try check(ledger.settle(sessionID: s).isEmpty && learned(dict).isEmpty, "ordinary-word swap rejected under one-fix learning")
        }

        // History, October 2026: one fix of a garbled name in pasted text.
        do {
            let (dict, ledger) = try fresh("garbled")
            dict.isCommonWord = { ["errors", "across", "the", "or", "codex", "app", "latest", "version"].contains($0) }
            let s = UUID()
            try ledger.record(obs(s, "errors across the ChadJuT or Codex app", "errors across the ChatGPT or Codex app"))
            try check(try ledger.settle(sessionID: s).map(\.preferred) == ["ChatGPT"], "ChadJuT fix learned from one edit")
            check(dict.apply(to: "the ChadJuT app", isCommonWord: dict.isCommonWord) == "the ChatGPT app", "learned form replaced")
        }

        // Learning off records nothing.
        do {
            let (dict, ledger) = try fresh("off")
            let a = UUID()
            try ledger.record(obs(a, "Acme", "Akme"))
            try ledger.setLearningEnabled(false)
            check(ledger.evidence.isEmpty, "disabling drops provisional evidence")
            for _ in 0..<3 {
                let s = UUID()
                try check(ledger.record(obs(s, "Acme", "Akme")) == .learningDisabled, "off records nothing")
                try ledger.settle(sessionID: s)
            }
            check(ledger.evidence.isEmpty && learned(dict).isEmpty, "nothing stored or promoted while off")
            let reopened = try CorrectionLedger(directory: dir.appendingPathComponent("off"), dictionary: dict)
            check(!reopened.learningEnabled, "toggle persists")
        }

        // Persistence across launches: a promotion and provisional evidence survive a restart.
        do {
            let d = dir.appendingPathComponent("persist")
            let a = UUID(), b = UUID(), c = UUID()
            do {
                let dict = try DictionaryStore(directory: d)
                let ledger = try CorrectionLedger(directory: d, dictionary: dict)
                try ledger.record(obs(a, "Acme", "Akme")); try ledger.settle(sessionID: a)
                try ledger.record(obs(c, "Zorblat", "Zorblatt"))  // provisional survives too
            }
            let dict = try DictionaryStore(directory: d)
            let ledger = try CorrectionLedger(directory: d, dictionary: dict)
            check(ledger.evidence.count == 1 && ledger.provisionalSessions == [c] && learned(dict).count == 1, "ledger round-trip")
            try ledger.record(obs(b, "Acme", "Akme")); try ledger.settle(sessionID: b)
            check(learned(dict).count == 1, "a repeat fix after restart confirms")
            let again = try CorrectionLedger(directory: d, dictionary: try DictionaryStore(directory: d))
            try again.revert(sessionID: a)
            try check(DictionaryStore(directory: d).entries.filter { $0.source == .learned }.isEmpty, "promotion sessions persist for revert")
        }
    }

    static func retentionChecks(_ dir: URL) throws {
        let history = dir.appendingPathComponent("history")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        var items: [Item] = []
        for i in 0..<5 {
            let item = Item(id: UUID().uuidString, recordedAt: base.addingTimeInterval(Double(i) * 60))
            try Data(repeating: 0x20, count: 1000).write(to: history.appendingPathComponent(item.id + ".json"))
            items.append(item)
        }
        try check(HistoryCap.usage(directory: history) == 5000, "usage sums files")
        check(HistoryCap.defaultCapBytes == 50 * 1024 * 1024, "50 MB default cap")

        // Pure plan: drop oldest first until within cap.
        let sizes = Dictionary(uniqueKeysWithValues: items.map { ($0.id, Int64(1000)) })
        let plan = HistoryCap.plan(entries: items.shuffled(), sizes: sizes, retention: .thirtyDays, capBytes: 2500)
        check(plan.dropped.map(\.id) == items.prefix(3).map(\.id), "drops the three oldest")
        check(plan.status == .withinCap(usedBytes: 2000, capBytes: 2500), "within cap after drop")
        let single = HistoryCap.plan(entries: [items[4]], sizes: sizes, retention: .sixMonths, capBytes: 500)
        check(single.dropped.isEmpty && single.status == .overCap(usedBytes: 1000, capBytes: 500), "newest entry kept")
        // Forever warns instead of dropping.
        let forever = HistoryCap.plan(entries: items, sizes: sizes, retention: .forever, capBytes: 2500)
        check(forever.dropped.isEmpty && forever.status == .overCap(usedBytes: 5000, capBytes: 2500) && forever.status.warning != nil, "forever over cap warns")
        let near = HistoryCap.plan(entries: items, sizes: sizes, retention: .forever, capBytes: 5400)
        check(near.status == .approachingCap(usedBytes: 5000, capBytes: 5400) && near.status.warning != nil, "forever approaching warns")
        let fine = HistoryCap.plan(entries: items, sizes: sizes, retention: .forever, capBytes: 50_000)
        check(fine.status.warning == nil, "no warning well under cap")

        // Enforce against the directory with a delete closure.
        var deleted: [String] = []
        let result = try HistoryCap.enforce(entries: items, directory: history, retention: .thirtyDays, capBytes: 3000) { item in
            deleted.append(item.id)
            try FileManager.default.removeItem(at: history.appendingPathComponent(item.id + ".json"))
        }
        check(deleted == items.prefix(2).map(\.id) && result.status.usedBytes == 3000, "enforce deletes oldest")
        try check(HistoryCap.usage(directory: history) == 3000, "files removed")
        let remaining = Array(items.suffix(3))
        let noDrop = try HistoryCap.enforce(entries: remaining, directory: history, retention: .forever, capBytes: 1000) { _ in check(false, "forever must not delete") }
        check(noDrop.dropped.isEmpty, "forever enforce drops nothing")
        let quarantine = history.appendingPathComponent("unreadable")
        try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 700).write(to: quarantine.appendingPathComponent("damaged.json"))
        try FileManager.default.createSymbolicLink(at: history.appendingPathComponent("outside-link"), withDestinationURL: dir)
        try check(HistoryCap.usage(directory: history) == 3700, "quarantined bytes count without following symlinks")
        check(HistoryRetention(rawValue: "six-months") == .sixMonths && HistoryRetention(rawValue: "30-days") == .thirtyDays, "retention strings match HistoryStore")

        // History-off mode.
        check(!HistoryMode.off.persistsTranscripts && HistoryMode.on.persistsTranscripts, "history mode flag")
        check(HistoryMode.offDisclosure.contains("cannot be recovered"), "history-off disclosure")

        // Delete all data.
        let base2 = dir.appendingPathComponent("Dictation")
        let locations = MurmurDataLocations.standard(base: base2)
        let dict = try DictionaryStore(directory: locations.dictionary)
        try dict.add(preferred: "Akme", variants: ["Acme"])
        let ledger = try CorrectionLedger(directory: locations.dictionary, dictionary: dict)
        try ledger.record(ObservedCorrection(sessionID: UUID(), source: "Acme", target: "Akme", observedAt: base))
        try FileManager.default.createDirectory(at: locations.history, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: locations.history.appendingPathComponent(UUID().uuidString + ".json"))
        try FileManager.default.createDirectory(at: locations.retryAudio, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: locations.retryAudio.appendingPathComponent("retry.wav"))
        try FileManager.default.createDirectory(at: locations.chunks, withIntermediateDirectories: true)
        try Data([4, 5, 6]).write(to: locations.chunks.appendingPathComponent("chunk.wav"))
        try FileManager.default.createDirectory(at: locations.keptAudio, withIntermediateDirectories: true)
        try Data([7, 8, 9]).write(to: locations.keptAudio.appendingPathComponent("meeting.m4a"))
        var keychainCalled = false
        let report = DataWipe.deleteAllData(locations) { keychainCalled = true; return ["custom-api-key"] }
        check(report.succeeded && keychainCalled && report.keychainItems == ["custom-api-key"], "deleteAll reports keychain removal")
        check(report.removed.count == 5, "history, dictionary+ledger, retry audio, abandoned chunks and kept meeting audio removed")
        for url in [locations.history, locations.dictionary, locations.retryAudio, locations.chunks, locations.keptAudio] {
            check(!FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) gone")
        }
        try dict.reload(); try ledger.reload()
        check(dict.entries.isEmpty && ledger.evidence.isEmpty, "reloaded stores are empty")
        struct KeychainFailure: Error {}
        let second = DataWipe.deleteAllData(locations) { throw KeychainFailure() }
        // reload() recreated the empty dictionary directory; the other locations are absent.
        check(second.absent.count == 4 && second.removed.count == 1 && !second.succeeded && second.failures.count == 1, "absent data and keychain failure reported")
    }
}
