import Foundation

// The cleanup value vocabulary: options, tone, screen context, failure reasons, paths, guard results and outcomes.
// Shared by History, meetings and writing modes.


struct CleanupOptions: Codable, Equatable, Hashable, Sendable {
    var fillers: Bool
    var corrections: Bool
    var lists: Bool
    /// Sentence punctuation and capitalization; words are never changed.
    var punctuation: Bool
    /// Polish instead of strict: fillers also go without commas, false starts go without a cue, and
    /// small grammar fixes are allowed (see `CleanupGuard.check`). It can change a word's meaning.
    var polish: Bool
    /// Professional, above polish (and sets it): rewrites for grammar and a professional tone,
    /// reordering words if needed; names, numbers and negations are still checked.
    var professional: Bool
    /// Spoken commands and numbers: "comma", "new paragraph", "two hundred thousand" -> 200,000,
    /// "at the rate", "hashtag", "ten percent", and the explicit "write an email to X saying" layout
    /// (see `RuleCleaner.spokenCommands`).
    var spoken: Bool
    /// Tidy: local rules only, never the cleanup model or a provider, on every route (`DictationStyle.usesModel`). Clears Polish and Professional.
    var tidy: Bool

    init(fillers: Bool = true, corrections: Bool = true, lists: Bool = true, punctuation: Bool = false, polish: Bool = false, professional: Bool = false, spoken: Bool = false, tidy: Bool = false) {
        self.fillers = fillers
        self.corrections = corrections
        self.lists = lists
        self.punctuation = punctuation
        self.polish = polish
        self.professional = professional
        self.spoken = spoken
        self.tidy = tidy
        includePolish()
    }

    /// Professional includes Polish; Tidy has neither.
    private mutating func includePolish() { polish = !tidy && (polish || professional); professional = !tidy && professional }

    /// One cleanup flag: the option it sets and where it is stored (`setting`, in Settings.swift). Every list of the flags walks `allCases`.
    enum Flag: CaseIterable {
        case fillers, corrections, lists, punctuation, polish, professional, spoken, tidy
        var path: WritableKeyPath<CleanupOptions, Bool> {
            switch self {
            case .fillers: \.fillers; case .corrections: \.corrections; case .lists: \.lists; case .punctuation: \.punctuation
            case .polish: \.polish; case .professional: \.professional; case .spoken: \.spoken; case .tidy: \.tidy
            }
        }
        /// The five edits. Users no longer switch them: every style runs all five (`migrated`); Tidy, Polish and Professional are the cleanup style.
        static let toggles: [Flag] = [.fillers, .corrections, .lists, .punctuation, .spoken]
    }

    init(_ value: (Flag) -> Bool) {
        self.init()
        for flag in Flag.allCases { self[keyPath: flag.path] = value(flag) }
        includePolish()
    }

    /// Saved options from before punctuation or spoken commands existed decode with them off; a stored `trustModel` is ignored (trust is `CleanupShape.trustsModel`).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(fillers: try c.decode(Bool.self, forKey: .fillers), corrections: try c.decode(Bool.self, forKey: .corrections),
                  lists: try c.decode(Bool.self, forKey: .lists), punctuation: try c.decodeIfPresent(Bool.self, forKey: .punctuation) ?? false,
                  polish: try c.decodeIfPresent(Bool.self, forKey: .polish) ?? false,
                  professional: try c.decodeIfPresent(Bool.self, forKey: .professional) ?? false,
                  spoken: try c.decodeIfPresent(Bool.self, forKey: .spoken) ?? false,
                  tidy: try c.decodeIfPresent(Bool.self, forKey: .tidy) ?? false)
    }

    /// Approved default: every comfort on.
    static let standard = CleanupOptions(punctuation: true, spoken: true)
    /// Every cleanup operation off: the words stay as dictated, apart from dictionary spellings.
    static let allOff = CleanupOptions(fillers: false, corrections: false, lists: false)

    var anyEnabled: Bool { fillers || corrections || lists || punctuation || spoken }
    /// Cleanup that may go through the chosen cleanup route: Tidy and every-edit-off never do.
    var usesRoute: Bool { anyEnabled && !tidy }

    /// Saved settings (global or a writing mode's) as a style: the switches left the UI, so every style runs all five edits and stored
    /// switch values are read only here. Every switch off (the old Faithful) becomes Tidy; otherwise the style stays Natural, Polish,
    /// Professional or Tidy. Applied on each load, so it is idempotent. History keeps the options a dictation ran with, unmigrated.
    var migrated: CleanupOptions {
        let tidy = self.tidy || !anyEnabled
        return CleanupOptions(punctuation: true, polish: polish, professional: professional, spoken: true, tidy: tidy)
    }
}


/// A writing mode's opt-in tone, applied by rules after cleanup.
/// Formal leaves text unchanged. Commas inside numbers ("250,000") are part of the word and stay.
enum Tone: String, Codable, CaseIterable, Sendable {
    case formal, casual
    case veryCasual = "very-casual"
    case excited

    var displayName: String {
        switch self {
        case .formal: return "Formal"
        case .casual: return "Casual"
        case .veryCasual: return "Very casual"
        case .excited: return "Excited"
        }
    }

    /// Casual drops commas and the final period; Very casual also lowercases sentence starts,
    /// keeping "I" and mixed-case words ("iPhone", "NASA"); Excited turns the final period into "!".
    func apply(_ text: String) -> String {
        guard self != .formal else { return text }
        var t = CleanupText.tokenize(text)
        if let last = t.lastIndex(where: { $0.kind != .space }), t[last].text == ".",
           last > 0, t[last - 1].kind == .word { // Not an ellipsis.
            if self == .excited { t[last].text = "!" } else { t.remove(at: last) }
        }
        guard self != .excited else { return CleanupText.render(t) }
        var i = 0
        while i < t.count {
            if t[i].isComma {
                // "a,b" keeps a space between the words; "a, b" just loses the comma.
                if i + 1 < t.count, t[i + 1].kind == .word, i > 0, t[i - 1].kind == .word { t[i] = CleanupToken(kind: .space, text: " ") }
                else { t.remove(at: i); continue }
            }
            i += 1
        }
        if self == .veryCasual {
            for k in t.indices where t[k].kind == .word && CleanupText.isSentenceStart(t, k) {
                let w = t[k].text, lower = t[k].lower
                guard lower != "i", !lower.hasPrefix("i'"), !w.dropFirst().contains(where: \.isUppercase) else { continue }
                t[k].text = w.prefix(1).lowercased() + w.dropFirst()
            }
        }
        return CleanupText.render(t)
    }
}

/// The built-in rewrites. Each has its own prompt and output check (`TransformPrompt`, `TransformGuard`).
enum ModeTransform: String, Codable, Sendable {
    case aiPrompt, email, notes
}

enum WritingModeLimits {
    /// A writing mode's custom instructions are capped at this many characters.
    static let instructions = 2_000
}


/// Reference-only text from the screen for AI cleanup routes: the selected text, the clipboard and
/// the focused window's text. Never sent on the local-rules route, never inserted, never stored.
struct ScreenContext: Equatable, Sendable {
    /// Pasteboard markers for passwords and other private or generated items (nspasteboard.org).
    static let privateTypes: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"]
    static let selectedLimit = 1_000, clipboardLimit = 1_000, windowLimit = 3_000
    var selected = ""
    var clipboard = ""
    var window = ""
    var isEmpty: Bool { selected.isEmpty && clipboard.isEmpty && window.isEmpty }

    /// Nil while Secure Event Input is on or a secure field is focused. A clipboard carrying any
    /// private marker type is dropped whole. Delimiter tags are stripped and each part is capped.
    static func make(selected: String?, clipboard: String?, clipboardTypes: [String], window: String?, secureInput: Bool, secureField: Bool) -> ScreenContext? {
        guard !secureInput, !secureField else { return nil }
        let clip = clipboardTypes.contains(where: privateTypes.contains) ? nil : clipboard
        let context = ScreenContext(selected: sanitized(selected, limit: selectedLimit), clipboard: sanitized(clip, limit: clipboardLimit),
                                    window: sanitized(window, limit: windowLimit))
        return context.isEmpty ? nil : context
    }

    static let delimiter = try! NSRegularExpression(pattern: #"<\s*/?\s*(?:transcript|context|instructions)[^>]*>?"#, options: [.caseInsensitive])

    /// Removes anything shaped like the prompt's delimiter tags, then caps the length.
    static func sanitized(_ text: String?, limit: Int) -> String {
        guard let text else { return "" }
        let ns = text as NSString
        let stripped = delimiter.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        return String(stripped.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }
}


/// Why cleanup output was rejected (and a fallback used). Never carries transcript text.
enum CleanupFailureReason: String, Codable, Equatable, Sendable, CaseIterable {
    case cleanerFailed
    case emptyOutput
    case lengthRatio
    case editDistance
    case unexplainedDeletion
    case insertedWords
    case numberAdded
    case numberDropped
    case nameAdded
    case nameDropped
    case negationChanged
    case answerPattern
    case structureAdded
    case quoteEdited
}

/// Which path supplied a dictation's final text, recorded in History. Content-free.
enum CleanupPath: String, Codable, Equatable, Sendable {
    case off
    case modelAccepted
    /// The model's words were rejected; its punctuation was applied to the local cleanup.
    case modelPunctuationOnLocal
    /// The model was rejected or failed (or not configured); local rules were used.
    case localRules
    /// The local route: local rules, no model.
    case localRoute
}

enum CleanupGuardResult: Equatable, Sendable {
    case pass
    case fail(CleanupFailureReason)
}


/// The typed request behind a built prompt, for the managed local model, which builds its own prompt.
struct CleanupInput: Equatable, Sendable {
    /// The transcript after Professional's comma-free corrections, before spoken commands: what the local model takes.
    var raw: String
    var options: CleanupOptions
    var terms: [String]
    /// Screen context, nil when none was given or it is empty.
    var context: ScreenContext? = nil
}

struct CleanupMessages: Equatable, Sendable {
    var system: String
    var user: String
    /// Set only by `CleanupPrompt.build`; nil for rewrite presets and meeting notes.
    var input: CleanupInput? = nil
    /// Set only by `TransformPrompt.build`: the typed preset request, for the managed local model.
    var preset: PresetInput? = nil
}

struct PresetInput: Equatable, Sendable {
    var kind: ModeTransform
    var transcript: String
    var terms: [String]
}

enum CleanupOutcome: Equatable, Sendable {
    /// Cleanup ran and passed the guard; insert this text.
    case cleaned(String)
    /// All options are off (or the transcript is blank); insert the raw text.
    case unchanged(String)
    /// The edit was rejected; the caller keeps the raw text.
    case rejected(reason: CleanupFailureReason)
}

