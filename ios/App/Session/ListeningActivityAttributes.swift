import ActivityKit
import Foundation
import SwiftUI

/// Shared by the app (starts/updates) and the widget extension (draws).
struct ListeningActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var expiresAt: Date?     // nil while dictating
        var dictating: Bool
        var processing: Bool? = nil
        var paused: Bool? = nil   // another app took the microphone; ready again when the interruption ends
        var failure: String? = nil   // shown briefly when a system Control could not start recording
        var speechReadiness: SpeechReadiness? = nil   // nil from an older build: never treated as ready
    }
}

/// What the Live Activity shows for a state. The Control Center prototype's Finish button and processing copy appear
/// only while `coldStart` (the feature flag) is on; with it off the activity matches the original design. A failure
/// notice comes only from a Control tap, and also explains a tap while the switch is off, so it shows either way.
struct ListeningActivityPresentation: Equatable {
    enum Action: Equatable { case stop, finish, none }
    enum Detail: Equatable { case failure(String), paused, recording, recordingLoading, processing, listening, loading, notReady }

    let title: String
    let symbol: String
    let compactSymbol: String
    let detail: Detail
    let action: Action

    init(state: ListeningActivityAttributes.ContentState, coldStart: Bool) {
        let readiness = state.speechReadiness ?? .unavailable
        // An interruption (a call, another recorder) pauses capture while the session stays alive: both designs
        // say so instead of overstating "listening" or "recording" until the interruption ends.
        if state.paused == true {
            title = "Murmur is paused"
            symbol = "pause.circle"
            compactSymbol = "pause.fill"
            detail = .paused
            // While a finished dictation is being written down, no action sits where Finish was: a second tap
            // must never reach Stop.
            action = coldStart && state.processing == true ? .none : .stop
        } else if let failure = state.failure {
            title = "Murmur couldn't record"
            symbol = "exclamationmark.triangle"
            compactSymbol = "exclamationmark.triangle"
            detail = .failure(failure)
            action = .none
        } else if !coldStart {
            if state.dictating {
                // "Ready" only while the model is loaded; while it loads, say that recording works but the text waits.
                title = readiness == .ready ? "Murmur is ready" : "Murmur is recording"
                symbol = "waveform"
                compactSymbol = "mic.fill"
                detail = readiness == .ready ? .recording : .recordingLoading
                action = .stop
            } else {
                let idle = Self.idle(readiness)
                title = idle.0; symbol = idle.1; compactSymbol = idle.2; detail = idle.3
                action = .stop
            }
        } else if state.dictating {
            title = "Murmur is recording"
            symbol = "mic.fill"
            compactSymbol = "mic.fill"
            detail = readiness == .ready ? .recording : .recordingLoading
            action = .finish
        } else if state.processing == true {
            title = "Murmur is writing it down"
            symbol = "waveform"
            compactSymbol = "ellipsis"
            detail = .processing
            // No action while processing: Finish turns into Stop in the same spot used to, and a second tap on
            // Finish then hit Stop, which aborted the dictation (a 144 s one was lost this way).
            action = .none
        } else {
            let idle = Self.idle(readiness)
            title = idle.0; symbol = idle.1; compactSymbol = idle.2; detail = idle.3
            action = .stop
        }
    }

    /// Idle copy: only a loaded speech model may say "ready"; no countdown (a ticking timer read as recording).
    private static func idle(_ readiness: SpeechReadiness) -> (String, String, String, Detail) {
        switch readiness {
        case .ready: return ("Murmur is ready", "waveform", "waveform", .listening)
        case .loading: return ("Murmur is getting ready", "hourglass", "hourglass", .loading)
        case .unavailable: return ("Murmur isn't ready", "exclamationmark.circle", "exclamationmark.circle", .notReady)
        }
    }
}

// MARK: The Live Activity's content, shared by the widget extension and the UI-test harness

private let activityBlue = Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255)

/// The presentation for a state with the Control Center switch as the widget extension reads it.
func activityPresentation(_ state: ListeningActivityAttributes.ContentState) -> ListeningActivityPresentation {
    ListeningActivityPresentation(state: state, coldStart: ColdStartFeature.isEnabled())
}

struct ListeningActivityDetail: View {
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

struct ListeningActivityStopButton: View {
    var body: some View {
        Button(intent: StopListeningIntent()) { Image(systemName: "stop.fill").frame(minWidth: 44, minHeight: 44) }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop staying ready")
    }
}

struct ListeningActivityFinishButton: View {
    var body: some View {
        Button(intent: FinishDictationIntent()) { Image(systemName: "checkmark").frame(minWidth: 44, minHeight: 44) }
            .buttonStyle(.plain)
            .accessibilityLabel("Finish recording")
    }
}

/// The action at the right of the activity: Finish while recording (Control Center prototype), Stop for "Stop
/// staying ready", and nothing while a finished dictation is being written down.
struct ListeningActivityAction: View {
    let action: ListeningActivityPresentation.Action
    var body: some View {
        switch action {
        case .stop: ListeningActivityStopButton()
        case .finish: ListeningActivityFinishButton()
        case .none: EmptyView()
        }
    }
}

/// The Live Activity's Lock Screen and banner content.
struct ListeningActivityContent: View {
    let state: ListeningActivityAttributes.ContentState
    var body: some View {
        let p = activityPresentation(state)
        HStack(spacing: 12) {
            Image(systemName: p.symbol).foregroundStyle(activityBlue).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.title).font(.headline)
                ListeningActivityDetail(detail: p.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            ListeningActivityAction(action: p.action)
        }
        .padding()
    }
}
