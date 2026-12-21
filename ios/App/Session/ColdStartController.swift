import AVFAudio
import ActivityKit
import Foundation
import WidgetKit

/// Why a Control Center / Action button start could not begin, with the message the user sees.
enum ColdStartError: LocalizedError, CustomLocalizedStringResourceConvertible, Equatable {
    case disabled
    case microphoneUndetermined
    case microphoneDenied
    case speechModelMissing
    case liveActivitiesOff
    case liveActivityRefused
    case liveActivityHidden
    case alreadyRecording
    case startFailed(String)

    var errorDescription: String? { message }
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
    /// Whether to replace the activity with a failure notice. A recording already in flight keeps its own activity.
    /// A switched-off control shows one too: it stays tappable so a tap explains itself instead of doing nothing.
    var showsFailureNotice: Bool {
        switch self {
        case .alreadyRecording: return false
        default: return true
        }
    }
    var message: String {
        switch self {
        case .disabled: return "Turn on Control Center recording in Murmur Settings."
        case .microphoneUndetermined: return "Open Murmur once to allow the microphone, then try again."
        case .microphoneDenied: return "Microphone access is off. Turn it on in Settings."
        case .speechModelMissing: return "Open Murmur to finish downloading the speech model."
        case .liveActivitiesOff: return "Turn on Live Activities for Murmur in Settings to record from the control."
        case .liveActivityRefused: return "iOS didn't let Murmur show its Live Activity, so it couldn't record. Open Murmur and try again."
        case .liveActivityHidden: return "iOS didn't let Murmur show its Live Activity. Your recording is kept. Open Murmur to see it."
        case .alreadyRecording: return "Murmur is already recording."
        case .startFailed(let why): return why
        }
    }
}

/// Gate and start for the cold-start prototype: checks availability, starts a keyboard-adopted recording,
/// makes a failure visible when the app is not on screen, and handles the control toggle's off tap (finish and
/// deliver, never abort).
@MainActor
final class ColdStartController {
    struct Dependencies {
        var enabled: @MainActor () -> Bool
        var micPermission: @MainActor () -> AVAudioApplication.recordPermission
        var speechModelState: @MainActor () -> SpeechModelState
        var liveActivitiesEnabled: @MainActor () -> Bool
        var begin: @MainActor () async throws -> Void
        /// Awaited before the intent returns: after `perform()` iOS no longer lets a background app start the notice.
        var showFailure: @MainActor (String) async -> Void
        var noteError: @MainActor (String) -> Void
        /// Whether the speech model's files are on disk; a failed download that left none is gated like not downloaded.
        var speechFilesPresent: @MainActor () -> Bool = { true }
        /// The session's current state, for the toggle's trace and to leave a running recording alone.
        var state: @MainActor () -> ListeningSession.State = { .off }
        /// The toggle's off tap: finishes a recording and delivers it, leaves processing to deliver, and returns only
        /// once it is safe for an `AudioRecordingIntent` to return (audio session off, or a Live Activity up).
        var finishRecording: @MainActor () async throws -> Void = {}
        /// The toggle's on tap during a recording: leaves it alone, and returns only once that is safe in the same way.
        var keepRecording: @MainActor () async throws -> Void = {}
    }

    static let shared = ColdStartController(dependencies: .init(
        enabled: { ColdStartFeature.isEnabled() },
        micPermission: { AVAudioApplication.shared.recordPermission },
        speechModelState: { SpeechModel.shared.state },
        liveActivitiesEnabled: { ActivityAuthorizationInfo().areActivitiesEnabled },
        begin: { try await ListeningSession.shared.beginColdStart() },
        showFailure: { await ListeningSession.shared.showFailureNotice($0) },
        noteError: { ListeningSession.shared.noteError($0) },
        speechFilesPresent: { SpeechModel.shared.hasFiles },
        state: { ListeningSession.shared.state },
        finishRecording: { try await ListeningSession.shared.finishControlRecording() },
        keepRecording: { try await ListeningSession.shared.keepControlRecording() }
    ))

    private let dependencies: Dependencies
    /// One control action at a time. A double tap sends "on" then "off"; the "off" must act on the recording the
    /// "on" started, never race it.
    private var tail: Task<Void, Never>?

    init(dependencies: Dependencies) { self.dependencies = dependencies }

    /// Whether the shared speech model is far enough along to start a recording. Files on disk are not ready:
    /// a download in progress can already have an `.mlmodelc` folder. Preparing can wait on the shared load,
    /// and an unloaded model reloads when the recording warms up. A failed load over files on disk is retried by
    /// `begin`; a failed download that left no files is gated like not downloaded, so the user is told to finish
    /// the download before anything records rather than getting a generic error afterwards.
    static func speechModelAvailable(_ state: SpeechModelState, filesPresent: Bool = true) -> Bool {
        switch state {
        case .notDownloaded, .downloading: return false
        case .preparing, .ready, .unloaded: return true
        case .failed: return filesPresent
        }
    }

    /// The control toggle's action. `true` starts a recording (or stays on when one is already running, whoever
    /// started it); `false` finishes a recording and delivers it, leaving an in-flight delivery alone.
    func setRecording(_ on: Bool) async throws {
        AudioLog.add("cold start: control toggle \(on ? "on" : "off") tapped (app \(AppLifecycleLog.state), session \(dependencies.state()))")
        try await serialized {
            if on {
                if self.dependencies.state() == .dictating {
                    AudioLog.add("cold start: toggle on while already recording, staying on")
                    try await self.dependencies.keepRecording()
                    return
                }
                try await self.startCore()
            } else {
                try await self.dependencies.finishRecording()
            }
        }
    }

    /// Runs one toggle action after the one before it finished, passing its result or error back.
    private func serialized<T: Sendable>(_ op: @escaping @MainActor () async throws -> T) async throws -> T {
        let prev = tail
        let task = Task { @MainActor () throws -> T in
            await prev?.value
            return try await op()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    /// Starts a recording for the keyboard (Shortcuts and the Action Button's "Record for Murmur").
    func start() async throws {
        AudioLog.add("cold start: control tapped (app \(AppLifecycleLog.state))")
        try await startCore()
    }

    /// Starts a recording for the keyboard. Throws a `ColdStartError` carrying the message the system can show;
    /// the failure is also shown in a short Live Activity notice and noted in the app. Returns, and lets the intent's
    /// `perform()` return, only after the recording's Live Activity or the failure notice was requested.
    private func startCore() async throws {
        do {
            guard dependencies.enabled() else { throw ColdStartError.disabled }
            switch dependencies.micPermission() {
            case .granted: break
            case .undetermined: throw ColdStartError.microphoneUndetermined
            case .denied: throw ColdStartError.microphoneDenied
            @unknown default: throw ColdStartError.microphoneUndetermined
            }
            guard Self.speechModelAvailable(dependencies.speechModelState(), filesPresent: dependencies.speechFilesPresent()) else {
                throw ColdStartError.speechModelMissing
            }
            guard dependencies.liveActivitiesEnabled() else { throw ColdStartError.liveActivitiesOff }
            try await dependencies.begin()
            AudioLog.add("cold start: started, returning to iOS")
        } catch let error as ColdStartError {
            AudioLog.add("cold start: refused: \(error.message)")
            if error.showsFailureNotice {
                dependencies.noteError(error.message)
                await dependencies.showFailure(error.message)
            }
            AudioLog.add("cold start: returning the refusal to iOS")
            throw error
        } catch {
            let message = error.localizedDescription
            AudioLog.add("cold start: failed: \(message)")
            dependencies.noteError(message)
            await dependencies.showFailure(message)
            AudioLog.add("cold start: returning the failure to iOS")
            throw ColdStartError.startFailed(message)
        }
    }

    /// Re-evaluates the control after the Settings switch changes or the recording state flips.
    static func refreshControls() { ControlCenter.shared.reloadControls(ofKind: ColdStartFeature.controlKind) }
}
