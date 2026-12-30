import AppKit
import SwiftUI

extension SettingsView {
    func page<Content: View>(_ title: String, _ lede: String, @ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(WindowType.display(64)).tracking(-1.28)
                Text(lede).font(WindowType.body(16)).foregroundStyle(Palette.ink70).padding(.top, 10)
                content()
            }
            .padding(EdgeInsets(top: 16, leading: 24, bottom: 24, trailing: 24))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var home: some View {
        page("Home", "Dictate anywhere the cursor is.") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                help("Transcription: \(controller.transcriptionRoute == .local ? "On this Mac" : "Custom Provider") · Cleanup: \((cleanupStyle.wrappedValue.needsModel ? controller.cleanupChoice.displayName : CleanupChoice.rulesDisplayName))")
                SettingInfoButton(text: ([controller.routeDisclosure(.transcription), controller.routeDisclosure(.cleanup)].compactMap { $0 } + ["On-device routes process data on this Mac. Custom providers use the server configured in Settings."]).joined(separator: "\n\n"))
                    .accessibilityLabel("Where dictation data goes")
            }.padding(.top, 12)
            HomeMilestoneCard(tips: controller.tips).padding(.top, 20)
            HStack(spacing: 4) {
                eyebrow("Shortcut")
                SettingInfoButton(text: controller.pressToToggle ? "Press to start, press again to stop. Escape cancels." : "Hold to record, or double-press to keep recording until you press again. Escape cancels.")
                    .accessibilityLabel("How to use the shortcut")
            }.padding(.top, 28)
            HStack(alignment: .center, spacing: 20) {
                Text(controller.shortcutName).font(WindowType.body(28, weight: .bold)).tracking(-0.8)
                Spacer()
                if controller.phase == .listening {
                    Button("Finish Dictation", action: controller.stopRecording).buttonStyle(InkButtonStyle(kind: .filled))
                } else {
                    Button("Start Dictation", action: controller.startDictationFromHome).buttonStyle(InkButtonStyle(kind: .filled))
                        .disabled(!canStartDictation || controller.isBusy)
                        .help("Murmur steps aside so your words go to the app you were using. Press the shortcut to finish.")
                }
            }
            .padding(.vertical, 18).padding(.top, 8)
            HStack(alignment: .center, spacing: 20) {
                HStack(spacing: 4) {
                    Text("Meeting notes").font(WindowType.body(17, weight: .semibold))
                    SettingInfoButton(text: controller.meetingRecorder.live == nil ? "Transcribe a call: your microphone as Me, the call’s audio as Them." : "Recording now. The live panel shows the transcript.")
                        .accessibilityLabel("About meeting notes")
                }
                Spacer()
                if controller.meetingRecorder.live == nil { MeetingStartMenu(controller: controller) }
                else { Button("Open Meetings") { screen = .meetings }.buttonStyle(InkButtonStyle(kind: .outline)) }
            }
            .padding(.vertical, 18).padding(.top, 16)

            HStack(spacing: 16) {
                help("Add names and terms you want Murmur to spell correctly.")
                Spacer()
                Button("Open Dictionary") { section = .dictionary; screen = .settings }
                    .buttonStyle(InkButtonStyle(kind: .outline))
            }
            .padding(.top, 20)

            HStack(alignment: .firstTextBaseline) {
                eyebrow("Ready to dictate")
                Spacer()
                if !setupComplete { Button("Open Welcome Guide") { screen = .setup }.buttonStyle(InkButtonStyle(kind: .plain)) }
            }
            .padding(.top, 28)
            VStack(spacing: 0) {
                ForEach(Permission.allCases, id: \.self) { permissionRow($0) }
                permissionRow("Speech model", allowed: controller.speechModelSatisfied, actionTitle: "Open Transcription") { section = .transcription; screen = .settings }
            }
            .overlay(alignment: .top) { rule }.padding(.top, 8)

            HStack(alignment: .firstTextBaseline) {
                eyebrow("Recent dictations")
                Spacer()
                if !controller.history.isEmpty { Button("Show All in History →") { screen = .history }.buttonStyle(InkButtonStyle(kind: .plain)) }
            }
            .padding(.top, 28)
            VStack(spacing: 0) {
                if controller.history.isEmpty {
                    help(controller.historyMode == .on ? "Nothing yet. Your dictations appear here and in History." : "History is off, so dictations are kept only until Murmur quits.")
                        .padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(controller.history.prefix(5)) { entry in
                    Button { selectedID = entry.id; searchText = ""; screen = .history } label: {
                        HStack(alignment: .top, spacing: 16) {
                            Text(entry.recordedAt, format: .relative(presentation: .named))
                                .font(.system(size: 13, design: .monospaced)).foregroundStyle(Palette.ink70).lineLimit(1).frame(width: 120, alignment: .leading)
                            Text((entry.finalText.isEmpty ? entry.rawText : entry.finalText).replacingOccurrences(of: "\n", with: " "))
                                .font(WindowType.body(15)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            if let label = entry.statusLabel { mono(label, size: 11, color: Palette.accentInk) }
                        }
                        .padding(.vertical, 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).overlay(alignment: .bottom) { softRule }
                }
            }
            .overlay(alignment: .top) { rule }.padding(.top, 8)
            HStack(spacing: 8) {
                Button("Replay Welcome Guide", action: replayGuide).buttonStyle(InkButtonStyle(kind: .outline))
                Button("Terms") { termsSheet = .terms }.buttonStyle(InkButtonStyle(kind: .plain))
                Button("Model Licences") { termsSheet = .licences }.buttonStyle(InkButtonStyle(kind: .plain))
            }
            .padding(.top, 28)
            .sheet(item: $termsSheet) { GuideSheetView(kind: $0, controller: controller) }
        }
    }
}
