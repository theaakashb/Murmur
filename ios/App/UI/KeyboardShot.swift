import SwiftUI

/// UI-test only: the real KeyboardView and KeyboardModel hosted under a mock message field, one state per launch
/// (`-kbstate idle|idle-off|loading|notready|noaccess|talking|starting|processing|status|status-loading|confirm|confirm-short|off|failed|setup`),
/// plus `-kbglobe` to show the globe key as it is when the host needs an input-mode switch.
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
            KeyboardView(model: model)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("keyboardPanel")
                .background(Color(UIColor.systemGray5))
        }
        .background(Palette.card.ignoresSafeArea()).foregroundStyle(Palette.ink)
        .onAppear {
            model.hasFullAccess = state != "setup" && state != "noaccess"
            model.phase = .keys; model.undo = nil
            model.needsInputModeSwitchKey = ProcessInfo.processInfo.arguments.contains("-kbglobe")
            switch state {
            case "talking": model.phase = .talking; model.levels = [0.2, 0.5, 0.9, 0.6, 0.8, 0.4, 0.15]
            case "starting": model.phase = .starting
            case "processing": model.phase = .processing
            case "status": model.phase = .status
            case "status-loading": model.phase = .status
            case "off": model.phase = .off
            case "failed": model.phase = .failed("Murmur stopped before answering. Check History.")
            case "setup": model.phase = .setup
            #if DEBUG
            case "confirm":
                model.phase = .confirm
                model.confirmationText = "Hey Sam, I’m running about fifteen minutes late because the train stopped outside the station. Can you start without me? I’ll order the coffee when I get there, and I’ll bring the printed notes for the afternoon review. If the meeting runs long, could you push the follow-up to Thursday morning? I’ll send the updated numbers tonight once I’ve had a chance to check them against the spreadsheet."
            case "confirm-short":
                model.phase = .confirm
                model.confirmationText = KeyboardSeed.shortText
            #endif
            default: break
            }
            model.listening = ["idle", "loading", "notready", "status", "status-loading"].contains(state)
            model.speechReadiness = state == "loading" || state == "status-loading" ? .loading : state == "notready" ? .unavailable : .ready
            model.listeningUntil = model.listening ? Date().addingTimeInterval(12 * 60 + 30) : nil
        }
    }
}
