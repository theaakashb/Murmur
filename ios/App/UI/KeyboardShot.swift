import SwiftUI

/// UI-test only: the real KeyboardView and KeyboardModel hosted under a mock message field, one state per launch (`-kbstate idle|listening|typed|setup`).
struct KeyboardShot: View {
    let state: String
    @StateObject private var model = KeyboardModel.shared
    var body: some View {
        VStack(spacing: 0) {
            Text("Sam").font(Fonts.body(15, .semibold)).padding(.top, 12)
            Spacer()
            Text("Are you close?").font(Fonts.body(14)).padding(.horizontal, 12).padding(.vertical, 8).background(Palette.line, in: Capsule()).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
            Text(state == "typed" ? "Hey Sam, I’m running fifteen minutes late. Can you start without me?" : "Message")
                .font(Fonts.body(14)).foregroundStyle(state == "typed" ? Palette.ink : Palette.muted)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.line)).padding(12)
            KeyboardView(model: model).background(Color(UIColor.systemGray5))
        }
        .background(Palette.card.ignoresSafeArea()).foregroundStyle(Palette.ink)
        .onAppear {
            model.hasFullAccess = state != "setup"
            model.phase = .keys; model.undo = nil
            if state == "listening" { model.phase = .talking; model.levels = [0.2, 0.5, 0.9, 0.6, 0.8, 0.4, 0.15] }
            if state == "typed" { model.undo = .init(typed: "", rawTyped: "") }
            model.listening = state == "idle"; model.listeningUntil = state == "idle" ? Date().addingTimeInterval(12 * 60 + 30) : nil
        }
    }
}
