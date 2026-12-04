import SwiftUI

/// In-app dictation: tap to start, tick to finish, cancel to discard. The result is copied and saved by the session.
struct DictationView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var session = ListeningSession.shared
    @State private var started = Date()
    @State private var copied = false

    var body: some View {
        VStack(spacing: 24) {
            HStack {
                Button { session.cancelDictation(); dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Cancel")
                Spacer()
                if session.state == .dictating {
                    TimelineView(.periodic(from: started, by: 1)) { c in
                        let s = Int(c.date.timeIntervalSince(started)); Text(String(format: "%d:%02d", s / 60, s % 60)).font(Fonts.body(17, .medium)).monospacedDigit()
                    }
                }
                Spacer()
                Button { session.finishDictation() } label: { Image(systemName: "checkmark").frame(width: 44, height: 44) }
                    .buttonStyle(.borderedProminent).clipShape(Circle()).accessibilityLabel("Finish").disabled(session.state != .dictating)
            }.foregroundStyle(Palette.ink)
            Spacer()
            if let error = session.lastError {
                Text(error).font(Fonts.body(15)).foregroundStyle(Palette.muted)
            } else if let r = session.lastResult, session.state != .dictating {
                Text(r.cleaned).font(Fonts.body(18)).foregroundStyle(Palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? "Copied" : "Copy") { UIPasteboard.general.string = r.cleaned; copied = true }.buttonStyle(PillButton(kind: .blue))
            } else {
                Bars(level: CGFloat(session.level)).frame(height: 80)
                Text(session.state == .processing ? "Writing it down" : "Listening").font(Fonts.body(15)).foregroundStyle(Palette.muted)
            }
            Spacer()
        }
        .padding(20).background(Palette.ground.ignoresSafeArea())
        .onAppear { started = Date(); Task { await session.beginDictation() } }
        .accessibilityElement(children: .contain)
    }
}

private struct Bars: View {
    let level: CGFloat
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            ForEach(Array(LogoBars.bars.enumerated()), id: \.offset) { _, b in
                Capsule().fill(Palette.blue).frame(width: 10, height: 12 + (b.height / 68) * 60 * max(level, 0.15))
            }
        }.animation(.easeOut(duration: 0.1), value: level).accessibilityHidden(true)
    }
}
