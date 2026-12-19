import ActivityKit
import Foundation

/// Shared by the app (starts/updates) and the widget extension (draws).
struct ListeningActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var expiresAt: Date?     // nil while dictating
        var dictating: Bool
        var processing: Bool? = nil
        var paused: Bool? = nil   // another app took the microphone; listening resumes when the interruption ends
        var failure: String? = nil   // shown briefly when a system Control could not start recording
    }
}

/// What the Live Activity shows for a state. The Control Center prototype's Finish button and processing/failure
/// copy appear only while `coldStart` (the feature flag) is on; with it off the activity matches the original design.
struct ListeningActivityPresentation: Equatable {
    enum Action: Equatable { case stop, finish, none }
    enum Detail: Equatable { case failure(String), paused, recording, processing, countdown(Date), listening }

    let title: String
    let symbol: String
    let compactSymbol: String
    let detail: Detail
    let action: Action

    init(state: ListeningActivityAttributes.ContentState, coldStart: Bool) {
        // An interruption (a call, another recorder) pauses capture while the session stays alive: both designs
        // say so instead of overstating "listening" or "recording" until the interruption ends.
        if state.paused == true {
            title = "Murmur is paused"
            symbol = "pause.circle"
            compactSymbol = "pause.fill"
            detail = .paused
            action = .stop
        } else if !coldStart {
            title = "Murmur is listening"
            symbol = "waveform"
            compactSymbol = state.dictating ? "mic.fill" : "ear"
            detail = state.dictating ? .recording : (state.expiresAt.map { .countdown($0) } ?? .listening)
            action = .stop
        } else if let failure = state.failure {
            title = "Murmur couldn't record"
            symbol = "exclamationmark.triangle"
            compactSymbol = "exclamationmark.triangle"
            detail = .failure(failure)
            action = .none
        } else if state.dictating {
            title = "Murmur is recording"
            symbol = "mic.fill"
            compactSymbol = "mic.fill"
            detail = .recording
            action = .finish
        } else if state.processing == true {
            title = "Murmur is writing it down"
            symbol = "waveform"
            compactSymbol = "ellipsis"
            detail = .processing
            action = .stop
        } else {
            title = "Murmur is listening"
            symbol = "waveform"
            compactSymbol = "ear"
            detail = state.expiresAt.map { .countdown($0) } ?? .listening
            action = .stop
        }
    }
}
