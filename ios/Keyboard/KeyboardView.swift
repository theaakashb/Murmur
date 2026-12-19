import SwiftUI

private let blue = Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255)
private func dyn(_ light: UIColor, _ dark: UIColor) -> Color { Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light }) }
private let letterKey = dyn(.white, UIColor(white: 0.42, alpha: 1))
private let darkKey = dyn(UIColor(red: 0.67, green: 0.69, blue: 0.73, alpha: 1), UIColor(white: 0.26, alpha: 1))
private let chipFill = dyn(.white, UIColor(white: 0.34, alpha: 1))
private let muted = dyn(UIColor(red: 0.31, green: 0.35, blue: 0.30, alpha: 1), UIColor(white: 0.75, alpha: 1))

struct KeyboardView: View {
    static let height: CGFloat = 252
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 5) {
            switch model.phase {
            case .keys: TopBar(model: model); Keys(model: model)
            case .starting, .talking: TalkingPanel(model: model)
            case .status: StatusPanel(model: model)
            case .processing: ProcessingPanel(model: model)
            case .confirm: ConfirmPanel(model: model)
            case .off: MessagePanel(text: "Listening is off. Open Murmur to start.", button: "Cancel", model: model)
            case .failed(let why): MessagePanel(text: why, button: "OK", model: model)
            case .setup: MessagePanel(text: "Allow Full Access in Settings › Keyboards › Murmur.", button: "Back", model: model)
            }
        }
        .padding(.horizontal, 4).padding(.top, 6).padding(.bottom, 4)
        .frame(height: Self.height, alignment: .top)
    }
}

// MARK: Logo and chips

private struct Bars: View {
    var heights: [CGFloat] = [6, 15, 9, 12, 5]
    var width: CGFloat = 3
    var body: some View {
        HStack(spacing: 2) { ForEach(heights.indices, id: \.self) { RoundedRectangle(cornerRadius: width / 2).frame(width: width, height: heights[$0]) } }
    }
}

private struct Chip: View {
    let title: String
    var fill: Color = chipFill
    var ink: Color = .primary
    var body: some View {
        Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(ink)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(fill, in: Capsule())
            .frame(minHeight: 44)
    }
}

private struct RoundButton: View {
    let symbol: String, label: String, filled: Bool, action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(filled ? Color.white : .primary)
                .frame(width: 40, height: 40)
                .background(filled ? Color(red: 0.125, green: 0.133, blue: 0.122) : chipFill, in: Circle())
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }
}

// MARK: Top bar

private struct TopBar: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        HStack(spacing: 6) {
            if model.hasFullAccess {
                if model.availableStyles.count > 1 {
                    Menu {
                        ForEach(model.availableStyles, id: \.self) { s in Button(s.chipTitle) { model.setStyle(s) } }
                    } label: { Chip(title: model.style.chipTitle + " ▾") }
                        .accessibilityLabel("Style, \(model.style.chipTitle)")
                } else {
                    // A phone that cannot run the cleanup model offers Tidy alone: no menu to pick another style.
                    Chip(title: model.style.chipTitle)
                        .accessibilityLabel("Style, \(model.style.chipTitle)")
                }
            }
            Spacer(minLength: 0)
            if model.hasFullAccess, model.listening {
                Button { model.statusTapped() } label: { ListeningChip(until: model.listeningUntil) }
                    .accessibilityLabel(ListeningChip.spoken(until: model.listeningUntil))
                    .accessibilityHint("Shows Stop listening")
            }
            if model.undo != nil {
                Button { model.undoTapped() } label: { Chip(title: "Undo") }
                    .accessibilityLabel("Undo, put back the word-for-word text")
            }
            if model.hasFullAccess {
                Button { model.micTapped() } label: {
                    Bars().foregroundStyle(.white).frame(width: 40, height: 40).background(blue, in: Circle()).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Dictate")
            } else {
                Button { model.phase = .setup } label: { Chip(title: "Finish setup", fill: Color(red: 0.125, green: 0.133, blue: 0.122), ink: .white) }
                    .accessibilityLabel("Finish setup, turn on Full Access")
            }
        }
        .frame(height: 44)
    }
}

/// Time left on the app's listening session; "On" when it listens until turned off.
private struct ListeningChip: View {
    let until: Date?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 5) {
                Circle().fill(blue).frame(width: 7, height: 7)
                Text(until.map { ListeningChip.label($0, now: ctx.date) } ?? "On").monospacedDigit()
            }
            .font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(chipFill, in: Capsule())
            .frame(minHeight: 44)
        }
    }
    static func label(_ until: Date, now: Date) -> String {
        let s = max(0, Int(until.timeIntervalSince(now).rounded(.up))); return String(format: "%d:%02d", s / 60, s % 60)
    }
    static func spoken(until: Date?) -> String {
        guard let until else { return "Listening until you turn it off" }
        let m = max(1, Int((until.timeIntervalSinceNow / 60).rounded(.up)))
        return "Listening, \(m) \(m == 1 ? "minute" : "minutes") left"
    }
}

// MARK: Keys

private struct Keys: View {
    @ObservedObject var model: KeyboardModel
    private var rows: [[String]] {
        model.symbols
            ? [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="], ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]]
            : [["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"], ["-", "/", ":", ";", "(", ")", "$", "&", "@", "”"]]
    }
    var body: some View {
        VStack(spacing: 5) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 4) { ForEach(rows[r], id: \.self) { k in Key(title: k) { model.type(k) } } }
            }
            HStack(spacing: 4) {
                Key(title: model.symbols ? "123" : "#+=", dark: true, width: 56, size: 14) { model.symbols.toggle() }
                ForEach([".", ",", "?", "!", "’"], id: \.self) { k in Key(title: k) { model.type(k) } }
                DeleteKey(model: model)
            }
            HStack(spacing: 4) {
                Key(title: "ABC", dark: true, width: 56, size: 14, label: "Switch keyboard") { model.nextKeyboard() }
                Key(title: "Murmur", size: 13, label: "Space", muted: true) { model.type(" ") }
                Key(title: "return", dark: true, width: 80, size: 14) { model.type("\n") }
            }
        }
    }
}

private struct Key: View {
    let title: String
    var dark = false
    var width: CGFloat?
    var size: CGFloat = 20
    var label: String?
    var muted = false
    let action: () -> Void
    var body: some View {
        Button { Haptics.light(); action() } label: {
            Text(title).font(.system(size: size)).foregroundStyle(muted ? Color.secondary : .primary)
                .frame(maxWidth: width == nil ? .infinity : nil).frame(width: width, height: 44)
                .background(dark ? darkKey : letterKey, in: RoundedRectangle(cornerRadius: 7))
                .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? title)
    }
}

private struct DeleteKey: View {
    @ObservedObject var model: KeyboardModel
    @State private var repeater: Task<Void, Never>?
    var body: some View {
        Image(systemName: "delete.left").font(.system(size: 16))
            .frame(width: 56, height: 44)
            .background(darkKey, in: RoundedRectangle(cornerRadius: 7))
            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard repeater == nil else { return }
                    Haptics.light(); model.backspace()
                    repeater = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        while !Task.isCancelled { model.backspace(); try? await Task.sleep(nanoseconds: 80_000_000) }
                    }
                }
                .onEnded { _ in repeater?.cancel(); repeater = nil })
            .accessibilityElement().accessibilityLabel("Delete").accessibilityAddTraits(.isButton)
            .accessibilityAction { model.backspace() }
    }
}

// MARK: Panels

private struct TalkingPanel: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 5) {
            HStack {
                RoundButton(symbol: "xmark", label: "Cancel dictation", filled: false) { model.cancelTapped() }
                Spacer()
                if model.phase == .talking {
                    TimelineView(.periodic(from: model.startedAt, by: 1)) { ctx in
                        let s = Int(ctx.date.timeIntervalSince(model.startedAt))
                        Chip(title: String(format: "%d:%02d", s / 60, s % 60)).monospacedDigit()
                            .accessibilityLabel("Recording time \(s) seconds")
                    }
                }
                Spacer()
                RoundButton(symbol: "checkmark", label: "Finish dictation", filled: true) { model.finishTapped() }
            }
            .frame(height: 44)
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                ForEach(model.levels.indices, id: \.self) { i in
                    Capsule().fill(blue).frame(width: 5, height: 8 + CGFloat(model.levels[i]) * 36)
                }
            }
            .frame(height: 44).animation(.easeOut(duration: 0.1), value: model.levels)
            .accessibilityHidden(true)
            Text(model.phase == .talking ? "Listening" : model.finishQueued ? "Finishing…" : "Starting…").font(.footnote).foregroundStyle(muted)
            Spacer(minLength: 0)
        }
    }
}

private struct StatusPanel: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(model.listeningUntil.map { "Murmur is listening. \(ListeningChip.label($0, now: ctx.date)) left." } ?? "Murmur is listening until you turn it off.")
                    .font(.callout).foregroundStyle(muted).multilineTextAlignment(.center).monospacedDigit()
            }
            HStack(spacing: 10) {
                Button { model.dismissPanel() } label: { Chip(title: "Keep listening") }
                Button { model.stopListeningTapped() } label: { Chip(title: "Stop listening", fill: Color(red: 0.125, green: 0.133, blue: 0.122), ink: .white) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ProcessingPanel: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 10) {
            HStack { RoundButton(symbol: "xmark", label: "Stop waiting", filled: false) { model.dismissPanel() }; Spacer() }.frame(height: 44)
            Spacer(minLength: 0)
            ProgressView()
            Text("Tidying up…").font(.footnote).foregroundStyle(muted)
            Spacer(minLength: 0)
        }
    }
}

private struct ConfirmPanel: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 10) {
            Text("Insert this dictation?").font(.footnote).foregroundStyle(muted)
            Text(model.confirmationText).font(.callout).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button { model.confirmDiscard() } label: { Chip(title: "Discard") }
                Button { model.confirmInsert() } label: { Chip(title: "Insert", fill: blue, ink: .white) }
            }
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 8)
    }
}

private struct MessagePanel: View {
    let text: String, button: String
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Text(text).font(.callout).foregroundStyle(muted).multilineTextAlignment(.center)
            Button { model.dismissPanel() } label: { Chip(title: button) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }
}
