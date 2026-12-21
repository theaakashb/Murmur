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

private struct ActivityDetail: View {
    let detail: ListeningActivityPresentation.Detail
    var body: some View {
        switch detail {
        case .failure(let message): Text(message)
        case .paused: Text("Paused. Another app is using the microphone.")
        case .recording: Text("Recording")
        case .recordingLoading: Text("Recording · getting ready…")
        case .processing: Text("Writing it down…")
        case .listening: Text("Ready in the background")
        case .loading: Text("Getting ready…")
        case .notReady: Text("Speech model not loaded")
        }
    }
}

private struct StopButton: View {
    var body: some View {
        Button(intent: StopListeningIntent()) { Image(systemName: "stop.fill").frame(minWidth: 44, minHeight: 44) }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop staying ready")
    }
}

private struct FinishButton: View {
    var body: some View {
        Button(intent: FinishDictationIntent()) { Image(systemName: "checkmark").frame(minWidth: 44, minHeight: 44) }
            .buttonStyle(.plain)
            .accessibilityLabel("Finish recording")
    }
}

private struct ActivityAction: View {
    let action: ListeningActivityPresentation.Action
    var body: some View {
        switch action {
        case .stop: StopButton()
        case .finish: FinishButton()
        case .none: EmptyView()
        }
    }
}

private func presentation(_ state: ListeningActivityAttributes.ContentState) -> ListeningActivityPresentation {
    ListeningActivityPresentation(state: state, coldStart: ColdStartFeature.isEnabled())
}

struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { ctx in
            HStack(spacing: 12) {
                Image(systemName: presentation(ctx.state).symbol).foregroundStyle(blue).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(presentation(ctx.state).title).font(.headline)
                    ActivityDetail(detail: presentation(ctx.state).detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                ActivityAction(action: presentation(ctx.state).action)
            }
            .padding()
            .activityBackgroundTint(nil)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: presentation(ctx.state).symbol).foregroundStyle(blue).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.trailing) { ActivityAction(action: presentation(ctx.state).action) }
                DynamicIslandExpandedRegion(.center) { Text(presentation(ctx.state).title).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) { ActivityDetail(detail: presentation(ctx.state).detail).foregroundStyle(.secondary).lineLimit(2) }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(blue)
            } compactTrailing: {
                Image(systemName: presentation(ctx.state).compactSymbol).foregroundStyle(blue)
            } minimal: {
                Image(systemName: presentation(ctx.state).symbol).foregroundStyle(blue)
            }
        }
    }
}
