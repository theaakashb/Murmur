import Foundation

/// The values that change every timer tick, kept off `AppController` and `MeetingRecorder` so only the bubble
/// and the live meeting views re-render with them; Settings, Home and the Meetings page do not observe it.
@MainActor final class LiveMeter: ObservableObject {
    @Published var voiceLevel = 0.0
    /// The running preview transcript. Display only: never saved, logged, learned from or cleaned.
    @Published var liveText = ""
    @Published var meLevel = 0.0
    @Published var themLevel = 0.0
    @Published var elapsed: TimeInterval = 0
}
