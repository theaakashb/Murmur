import SwiftUI

private let blue = Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255)
private func dyn(_ light: UIColor, _ dark: UIColor) -> Color { Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light }) }
private let chipFill = dyn(.white, UIColor(white: 0.34, alpha: 1))
private let muted = dyn(UIColor(red: 0.31, green: 0.35, blue: 0.30, alpha: 1), UIColor(white: 0.75, alpha: 1))
/// The filled Finish circle and Stop chip: near-black in light mode, near-white in dark mode, so both stand out from the
/// keyboard's background by at least 3:1 (WCAG non-text contrast). The glyph or label on them flips with it.
enum KeyboardInk {
    static let fill = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.93, alpha: 1) : UIColor(red: 0.125, green: 0.133, blue: 0.122, alpha: 1) }
    static let onFill = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.125, green: 0.133, blue: 0.122, alpha: 1) : .white }
}
private let inkFill = Color(KeyboardInk.fill)
private let onInk = Color(KeyboardInk.onFill)
/// Buttons and status lines scale with Dynamic Type up to a size that still fits the keyboard's fixed height; messages
/// scale further and scroll.
private let controlType = DynamicTypeSize.accessibility2

struct KeyboardView: View {
    static let height: CGFloat = 252
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 5) {
            switch model.phase {
            case .keys, .starting, .talking: RecordingPanel(model: model)
            case .processing: ProcessingPanel(model: model)
            case .status: StatusPanel(model: model)
            case .confirm: ConfirmPanel(model: model)
            case .off: MessagePanel(text: "Murmur isn't ready in the background. Open Murmur to start.", button: "Cancel", model: model)
            case .failed(let why): MessagePanel(text: why, button: "OK", model: model)
            case .setup: MessagePanel(text: "Allow Full Access in Settings › Keyboards › Murmur.", button: "Back", model: model)
            }
        }
        .padding(.horizontal, 4).padding(.top, 6).padding(.bottom, 4)
        .frame(height: Self.height, alignment: .top)
        .overlay(alignment: .bottomLeading) {
            // iOS requires the next-keyboard key whenever the host needs an input-mode switch (App Review 4.4.1).
            if model.needsInputModeSwitchKey {
                Button { model.nextKeyboard() } label: {
                    Image(systemName: "globe").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Next keyboard")
                .padding(.leading, 4)
            }
        }
    }
}

// MARK: Shared pieces

private struct Bars: View {
    var heights: [CGFloat] = [6, 15, 9, 12, 5]
    var width: CGFloat = 3
    var spacing: CGFloat = 2
    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(heights.indices, id: \.self) { RoundedRectangle(cornerRadius: width / 2).frame(width: width, height: heights[$0]) }
        }
    }
}

private struct Chip: View {
    let title: String
    var fill: Color = chipFill
    var ink: Color = .primary
    var body: some View {
        Text(title).font(.subheadline.weight(.medium)).foregroundStyle(ink)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .dynamicTypeSize(...controlType)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(fill, in: Capsule())
            .frame(minHeight: 44)
    }
}

private struct RoundButton: View {
    let symbol: String, label: String, filled: Bool
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(filled ? onInk : .primary)
                .frame(width: 40, height: 40)
                .background(filled ? inkFill : chipFill, in: Circle())
                .frame(width: 44, height: 44)
        }
        .disabled(disabled)
        .opacity(disabled ? 0.3 : 1)
        .accessibilityLabel(label)
    }
}

/// The app's five-bar waveform: flat when idle, live while recording.
private struct Waveform: View {
    let levels: [Float]
    var body: some View {
        HStack(spacing: 5) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule().fill(blue).frame(width: 5, height: 8 + CGFloat(levels[i]) * 36)
            }
        }
        .animation(.easeOut(duration: 0.1), value: levels)
        .accessibilityHidden(true)
    }
}

// MARK: Recording format

/// The keyboard's one look: Cancel top left, status top centre, Finish top right, the waveform and the large centred
/// record button. Idle shows the same format with a flat waveform and a record button; recording shows the live
/// waveform with the same Cancel and Finish in the same places.
private struct RecordingPanel: View {
    @ObservedObject var model: KeyboardModel
    private var recording: Bool { model.phase != .keys }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                RoundButton(symbol: "xmark", label: "Cancel dictation", filled: false, disabled: !recording) { model.cancelTapped() }
                Spacer(minLength: 0)
                if model.phase == .talking {
                    TimelineView(.periodic(from: model.startedAt, by: 1)) { ctx in
                        let s = Int(ctx.date.timeIntervalSince(model.startedAt))
                        Chip(title: String(format: "%d:%02d", s / 60, s % 60)).monospacedDigit()
                            .accessibilityLabel("Recording time \(s) seconds")
                    }
                } else if model.phase == .keys, model.hasFullAccess, model.listening {
                    Button { model.statusTapped() } label: { ListeningChip() }
                        .accessibilityLabel(ListeningChip.spoken)
                        .accessibilityHint("Shows Stop")
                }
                Spacer(minLength: 0)
                RoundButton(symbol: "checkmark", label: "Finish dictation", filled: true, disabled: !recording) { model.finishTapped() }
            }
            .frame(minHeight: 44)
            Spacer(minLength: 0)
            Group {
                if model.phase == .keys {
                    Button { model.micTapped() } label: {
                        Bars(heights: [9, 22, 13, 18, 7], width: 5, spacing: 3.5).foregroundStyle(.white)
                            .frame(width: 80, height: 80)
                            .background(blue, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.hasFullAccess ? "Dictate" : "Finish setup, turn on Full Access")
                } else {
                    Color.clear   // keeps the waveform and label in place while recording
                }
            }
            .frame(height: 80)
            Waveform(levels: model.phase == .talking ? model.levels : [Float](repeating: 0, count: 7))
                .frame(height: 44)
            Text(statusText).font(.footnote).foregroundStyle(muted)
                .lineLimit(1).minimumScaleFactor(0.6).dynamicTypeSize(...controlType)
            Spacer(minLength: 0)
        }
    }

    private var statusText: String {
        switch model.phase {
        case .talking: return "Recording"
        case .starting: return model.finishQueued ? "Finishing…" : "Starting…"
        default: return model.hasFullAccess ? "Tap to record" : "Finish setup"
        }
    }
}

/// The app is ready in the background. No countdown: a ticking timer read as if Murmur were recording.
private struct ListeningChip: View {
    static let spoken = "Ready in the background"
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(blue).frame(width: 7, height: 7)
            Text("Ready")
        }
        .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
        .dynamicTypeSize(...controlType)
        .padding(.horizontal, 12).frame(minHeight: 36)
        .background(chipFill, in: Capsule())
        .frame(minHeight: 44)
    }
}

// MARK: Other states in the same format

private struct ProcessingPanel: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                RoundButton(symbol: "xmark", label: "Stop waiting", filled: false) { model.dismissPanel() }
                Spacer(minLength: 0)
                RoundButton(symbol: "checkmark", label: "Finish dictation", filled: true, disabled: true) {}
            }
            .frame(minHeight: 44)
            Spacer(minLength: 0)
            ProgressView()
            Text("Tidying up…").font(.footnote).foregroundStyle(muted).lineLimit(1).minimumScaleFactor(0.6).dynamicTypeSize(...controlType)
            Spacer(minLength: 0)
        }
    }
}

private struct StatusPanel: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 10) {
            Text("Ready in the background").font(.footnote).foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true).dynamicTypeSize(...controlType)
            GeometryReader { geo in
                ScrollView {
                    Text("Murmur is ready in the background. Nothing is recorded until you tap the record button.")
                        .font(.callout).foregroundStyle(muted).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: geo.size.height, alignment: .center)
                        .padding(.vertical, 2)
                }
            }
            HStack(spacing: 10) {
                Button { model.dismissPanel() } label: { Chip(title: "Stay ready") }
                Button { model.stopListeningTapped() } label: { Chip(title: "Stop", fill: inkFill, ink: onInk) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 8)
    }
}

private struct ConfirmPanel: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 10) {
            Text("Insert this dictation?").font(.footnote).foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true).dynamicTypeSize(...controlType)
            // The whole dictation wraps and scrolls in the space between the title and the buttons, so Insert and
            // Discard stay on screen however long the dictation is or large the text size.
            ScrollView {
                Text(model.confirmationText).font(.callout).foregroundStyle(.primary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 10) {
                Button { model.confirmDiscard() } label: { Chip(title: "Discard") }
                Button { model.confirmInsert() } label: { Chip(title: "Insert", fill: blue, ink: .white) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 8)
    }
}

private struct MessagePanel: View {
    let text: String, button: String
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 10) {
            // The message scrolls in the space above the button, so the button stays on screen at every text size.
            GeometryReader { geo in
                ScrollView {
                    Text(text).font(.callout).foregroundStyle(muted).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: geo.size.height, alignment: .center)
                        .padding(.vertical, 2)
                }
            }
            Button { model.dismissPanel() } label: { Chip(title: button) }
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 8)
    }
}
