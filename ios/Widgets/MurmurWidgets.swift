import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private let blue = Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255)

@main
struct MurmurWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ListeningLiveActivity()
        ColdStartControl()
    }
}

private struct Countdown: View {
    let state: ListeningActivityAttributes.ContentState
    var body: some View {
        if let failure = state.failure {
            Text(failure)
        } else if state.dictating {
            Text("Recording")
        } else if state.processing == true {
            Text("Writing it down…")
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

private struct FinishButton: View {
    var body: some View {
        Button(intent: FinishDictationIntent()) { Image(systemName: "checkmark").frame(minWidth: 44, minHeight: 44) }
            .buttonStyle(.plain)
            .accessibilityLabel("Finish recording")
    }
}

private func title(_ state: ListeningActivityAttributes.ContentState) -> String {
    if state.failure != nil { return "Murmur couldn't record" }
    if state.dictating { return "Murmur is recording" }
    if state.processing == true { return "Murmur is writing it down" }
    return "Murmur is listening"
}

private func symbol(_ state: ListeningActivityAttributes.ContentState) -> String {
    if state.failure != nil { return "exclamationmark.triangle" }
    if state.dictating { return "mic.fill" }
    return "waveform"
}

struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { ctx in
            HStack(spacing: 12) {
                Image(systemName: symbol(ctx.state)).foregroundStyle(blue).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(ctx.state)).font(.headline)
                    Countdown(state: ctx.state).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if ctx.state.failure == nil {
                    if ctx.state.dictating { FinishButton() } else { StopButton() }
                }
            }
            .padding()
            .activityBackgroundTint(nil)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: symbol(ctx.state)).foregroundStyle(blue).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.trailing) {
                    if ctx.state.failure == nil {
                        if ctx.state.dictating { FinishButton() } else { StopButton() }
                    }
                }
                DynamicIslandExpandedRegion(.center) { Text(title(ctx.state)).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) { Countdown(state: ctx.state).foregroundStyle(.secondary).lineLimit(2) }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(blue)
            } compactTrailing: {
                Image(systemName: ctx.state.failure != nil ? "exclamationmark.triangle" : ctx.state.dictating ? "mic.fill" : ctx.state.processing == true ? "ellipsis" : "ear").foregroundStyle(blue)
            } minimal: {
                Image(systemName: symbol(ctx.state)).foregroundStyle(blue)
            }
        }
    }
}
