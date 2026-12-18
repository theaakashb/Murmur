import SwiftUI

extension AppController {
    /// Why the dictation shortcut can't be this key: it is the separate voice edit shortcut.
    func voiceEditConflict(keyCode: Int64, modifiers: CGEventFlags) -> String? {
        guard let edit = VoiceEditTrigger(stored: voiceEditShortcut).separateShortcut, edit.matches(keyCode: keyCode, modifiers: modifiers) else { return nil }
        return "That is your voice edit shortcut. Pick another key."
    }
}

/// Settings → Dictation: how voice edit is started. Default is the dictation key itself, when text is selected.
struct VoiceEditShortcutSettings: View {
    @ObservedObject var controller: AppController
    @State private var separate = false
    private enum Choice: Hashable { case sameKey, separate, off }
    private var trigger: VoiceEditTrigger { VoiceEditTrigger(stored: controller.voiceEditShortcut) }
    private var choice: Choice {
        if separate || trigger.separateShortcut != nil { return .separate }
        return trigger == .off ? .off : .sameKey
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Voice edit shortcut").font(.system(size: 13))
                Spacer()
                Picker("Voice edit shortcut", selection: Binding(
                    get: { choice },
                    set: { next in
                        separate = next == .separate
                        switch next {
                        case .sameKey: controller.voiceEditShortcut = EditTrigger.sameKey
                        case .off: controller.voiceEditShortcut = EditTrigger.off
                        case .separate: break
                        }
                    })) {
                    Text("Same as dictation key, when text is selected").tag(Choice.sameKey)
                    Text("A separate shortcut").tag(Choice.separate)
                    Text("Off").tag(Choice.off)
                }.labelsHidden().frame(minWidth: 340, maxWidth: 360)
            }
            if choice == .separate {
                ShortcutRecorder(controller: controller, target: \.voiceEditShortcut, resetTo: EditTrigger.sameKey)
                Text("A key that also edits text, such as ⌃E, is used only when text is selected. Otherwise it works as usual.")
                    .font(WindowType.body(13)).foregroundStyle(Palette.ink70).fixedSize(horizontal: false, vertical: true)
            }
            Text(choice == .off
                ? "Voice edit is off. Your dictation shortcut always dictates; if text is selected, dictation replaces it as usual."
                : "Select text, press the shortcut and say how to change it. To replace selected text by dictation, delete it first, or pick a separate voice edit shortcut or Off. Works with Apple Intelligence (macOS 26) or your own API key; pasting the result makes rich text plain.")
                .font(WindowType.body(13)).foregroundStyle(Palette.ink70).fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 12)
    }
}
