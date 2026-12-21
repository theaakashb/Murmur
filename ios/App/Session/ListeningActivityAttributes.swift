import ActivityKit
import Foundation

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
            action = .stop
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
            action = .stop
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
