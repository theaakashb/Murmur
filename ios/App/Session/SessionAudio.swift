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
    /// Restarts capture after a route change or interruption end without asking again.
    func restart() throws
    /// Stops the engine when another app takes the microphone, keeping any recording in progress.
    func suspend()
    func stop()
    func beginCapture(file: FileHandle)
    func endCapture() -> (samples: [Float], writeFailed: Bool)
}

extension SessionAudio { func suspend() {} }

/// The real microphone and the audio session held open while listening.
@MainActor
final class LiveSessionAudio: SessionAudio {
    private let mic = MicCapture()
    var onWriteFailure: (@Sendable () -> Void)? { get { mic.onWriteFailure } set { mic.onWriteFailure = newValue } }
    var onLevel: (@Sendable (Float) -> Void)? { get { mic.onLevel } set { mic.onLevel = newValue } }
    var onLimit: (@Sendable () -> Void)? { get { mic.onLimit } set { mic.onLimit = newValue } }
    var onConfigChange: (@Sendable () -> Void)? { get { mic.onConfigChange } set { mic.onConfigChange = newValue } }

    /// Listening mixes with other audio so music keeps playing through a dictation. The iOS 27.3 SDK header says
    /// `allowBluetoothA2DP` lets a paired A2DP device stay an available output route while recording through the
    /// category-appropriate input (the built-in microphone), so music playing on Bluetooth headphones stays there.
    /// `allowBluetoothHFP` (Bluetooth headset microphone input) is not set: it would move music onto the low-quality
    /// HFP route, against the owner's "music keeps playing" decision. Measured on an iPhone 16 Pro (iOS 27.3): a
    /// background app may not interrupt other audio (error 560557684), so pausing music for the dictation is not available.
    static let mixOptions: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw SessionError.micDenied }
        let a = AVAudioSession.sharedInstance()
        try Self.mixable(a)
        try a.setActive(true)
        do { try mic.start() } catch { try? a.setActive(false, options: .notifyOthersOnDeactivation); throw error }
    }

    /// After a route change the session is still active; after an interruption ends the system left it inactive.
    func restart() throws {
        try AVAudioSession.sharedInstance().setActive(true)
        try mic.start()
    }

    func suspend() { mic.suspend() }

    func stop() {
        mic.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func beginCapture(file: FileHandle) { mic.beginCapture(file: file) }
    func endCapture() -> (samples: [Float], writeFailed: Bool) { mic.endCapture() }

    private static func mixable(_ a: AVAudioSession) throws {
        try a.setCategory(.playAndRecord, mode: .default, options: mixOptions)
    }
}
