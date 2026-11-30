import AppKit
import SwiftUI

/// Consent is independent of Settings, including when a detected call starts from its offer.
@MainActor final class MeetingConsentPresenter {
    private var panel: NSPanel?

    func show(source: MeetingSource, body: String, done: @escaping (Bool) -> Void) {
        panel?.orderOut(nil)
        let next = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        next.title = "Start Meeting Notes"
        next.isReleasedWhenClosed = false; next.hidesOnDeactivate = false
        next.level = .floating
        next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: MeetingConsentSheet(source: source, text: body) { [weak self] acknowledged in
            self?.panel?.orderOut(nil); self?.panel = nil
            done(acknowledged)
        })
        panel = next
        next.present(host)
    }
}

struct MeetingConsentSheet: View {
    let source: MeetingSource
    let text: String
    let done: (Bool) -> Void
    @State private var ticked = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(MeetingConsent.title).font(WindowType.body(20, weight: .bold))
            lede(text)
            Toggle(MeetingConsent.acknowledgement, isOn: $ticked).toggleStyle(.checkbox).font(WindowType.body(14, weight: .semibold))
            HStack {
                Spacer()
                Button("Cancel") { done(false) }.buttonStyle(InkButtonStyle(kind: .plain)).keyboardShortcut(.cancelAction)
                Button("Start Meeting Notes") { done(true) }.buttonStyle(InkButtonStyle(kind: .filled)).disabled(!ticked).keyboardShortcut(.defaultAction)
            }
        }
        .modalCard(width: 460)
    }
}
