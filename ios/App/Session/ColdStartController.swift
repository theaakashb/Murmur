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
    case alreadyRecording
    case startFailed(String)

    var errorDescription: String? { message }
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
    /// Whether to replace the activity with a failure notice. A recording already in flight keeps its own activity.
    var showsFailureNotice: Bool {
        switch self {
        case .disabled, .alreadyRecording: return false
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
        case .alreadyRecording: return "Murmur is already recording."
        case .startFailed(let why): return why
        }
    }
}

/// Gate and start for the cold-start prototype: checks availability, starts a keyboard-adopted recording,
/// and makes a failure visible when the app is not on screen.
@MainActor
final class ColdStartController {
    struct Dependencies {
        var enabled: @MainActor () -> Bool
        var micPermission: @MainActor () -> AVAudioApplication.recordPermission
        var speechModelState: @MainActor () -> SpeechModelState
        var liveActivitiesEnabled: @MainActor () -> Bool
        var begin: @MainActor () async throws -> Void
        var showFailure: @MainActor (String) -> Void
        var noteError: @MainActor (String) -> Void
        /// Whether the speech model's files are on disk; a failed download that left none is gated like not downloaded.
        var speechFilesPresent: @MainActor () -> Bool = { true }
    }

    static let shared = ColdStartController(dependencies: .init(
        enabled: { ColdStartFeature.isEnabled() },
        micPermission: { AVAudioApplication.shared.recordPermission },
        speechModelState: { SpeechModel.shared.state },
        liveActivitiesEnabled: { ActivityAuthorizationInfo().areActivitiesEnabled },
        begin: { try await ListeningSession.shared.beginColdStart() },
        showFailure: { ListeningSession.shared.showFailureNotice($0) },
        noteError: { ListeningSession.shared.noteError($0) },
        speechFilesPresent: { SpeechModel.shared.hasFiles }
    ))

    private let dependencies: Dependencies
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

    /// Starts a recording for the keyboard. Throws a `ColdStartError` carrying the message the system can show;
    /// when the flag is on, the failure is also shown in a short Live Activity notice and noted in the app.
    func start() async throws {
        AudioLog.add("cold start: control tapped (app \(AppLifecycleLog.state))")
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
        } catch let error as ColdStartError {
            AudioLog.add("cold start: refused: \(error.message)")
            if error.showsFailureNotice {
                dependencies.noteError(error.message)
                dependencies.showFailure(error.message)
            }
            throw error
        } catch {
            let message = error.localizedDescription
            AudioLog.add("cold start: failed: \(message)")
            dependencies.noteError(message)
            dependencies.showFailure(message)
            throw ColdStartError.startFailed(message)
        }
    }

    /// Re-evaluates the control after the Settings switch changes.
    static func refreshControls() { ControlCenter.shared.reloadAllControls() }
}
