import Foundation

// The correction-observation tracker. The one-letter candidate below is test-only: the app feeds
// initial -> edited to the learning ledger instead.

struct TermCorrection: Hashable {
    let source: String
    let target: String
}

extension DictationObservation {
    var candidate: TermCorrection? { edited.flatMap { Self.replacement(initial, $0) } }

    @discardableResult
    mutating func observeCandidate(value: String, now: TimeInterval,
                                   sameFocusedField: Bool, readableNonsecure: Bool) -> TermCorrection? {
        // Two looks: a reading counts once it has stood for a moment.
        for look in [now, now + 0.3] { observe(value: value, now: look, sameFocusedField: sameFocusedField, readableNonsecure: readableNonsecure) }
        return candidate
    }

    static func oneLetterEdit(_ source: String, _ target: String) -> Bool {
        let a = Array(source), b = Array(target)
        guard abs(a.count - b.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if a.count >= b.count { i += 1 }
            if b.count >= a.count { j += 1 }
        }
        return edits + (a.count - i) + (b.count - j) == 1
    }

    static func replacement(_ original: String, _ current: String) -> TermCorrection? {
        let before = original.components(separatedBy: " ")
        let after = current.components(separatedBy: " ")
        guard before.count == after.count else { return nil }
        let changes = before.indices.filter { before[$0] != after[$0] }
        guard changes.count == 1, let index = changes.first else { return nil }
        let source = before[index].lowercased()
        let target = after[index].lowercased()
        guard source != target, source.count >= 3, target.count >= 3,
              source.count <= 40, target.count <= 40,
              source.unicodeScalars.allSatisfy(CharacterSet.letters.contains),
              target.unicodeScalars.allSatisfy(CharacterSet.letters.contains),
              Self.oneLetterEdit(source, target) else { return nil }
        // Structural candidate only. Even one letter can change meaning; ledger needs an eligibility gate.
        return TermCorrection(source: source, target: target)
    }
}

@main struct ObservationChecks {
    static func main() {
        func tracker(_ value: String = "🙂 Acme done") -> DictationObservation {
            DictationObservation(value: value, insertedRange: NSRange(location: 3, length: 9), now: 0)!
        }
        let corrected = TermCorrection(source: "acme", target: "akme")
        var observation = tracker()
        assert(observation.observeCandidate(value: "🙂 Akme done", now: 1,
                                   sameFocusedField: true, readableNonsecure: true) == corrected)
        assert(observation.range == NSRange(location: 3, length: 9))
        assert(observation.observeCandidate(value: "🙂 Acme done", now: 2,
                                   sameFocusedField: true, readableNonsecure: true) == nil)
        var outside = tracker()
        _ = outside.observeCandidate(value: "x🙂 Acme done", now: 1,
                            sameFocusedField: true, readableNonsecure: true)
        assert(!outside.stopped && outside.edited == "Acme done")  // an edit before the span only moves it
        var appended = tracker()
        _ = appended.observeCandidate(value: "🙂 Akme done more", now: 1,
                             sameFocusedField: true, readableNonsecure: true)
        assert(!appended.stopped && appended.edited == "Akme done more")  // a fix and more typing between two looks stays attributed
        var sent = tracker()
        _ = sent.observeCandidate(value: "🙂 Akme done", now: 1, sameFocusedField: true, readableNonsecure: true)
        _ = sent.observeCandidate(value: "🙂 ", now: 2, sameFocusedField: true, readableNonsecure: true)
        assert(sent.stopped && sent.edited == "Akme done")  // Return sent the message: the fix stands
        for reset in ["", "\n", " \n\t ", "\r\n", "\u{00A0}"] {
            for prior in [nil, "Acme done", "Akme done"] as [String?] {
                var item = tracker()
                if let prior {
                    _ = item.observeCandidate(value: "🙂 " + prior, now: 1,
                                     sameFocusedField: true, readableNonsecure: true)
                }
                _ = item.observeCandidate(value: "🙂 " + reset, now: 2,
                                 sameFocusedField: true, readableNonsecure: true)
                assert(item.stopped && item.stopReason == .spanCleared)
                assert(item.edited == prior && item.candidate == (prior == "Akme done" ? corrected : nil))
                _ = item.observeCandidate(value: "", now: 3,
                                 sameFocusedField: false, readableNonsecure: true)
                assert(item.edited == prior)
            }
        }
        aroundTheSpan()
        typedKeys()
        for reason in ["expiry", "focus", "secure"] {
            var item = tracker()
            _ = item.observeCandidate(value: "🙂 Acme done",
                             now: reason == "expiry" ? 60 : 1,
                             sameFocusedField: reason != "focus", readableNonsecure: reason != "secure")
            assert(item.stopped)
        }
        for value in ["🙂 ACME done", "🙂 Acme! done", "🙂 done", "🙂 Acme undone now", "🙂 I decline"] {
            var item = tracker()
            assert(item.observeCandidate(value: value, now: 1,
                                sameFocusedField: true, readableNonsecure: true) == nil)
        }
        assert(DictationObservation(value: "🙂", insertedRange: NSRange(location: 1, length: 1), now: 0) == nil)
        for (focused, readable, time, retained) in [(true, false, 2.0, false),
                                                     (false, false, 60.0, false),
                                                     (false, true, 2.0, true),
                                                     (true, true, 60.0, true),
                                                     (true, true, .nan, false)] {
            var item = tracker()
            _ = item.observeCandidate(value: "🙂 Akme done", now: 1,
                             sameFocusedField: true, readableNonsecure: true)
            _ = item.observeCandidate(value: "", now: time,
                             sameFocusedField: focused, readableNonsecure: readable)
            assert(item.stopped && (item.candidate != nil) == retained)
        }
        for fragment in ["e\u{301}", "👩‍💻", "🇺🇸"] {
            assert(DictationObservation(value: fragment, insertedRange: NSRange(location: 0, length: 1), now: 0) == nil)
        }
        assert(DictationObservation(value: "Acmes", insertedRange: NSRange(location: 0, length: 4), now: 0) == nil)
        var combined = DictationObservation(value: "e\u{301} Acme", insertedRange: NSRange(location: 3, length: 4), now: 0)!
        assert(combined.observeCandidate(value: "e\u{301} Akme", now: 1,
                                sameFocusedField: true, readableNonsecure: true) == corrected)
        print("Observation checks passed")
    }

    /// The field holds other text around the dictation.
    static func aroundTheSpan() {
        /// A dictation between other text, then the field's values, each standing for half a second.
        func watch(_ values: [String]) -> DictationObservation {
            var o = DictationObservation(value: "Hi Sam. Call Acme today. Thanks", insertedRange: NSRange(location: 8, length: 16), now: 0)!
            for (i, value) in values.enumerated() {
                for look in [0, 0.25] { o.observe(value: value, now: Double(i + 1) / 2 + look, sameFocusedField: true, readableNonsecure: true) }
            }
            return o
        }
        let fixed = "Hi Sam. Call Akme today. Thanks", span = "Call Akme today."
        for sent in ["", "\n", "\u{200B}\n"] {
            let o = watch([fixed, sent.replacingOccurrences(of: "\u{200B}", with: " ")])
            assert(o.stopReason == .spanCleared && o.edited == span)  // sent, with text around the dictation
        }
        // A fix first, then an edit outside; and the other way round.
        assert(watch([fixed, "Hi Sam, hello. Call Akme today. Thanks"]).edited == span)
        assert(watch([fixed, "Hi Sam. Call Akme today. Thanks a lot"]).edited == span)
        assert(watch(["Hi Samuel. Call Acme today. Thanks", "Hi Samuel. Call Akme today. Thanks"]).edited == span)
        assert(watch(["Hi Sam. Call Acme today. Thank you", "Hi Sam. Call Akme today. Thank you"]).edited == span)
        assert(watch(["Call Acme today. Thanks", "Call Acme today.", "Call Akme today."]).edited == span)
        assert(!watch([fixed, "Hi Sam, hello. Call Akme today. Thanks"]).stopped)
        // Text deleted in front of the dictation and typed anew, also with a word that the dictation has.
        let code = watch([fixed, "Call Akme today. Thanks", "mCall Akme today. Thanks", "my code. Call 4411 Call Akme today. Thanks"])
        assert(!code.stopped && code.edited == span)
        // The last word deleted and typed anew is the dictation's, typing after it is not.
        let end = NSRange(location: 0, length: 9)
        var anew = DictationObservation(value: "Call Acme", insertedRange: end, now: 0)!
        for (i, value) in ["Call", "Call Ak", "Call Akme", "Call Akme", "Call Akme pw", "Call Akme pw Acme"].enumerated() { anew.observe(value: value, now: Double(i + 1), sameFocusedField: true, readableNonsecure: true) }
        assert(anew.edited == "Call Akme" && anew.range == end)
        // Typed on, then deleted back into the dictation to fix its last word; the same in front of it.
        for (before, after) in [("", ""), ("Hi. ", " Bye")] {
            func last(_ said: String, _ values: [String]) -> DictationObservation {
                var o = DictationObservation(value: before + said + after, insertedRange: NSRange(location: (before as NSString).length, length: (said as NSString).length), now: 0)!
                for (i, value) in values.enumerated() { for look in [0, 0.25] { o.observe(value: before + value + after, now: Double(i + 1) / 2 + look, sameFocusedField: true, readableNonsecure: true) } }
                return o
            }
            for cut in [["Call Acm"], ["Call "], ["Call"], ["Call Acme and ", "Call Acme ", "Call "]] {
                let back = last("Call Acme", ["Call Acme and", "Call Acme and then"] + cut + [ "Call Akm", "Call Akme"])
                assert(!back.stopped && back.edited == "Call Akme")
            }
            assert(last("Call Acme", ["my Call Acme", "my old Call Acme", "my Ring Acme"]).edited?.hasSuffix("Ring Acme") == true)
            // A spacing fix leaves fewer words; typing on after it is still not part of it, a missing last word is.
            let spaced = last("open the git hub", ["open the GitHub", "open the GitHub 4411", "open the GitHub 4411 is"])
            assert(spaced.edited == "open the GitHub")
            assert(last("ship it to Acme", ["ship it to", "ship it to Ak", "ship it to Akme"]).edited == "ship it to Akme")
        }
        // Other text in the same field is not an edit of the dictation; the fix before it stands, the new text is never taken.
        let replaced = watch([fixed, "Something else entirely"])
        assert(replaced.stopReason == .outsideAnchorsChanged && replaced.edited == span)
        assert(watch([fixed, "Hi Sam. Call Acme today. Thanks"]).edited == "Call Acme today.")  // undone in the field

        halfTyped()

        // Where a dictation stands in the field.
        let value = "Call Acme, then Acme"
        assert(DictationObservation.span(of: "Acme", in: value, at: 16) == NSRange(location: 16, length: 4))
        assert(DictationObservation.span(of: "Acme", in: value, at: nil) == nil && DictationObservation.span(of: "Acme", in: value, at: 400) == nil)
        assert(DictationObservation.span(of: "then", in: value, at: 0) == NSRange(location: 11, length: 4))
        assert(DictationObservation.span(of: "there", in: value, at: nil) == nil)
        assert(DictationObservation.plain("Call\u{00A0}Acme ") == "Call Acme ")
    }

    /// A field is read a few times a second, so the last letters and Return can both come after the last look.
    static func halfTyped() {
        /// The field's values and when each was seen, for a dictation at `at`.
        func watch(_ value: String, _ at: NSRange, _ looks: [(Double, String)]) -> String? {
            var o = DictationObservation(value: value, insertedRange: at, now: 0)!
            for (now, value) in looks { o.observe(value: value, now: now, sameFocusedField: true, readableNonsecure: true) }
            return o.edited
        }
        for (before, after) in [("", ""), ("Hi. ", ""), ("", " Bye"), ("Hi. ", " Bye")] {
            func field(_ s: String) -> String { before + s + after }
            let at = NSRange(location: (before as NSString).length, length: 9)
            func sent(_ looks: [(Double, String)], _ last: String = "") -> String? { watch(field("Call Acme"), at, looks.map { ($0.0, field($0.1)) } + [(looks.last!.0 + 0.1, last)]) }
            assert(sent([(1, "Call A"), (1.1, "Call Ak"), (1.2, "Call Akm")]) == nil)  // the "e" was never seen
            assert(sent([(1, "Call Akm")], before.isEmpty && after.isEmpty ? "" : "Other") == nil)
            assert(sent([(1, "Call Akm"), (1.1, "Call Akme"), (1.2, "Call Akme"), (1.35, "Call Akme")]) == "Call Akme")
            assert(sent([(1, "Call Acme")]) == "Call Acme")
            // Typing on after a fix, or in front of it, does not make the fix fresh again and is not part of it.
            assert(sent([(1, "Call Akme"), (1.25, "Call Akme a"), (1.5, "Call Akme at no")]) == "Call Akme")
            assert(sent([(1, "Call Akme"), (1.25, "pCall Akme"), (1.5, "pw x1 Call Akme")]) == "Call Akme")
            // A word added first must not hide that the last one is half typed.
            for added in ["Call over Acme", "Please Call Acme"] {
                assert(sent([(1, added), (4, added), (5, added.replacingOccurrences(of: "Acme", with: "")), (5.1, added.replacingOccurrences(of: "Acme", with: "Akm"))])?.contains("Akm") != true)
            }
            // A fix that stood stays when a second one is cut off, unless it was undone.
            assert(sent([(1, "Call Akme"), (3.1, "Call Akme"), (3.2, "Cal Akme")]) == "Call Akme")
            assert(sent([(1, "Call Akme"), (3.1, "Call Akme"), (3.2, "Call Acme")]) == "Call Acme")
            assert(sent([(1, "Call Akme"), (3.1, "Call Akme"), (3.2, "Call Acme"), (3.3, "Call Ac")]) == nil)
        }
    }

    /// A field followed by the keys typed in it.
    static func typedKeys() {
        typealias Key = KeystrokeSpan.Key
        /// Each group of keys falls between two looks at the span; `leaves` also moves the focus in the last one.
        func watch(_ groups: [[Key]], leaves: Bool = false, secure: Bool = false) -> DictationObservation {
            var span = KeystrokeSpan("Call Acme")
            span.resolve = { readings in readings.first { $0 == "Call Akme" } }
            var o = DictationObservation(value: span.value, insertedRange: NSRange(location: 0, length: 9), now: 0)!
            for (i, keys) in groups.enumerated() {
                keys.forEach { span.apply($0) }
                span.refresh()
                let last = i == groups.count - 1
                o.observe(keys: span, now: Double(i + 1) / 4, sameFocusedField: !(leaves && last), readableNonsecure: !(secure && last))
            }
            return o
        }
        let fix: [Key] = Array(repeating: .backspace(word: false), count: 3) + "kme".map { .text(String($0)) }
        assert(watch([fix, [.other]]).edited == "Call Akme" && watch([fix, [.other]]).stopReason == .focusDeparted)  // ⌘Return, ⌘V
        assert(watch([fix + [.text("\r")]]).edited == "Call Akme")  // fixed and sent between two looks
        assert(watch([Array(fix.dropLast()), [fix.last!, .text("\r")]]).edited == "Call Akme")  // not the half-typed word
        assert(watch([fix], leaves: true).edited == "Call Akme")
        assert(watch([[.noEdit, .text("")] + fix]).edited == "Call Akme")  // ⌘C, a dead key
        assert(watch([[.jump, .jump] + fix]).edited == "Call Akme")  // ↑ or ⌘←, then somewhere in the text
        assert(watch([fix, [.forwardDelete]]).edited == "Call Akme")
        assert(watch([fix, [.undo]]).edited == nil && watch([fix, [.undo]]).stopReason == .undone)
        assert(watch([fix, []], secure: true).edited == nil && watch([fix, [.undo]], secure: true).stopReason == .accessLost)
        assert(watch([[.text("\r")]]).edited == "Call Acme")  // sent unchanged is seen as unchanged
    }
}
