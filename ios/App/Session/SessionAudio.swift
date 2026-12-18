import AVFoundation

/// Seam between the listening session and audio capture, so tests can enter the live recording state without hardware audio.
@MainActor
protocol SessionAudio: AnyObject {
    var onWriteFailure: (@Sendable () -> Void)? { get set }
    var onLevel: (@Sendable (Float) -> Void)? { get set }
    var onLimit: (@Sendable () -> Void)? { get set }
    var onConfigChange: (@Sendable () -> Void)? { get set }
    /// Asks for microphone permission, activates the audio session and starts capture.
    func start() async throws
    /// Restarts capture after a route change without asking again.
    func restart() throws
    func stop()
    func beginCapture(file: FileHandle)
    func endCapture() -> (samples: [Float], writeFailed: Bool)
}

/// The real microphone and the audio session held open while listening.
@MainActor
final class LiveSessionAudio: SessionAudio {
    private let mic = MicCapture()
    var onWriteFailure: (@Sendable () -> Void)? { get { mic.onWriteFailure } set { mic.onWriteFailure = newValue } }
    var onLevel: (@Sendable (Float) -> Void)? { get { mic.onLevel } set { mic.onLevel = newValue } }
    var onLimit: (@Sendable () -> Void)? { get { mic.onLimit } set { mic.onLimit = newValue } }
    var onConfigChange: (@Sendable () -> Void)? { get { mic.onConfigChange } set { mic.onConfigChange = newValue } }

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw SessionError.micDenied }
        let a = AVAudioSession.sharedInstance()
        try Self.mixable(a)
        try a.setActive(true)
        do { try mic.start() } catch { try? a.setActive(false, options: .notifyOthersOnDeactivation); throw error }
    }

    func restart() throws { try mic.start() }

    func stop() {
        mic.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func beginCapture(file: FileHandle) { mic.beginCapture(file: file) }
    func endCapture() -> (samples: [Float], writeFailed: Bool) { mic.endCapture() }

    /// Listening mixes with other audio: music keeps playing through a dictation. Measured on an iPhone 16 Pro (iOS 27.3): a background app
    /// may not interrupt other audio (error 560557684), so pausing music for the dictation is not available. Speaker and A2DP keep music where it was.
    private static func mixable(_ a: AVAudioSession) throws {
        try a.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
    }
}
