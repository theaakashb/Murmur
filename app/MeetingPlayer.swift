import AVFoundation
import Combine

/// Plays kept meeting audio, one meeting at a time. Only the player bar and the play buttons observe it,
/// so the Meetings page does not re-render while it plays.
@MainActor final class MeetingPlayer: ObservableObject {
    /// The meeting that is loaded, playing or paused.
    @Published private(set) var meeting: String?
    @Published private(set) var isPlaying = false
    /// Seconds from the meeting's start, like a transcript line's time.
    @Published private(set) var time = 0.0
    /// Where the last play button started; nil once the slider moved. Lines overlap, so the time alone does not say which button is playing.
    private(set) var start: Double?
    private var audio: AVAudioPlayer?
    private var clock: Timer?

    var seconds: Double { audio?.duration ?? 0 }

    /// Plays from `start`, or from where the meeting was paused. False when the file cannot be played.
    func play(_ id: String, file: URL, from start: Double? = nil) -> Bool {
        if meeting != id { stop() }
        if audio == nil { audio = try? AVAudioPlayer(contentsOf: file) }
        guard let audio else { return false }
        if let start { self.start = start; audio.currentTime = min(start, audio.duration) }
        guard audio.play() else { stop(); return false }
        meeting = id; isPlaying = true; time = audio.currentTime
        if clock == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(timer, forMode: .common)
            clock = timer
        }
        return true
    }

    private func tick() {
        guard let audio else { return }
        // At its end the audio stops itself and goes back to the start.
        if audio.isPlaying { time = audio.currentTime } else { pause(); start = nil }
    }

    func pause() {
        audio?.pause()
        clock?.invalidate(); clock = nil
        isPlaying = false; time = audio?.currentTime ?? 0
    }

    func seek(to seconds: Double) { audio?.currentTime = seconds; start = nil; time = seconds }

    func stop() {
        audio?.stop(); audio = nil
        pause()
        meeting = nil; start = nil
    }
}
