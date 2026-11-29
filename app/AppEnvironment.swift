// What the app may touch outside its own process. The real app runs `live()`; the UI fixture and the `--preview` and `--test-audio`
// launches run `fixture()`: a temporary data folder, no login Keychain, shortcut, updater, notifications, sounds, tips, login item or model work.
import Foundation

struct AppEnvironment {
    /// The folder History, retry audio and the dictionary live in.
    let dataDirectory: URL
    /// The fixture's folder is temporary and removed when the app quits.
    let deletesDataOnQuit: Bool
    /// Keys live in the login Keychain; otherwise in memory only.
    let usesKeychain: Bool
    let listensForShortcut: Bool
    /// Sparkle: update checks and installation.
    let checksForUpdates: Bool
    /// Model-ready and model-update notifications.
    let sendsNotifications: Bool
    let playsSounds: Bool
    /// Tips and meeting offers.
    let showsTipsAndCallOffers: Bool
    let managesLoginItem: Bool
    /// Asks for, and opens System Settings for, Accessibility, Input Monitoring and the microphone.
    let promptsForPermissions: Bool
    /// The transcription helper: prewarming, live words and meeting transcription.
    let runsHelper: Bool
    let downloadsModels: Bool

    func makeCredentials() -> CredentialStore { usesKeychain ? KeychainCredentialStore() : InMemoryCredentialStore() }

    static func live() -> AppEnvironment {
        AppEnvironment(dataDirectory: MurmurDataLocations.applicationSupport, deletesDataOnQuit: false, usesKeychain: true, listensForShortcut: true,
                       checksForUpdates: true, sendsNotifications: true, playsSounds: true, showsTipsAndCallOffers: true, managesLoginItem: true,
                       promptsForPermissions: true, runsHelper: true, downloadsModels: true)
    }

    static func fixture() -> AppEnvironment {
        AppEnvironment(dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("Dictation-preview-" + UUID().uuidString), deletesDataOnQuit: true,
                       usesKeychain: false, listensForShortcut: false, checksForUpdates: false, sendsNotifications: false, playsSounds: false,
                       showsTipsAndCallOffers: false, managesLoginItem: false, promptsForPermissions: false, runsHelper: false, downloadsModels: false)
    }
}
