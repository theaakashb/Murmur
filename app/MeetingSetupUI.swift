import AppKit
import SwiftUI

// What the Meetings page asks before the first recording: the notes route, first-time setup and the first-Stop question.

extension AppController {
    /// Saves the notes route and lets the recorder act on it (a meeting waiting for the choice); keep the two together.
    func chooseNotesRoute(_ route: MeetingNotesRoute) { meetingNotesRoute = route; meetingRecorder.notesRouteChosen(route) }
    var notesRouteOff: Bool { meetingNotesRoute == nil || meetingNotesRoute == MeetingNotesRoute.none }
}

struct MeetingNotesRoutePicker: View {
    @ObservedObject var controller: AppController
    var tooltipDetails = false
    @Binding var selection: MeetingNotesRoute
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            segmented([(MeetingNotesRoute.none, "None (transcript only)")] + (AppleSystemModel.isSupported ? [(.appleIntelligence, "Apple Intelligence")] : []), $selection, size: 14)
            HStack(spacing: 4) {
                if selection == .appleIntelligence { lede("On-device", color: Palette.ink70) }
                if tooltipDetails && selection != .appleIntelligence { SettingInfoButton(text: controller.meetingNotesDisclosure(selection)) }
            }
            if !tooltipDetails { lede(controller.meetingNotesDisclosure(selection), color: Palette.ink) }
            if selection != MeetingNotesRoute.none, let refusal = controller.meetingNotesSetupProblem(selection) { lede(refusal, color: Palette.accentInk) }
        }
    }
}

/// The Meetings page the first time it opens: meeting languages (a copy of the dictation languages to start),
/// the on-device model they need, and how notes are written. Continue saves the languages, which ends setup.
struct MeetingsSetup: View {
    @ObservedObject var controller: AppController
    @State private var languages: [String] = []

    private var model: DictationLanguages.LocalModel { DictationLanguages(codes: Set(languages))?.localModel ?? .parakeetEnglish }
    private var slot: ModelSlot { controller[keyPath: controller.speechModelSlot(for: model)] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Set up meetings").font(WindowType.body(28, weight: .bold))
                lede("Murmur \(controller.meetingTranscription == .custom ? "sends meeting audio to your custom API provider to transcribe it" : "transcribes meetings on this Mac") and can write notes when you stop. Meetings can use different languages from dictation, for example when you speak one language and the other person another.")
                DictationLanguagePicker(languages: $languages, onDevice: true, title: "What languages do you take meetings in?")
                VStack(alignment: .leading, spacing: 6) {
                    Text("Meeting transcription").font(WindowType.body(16, weight: .semibold))
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(slot.facts.title).font(WindowType.body(15, weight: .medium))
                            lede(slot.row.isReady ? "Ready ✓" : slot.row.statusText + (slot.row.isReady || slot.row.isWorking ? "" : " · needed for these languages"), color: Palette.ink70)
                        }
                        Spacer()
                        if slot.row.isWorking {
                            Button("Cancel") { slot.downloader?.cancel() }.buttonStyle(InkButtonStyle(kind: .outline))
                        } else if !slot.row.isReady {
                            Button("Download…") { controller.downloadSpeechModel(model) }.buttonStyle(InkButtonStyle(kind: .outline))
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Meeting notes").font(WindowType.body(16, weight: .semibold))
                    MeetingNotesRoutePicker(controller: controller, tooltipDetails: true, selection: Binding(get: { controller.meetingNotesRoute ?? .none }, set: controller.chooseNotesRoute))
                }
                lede("A Custom Provider for both is under Advanced in Settings → Meetings.", color: Palette.ink70)
                HStack {
                    Spacer()
                    Button("Continue") { controller.chooseNotesRoute(controller.meetingNotesRoute ?? .none); controller.meetingLanguages = languages }
                        .buttonStyle(InkButtonStyle(kind: .filled)).keyboardShortcut(.defaultAction).disabled(languages.isEmpty)
                }
            }
            .padding(48).frame(maxWidth: 760, alignment: .leading)
        }
        .onAppear { if languages.isEmpty { languages = controller.dictationLanguages } }
    }
}

/// Asked once, at the first Stop, with None preselected.
struct MeetingNotesChoiceSheet: View {
    @ObservedObject var controller: AppController
    let done: (MeetingNotesRoute) -> Void
    @State private var route = MeetingNotesRoute.none
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Write notes for your meetings?").font(WindowType.body(20, weight: .bold))
            lede("After Stop, a model can write a title, a summary, key points, decisions and action items from the transcript. Each item cites the lines it rests on, and items the transcript does not support are left out. You can change this in Settings → Meetings.")
            MeetingNotesRoutePicker(controller: controller, selection: $route)
            HStack {
                Spacer()
                Button("Save") { done(route) }.buttonStyle(InkButtonStyle(kind: .filled)).keyboardShortcut(.defaultAction)
            }
        }
        .modalCard(width: 500)
    }
}
