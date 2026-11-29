import Foundation

/// The header lines the model was trained on, built here from the app's semantic fields so the format lives in one place
/// (MurmurModel `common.screen_text` for the screen line). Foundation only; app/check_local_cleanup.swift compiles this file.
enum PromptHeader {
    static let maximumTerms = 12
    static let maximumScreenCharacters = 400

    /// `[tone:]`, `[mode:]`, `[vocab:]` and `[screen:]`, each on its own line, or "" when there is none. A rewrite preset
    /// (non-empty `mode`) never takes screen text.
    static func make(tone: String, mode: String, terms: [String], selected: String, clipboard: String, window: String) -> String {
        var lines: [String] = []
        if tone == "formal" { lines.append("[tone: formal]") }
        if ["email", "notes", "prompt"].contains(mode) { lines.append("[mode: \(mode)]") }
        let vocab = terms.prefix(maximumTerms).map { $0.replacingOccurrences(of: ";", with: ",").replacingOccurrences(of: "\n", with: " ") }
        if !vocab.isEmpty { lines.append("[vocab: " + vocab.joined(separator: "; ") + "]") }
        let screen = mode.isEmpty ? screenLine(selected: selected, clipboard: clipboard, window: window) : ""
        if !screen.isEmpty { lines.append("[screen: " + screen + "]") }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// Selected, clipboard and window text in that order, whitespace collapsed, "[" "]" written "(" ")", at most 400 characters.
    static func screenLine(selected: String, clipboard: String, window: String) -> String {
        let parts = [selected, clipboard, window].map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }
        return String(parts.joined(separator: " | ").replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")").prefix(maximumScreenCharacters))
    }
}
