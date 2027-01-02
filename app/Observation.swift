import Foundation

/// Pure snapshots only: the caller owns AX access, monotonic time, focus identity and polling.
/// Start only after verified insertion, in a nonsecure field with a readable value.
struct DictationObservation {
    /// Why observation ended; the raw values are logged and stored in History's `AfterPaste.endReason`.
    enum StopReason: String {
        case accessLost = "access or security lost", invalidClock = "invalid clock", focusDeparted = "focus departed", windowEnded = "window ended"
        case outsideAnchorsChanged = "outside anchors changed", spanCleared = "span cleared", undone, finished
        /// A valid prior edit survives these (it was made before the text went away); any other reason removes it.
        var keepsEdit: Bool { [.windowEnded, .focusDeparted, .outsideAnchorsChanged, .spanCleared].contains(self) }
    }
    let sessionID: UUID
    /// The dictated span as inserted, original casing.
    let initial: String
    /// The text around the span as last seen; an edit there moves the span and is never part of it.
    private var prefix: String
    private var suffix: String
    /// Words typed since right before and after the span, between it and that text.
    private var typedBefore = "", typedAfter = ""
    let start: TimeInterval
    private(set) var range: NSRange
    private(set) var stopped = false
    private(set) var stopReason: StopReason?
    /// The span's current text, original casing; nil once attribution is lost. The app feeds
    /// `initial` -> `edited` to the ledger.
    private(set) var edited: String?
    /// Earlier whole readings (`isWhole`), newest last: what is typed around one of them is not an edit of it.
    private var readings: [(text: String, changedAt: TimeInterval)]
    /// When the span last changed, and the last look at it. A field is read a few times a second, so a word can be
    /// sent before its last letters were seen: an edit that changed less than `steadyAfter` before the end does not
    /// count, and the one that stood for `standsAfter` before it, if any, does.
    private var changedAt = -TimeInterval.infinity, lookedAt: TimeInterval
    private var standing: String?
    /// Followed by keys: every letter is seen.
    private var exact = false
    /// Just under two looks 0.1 seconds apart.
    private static let steadyAfter: TimeInterval = 0.18, standsAfter: TimeInterval = 2

    init?(sessionID: UUID = UUID(), value: String, insertedRange: NSRange, now: TimeInterval) {
        let text = value as NSString
        guard now.isFinite, insertedRange.location >= 0, insertedRange.length > 0,
              insertedRange.location <= text.length,
              insertedRange.length <= text.length - insertedRange.location,
              Range(insertedRange, in: value) != nil,
              Self.validBoundaries(insertedRange, value) else { return nil }
        // A span cutting a word cannot establish a whole-word correction.
        let before = text.substring(to: insertedRange.location)
        let inserted = text.substring(with: insertedRange)
        let after = text.substring(from: NSMaxRange(insertedRange))
        guard !(before.last?.isLetter == true && inserted.first?.isLetter == true),
              !(inserted.last?.isLetter == true && after.first?.isLetter == true) else { return nil }
        self.sessionID = sessionID
        self.initial = text.substring(with: insertedRange)
        self.prefix = text.substring(to: insertedRange.location)
        self.suffix = text.substring(from: NSMaxRange(insertedRange))
        self.range = insertedRange
        self.start = now
        self.lookedAt = now
        self.readings = [(initial, -.infinity)]
    }
    /// Whether no dictated word is missing at the end, where it may be about to be typed anew: as many words as were
    /// dictated, or fewer that end in the same letters (git hub, GitHub).
    private func isWhole(_ text: String) -> Bool {
        func letters(_ s: some StringProtocol) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let words = text.split(whereSeparator: \.isWhitespace), last = letters(words.last ?? "")
        return words.count >= initial.split(whereSeparator: \.isWhitespace).count || !last.isEmpty && letters(initial).hasSuffix(last)
    }

    /// A field's value as observed: web fields show some spaces as no-break ones. Same length, so offsets hold.
    static func plain(_ value: String) -> String { value.replacingOccurrences(of: "\u{00A0}", with: " ") }

    /// Where the dictation stands in a field's value: at the offset it was pasted to, else its only occurrence.
    static func span(of text: String, in value: String, at offset: Int?) -> NSRange? {
        let field = value as NSString, length = (text as NSString).length
        if let offset, offset >= 0, offset + length <= field.length {
            let range = NSRange(location: offset, length: length)
            if field.substring(with: range) == text { return range }
        }
        let first = field.range(of: text, options: .literal)
        guard first.location != NSNotFound else { return nil }
        return field.range(of: text, options: [.literal, .backwards]).location == first.location ? first : nil
    }

    /// Call even on unchanged snapshots so expiry/focus/permission changes stop observation.
    mutating func observe(value: String, now: TimeInterval, sameFocusedField: Bool, readableNonsecure: Bool) {
        guard !stopped else { return }
        guard readableNonsecure else { return stop(.accessLost) }
        guard now.isFinite, now >= start else { return stop(.invalidClock) }
        guard sameFocusedField else { return stop(.focusDeparted) }
        guard now - start < 60 else { return stop(.windowEnded) }
        // A chat composer empties when Return sends it, whatever stood around the span: keep the fix made before that.
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if blank(value) { return stop(.spanCleared) }
        let text = value as NSString
        guard follow(text) else { return stop(.outsideAnchorsChanged) }
        let start = ((prefix + typedBefore) as NSString).length
        let updatedRange = NSRange(location: start, length: text.length - start - ((typedAfter + suffix) as NSString).length)
        guard Range(updatedRange, in: value) != nil, Self.validBoundaries(updatedRange, value) else { return stop(.outsideAnchorsChanged) }
        var current = text.substring(with: updatedRange)
        // With the last dictated word gone, what stands after it may be that word typed anew.
        if !isWhole(current) { current += typedAfter; typedAfter = "" }
        if blank(current) { return stop(.spanCleared) }
        if current != edited { current = leaveOutTyped(current) }
        range = NSRange(location: ((prefix + typedBefore) as NSString).length, length: (current as NSString).length)
        if current == initial { changedAt = -.infinity; standing = nil } else if current != edited ?? initial { changedAt = now }
        if current != readings.last?.text, isWhole(current) { readings = readings.suffix(50) + [(current, changedAt)] }
        edited = current
        lookedAt = now
        if changedAt.isFinite, now - changedAt >= Self.standsAfter { standing = current }
    }

    /// The same for a field followed by keys. The app feeds keys only while the field is focused, so what
    /// was typed before the focus left, in the same quarter second too, still counts.
    mutating func observe(keys: KeystrokeSpan, now: TimeInterval, sameFocusedField: Bool, readableNonsecure: Bool) {
        exact = true
        if keys.state == .undone, !stopped, readableNonsecure { return stop(.undone) }
        observe(value: keys.value, now: now, sameFocusedField: true, readableNonsecure: readableNonsecure)
        if !stopped, !sameFocusedField || keys.state == .departed { stop(.focusDeparted) }
    }

    /// Words typed on after the span, or in front of it, join the text around it. After the last word only from a space
    /// on, and never while words are missing: that may be the last word typed anew. In front the first letters touch
    /// the span, so an earlier reading shows where it starts.
    private mutating func leaveOutTyped(_ current: String) -> String {
        var span = current
        if let last = readings.last?.text, last == edited ?? initial, span.hasPrefix(last) {
            let typed = span.dropFirst(last.count)
            if typed.first?.isWhitespace == true { typedAfter = typed + typedAfter; span = last }
        }
        if let reading = readings.last(where: { span.count > $0.text.count && span.hasSuffix($0.text) }) {
            let typed = span.dropLast(reading.text.count)
            if typed.contains(where: \.isWhitespace) { typedBefore += typed; span = reading.text; edited = span; changedAt = reading.changedAt }
        }
        return span
    }

    /// Takes one changed stretch wholly before or after the span into the text around it. One that reaches from the
    /// words typed there into the span makes them part of it again, as when the user deletes back to a wrong word.
    /// False when it reaches into the field's other text too: what is there now is not an edit of the span.
    private mutating func follow(_ text: NSString) -> Bool {
        func holds(_ before: String, _ after: String) -> Bool {
            let head = (before as NSString).length, tail = (after as NSString).length
            return text.length >= head + tail && text.substring(to: head) == before && text.substring(from: text.length - tail) == after
        }
        let before = prefix + typedBefore, after = typedAfter + suffix
        if holds(before, after) { return true }
        let old = (before + (edited ?? initial) + after) as NSString
        let start = (before as NSString).length, end = old.length - (after as NSString).length
        let shorter = min(old.length, text.length)
        var head = 0, tail = 0
        while head < shorter, old.character(at: head) == text.character(at: head) { head += 1 }
        while tail < shorter - head, old.character(at: old.length - 1 - tail) == text.character(at: text.length - 1 - tail) { tail += 1 }
        if old.length - tail <= start {
            let now = text.substring(to: start + text.length - old.length)
            if now.hasPrefix(prefix) { typedBefore = String(now.dropFirst(prefix.count)) }
            else if now.hasSuffix(typedBefore) { prefix = String(now.dropLast(typedBefore.count)) }
            else { prefix = now; typedBefore = "" }
            return true
        }
        if head >= end {
            let now = text.substring(from: end)
            if now.hasSuffix(suffix) { typedAfter = String(now.dropLast(suffix.count)) }
            else if now.hasPrefix(typedAfter) { suffix = String(now.dropFirst(typedAfter.count)) }
            else { suffix = now; typedAfter = "" }
            return true
        }
        guard holds(prefix, suffix) else { return false }
        edited = typedBefore + (edited ?? initial) + typedAfter
        typedBefore = ""; typedAfter = ""
        return true
    }

    /// Finish after a final snapshot; evidence remains reversible by session ID in the ledger.
    mutating func finish() { stopped = true; stopReason = stopReason ?? .finished }

    private mutating func stop(_ reason: StopReason) {
        stopped = true
        stopReason = reason
        if !reason.keepsEdit { edited = nil } else if !exact, lookedAt - changedAt < Self.steadyAfter { edited = standing }
    }

    private static func validBoundaries(_ range: NSRange, _ value: String) -> Bool {
        // AX offsets are UTF16; NSString accepts surrogate/combining/ZWJ fragments.
        // ponytail: linear boundary scan; indexed boundaries if large-field polling proves expensive.
        var offset = 0
        var boundaries: Set<Int> = [0]
        for character in value {
            offset += String(character).utf16.count
            boundaries.insert(offset)
        }
        return boundaries.contains(range.location) && boundaries.contains(NSMaxRange(range))
    }
}

/// Stand-in for a field with no readable text (VS Code's stub, web canvases): a virtual copy of
/// the pasted span, edited by the keys typed after it, starting with the caret at its end. Its
/// `value` feeds `DictationObservation` as snapshots with no text around the span.
/// `undone` (⌘Z) drops the evidence; `departed` (Return, Tab, a ⌘/⌃ chord whose effect is unknown, or
/// the caret or a deletion leaving the span) keeps it, like focus departure.
/// After a click, or a key that jumps (↑, Home, ⌘←), the caret could be anywhere: every caret position and every selection of 1–3 whole words
/// is followed at once, and the span reads as the single edit `resolve` finds plausible.
/// ponytail: the target app's own autocorrect/autocomplete is invisible here; the ledger's filter
/// and two-session rule are the backstop. Read the field instead wherever AX exposes it.
struct KeystrokeSpan {
    enum Key: Equatable {
        case text(String), backspace(word: Bool), forwardDelete
        case left(word: Bool, extend: Bool), right(word: Bool, extend: Bool)
        /// The caret went somewhere unknown; ⌘Z; a key that changes no text (⌘C); any other chord.
        case jump, undo, noEdit, other
    }
    enum State { case editing, departed, undone }
    private(set) var chars: [Character]
    private(set) var state = State.editing
    private var anchor: Int, caret: Int
    /// Where the caret might be after a click; empty while its position is known.
    private var guesses: [KeystrokeSpan] = []
    private var typedSinceClick = false
    private var unresolved = false
    /// Picks the plausible reading among the guesses (the ledger's filter in the app).
    var resolve: ([String]) -> String? = { _ in nil }

    init(_ text: String) { chars = Array(text); anchor = chars.count; caret = chars.count }
    private init(_ chars: [Character], anchor: Int, caret: Int) { self.chars = chars; self.anchor = anchor; self.caret = caret }

    var value: String { String(chars) }
    mutating func depart() { if state == .editing { state = .departed } }

    /// Takes the plausible reading of the guesses as `value`. Resolving runs the ledger's filter
    /// (tens of ms on a long span), so the app calls this on its poll, not per keystroke.
    mutating func refresh() {
        guard unresolved else { return }
        unresolved = false
        if let reading = resolve(guesses.map(\.value)) { chars = Array(reading) }
    }

    /// A click in the app (a double-click is two). A click after typing that still has no
    /// plausible reading ends the watch; otherwise the guesses restart from the current text.
    /// ponytail: one guess per caret position and word, O(span length) work per key; bound the
    /// span if very long dictations make keystrokes lag.
    mutating func click() {
        guard state == .editing else { return }
        if typedSinceClick {
            guard let reading = resolve(guesses.map(\.value)) else { state = .departed; return }
            chars = Array(reading)
        }
        typedSinceClick = false; unresolved = false
        let words = chars.indices.filter { isWord(chars[$0]) && ($0 == 0 || !isWord(chars[$0 - 1])) }
        // Selections of 1–3 whole words cover a double-click and a mouse drag across a spacing fix
        // (git hub → GitHub); the ledger learns at most 3 words per side.
        guesses = (0...chars.count).map { KeystrokeSpan(chars, anchor: $0, caret: $0) }
            + words.flatMap { start in
                var end = start
                return (0..<3).compactMap { _ -> KeystrokeSpan? in
                    end = wordEnd(after: end)
                    return end <= chars.count ? KeystrokeSpan(chars, anchor: start, caret: end) : nil
                }
            }
    }

    mutating func apply(_ key: Key) {
        guard state == .editing else { return }
        switch key {
        case .noEdit, .text(""): return  // A dead key types nothing yet.
        case .jump: return click()
        case .undo: state = .undone; return
        case .other: state = .departed; return
        default: break
        }
        if !guesses.isEmpty {
            typedSinceClick = true
            var seen = Set<String>()
            let next = guesses.compactMap { guess -> KeystrokeSpan? in
                var next = guess
                next.apply(key)
                return next.state == .editing && seen.insert("\(next.anchor) \(next.caret) \(next.value)").inserted ? next : nil
            }
            // Return or a caret key ends the edit: settle what was typed before it.
            if next.isEmpty { refresh(); state = .departed; return }
            guesses = next
            unresolved = true
            return
        }
        let low = min(anchor, caret), high = max(anchor, caret)
        switch key {
        case .text(let text):
            // Return, Tab and Escape (control) and function keys (private-use U+F700...) end the
            // edit (a chat sends, the caret moves away) without undoing it.
            guard !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) || (0xF700...0xF8FF).contains($0.value) }) else { state = .departed; return }
            chars.replaceSubrange(low..<high, with: Array(text)); caret = low + text.count; anchor = caret
        case .backspace(let word):
            if low < high { remove(low..<high); return }
            let start = word ? wordStart(before: caret) : caret - 1
            guard start >= 0, caret > 0 else { state = .departed; return }
            remove(start..<caret)
        case .forwardDelete:
            if low < high { remove(low..<high); return }
            guard caret < chars.count else { state = .departed; return }
            remove(caret..<caret + 1)
        case .left(let word, let extend):
            var next = !extend && low < high ? low : caret
            if word || extend || low == high { next = word ? wordStart(before: next) : next - 1 }
            guard next >= 0 else { state = .departed; return }
            caret = next; if !extend { anchor = next }
        case .right(let word, let extend):
            var next = !extend && low < high ? high : caret
            if word || extend || low == high { next = word ? wordEnd(after: next) : next + 1 }
            guard next <= chars.count else { state = .departed; return }
            caret = next; if !extend { anchor = next }
        case .jump, .undo, .noEdit, .other: break  // Handled above.
        }
    }

    private mutating func remove(_ range: Range<Int>) { chars.removeSubrange(range); caret = range.lowerBound; anchor = caret }
    private func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "\u{2019}" }
    /// macOS Option-Left: skip separators, then the word. -1 when that would leave the span.
    private func wordStart(before index: Int) -> Int {
        var i = index
        while i > 0, !isWord(chars[i - 1]) { i -= 1 }
        guard i > 0 else { return -1 }
        while i > 0, isWord(chars[i - 1]) { i -= 1 }
        return i
    }
    private func wordEnd(after index: Int) -> Int {
        var i = index
        while i < chars.count, !isWord(chars[i]) { i += 1 }
        guard i < chars.count else { return chars.count + 1 }
        while i < chars.count, isWord(chars[i]) { i += 1 }
        return i
    }
}
