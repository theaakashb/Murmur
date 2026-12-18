import Foundation
import Carbon.HIToolbox

// Which keys can be voice edit's separate shortcut. Needs only Shortcut.swift, so it is checked on its own.

/// Voice edit's trigger setting (`Prefs.voiceEditShortcut`), decoded. Unknown or old values fall back to the default,
/// "Same as dictation key, when text is selected", so existing settings keep working.
enum VoiceEditTrigger: Equatable {
    case sameKey, off
    case separate(CustomShortcut)

    init(stored: String) {
        if stored == EditTrigger.off { self = .off }
        else if stored != EditTrigger.sameKey, case .custom(let shortcut) = ShortcutBinding(stored: stored) { self = .separate(shortcut) }
        else { self = .sameKey }
    }
    /// The recorded shortcut, when voice edit has its own key.
    var separateShortcut: CustomShortcut? { if case .separate(let shortcut) = self { return shortcut }; return nil }
    /// The dictation key starts a voice edit when text is selected; otherwise it dictates as usual.
    var usesDictationKey: Bool { self == .sameKey }
    /// Whether voice edit is on at all.
    var isOn: Bool { self != .off }
}

extension CustomShortcut {
    /// Why a key can't be the separate voice edit shortcut: whatever can't be a dictation shortcut, the dictation key itself,
    /// and the chords Murmur already keeps (⌃⌘C, ⌃⌘V, ⌃⌘Z). A plain text-editing key such as ⌃E is allowed: it is captured only on a selection.
    static func editRefusal(keyCode: Int64, modifiers: CGEventFlags, dictation: String) -> String? {
        if let reason = refusal(keyCode: keyCode, modifiers: modifiers) { return reason }
        let flags = modifiers.intersection(relevant)
        if keyCode == Int64(kVK_ANSI_Z) && flags == [.maskControl, .maskCommand] { return "⌃⌘Z undoes a canceled dictation." }
        if ShortcutBinding(stored: dictation).matches(keyCode: keyCode, modifiers: flags) { return "That is your dictation shortcut. Pick another key." }
        return nil
    }
    /// This shortcut is the same key with the same modifiers.
    func matches(keyCode code: Int64, modifiers flags: CGEventFlags) -> Bool {
        code == keyCode && flags.intersection(Self.relevant) == modifiers
    }
}

extension ShortcutBinding {
    /// This binding is the same key with the same modifiers.
    func matches(keyCode code: Int64, modifiers flags: CGEventFlags) -> Bool {
        switch self {
        case .rightOption, .fn: return false // Modifier keys on their own can't be recorded as a voice edit shortcut.
        case .controlOptionSpace: return code == keyCode && flags == [.maskControl, .maskAlternate]
        case .custom(let shortcut): return shortcut.matches(keyCode: code, modifiers: flags)
        }
    }
}
