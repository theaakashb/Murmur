import SwiftUI

// The History row's Professional hint. It appears after enough use, on a dictation Professional would visibly
// improve (ProfessionalHint.swift), and offers to turn Professional on. Nothing is sent.

struct ProfessionalHintLine: View {
    @ObservedObject var hint: ProfessionalHint
    @ObservedObject var controller: AppController
    let entry: HistoryEntry

    var body: some View {
        if hint.state.offerID == entry.id { card }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ProfessionalSignal.sentence(ProfessionalSignal.reasons(entry.rawText))).font(WindowType.body(14)).foregroundStyle(Palette.ink80)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Use Professional") { controller.cleanupStyle = .professional; controller.settingsChanged(); hint.finish() }.buttonStyle(InkButtonStyle(kind: .filled)).fixedSize()
                Button("Not now") { hint.dismiss() }.buttonStyle(InkButtonStyle(kind: .plain)).fixedSize()
            }
            if controller.cleanupChoice != .customAPI { Text("Professional runs on this Mac with the Local model.").font(WindowType.body(13)).foregroundStyle(Palette.ink64).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.accent16).padding(.bottom, 12)
    }
}
