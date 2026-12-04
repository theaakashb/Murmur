import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private let blue = Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255)

@main
struct MurmurWidgetsBundle: WidgetBundle {
    var body: some Widget { ListeningLiveActivity() }
}

private struct Countdown: View {
    let state: ListeningActivityAttributes.ContentState
    var body: some View {
        if state.dictating {
            Text("Recording")
        } else if let e = state.expiresAt, e > .now {
            Text(timerInterval: Date.now...e, countsDown: true).monospacedDigit()
        } else {
            Text("Listening")
        }
    }
}

private struct StopButton: View {
    var body: some View {
        Button(intent: StopListeningIntent()) { Image(systemName: "stop.fill").frame(minWidth: 44, minHeight: 44) }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop listening")
    }
}

struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { ctx in
            HStack(spacing: 12) {
                Image(systemName: "waveform").foregroundStyle(blue).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Murmur is listening").font(.headline)
                    Countdown(state: ctx.state).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                StopButton()
            }
            .padding()
            .activityBackgroundTint(nil)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "waveform").foregroundStyle(blue).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.trailing) { StopButton() }
                DynamicIslandExpandedRegion(.center) { Text("Murmur is listening").font(.headline) }
                DynamicIslandExpandedRegion(.bottom) { Countdown(state: ctx.state).foregroundStyle(.secondary) }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(blue)
            } compactTrailing: {
                Image(systemName: ctx.state.dictating ? "mic.fill" : "ear").foregroundStyle(blue)
            } minimal: {
                Image(systemName: "waveform").foregroundStyle(blue)
            }
        }
    }
}
