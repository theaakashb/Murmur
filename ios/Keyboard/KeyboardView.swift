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
                GlobeKey(controller: model.inputController) { model.nextKeyboard() }
                    .frame(width: 44, height: 44)
                    .padding(.leading, 4)
            }
        }
    }
}

// MARK: Shared pieces

/// The globe key, a UIKit button like the system keyboards': every touch goes to the controller's
/// `handleInputModeList(from:with:)`, so a tap switches to the next keyboard and a long press shows the keyboard list.
/// VoiceOver activation switches to the next keyboard. Without a controller (the UI-test harness) a tap calls `fallback`.
struct GlobeKey: UIViewRepresentable {
    weak var controller: UIInputViewController?
    let fallback: () -> Void

    final class Button: UIButton {
        var activate: () -> Void = {}
        override func accessibilityActivate() -> Bool { activate(); return true }
    }

    func makeUIView(context: Context) -> Button {
        let b = Button(type: .system)
        b.setImage(UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
        b.tintColor = .label
        b.accessibilityLabel = "Next keyboard"
        Self.wire(b, controller: controller, fallback: fallback)
        return b
    }

    func updateUIView(_ b: Button, context: Context) { Self.wire(b, controller: controller, fallback: fallback) }

    static let fallbackAction = UIAction.Identifier("globe.fallback")

    /// Points the button at the current controller; the controller can attach after the view is first made.
    static func wire(_ b: Button, controller: UIInputViewController?, fallback: @escaping () -> Void) {
        b.removeTarget(nil, action: nil, for: .allEvents)
        b.removeAction(identifiedBy: fallbackAction, for: .primaryActionTriggered)
        if let controller {
            b.addTarget(controller, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
            b.activate = { [weak controller] in controller?.advanceToNextInputMode() }
        } else {
            b.addAction(UIAction(identifier: fallbackAction) { _ in fallback() }, for: .primaryActionTriggered)
            b.activate = fallback
        }
    }
}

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
                    Button { model.statusTapped() } label: { ListeningChip(readiness: model.speechReadiness) }
                        .accessibilityLabel(ListeningChip.spoken(model.speechReadiness))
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
        case .talking: return model.speechReadiness == .ready ? "Recording" : "Recording · getting ready…"
        case .starting: return model.finishQueued ? "Finishing…" : "Starting…"
        default: return model.hasFullAccess ? "Tap to record" : "Finish setup"
        }
    }
}

/// The app is listening in the background. "Ready" only while the speech model is loaded; no countdown
/// (a ticking timer read as if Murmur were recording).
private struct ListeningChip: View {
    var readiness: SpeechReadiness = .ready
    static func spoken(_ readiness: SpeechReadiness) -> String {
        switch readiness {
        case .ready: return "Ready in the background"
        case .loading: return "Getting ready"
        case .unavailable: return "Not ready"
        }
    }
    private var title: String {
        switch readiness {
        case .ready: return "Ready"
        case .loading: return "Getting ready…"
        case .unavailable: return "Not ready"
        }
    }
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(readiness == .ready ? blue : muted).frame(width: 7, height: 7)
            Text(title).lineLimit(1).minimumScaleFactor(0.7)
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
            Text(model.speechReadiness == .ready ? "Tidying up…" : "Getting ready…").font(.footnote).foregroundStyle(muted).lineLimit(1).minimumScaleFactor(0.6).dynamicTypeSize(...controlType)
            Spacer(minLength: 0)
        }
    }
}

private struct StatusPanel: View {
    @ObservedObject var model: KeyboardModel
    var body: some View {
        VStack(spacing: 10) {
            Text(heading).font(.footnote).foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true).dynamicTypeSize(...controlType)
            GeometryReader { geo in
                ScrollView {
                    Text(bodyText)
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
    private var heading: String {
        switch model.speechReadiness {
        case .ready: return "Ready in the background"
        case .loading: return "Getting ready…"
        case .unavailable: return "Not ready"
        }
    }
    private var bodyText: String {
        switch model.speechReadiness {
        case .ready:
            return "Murmur is ready in the background. Nothing is recorded until you tap the record button."
        case .loading:
            return "Murmur is loading the speech model. You can record now; the text takes a moment longer until it's ready. Nothing is recorded until you tap the record button."
        case .unavailable:
            return "The speech model isn't loaded, so Murmur isn't ready yet. Tap the record button to load it. Nothing is recorded until you tap."
        }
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
