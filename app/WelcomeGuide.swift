// Where the welcome guide is and which version of it was finished. Foundation only.
import Foundation

/// Where the guide is and which version of it was finished, in UserDefaults. Raise `version` when the
/// guide changes enough that everyone should see it again.
enum WelcomeGuide {
    static let version = 1
    enum Step: Int, CaseIterable {
        // `reopenForPermissions` saves the microphone step as raw value 0.
        case microphone, accessibility, inputMonitoring, model, tryIt, transcription, cleanup, welcome
        static let allCases: [Step] = [.welcome, .microphone, .accessibility, .inputMonitoring, .transcription, .cleanup, .model, .tryIt]
        var isConfiguration: Bool { self == .transcription || self == .cleanup }
        enum Phase: Int, CaseIterable { case welcome, getReady, firstWords
            var title: String { ["Welcome", "Get ready", "First words"][rawValue] }
        }
        var phase: Phase { self == .welcome ? .welcome : self == .tryIt ? .firstWords : .getReady }
    }
    static let stepKey = "welcomeGuideStep", completedKey = "welcomeGuideCompletedVersion"

    private static let reviewedKey = "welcomeGuideReviewedChoices"
    static func confirm(_ step: Step, _ defaults: UserDefaults = .standard) {
        guard step.isConfiguration else { return }
        let reviewed = defaults.array(forKey: reviewedKey) as? [Int] ?? []
        defaults.set(Array(Set(reviewed + [step.rawValue])), forKey: reviewedKey)
    }
    static func isConfirmed(_ step: Step, _ defaults: UserDefaults = .standard) -> Bool {
        (defaults.array(forKey: reviewedKey) as? [Int] ?? []).contains(step.rawValue)
    }
    static func nextUnconfirmed(_ defaults: UserDefaults = .standard) -> Step? {
        Step.allCases.first { $0.isConfiguration && !isConfirmed($0, defaults) }
    }

    /// The step to reopen at; a missing or unknown saved step starts at Welcome.
    static func resumeStep(_ defaults: UserDefaults = .standard) -> Step {
        guard defaults.object(forKey: stepKey) != nil, let step = Step(rawValue: defaults.integer(forKey: stepKey)) else { return .welcome }
        return step
    }
    static func save(_ step: Step, _ defaults: UserDefaults = .standard) { defaults.set(step.rawValue, forKey: stepKey) }
    static func opensAtLaunch(_ defaults: UserDefaults = .standard) -> Bool { defaults.integer(forKey: completedKey) < version }
    static func complete(_ defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: completedKey); defaults.removeObject(forKey: stepKey)
    }
    /// After the bundle identifier changed, macOS has forgotten every permission. Reopen the guide at its
    /// first permission step so its Allow buttons ask again; the choices already confirmed stay confirmed.
    static func reopenForPermissions(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: completedKey); save(.microphone, defaults)
    }
    /// Replay from the menu starts over; finishing it again records the version again.
    static func replay(_ defaults: UserDefaults = .standard) { defaults.removeObject(forKey: reviewedKey); save(.welcome, defaults) }
}
