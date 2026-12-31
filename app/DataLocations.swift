import Foundation

// Where Murmur keeps user data, and the two plans that must list the same directories: Delete all data and Backup & Restore.
// Foundation only; builds in Linux checks.

/// Where Murmur keeps user data. The dictionary, ledger and cues share the `dictionary` directory.
struct MurmurDataLocations {
    var history: URL
    var dictionary: URL
    var retryAudio: URL
    var chunks: URL
    /// Audio of meetings recorded with "Keep meeting audio" on (KeptAudio.swift).
    var keptAudio: URL
    /// Meetings live inside the history and retry-audio folders, so retention and Delete All Data cover them.
    var meetings: URL { history.appendingPathComponent("meetings") }
    var meetingAudio: URL { retryAudio.appendingPathComponent("meetings") }

    /// Every directory Delete All Data removes.
    var all: [URL] { [history, dictionary, retryAudio, chunks, keptAudio] }
    /// The directories Backup & Restore copies; audio stays out: retry audio and chunks are short-lived, kept meeting audio is large.
    var backedUp: [URL] { [history, dictionary] }

    /// Application Support/Dictation, the base of every location below.
    static var applicationSupport: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dictation") }

    /// The layout under `base`; the controller and Delete All Data both use it.
    static func standard(base: URL) -> MurmurDataLocations {
        MurmurDataLocations(history: base.appendingPathComponent("history"), dictionary: base.appendingPathComponent("dictionary"),
                            retryAudio: base.appendingPathComponent("retry-audio"), chunks: base.appendingPathComponent("chunks"),
                            keptAudio: base.appendingPathComponent("meeting-audio"))
    }
}

struct DeleteAllReport {
    var removed: [URL] = []
    /// Locations that did not exist (nothing to delete).
    var absent: [URL] = []
    var keychainItems: [String] = []
    var failures: [String] = []
    var succeeded: Bool { failures.isEmpty }
}

enum DataWipe {
    /// Removes history, dictionary, ledger, cues, retry audio, chunk and kept meeting audio directories, then calls
    /// `removeKeychainItems` (which returns the item names it removed). Continues past failures
    /// and reports them. In-memory stores must be reloaded or discarded afterwards
    /// (`DictionaryStore.reload()`, `CorrectionLedger.reload()`, a new `HistoryStore`).
    /// Deletion is a filesystem unlink; backups or snapshots may still hold copies.
    static func deleteAllData(_ locations: MurmurDataLocations,
                              removeKeychainItems: () throws -> [String]) -> DeleteAllReport {
        var report = DeleteAllReport()
        var seen = Set<String>()
        let fm = FileManager.default
        for url in locations.all {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            guard (try? fm.attributesOfItem(atPath: path)) != nil else { report.absent.append(url); continue }
            do { try fm.removeItem(atPath: path); report.removed.append(url) }
            catch { report.failures.append("Could not delete \(url.lastPathComponent): \(error.localizedDescription)") }
        }
        do { report.keychainItems = try removeKeychainItems() }
        catch { report.failures.append("Could not remove Keychain items: \(error.localizedDescription)") }
        return report
    }
}

enum DeleteAllDataText {
    static let title = "Delete all Murmur data?"
    static let body = "This permanently deletes transcript history and meeting notes, your dictionary, learned entries and cues, retry audio, kept meeting audio, and API keys Murmur saved in the Keychain. A meeting being recorded is stopped and discarded. Settings and the downloaded model are kept. Backups or snapshots may still hold copies. This cannot be undone."
    static let explanation = "Deletes history and meetings, dictionary, learned entries, cues, retry audio, kept meeting audio and saved API keys. Settings and the downloaded model stay."
}

/// What happens after DataWipe: every in-memory store pointing at a deleted directory is discarded
/// and recreated empty, in this order. Steps run even when an earlier one fails.
enum PostWipeStep: String, CaseIterable, Equatable {
    /// Drop history router (including memory-only entries), recovery selection and retry-audio pointer.
    case discardInMemoryState
    case recreateHistory
    case recreateRetryAudio
    /// A new ProcessingCoordinator re-reads the (now absent) dictionary, ledger and cues as empty.
    case reloadDictionary
    case refreshViews

    var label: String {
        switch self {
        case .discardInMemoryState: return "in-memory data"
        case .recreateHistory: return "history"
        case .recreateRetryAudio: return "retry audio"
        case .reloadDictionary: return "dictionary"
        case .refreshViews: return "display"
        }
    }

    /// Returns the steps that failed.
    static func run(_ perform: (PostWipeStep) throws -> Void) -> [PostWipeStep] {
        var failed: [PostWipeStep] = []
        for step in allCases {
            do { try perform(step) } catch { failed.append(step) }
        }
        return failed
    }

    static func message(report: DeleteAllReport, failedSteps: [PostWipeStep]) -> (succeeded: Bool, text: String) {
        var problems = report.failures
        if !failedSteps.isEmpty {
            problems.append("Could not set up empty storage for: " + failedSteps.map(\.label).joined(separator: ", ") + ".")
        }
        if problems.isEmpty {
            return (true, "All Murmur data was deleted. Settings and the downloaded model were kept.")
        }
        return (false, "Some Murmur data could not be deleted. " + problems.joined(separator: " "))
    }
}

/// Backup & Restore: settings, history (with meetings), dictionary, learned entries and cues, copied
/// into one folder. API keys and audio stay out: keys belong in the Keychain, audio is short-lived or large.
enum DataBackup {
    static let settingsFile = "settings.plist"

    /// Settings that describe this Mac, not the user: paths, devices, window frames, updater state,
    /// which host each Keychain key was approved for (restoring that could send a key elsewhere),
    /// where dictations are sent: a backup from someone else must never change the destination,
    /// and the meeting consent: only whoever uses this Mac can give it.
    static func isMachineSetting(_ key: String) -> Bool {
        ["modelDirectory", "inputDeviceUID"].contains(key) || destinationSettings.contains(key)
            || key.hasPrefix("customAPIKeyEndpoint") || key.hasPrefix("SU") || key.hasPrefix("NSWindow Frame") || key.hasPrefix("meetingConsent")
    }
    /// Literal keys keep this file Foundation-only; check_routes ties them to `Prefs`.
    static let destinationSettings: Set<String> = [
        "transcriptionRoute", "cleanupChoice", "customAPIBaseURL", "customTranscriptionAPIBaseURL",
        "meetingTranscription", "meetingNotesRoute", "liveWordsOnCloud",
    ]

    /// Writes to a sibling folder first, so a failed backup never removes the one it replaces.
    static func export(_ locations: MurmurDataLocations, settings: [String: Any], to folder: URL) throws {
        let fm = FileManager.default
        let staged = folder.deletingLastPathComponent().appendingPathComponent(".murmur-backup-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staged) }
        try fm.createDirectory(at: staged, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for dir in locations.backedUp where fm.fileExists(atPath: dir.path) {
            try fm.copyItem(at: dir, to: staged.appendingPathComponent(dir.lastPathComponent))
        }
        let file = staged.appendingPathComponent(settingsFile)
        try PropertyListSerialization.data(fromPropertyList: settings.filter { !isMachineSetting($0.key) }, format: .xml, options: 0).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        if fm.fileExists(atPath: folder.path) { _ = try fm.replaceItemAt(folder, withItemAt: staged) } else { try fm.moveItem(at: staged, to: folder) }
    }

    /// The backup's settings; throws for a folder that is not a Murmur backup.
    static func readSettings(from folder: URL) throws -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent(settingsFile).path),
              let settings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw RetentionError("This folder is not a Murmur backup.") }
        return settings
    }

    /// The backup's settings, keeping this Mac's machine settings. The backup can turn "Keep meeting audio" on,
    /// so the consent for kept audio is asked again even when this Mac had it.
    static func merged(backup: [String: Any], current: [String: Any]) -> [String: Any] {
        backup.filter { !isMachineSetting($0.key) }.merging(current.filter { isMachineSetting($0.key) && $0.key != "meetingConsentAudioVersion" }) { _, mine in mine }
    }

    /// A backup is someone else's folder: a link inside it could point purge or writes outside Murmur's storage.
    static func removeLinks(in folder: URL) throws {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            try fm.removeItem(at: url)
        }
    }

    /// Copies both folders in beside the live ones, then swaps them, so a failed copy changes nothing.
    /// A folder missing from the backup is restored as empty.
    static func restore(from folder: URL, into locations: MurmurDataLocations) throws {
        let fm = FileManager.default
        let dirs = locations.backedUp
        let staged = dirs.map { $0.deletingLastPathComponent().appendingPathComponent(".restore-" + $0.lastPathComponent) }
        defer { staged.forEach { try? fm.removeItem(at: $0) } }
        for (dir, stage) in zip(dirs, staged) {
            try? fm.removeItem(at: stage)
            let source = folder.appendingPathComponent(dir.lastPathComponent)
            if fm.fileExists(atPath: source.path) {
                try fm.copyItem(at: source, to: stage)
                try removeLinks(in: stage)
            }
            else { try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        }
        for (dir, stage) in zip(dirs, staged) {
            if fm.fileExists(atPath: dir.path) { _ = try fm.replaceItemAt(dir, withItemAt: stage) } else { try fm.moveItem(at: stage, to: dir) }
        }
    }
}
