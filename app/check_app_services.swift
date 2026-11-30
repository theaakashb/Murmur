import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Network-free checks for ModelText, HistoryRouter, WelcomeGuide, SettingsPanes, UpdateText (AppUpdater) and the delete-all text (DataLocations).

var failures = 0
func check(_ condition: Bool, _ name: String) {
    if !condition { failures += 1; print("FAIL: \(name)") }
}

struct Item: RetainedHistoryItem, Equatable {
    let id: String
    let recordedAt: Date
    var text: String
}

final class FakeDisk {
    var items: [String: Item] = [:]
    var saves = 0
    var failSave = false
    var disk: HistoryDisk<Item> {
        HistoryDisk(save: { [self] item in
            if self.failSave { throw RetentionError("disk full") }
            self.saves += 1; self.items[item.id] = item
        }, entries: { [self] in Array(self.items.values) },
           delete: { [self] item in
            guard self.items.removeValue(forKey: item.id) != nil else { throw RetentionError("missing") }
        })
    }
}

func item(_ secondsAgo: TimeInterval, _ text: String = "t", now: Date = Date()) -> Item {
    Item(id: UUID().uuidString, recordedAt: now.addingTimeInterval(-secondsAgo), text: text)
}

// MARK: Model facts and row

func checkModelRow() {
    let home = URL(fileURLWithPath: "/Users/someone")
    check(ModelFacts.batch.directory(home).path == "/Users/someone/Library/Caches/Dictation/module-one/unified-d32e972", "default model directory matches existing installs")
    check(ModelFacts.formatBytes(1_801_783_964) == "1.80 GB", "pinned size formats as 1.80 GB")
    check(ModelFacts.formatBytes(512_400_000) == "512 MB", "megabytes")
    check(ModelFacts.formatBytes(-5) == "0 bytes" && ModelFacts.formatBytes(999) == "999 bytes", "small and negative sizes")
    check(ModelFacts.batch.summary(downloadSize: 1_801_783_964) == "1.80 GB download · English · Runs on this Mac", "row summary")

    let license = ModelFacts.parakeetUnpinnedLicense
    let text = ModelFacts.licenseText(license)
    check(text.contains("NVIDIA Open Model License") && text.contains("CC-BY-4.0"), "license text names both declarations")
    check(text.contains("https://www.nvidia.com/") && text.contains("https://huggingface.co/FluidInference/"), "license text has both links")
    check(text.contains("has not resolved"), "license text keeps the unresolved note")
    let confirm = ModelFacts.batch.confirmation(downloadSize: 1_801_783_964, license: license, folder: home)
    check(confirm.title.contains("1.80 GB") && confirm.body.contains("1.80 GB") && confirm.body.contains("License:") && confirm.body.contains(license.note), "confirmation states size and license before download")

    check(ModelFacts.batch.completionMessage(.success(())).contains("ready"), "success message")
    check(ModelFacts.batch.completionMessage(.failure(.cancelled)).contains("Retry"), "cancel message explains retry")
    check(ModelFacts.batch.completionMessage(.failure(.diskFull)) == ModelDownloadError.diskFull.userMessage, "errors use the downloader's messages")

    let missing = ModelRowPresentation.make(nil)
    check(missing.actions.isEmpty && missing.statusText == ModelDownloadError.invalidManifest.userMessage, "missing manifest offers nothing")
    check(ModelRowPresentation.make(.notDownloaded).actions == [.download], "not downloaded offers Download")
    let half = ModelRowPresentation.make(.downloading(ModelDownloadProgress(bytesDone: 900_891_982, totalBytes: 1_801_783_964)))
    check(half.actions == [.cancel] && half.isWorking && half.progress == 0.5 && half.statusText.contains("50%") && half.statusText.contains("of 1.80 GB"), "downloading shows progress and Cancel")
    let verifying = ModelRowPresentation.make(.verifying)
    check(verifying.actions == [.cancel] && verifying.isWorking && verifying.progress == nil, "verifying offers Cancel")
    let ready = ModelRowPresentation.make(.ready)
    check(ready.actions == [.reinstall, .remove] && ready.isReady && !ready.isWorking, "ready offers Reinstall and Remove")
    check(ModelRowPresentation.make(.corrupt(ModelDownloader.corruptReason)).actions == [.retry, .remove], "corrupt offers Retry and Remove")
    let failed = ModelRowPresentation.make(.failed(.network))
    check(failed.actions == [.retry, .remove] && failed.statusText == ModelDownloadError.network.userMessage, "failed offers Retry and Remove")
    check(ModelRowPresentation.make(.failed(.cancelled)).actions == [.retry, .remove], "cancelled offers Retry and Remove (discard partial)")

    check(ModelGate.startRefusal(modelAvailable: true, runtimeAvailable: true, downloadingActiveModel: false) == nil, "ready model may record")
    check(ModelGate.startRefusal(modelAvailable: true, runtimeAvailable: true, downloadingActiveModel: true) == ModelGate.downloadingMessage, "download of active folder blocks recording")
    check(ModelGate.startRefusal(modelAvailable: false, runtimeAvailable: true, downloadingActiveModel: false)?.contains("Download the model in Settings") == true, "missing model explains recovery")
    check(ModelGate.startRefusal(modelAvailable: true, runtimeAvailable: false, downloadingActiveModel: false) == ModelGate.missingRuntimeMessage, "missing runtime")
    check(ModelGate.removeRefusal(isBusy: true, downloadsEnabled: true, downloading: false) != nil, "remove refused while recording or processing")
    check(ModelGate.removeRefusal(isBusy: false, downloadsEnabled: true, downloading: true) != nil, "remove refused while downloading")
    check(ModelGate.removeRefusal(isBusy: false, downloadsEnabled: false, downloading: false) != nil, "remove refused in preview")
    check(ModelGate.removeRefusal(isBusy: false, downloadsEnabled: true, downloading: false) == nil, "remove allowed when idle")
    check(ModelGate.downloadRefusal(isBusy: true, downloadsEnabled: true, downloading: false) != nil, "download refused while busy")
    check(ModelGate.downloadRefusal(isBusy: false, downloadsEnabled: true, downloading: true) == ModelDownloadError.busy.userMessage, "second download refused")
    check(ModelGate.downloadRefusal(isBusy: false, downloadsEnabled: false, downloading: false) != nil, "download refused in preview")
    check(ModelGate.downloadRefusal(isBusy: false, downloadsEnabled: true, downloading: false) == nil, "download allowed when idle")
    check(Set(license.declarations.map(\.id)).count == license.declarations.count, "license declarations have distinct ids")
}

// MARK: History routing

func checkHistoryRouter() throws {
    let fake = FakeDisk()
    let router = HistoryRouter(disk: fake.disk, persists: true)
    let a = item(60)
    try router.save(a)
    check(fake.items[a.id] == a && router.sessionOnlyIDs.isEmpty, "history on writes to disk")

    router.persistsTranscripts = false
    var held = item(10, "held cleanup")
    try router.save(held)
    check(fake.items[held.id] == nil && router.sessionOnlyIDs == [held.id], "history off keeps the entry in memory only")
    held.text = "insertion failed"
    router.persistsTranscripts = true
    try router.save(held)
    check(fake.items[held.id] == nil && router.sessionOnlyIDs == [held.id], "a memory entry stays in memory after history is turned back on")
    let listed = try router.entries()
    check(listed.map(\.id) == [held.id, a.id] && listed.first?.text == "insertion failed", "entries merge memory and disk, newest first, latest status")

    // A disk failure is reported, not silently moved to memory.
    fake.failSave = true
    do { try router.save(item(1)); check(false, "disk failure must throw") } catch { }
    fake.failSave = false

    try router.delete(held)
    check(router.sessionOnlyIDs.isEmpty && fake.items[a.id] != nil, "deleting a memory entry leaves disk alone")
    try router.delete(a)
    check(fake.items.isEmpty, "deleting a disk entry removes it from disk")

    // Same id on disk and in memory: memory wins in the list, delete removes the memory copy first.
    let dual = item(5)
    fake.items[dual.id] = dual
    router.persistsTranscripts = false
    var newer = dual; newer.text = "newer"
    try router.save(newer)
    check(try router.entries().filter { $0.id == dual.id }.map(\.text) == ["newer"], "memory copy wins over disk copy")

    // Memory bound and retention.
    let small = HistoryRouter(disk: FakeDisk().disk, persists: false, memoryLimit: 3)
    let now = Date()
    let olds = (0..<5).map { item(Double(50 - $0 * 10), "n\($0)", now: now) }
    for entry in olds { try small.save(entry) }
    check(small.sessionOnlyIDs == Set(olds.suffix(3).map(\.id)), "memory keeps the newest entries within its limit")
    small.purgeSessionOnly(recordedAtOrBefore: now.addingTimeInterval(-25))
    check(small.sessionOnlyIDs == Set(olds.suffix(2).map(\.id)), "memory retention drops entries at or before the cutoff")
    small.clearSessionOnly()
    check(try small.entries().isEmpty, "clear empties memory")

    // Concurrent saves from a background queue while the main thread lists.
    let concurrent = HistoryRouter(disk: FakeDisk().disk, persists: false, memoryLimit: 1000)
    DispatchQueue.concurrentPerform(iterations: 200) { i in
        if i % 2 == 0 { try? concurrent.save(item(Double(i))) } else { _ = try? concurrent.entries() }
    }
    check(concurrent.sessionOnlyIDs.count == 100, "concurrent saves are all kept")
}

func checkExpiryAndText() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    check(HistoryRetention.forever.cutoff(now: now, calendar: calendar) == nil, "forever has no cutoff")
    check(HistoryRetention.thirtyDays.cutoff(now: now, calendar: calendar) == now.addingTimeInterval(-30 * 86400), "30-day cutoff matches HistoryStore")
    check(HistoryRetention.sixMonths.cutoff(now: now, calendar: calendar) == Date(timeIntervalSince1970: 1_774_102_400), "six months uses calendar months")

    check(HistoryText.summary(mode: .on, count: 2, sessionOnly: 0) == "Saved locally · 2 transcripts", "history on summary keeps the existing wording")
    check(HistoryText.summary(mode: .on, count: 1, sessionOnly: 1).contains("1 kept only until Murmur quits"), "history on with memory entries says so")
    check(HistoryText.summary(mode: .off, count: 0, sessionOnly: 0).hasPrefix("History is off"), "history off summary")
    check(HistoryText.saved(persists: true) == "Saved in History." && HistoryText.saved(persists: false).contains("until Murmur quits"), "saved wording follows mode")
    check(HistoryMode.offDisclosure.contains("cannot be recovered"), "off disclosure available")
}

// MARK: Delete all data

func checkWipe() throws {
    var order: [PostWipeStep] = []
    let failed = PostWipeStep.run { step in
        order.append(step)
        if step == .recreateRetryAudio { throw RetentionError("no") }
    }
    check(order == PostWipeStep.allCases, "every reload step runs, in order, past a failure")
    check(order.first == .discardInMemoryState && order.last == .refreshViews, "discard first, refresh last")
    check(failed == [.recreateRetryAudio], "failed steps are reported")

    let clean = PostWipeStep.message(report: DeleteAllReport(), failedSteps: [])
    check(clean.succeeded && clean.text.contains("All Murmur data was deleted"), "success message")
    var partial = DeleteAllReport(); partial.failures = ["Could not remove Keychain items: denied"]
    let bad = PostWipeStep.message(report: partial, failedSteps: [.recreateHistory])
    check(!bad.succeeded && bad.text.contains("Keychain") && bad.text.contains("history"), "failure message lists problems")
    check(DeleteAllDataText.body.contains("Keychain") && DeleteAllDataText.body.contains("cannot be undone") && DeleteAllDataText.body.contains("Backups"), "wipe confirmation is explicit")
    check(DeleteAllDataText.body.contains("cues") && DeleteAllDataText.explanation.contains("cues"), "wipe confirmation names cues")

    // End to end with the real DataWipe on a temporary tree, then the reload plan recreates empty directories.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-wipe-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let locations = MurmurDataLocations.standard(base: base)
    for dir in [locations.history, locations.dictionary, locations.retryAudio] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("f.json"))
    }
    try Data("x".utf8).write(to: locations.dictionary.appendingPathComponent("cues.json"))
    var keychainCalls = 0
    let report = DataWipe.deleteAllData(locations) { keychainCalls += 1; return ["openrouter"] }
    check(report.succeeded && keychainCalls == 1, "wipe succeeds and removes Keychain items once")
    check(!FileManager.default.fileExists(atPath: locations.dictionary.appendingPathComponent("cues.json").path), "wipe removes cues.json with the dictionary folder")
    let fake = FakeDisk()
    var router: HistoryRouter<Item>? = HistoryRouter(disk: fake.disk, persists: false)
    try router?.save(item(1))
    let reloadFailed = PostWipeStep.run { step in
        switch step {
        case .discardInMemoryState: router?.clearSessionOnly(); router = nil
        case .recreateHistory: try FileManager.default.createDirectory(at: locations.history, withIntermediateDirectories: true); router = HistoryRouter(disk: fake.disk, persists: false)
        case .recreateRetryAudio: try FileManager.default.createDirectory(at: locations.retryAudio, withIntermediateDirectories: true)
        case .reloadDictionary: try FileManager.default.createDirectory(at: locations.dictionary, withIntermediateDirectories: true)
        case .refreshViews: break
        }
    }
    let emptyAfter = (try router?.entries().isEmpty) == true
    check(reloadFailed.isEmpty && emptyAfter, "reload leaves empty history, memory entries included")
    check(((try? FileManager.default.contentsOfDirectory(atPath: locations.history.path)) ?? ["x"]).isEmpty, "recreated history directory is empty")
}

// MARK: Updates

func checkBackup() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("murmur-backup-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let live = MurmurDataLocations.standard(base: root.appendingPathComponent("live")), folder = root.appendingPathComponent("backup")
    for dir in [live.history, live.dictionary] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    try Data("old".utf8).write(to: live.dictionary.appendingPathComponent("cues.json"))
    try Data("h".utf8).write(to: live.history.appendingPathComponent("h.json"))
    try fm.createDirectory(at: folder, withIntermediateDirectories: true) // an existing backup is replaced
    try DataBackup.export(live, settings: ["liveWords": true, "customAPIKeyEndpoint": "https://a.example", "modelDirectory": "/x"], to: folder)
    try Data("new".utf8).write(to: live.dictionary.appendingPathComponent("cues.json"))
    try fm.removeItem(at: live.history)
    let backup = try DataBackup.readSettings(from: folder)
    check(backup["liveWords"] as? Bool == true && backup["customAPIKeyEndpoint"] == nil && backup["modelDirectory"] == nil, "backup keeps user settings and drops machine ones")
    let merged = DataBackup.merged(backup: ["liveWords": true, "customAPIKeyEndpoint.x": "https://a.example"], current: ["liveWords": false, "customAPIKeyEndpoint.x": "https://b.example"])
    check(merged["liveWords"] as? Bool == true && merged["customAPIKeyEndpoint.x"] as? String == "https://b.example", "restore keeps this Mac's key bindings")
    try DataBackup.restore(from: folder, into: live)
    check(fm.contents(atPath: live.dictionary.appendingPathComponent("cues.json").path) == Data("old".utf8), "restore replaces cues with the backup's")
    check(fm.fileExists(atPath: live.history.appendingPathComponent("h.json").path), "restore recreates missing history")
    check(!(try fm.contentsOfDirectory(atPath: live.history.deletingLastPathComponent().path)).contains { $0.hasPrefix(".restore-") }, "restore leaves no staging folders")
    check((try? DataBackup.readSettings(from: root)) == nil, "a folder without settings.plist is refused")
    let routed = DataBackup.merged(backup: ["cleanupChoice": "custom-api", "customAPIBaseURL": "https://other.example/v1", "transcriptionRoute": "custom"],
                                   current: ["cleanupChoice": "local-rules"])
    check(routed["cleanupChoice"] as? String == "local-rules" && routed["customAPIBaseURL"] == nil && routed["transcriptionRoute"] == nil,
          "restore never changes where dictations are sent")

    // A backup's nested link must not survive restore, and purge must not follow one.
    let outside = root.appendingPathComponent("outside"), old = Date(timeIntervalSinceNow: -400 * 24 * 3600)
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    let victim = outside.appendingPathComponent("keep.wav")
    try Data("x".utf8).write(to: victim); try fm.setAttributes([.modificationDate: old], ofItemAtPath: victim.path)
    try fm.createSymbolicLink(at: folder.appendingPathComponent("history/unreadable"), withDestinationURL: outside)
    try DataBackup.restore(from: folder, into: live)
    check(!fm.fileExists(atPath: live.history.appendingPathComponent("unreadable").path), "restore drops links inside the backup")
    let recordings = DiagnosticRecordings.directory(inHistory: live.history)
    try? fm.removeItem(at: recordings)
    try fm.createSymbolicLink(at: recordings, withDestinationURL: outside)
    try DiagnosticRecordings.purge(history: live.history)
    check(fm.fileExists(atPath: victim.path), "recording purge does not follow a linked folder")
}

func checkUpdates() {
    check(UpdateText.explanation.contains("uses the network") && UpdateText.explanation.contains("Sparkle checks GitHub daily"), "automatic-check explanation")
}

/// Live words: the bubble dims only the last word and keeps the newest tail.
func checkLiveWordsSplit() {
    check(LiveWordsFacts.split("") == ("", ""), "empty preview")
    check(LiveWordsFacts.split("Thanks") == ("", "Thanks"), "a lone word is still a guess")
    check(LiveWordsFacts.split("Thanks for sending the onboard") == ("Thanks for sending the ", "onboard"), "only the last word is dimmed")
    let long = (1...80).map { "word\($0)" }.joined(separator: " ")
    let tail = LiveWordsFacts.split(long, limit: 60)
    check(tail.settled.hasPrefix("… ") && tail.settled.count <= 62 && tail.guess == "word80", "a long preview keeps the newest tail, cut at a word")
    check(LiveWordsFacts.starts(enabled: true, ready: true, cloudTranscription: false, onCloud: false), "local route: live words start")
    check(!LiveWordsFacts.starts(enabled: true, ready: true, cloudTranscription: true, onCloud: false), "cloud route with the toggle off (the default): the helper does not start")
    check(LiveWordsFacts.starts(enabled: true, ready: true, cloudTranscription: true, onCloud: true), "cloud route with the toggle on: live words start")
    check(!LiveWordsFacts.starts(enabled: false, ready: true, cloudTranscription: false, onCloud: true) && !LiveWordsFacts.starts(enabled: true, ready: false, cloudTranscription: false, onCloud: true), "off or not verified: never")
    check(ModelFacts.liveWords.directory(URL(fileURLWithPath: "/Users/x")).path.hasSuffix("unified-d32e972-live"), "live folder beside the batch model, not inside it")
}

/// Welcome guide: resume at the saved step, version-stamped completion.
func checkWelcomeGuide() {
    let defaultsSuite = "murmur-guide-check-\(UUID())"
    let defaults = UserDefaults(suiteName: defaultsSuite)!
    defer { defaults.removePersistentDomain(forName: defaultsSuite) }
    check(WelcomeGuide.opensAtLaunch(defaults, alreadySetUp: false) && WelcomeGuide.resumeStep(defaults) == .welcome, "a new install opens the guide at Welcome")
    check(WelcomeGuide.Step.allCases.map(\.phase).reduce(into: [WelcomeGuide.Step.Phase]()) { if $0.last != $1 { $0.append($1) } } == [.welcome, .getReady, .firstWords], "steps group into three ordered phases")
    defaults.set(WelcomeGuide.Step.meetings.rawValue, forKey: WelcomeGuide.stepKey)
    check(WelcomeGuide.resumeStep(defaults) == .model && WelcomeGuide.Step.allCases.contains(WelcomeGuide.resumeStep(defaults)), "a saved meetings step resumes at a step that still exists")
    defaults.set(0, forKey: WelcomeGuide.stepKey)
    check(WelcomeGuide.resumeStep(defaults) == .microphone, "an in-progress install keeps its saved microphone step")
    defaults.set(3, forKey: WelcomeGuide.stepKey)
    check(WelcomeGuide.resumeStep(defaults) == .model, "the old saved model step remains valid")
    defaults.set(4, forKey: WelcomeGuide.stepKey)
    check(WelcomeGuide.resumeStep(defaults) == .tryIt, "the old saved test step remains valid")
    for step in WelcomeGuide.Step.allCases {
        WelcomeGuide.save(step, defaults)
        check(WelcomeGuide.resumeStep(defaults) == step, "every guide step resumes: \(step)")
    }
    check(WelcomeGuide.nextUnconfirmed(defaults) == .transcription, "jumping to the test cannot bypass route review")
    WelcomeGuide.confirm(.transcription, defaults)
    check(WelcomeGuide.nextUnconfirmed(defaults) == .cleanup, "cleanup location and style are next")
    WelcomeGuide.confirm(.cleanup, defaults)
    WelcomeGuide.confirm(.meetings, defaults)
    check(WelcomeGuide.nextUnconfirmed(defaults) == nil && !WelcomeGuide.isConfirmed(.meetings, defaults), "meetings are not a first-run choice")
    WelcomeGuide.save(.model, defaults)
    check(WelcomeGuide.resumeStep(defaults) == .model, "quitting mid-guide resumes at the same step")
    check(WelcomeGuide.opensAtLaunch(defaults, alreadySetUp: true), "permissions granted mid-guide still reopen it until it is finished")
    defaults.set(42, forKey: WelcomeGuide.stepKey)
    check(WelcomeGuide.resumeStep(defaults) == .tryIt, "a step past the end clamps to the last")
    defaults.set(-3, forKey: WelcomeGuide.stepKey)
    check(WelcomeGuide.resumeStep(defaults) == .welcome, "a negative step clamps to the first")
    WelcomeGuide.complete(defaults)
    check(!WelcomeGuide.opensAtLaunch(defaults, alreadySetUp: false) && defaults.integer(forKey: WelcomeGuide.completedKey) == WelcomeGuide.version, "finishing records the version")
    check(WelcomeGuide.resumeStep(defaults) == .welcome, "finishing clears the step")
    // A later guide version shows it again to everyone who finished an older one.
    defaults.set(WelcomeGuide.version - 1, forKey: WelcomeGuide.completedKey)
    check(WelcomeGuide.opensAtLaunch(defaults, alreadySetUp: true), "a newer guide version reopens it")
    WelcomeGuide.complete(defaults)
    WelcomeGuide.save(.inputMonitoring, defaults); WelcomeGuide.replay(defaults)
    check(WelcomeGuide.resumeStep(defaults) == .welcome && !WelcomeGuide.opensAtLaunch(defaults, alreadySetUp: false), "replay starts over and keeps completion")
    check(WelcomeGuide.nextUnconfirmed(defaults) == .transcription, "replay asks users to confirm choices again")
    // Installs from before the guide: set up already means version 1 was seen.
    let upgradedSuite = "murmur-guide-upgrade-\(UUID())"
    let upgraded = UserDefaults(suiteName: upgradedSuite)!
    defer { upgraded.removePersistentDomain(forName: upgradedSuite) }
    check(!WelcomeGuide.opensAtLaunch(upgraded, alreadySetUp: true), "an existing set-up install skips the guide")
    WelcomeGuide.save(.microphone, upgraded)
    check(!WelcomeGuide.opensAtLaunch(upgraded, alreadySetUp: true), "the upgrade default survives a saved step")
    let notSetUpSuite = "murmur-guide-new-\(UUID())"
    let regrantSuite = "murmur-guide-regrant-\(UUID().uuidString)", regrant = UserDefaults(suiteName: regrantSuite)!
    defer { regrant.removePersistentDomain(forName: regrantSuite) }
    WelcomeGuide.complete(regrant)
    check(!WelcomeGuide.opensAtLaunch(regrant, alreadySetUp: true), "a finished guide stays closed")
    WelcomeGuide.reopenForPermissions(regrant)
    check(WelcomeGuide.opensAtLaunch(regrant, alreadySetUp: true) && WelcomeGuide.resumeStep(regrant) == .microphone, "after the identifier change the guide reopens at the microphone step")
    let notSetUp = UserDefaults(suiteName: notSetUpSuite)!
    defer { notSetUp.removePersistentDomain(forName: notSetUpSuite) }
    check(WelcomeGuide.opensAtLaunch(notSetUp, alreadySetUp: false), "an existing install that is not set up sees it")
}

func checkSettingsSearch() {
    check(Set(SettingsPane.groups.map(\.group)).count == 7 && SettingsPane.groups.allSatisfy { $0.group == $0 }, "destinations select distinct sidebar groups")
    check(SettingsPane.allCases.map(\.rawValue) == Array(0...11) && SettingsPane.allCases.allSatisfy { SettingsPane.groups.contains($0.group) }, "stored pane numbers are stable and every pane has a sidebar group")
    check(SettingsPane.transcription.tabs == [.recording, .transcription, .insertion], "dictation tabs preserve legacy transcription destination")
    check(SettingsPane.dictionary.tabs == [.cleanup, .modes, .dictionary, .cues] && SettingsPane.cues.rawValue == 11, "writing tabs keep their order and Cues is appended")
    check(SettingsSearch.matches("signature").first?.section == .cues, "cue search opens Cues")
    check(SettingsSearch.matches("hotkey").first?.section == .recording, "shortcut search opens Recording")
    check(SettingsSearch.matches("automatic paste").first?.section == .insertion, "insertion search opens Insertion")
    check(SettingsSearch.matches("  \n").isEmpty, "empty search has no results")
    check(SettingsSearch.matches("HOTKEY").contains { $0.title == "Shortcut" }, "keyboard alias ignores case")
    check(SettingsSearch.matches("cléanup style").contains { $0.title == "Cleanup style" }, "search folds accents")
    check(SettingsSearch.matches("meeting on-device").contains { $0.title == "Meeting transcription" }, "multiple words and on-device spelling work")
    check(SettingsSearch.matches("retention").contains { $0.section == .privacy && $0.target == "Keep transcripts for" }, "retention opens its setting")
    check(SettingsSearch.matches("meeting notes").contains { $0.section == .meetings && $0.target == "Meeting notes" }, "meeting notes opens its setting")
    check(SettingsSearch.matches("unfindable-feature").isEmpty, "unknown queries return no results")
    check(Set(SettingsSearch.all.map(\.id)).count == SettingsSearch.all.count, "result IDs are unique")
    check(SettingsSearch.all.allSatisfy { !$0.target.isEmpty }, "every result has a destination")
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let views = ["SettingsView", "SettingsPaneViews"].compactMap { try? String(contentsOf: dir.appendingPathComponent($0 + ".swift"), encoding: .utf8) }.joined()
    let missing = SettingsSearch.all.filter { !SettingsAnchor.all.contains($0.target) && !views.contains("\"\($0.target)\"") }.map(\.title)
    check(views.contains("toggleRow(") && missing.isEmpty, "every search target is an anchor or a label in the settings views: \(missing)")
}

@main struct AppServicesChecks {
    static func main() async throws {
        checkModelRow()
        checkLiveWordsSplit()
        checkWelcomeGuide()
        checkSettingsSearch()
        try checkHistoryRouter()
        checkExpiryAndText()
        try checkWipe(); try checkBackup()
        checkUpdates()
        if failures > 0 { print("\(failures) app services check(s) failed."); exit(1) }
        print("App services checks passed (model row, gates, history-off routing, retention, wipe reload, update text).")
    }
}
