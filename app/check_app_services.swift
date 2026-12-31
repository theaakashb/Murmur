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

    // End to end with the real DataWipe on a temporary tree.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-wipe-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let locations = MurmurDataLocations.standard(base: base)
    for dir in [locations.history, locations.dictionary, locations.retryAudio, locations.keptAudio] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("f.json"))
    }
    try Data("x".utf8).write(to: locations.dictionary.appendingPathComponent("cues.json"))
    var keychainCalls = 0
    let report = DataWipe.deleteAllData(locations) { keychainCalls += 1; return ["openrouter"] }
    check(report.succeeded && keychainCalls == 1, "wipe succeeds and removes Keychain items once")
    check(!FileManager.default.fileExists(atPath: locations.keptAudio.path) && !locations.backedUp.contains(locations.keptAudio) && DeleteAllDataText.body.contains("kept meeting audio"), "wipe removes kept meeting audio and says so; a backup leaves it out")
    check(!FileManager.default.fileExists(atPath: locations.dictionary.appendingPathComponent("cues.json").path), "wipe removes cues.json with the dictionary folder")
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
    try DataBackup.export(live, settings: ["liveWords": true, "customAPIKeyEndpoint": "https://a.example", "modelDirectory": "/x", "meetingConsentVersion": 1], to: folder)
    try Data("new".utf8).write(to: live.dictionary.appendingPathComponent("cues.json"))
    try fm.removeItem(at: live.history)
    let backup = try DataBackup.readSettings(from: folder)
    check(backup["liveWords"] as? Bool == true && backup["customAPIKeyEndpoint"] == nil && backup["modelDirectory"] == nil && backup["meetingConsentVersion"] == nil, "backup keeps user settings and drops machine ones")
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
    let meetingRoutes = DataBackup.merged(backup: ["meetingTranscription": "cloud", "meetingNotesRoute": "custom-api", "liveWordsOnCloud": true],
                                          current: ["meetingTranscription": "local"])
    check(meetingRoutes["meetingTranscription"] as? String == "local" && meetingRoutes["meetingNotesRoute"] == nil && meetingRoutes["liveWordsOnCloud"] == nil,
          "restore never changes where meeting audio, meeting notes or live words are sent")
    let consents = ["meetingConsentVersion": 1, "meetingConsentCustomVersion": 1, "meetingConsentAudioVersion": 1]
    let foreign = DataBackup.merged(backup: consents.merging(["keepMeetingAudio": 1]) { mine, _ in mine }, current: [:])
    check(foreign["keepMeetingAudio"] as? Int == 1 && foreign.count == 1, "restore turns on kept meeting audio without anyone's meeting consent")
    check(DataBackup.merged(backup: ["keepMeetingAudio": true], current: consents).keys.sorted() == ["keepMeetingAudio", "meetingConsentCustomVersion", "meetingConsentVersion"],
          "restore keeps this Mac's meeting consent but asks again about kept audio")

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
    check(LiveWordsFacts.starts(enabled: true, ready: true, customTranscription: false, onCustom: false), "local route: live words start")
    check(!LiveWordsFacts.starts(enabled: true, ready: true, customTranscription: true, onCustom: false), "cloud route with the toggle off (the default): the helper does not start")
    check(LiveWordsFacts.starts(enabled: true, ready: true, customTranscription: true, onCustom: true), "cloud route with the toggle on: live words start")
    check(!LiveWordsFacts.starts(enabled: false, ready: true, customTranscription: false, onCustom: true) && !LiveWordsFacts.starts(enabled: true, ready: false, customTranscription: false, onCustom: true), "off or not verified: never")
    check(ModelFacts.liveWords.directory(URL(fileURLWithPath: "/Users/x")).path.hasSuffix("unified-d32e972-live"), "live folder beside the batch model, not inside it")
}

/// Welcome guide: resume at the saved step, version-stamped completion.
func checkWelcomeGuide() {
    let defaultsSuite = "murmur-guide-check-\(UUID())"
    let defaults = UserDefaults(suiteName: defaultsSuite)!
    defer { defaults.removePersistentDomain(forName: defaultsSuite) }
    check(WelcomeGuide.opensAtLaunch(defaults) && WelcomeGuide.resumePage(defaults) == .uses, "a new install opens the guide at page 1")
    check(WelcomeGuide.Page.allCases.count == 4 && GuideText.steps.count == 4 && GuideText.phases.count == 4, "the guide has four pages")
    for page in WelcomeGuide.Page.allCases {
        WelcomeGuide.save(page, defaults)
        check(WelcomeGuide.resumePage(defaults) == page, "every page resumes: \(page)")
    }
    defaults.removeObject(forKey: WelcomeGuide.stepKey); defaults.set(2, forKey: "welcomeGuideStep")
    check(WelcomeGuide.resumePage(defaults) == .uses, "an old guide's saved step reopens the new guide at page 1")
    check(!WelcomeGuide.termsAccepted(defaults), "terms are not accepted before page 1's Continue")
    WelcomeGuide.acceptTerms(defaults)
    check(WelcomeGuide.termsAccepted(defaults) && defaults.object(forKey: WelcomeGuide.termsDateKey) != nil, "continuing past page 1 records the terms version and date")
    for stale in [-3, 4, 7] {
        defaults.set(stale, forKey: WelcomeGuide.stepKey)
        check(WelcomeGuide.resumePage(defaults) == .uses, "an unknown saved step (\(stale)) starts at page 1")
    }
    var progress = WelcomeGuide.Progress(uses: ["notes"], first: "notes", style: "Polish", wpm: 70, more: true)
    WelcomeGuide.save(progress, defaults)
    check(WelcomeGuide.progress(defaults) == progress, "picks, first use, style, own speed and details persist")
    progress.more = false
    defaults.set(Data("not json".utf8), forKey: WelcomeGuide.progressKey)
    check(WelcomeGuide.progress(defaults) == WelcomeGuide.Progress(), "unreadable saved choices start empty")
    WelcomeGuide.save(.voice, defaults); WelcomeGuide.save(progress, defaults)
    check(WelcomeGuide.opensAtLaunch(defaults), "choices made mid-guide still reopen it until it is finished")
    WelcomeGuide.complete(defaults)
    check(!WelcomeGuide.opensAtLaunch(defaults) && defaults.integer(forKey: WelcomeGuide.completedKey) == WelcomeGuide.version, "finishing records the version")
    check(WelcomeGuide.resumePage(defaults) == .uses && WelcomeGuide.progress(defaults) == WelcomeGuide.Progress(), "finishing clears the page and the choices")
    defaults.set(WelcomeGuide.version - 1, forKey: WelcomeGuide.completedKey)
    check(WelcomeGuide.opensAtLaunch(defaults), "a newer guide version reopens it")
    WelcomeGuide.complete(defaults); WelcomeGuide.save(.everywhere, defaults); WelcomeGuide.replay(defaults)
    check(WelcomeGuide.resumePage(defaults) == .uses && !WelcomeGuide.opensAtLaunch(defaults), "replay starts over and keeps completion")
    WelcomeGuide.reopenForPermissions(defaults)
    check(WelcomeGuide.opensAtLaunch(defaults) && WelcomeGuide.resumePage(defaults) == .everywhere, "after the identifier change the guide reopens at the permissions page")

    // The sums equal Insights for the same text and duration.
    let text = String(repeating: "word ", count: 20).trimmingCharacters(in: .whitespaces)
    let pace = GuidePace(text: text, seconds: 8)
    check(pace.words == Insights.standardWords(text) && pace.wpm == Insights.typingWPM, "words and typing speed come from Insights")
    check(abs((pace.typed - 8) - Insights.secondsSaved(final: text, seconds: 8)) < 1e-9, "typed minus said equals Insights' time saved")
    check(abs(pace.ratio - pace.typed / 8) < 1e-9, "ratio is typed over said")
    check(GuidePace(text: text, seconds: pace.typed / 1.2).isWin, "exactly 1.2 times faster is a win")
    check(!GuidePace(text: text, seconds: pace.typed / 1.19).isWin, "just under 1.2 is not")
    check(!GuidePace(text: text, seconds: 0).isWin && !GuidePace(text: "", seconds: 5).isWin, "no recording length or no words is never a win")
    // Real spoken words, not five-character words, gate the speed result at five.
    check(GuidePace.spokenWords("Okay.") == 1 && GuidePace.spokenWords("um, uh, okay.") == 3 && GuidePace.spokenWords("  ") == 0 && GuidePace.spokenWords("one two three four five") == 5, "real words in the dictated text")
    let oneWord = GuidePace(text: "Okay.", seconds: 0.2), fourWords = GuidePace(text: "one two three four", seconds: 0.5), fiveWords = GuidePace(text: "one two three four five", seconds: 1)
    check(oneWord.ratio > GuidePace.winRatio && !oneWord.isWin && !oneWord.hasEnoughWords, "a one-word dictation never wins however fast it was")
    check(fourWords.ratio > GuidePace.winRatio && !fourWords.isWin && !fourWords.hasEnoughWords, "four words is still too short")
    check(fiveWords.isWin && fiveWords.hasEnoughWords && fiveWords.wordCount == 5, "five words can win and the count is real words")
    check(GuideText.tooShortTitle == "Say a full sentence." && GuideText.tooShortShort == "At least five words, then press Try Again.", "the too-short prompt asks for five words and Try Again")
    // Scripts written without spaces count one word per character, identically on Windows.
    check(GuidePace.spokenWords("今日はとてもいい天気ですね。") == 13 && GuidePace.spokenWords("我今天想去公园散步。") == 9, "Japanese and Chinese sentences count each character as a word")
    check(GuidePace.spokenWords("はい。") == 2 && GuidePace.spokenWords("你好。") == 2 && GuidePace.spokenWords("Hello 今日は") == 4, "short unspaced text is too short and mixed scripts count each run")
    let japanese = GuidePace(text: "今日はとてもいい天気ですね。", seconds: 0.5), chinese = GuidePace(text: "我今天想去公园散步。", seconds: 1)
    check(japanese.hasEnoughWords && japanese.isWin && japanese.wordCount == 13 && chinese.hasEnoughWords && chinese.wordCount == 9, "a Japanese or Chinese sentence can continue and win")
    check(!GuidePace(text: "はい。", seconds: 0.2).hasEnoughWords && !GuidePace(text: "你好。", seconds: 0.2).hasEnoughWords, "a short Japanese or Chinese try is too short")
    // Letters and numbers follow Swift's Character predicates, identically on Windows (SwiftText).
    check(GuidePace.spokenWords("ខ្ញុំ") == 4 && GuidePace.spokenWords("ធំ") == 2, "Khmer marks outside the ranges count as letters")
    check(!GuidePace(text: "ខ្ញុំ", seconds: 0.1).hasEnoughWords, "a short Khmer try is too short")
    check(GuidePace.spokenWords("½") == 1 && GuidePace.spokenWords("①") == 1 && GuidePace.spokenWords("〇") == 1, "non-decimal numbers count as words")
    // A too-short try does not count, so it does not use up the one coached retry.
    let slow = GuidePace(text: text, seconds: 600)
    let afterShort = WelcomeGuide.triesAfter(oneWord, tries: 0)
    check(afterShort == 0 && !WelcomeGuide.coaches(oneWord, tries: afterShort), "a too-short try is not counted and gets no coaching")
    let afterSlow = WelcomeGuide.triesAfter(slow, tries: afterShort)
    check(afterSlow == 1 && WelcomeGuide.coaches(slow, tries: afterSlow), "a slow full sentence after a short try still gets coaching")
    let afterSecond = WelcomeGuide.triesAfter(slow, tries: afterSlow)
    check(afterSecond == 2 && !WelcomeGuide.coaches(slow, tries: afterSecond), "the second slow full try gets the award")
    check(!WelcomeGuide.canContinue(page: .firstWords, usesChosen: true, heard: true, tooShort: true, styleChosen: false, realDone: false) && WelcomeGuide.canContinue(page: .firstWords, usesChosen: true, heard: true, tooShort: false, styleChosen: false, realDone: false), "Continue is disabled on a too-short try and enabled from five words")
    check(GuidePace.times(2.0) == "2×" && GuidePace.times(2.44) == "2.4×" && GuidePace.times(2.45) == "2.5×" && GuidePace.times(1.2) == "1.2×", "ratio rounds to one decimal and drops a trailing .0")
    check(GuidePace(text: text, seconds: 8, ownWPM: 100).wpm == 100 && GuidePace(text: text, seconds: 8, ownWPM: 0).wpm == Insights.typingWPM, "own speed replaces the average; zero does not")
    let day = GuidePace(text: text, seconds: 8)
    check(day.dayTyped == Int((3000 / Insights.typingWPM).rounded()) && GuidePace.dailyWords == 3000 && day.daySaid == Int((3000 / (day.words / 8 * 60)).rounded()), "day figures follow the first dictation's pace")
    check(day.minutesBack == day.dayTyped - day.daySaid && day.saidShare == 8 / day.typed, "minutes back and the Said bar")
    // Detected apps: installed candidates in order for the picks, deduped, at most five; fewer than two fills from the fixed list.
    check(GuideText.appChips(uses: ["messages"]) { ["com.apple.MobileSMS", "com.hnc.Discord"].contains($0) } == ["Messages", "Discord"], "installed candidates only, in candidate order")
    check(GuideText.appChips(uses: ["messages", "email"]) { _ in true } == ["Slack", "Mail", "Messages", "Outlook", "WhatsApp"], "picks share the chips round-robin, at most five")
    check(GuideText.appChips(uses: ["messages", "email", "notes", "prompts"]) { _ in true } == ["Slack", "Mail", "Notes", "Claude", "Messages"], "four picks each show an app before any shows a second")
    check(GuideText.appChips(uses: ["email"]) { _ in true } == ["Mail", "Outlook", "Spark"], "a website candidate is never detected")
    check(GuideText.appChips(uses: ["notes"]) { $0 == "notion.id" } == ["Notion", "Notes"], "fewer than two detected fills from the fixed list")
    check(GuideText.appChips(uses: ["prompts"]) { _ in false } == ["Claude", "ChatGPT"], "none detected falls back to the fixed list")
    check(GuideText.appChips(uses: []) { $0 == "com.apple.MobileSMS" } == ["Messages", "Slack"], "no picks behaves as Messages")
    check(GuideText.bundleID("Slack") == "com.tinyspeck.slackmacgap" && GuideText.bundleID("Gmail") == nil, "bundle IDs come from the candidate table")
    // Review fixes.
    let fresh = UserDefaults(suiteName: "murmur-guide-resume-\(UUID())")!
    WelcomeGuide.save(.voice, fresh); WelcomeGuide.save(WelcomeGuide.Progress(uses: ["notes"], first: "notes", style: "Polish"), fresh)
    check(WelcomeGuide.startPage(fresh) == .uses, "a saved page 3 without accepted terms opens at page 1")
    WelcomeGuide.acceptTerms(fresh)
    check(WelcomeGuide.startPage(fresh) == .voice && WelcomeGuide.progress(fresh).style == "Polish", "page 3 resumes with its picks and saved style")
    WelcomeGuide.save(.everywhere, fresh)
    check(WelcomeGuide.startPage(fresh) == .everywhere, "page 4 resumes")
    WelcomeGuide.save(WelcomeGuide.Progress(), fresh)
    check(WelcomeGuide.startPage(fresh) == .uses, "no picks cannot resume past page 1")
    let first = fresh.object(forKey: WelcomeGuide.termsDateKey) as? Date
    WelcomeGuide.acceptTerms(fresh, now: Date().addingTimeInterval(3600))
    check(fresh.object(forKey: WelcomeGuide.termsDateKey) as? Date == first, "a replay keeps the first accepted date")
    fresh.removePersistentDomain(forName: "murmur-guide-resume")
    check(!WelcomeGuide.isUsable(text: "hello", seconds: nil) && !WelcomeGuide.isUsable(text: "  ", seconds: 4) && !WelcomeGuide.isUsable(text: "hello", seconds: 0) && WelcomeGuide.isUsable(text: "hello", seconds: 3), "a dictation needs words and a measured length")
    check(!pace.isWin(sample: true) && pace.isWin(sample: false), "a sample sentence never makes a time-saved claim")
    check(GuideText.uses.allSatisfy { u in GuidePace(text: u.samples[0], seconds: u.secs).hasEnoughWords && !GuidePace(text: u.samples[0], seconds: u.secs).isWin(sample: true) }, "every sample sentence is long enough to continue and never a win")
    check(GuideText.licencesList.contains { $0.contains("pyannote") } && GuideText.licencesList.contains { $0.contains("WeSpeaker") } && GuideText.licencesList.contains { $0.contains("Silero") } && GuideText.licencesList.contains { $0.contains("Parakeet") }, "the licence list names every model")
    check(GuideText.backMore(wpm: 52, daily: GuidePace.dailyWords).contains("estimate") && GuideText.backMore(wpm: 52, daily: GuidePace.dailyWords).contains(Int(GuidePace.dailyWords).formatted()), "the daily figure is called an estimate and comes from the constant")
    check(GuideText.restoredStyle("Professional", offered: ["Natural", "Polish"]) == nil && GuideText.restoredStyle("Natural", offered: ["Natural", "Polish"]) == "Natural" && GuideText.restoredStyle(nil, offered: ["Natural"]) == nil, "a restored style that is not offered is cleared")
    check(GuideText.openLabel(app: "Notion", opens: true) == "Open Notion" && GuideText.openLabel(app: "Gmail", opens: false) == "Ready in Gmail" && GuideText.openLabel(app: GuideText.anyApp, opens: false, another: true) == "Go to My App" && GuideText.openLabel(app: nil, opens: false) == "Go to My App", "Open <app> only when it launches the app")
    check(GuideText.sizeLine("2.54 GB") == "2.54 GB to download" && GuideText.modelLine(percent: 40, ready: false, failed: false, cancelled: true) == "Speech model cancelled" && GuideText.cleanupLine(percent: 40, ready: false, cancelled: true) == "Cleanup model cancelled", "size and cancelled lines")
    check(GuideText.licencesList.contains { $0.contains("Silero") && $0.contains("MIT") }, "the Silero licence is named")
    check(GuideText.sources(daily: GuidePace.dailyWords).contains { $0.contains(Int(GuidePace.dailyWords).formatted()) } && GuideText.sources(daily: 1234).contains { $0.contains("1,234") && !$0.contains("3,000") }, "Sources takes the daily figure from the one constant")
    check(GuideText.cleanupLine(percent: 60, ready: false, failed: true) == "Cleanup model stopped at 60%" && GuideText.cleanupLine(percent: 60, ready: false) == "Cleanup model, 60%", "the cleanup meter says when it stopped")
    check(!GuideText.sayInShort(app: "Notion").before.contains("Open") && (GuideText.sayInShort(app: "Notion").before + " Right Option " + GuideText.sayInShort(app: "Notion").after).count < 60, "page 4's one line stays short enough for one line")
    check(!GuideText.termsBody.contains { $0.1.contains("Settings > About") } && GuideText.termsBody.contains { $0.1.contains("murmurdictation.com/terms") }, "terms point to the website, not an About pane")
    check(GuideText.uses.allSatisfy { $0.samples.count == GuideText.tone.count + 1 }, "every use has the raw sample and one in every style")
    check(GuideText.uses.allSatisfy { !WelcomeGuide.previewsMatch(Array($0.samples.dropFirst())) }, "no two styles of a stored sample read the same")
    // An already-clean sentence comes out the same in the styles' previews; page 3 then shows the sample sentence instead.
    check(WelcomeGuide.readAlike("  Hi, Sam, how are you? ") == "hi, sam, how are you" && WelcomeGuide.readAlike("Really?!") == "really", "a preview reads trimmed, lowercased, without final punctuation")
    check(WelcomeGuide.previewsMatch(["Hi, Sam, how are you?", "hi, sam, how are you.", "HI SAM, HOW ARE YOU?"]), "previews the same in every style, whatever the case or final punctuation, are one")
    check(WelcomeGuide.previewsMatch(["Different.", "Same?", "same!"]) && WelcomeGuide.previewsMatch(["Same.", "Same.", "Different."]), "any two previews reading the same leaves no comparison")
    check(!WelcomeGuide.previewsMatch(["Um, hey Sam, so I'm running late.", "Hey Sam, running fifteen minutes late.", "Hi Sam, I'm running late."]), "three different previews keep the user's own sentence")
    check(!WelcomeGuide.previewsMatch(["Only Natural, before the model is ready."]) && !WelcomeGuide.previewsMatch([]), "a single offered preview, or none, is never a match")
    check(!WelcomeGuide.previewsMatch(["Hi Sam.", "Hi, Sam."]), "punctuation inside the sentence still tells the styles apart")
    check(GuideText.alreadyClean.contains("already clean") && GuideText.alreadyClean.contains("sample"), "the swapped line says the sentence was already clean and a sample stands in")
    // Page 3's preview pass: the swap decision, the per-style fallback, the sample's own match, and dropping a stale pass.
    // Covered in `checkPreviewPass()` (async).

    // Permission wording: the guide says when the microphone is used and names the Accessibility caption only where macOS shows it.
    check(GuideText.sayMore.contains("once") && GuideText.sayMore.contains("while you dictate or take meeting notes"), "the microphone line says it is asked once and covers dictation and meeting notes")
    let ax273 = GuideText.axWhy(version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))
    let ax272 = GuideText.axWhy(version: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0))
    let ax140 = GuideText.axWhy(version: OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0))
    check(ax273.contains("never presses Return") && ax273.contains("System Settings shows this access as “Control your entire Mac and all apps”"), "from macOS 27.3 the Accessibility tip quotes what System Settings shows")
    check(!ax273.contains("macOS calls this permission"), "the tip does not claim macOS calls it that")
    check(ax272.contains("never presses Return") && !ax272.contains("Control your entire Mac and all apps") && ax140.contains("never presses Return") && !ax140.contains("Control your entire Mac and all apps"), "earlier macOS versions do not quote a caption they do not show")
    check(GuideText.imWhy.contains("shortcut") && GuideText.imWhy.contains("Escape"), "the Input Monitoring tip says what is listened for")
    // Purpose strings are specific, active sentences about when recording happens.
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    if let data = try? Data(contentsOf: dir.appendingPathComponent("Info.plist")),
       let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
        let mic = plist["NSMicrophoneUsageDescription"] as? String ?? ""
        let audio = plist["NSAudioCaptureUsageDescription"] as? String ?? ""
        check(mic == "Murmur records your voice while you dictate and during meeting notes you start." && mic.hasSuffix("."), "the microphone purpose string says when Murmur records")
        check(audio == "Murmur records audio from other apps only during meeting notes you start." && audio.hasSuffix("."), "the system audio purpose string says what is recorded and when")
    } else { check(false, "Info.plist purpose strings are readable") }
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
    let views = ["SettingsView", "SettingsPaneViews", "CleanupStyle"].compactMap { try? String(contentsOf: dir.appendingPathComponent($0 + ".swift"), encoding: .utf8) }.joined()
    let missing = SettingsSearch.all.filter { !SettingsAnchor.all.contains($0.target) && !views.contains("\"\($0.target)\"") }.map(\.title)
    check(views.contains("toggleRow(") && missing.isEmpty, "every search target is an anchor or a label in the settings views: \(missing)")
    // Users choose only a cleanup style: no view, guide page or search result offers the five cleanup switches.
    let switches = ["Remove filler words", "Apply spoken corrections", "Format spoken lists", "Fix punctuation and capitalization", "Spoken commands and numbers"]
    let surfaces = views + ["WelcomeGuideView", "WelcomeGuideText", "SettingsView", "HomeView"].compactMap { try? String(contentsOf: dir.appendingPathComponent($0 + ".swift"), encoding: .utf8) }.joined()
    check(!surfaces.contains("Flag.toggles") && !surfaces.contains("dynamicMember: toggle") && switches.allSatisfy { !surfaces.contains($0) }, "no settings view or guide page shows a cleanup switch")
    // "Cleanup runs on" no longer offers Local rules: Tidy covers it, and the view offers no route picker of its own.
    let routes = (try? String(contentsOf: dir.appendingPathComponent("Routes.swift"), encoding: .utf8)) ?? ""
    check(routes.contains("enum CleanupChoice") && !routes.contains("case localRules") && !surfaces.contains("CleanupChoice.allCases") && !surfaces.contains(".localRules"), "Cleanup runs on offers no Local rules choice")
    // Dictation start preloads the Local model only through `DictationStyle.preloadsModel`, so plain Tidy dictation preloads nothing.
    let controllerSource = (try? String(contentsOf: dir.appendingPathComponent("Controller.swift"), encoding: .utf8)) ?? ""
    check(controllerSource.contains("DictationStyle.preloadsModel(startMode: dictation.mode") && !controllerSource.contains("(plan.cleaner as? LocalModelCleanupProvider)?.prewarm()"), "dictation start preloads the Local model only when the dictation can use it")
    check(switches.allSatisfy { title in !SettingsSearch.all.contains { $0.title == title } } && SettingsSearch.matches("filler").contains { $0.title == "Cleanup style" } && SettingsSearch.matches("tidy").contains { $0.title == "Cleanup style" }, "search finds the cleanup style, not the old switches")
}

/// Open at Login is opt-in: launch never registers Murmur, and the Settings toggle decides.
func checkLoginItemOptIn() {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let main = (try? String(contentsOf: dir.appendingPathComponent("main.swift"), encoding: .utf8)) ?? ""
    let prefs = (try? String(contentsOf: dir.appendingPathComponent("Settings.swift"), encoding: .utf8)) ?? ""
    let views = (try? String(contentsOf: dir.appendingPathComponent("SettingsPaneViews.swift"), encoding: .utf8)) ?? ""
    check(!main.isEmpty && !main.contains("setOpenAtLogin") && !main.contains("openAtLoginDefaulted"), "launch does not turn on Open at Login")
    check(!prefs.isEmpty && !prefs.contains("openAtLoginDefaulted"), "no first-launch login-item default remains")
    check(views.contains("\"Open at login\"") && views.contains("controller.setOpenAtLogin"), "the Settings toggle still controls Open at Login")
}

/// Page 3's preview pass: which sentence is shown, where the stored sample stands in, and when a stale pass is dropped.
func checkPreviewPass() async {
    let styles = ["natural", "polish", "pro"], stored = ["natural": "Stored N", "polish": "Stored P", "pro": "Stored Pro"]
    let sample = "sample raw"
    var asked: [(String, String)] = []
    func pass(_ raw: String, _ preview: @escaping (String, String) async -> String?, current: @escaping () -> Bool = { true }) async -> WelcomeGuide.PreviewOutcome<String>? {
        asked = []
        return await WelcomeGuide.previewPass(raw: raw, styles: styles, sample: sample, stored: stored,
            preview: { text, style in asked.append((text, style)); return await preview(text, style) }, isCurrent: current)
    }

    // Three distinct previews: the user's own sentence, sample never sent.
    let distinct = await pass("um hi") { text, style in text == sample ? "unexpected" : "\(style): \(text)" }
    check(distinct == WelcomeGuide.PreviewOutcome(previews: ["natural": "natural: um hi", "polish": "polish: um hi", "pro": "pro: um hi"]), "distinct previews keep the user's own sentence and do not swap")
    check(asked.map(\.0) == ["um hi", "um hi", "um hi"], "a distinct sentence never sends the sample")

    // All alike or any two alike: swap to the sample through the same route.
    let allSame = await pass("Hi, Sam.") { text, style in text == sample ? "\(style) sample" : "Hi, Sam." }
    check(allSame?.same == true && allSame?.samplePreviews == ["natural": "natural sample", "polish": "polish sample", "pro": "pro sample"], "alike previews swap to the sample sentence in every style")
    check(asked.map(\.0) == ["Hi, Sam.", "Hi, Sam.", "Hi, Sam.", sample, sample, sample], "the sample runs through the same route as the user's own")
    let twoSame = await pass("Hi, Sam.") { text, style in text == sample ? "\(style) sample" : style == "pro" ? "Hi, Sam!" : "Hi, Sam." }
    check(twoSame?.same == true && twoSame?.samplePreviews["pro"] == "pro sample", "any two alike previews swap to the sample")

    // One style the route cannot produce: failed, no swap, sample not sent.
    let failed = await pass("um hi") { text, style in style == "pro" ? nil : "\(style): \(text)" }
    check(failed?.failed == true && failed?.same == false && failed?.samplePreviews.isEmpty == true, "a style the route cannot produce fails the pass without swapping")
    check(asked.allSatisfy { $0.0 != sample }, "a failed pass sends no sample")

    // A single offered style never matches, so never swaps.
    let single = await WelcomeGuide.previewPass(raw: "um hi", styles: ["natural"], sample: sample, stored: stored,
        preview: { text, _ in text }, isCurrent: { true })
    check(single?.same == false && single?.samplePreviews.isEmpty == true, "a single offered style never swaps")

    // Sample route returns nil for one style: the stored sample stands in there only.
    let nilSample = await pass("Hi, Sam.") { text, style in
        if text == sample { return style == "polish" ? nil : "\(style) sample" }
        return "Hi, Sam."
    }
    check(nilSample?.same == true && nilSample?.samplePreviews == ["natural": "natural sample", "polish": "Stored P", "pro": "pro sample"], "the stored sample stands in for a sample style the route cannot produce")

    // Sample previews also alike (e.g. processing == nil returns the raw text for every style): stored samples for every row.
    let sameSample = await pass("Hi, Sam.") { text, _ in text == sample ? sample : "Hi, Sam." }
    check(sameSample?.same == true && sameSample?.samplePreviews == stored, "when the sample's own previews read alike, the stored samples stand in for every style")
    let twoSameSample = await pass("Hi, Sam.") { text, style in
        if text == sample { return style == "pro" ? "Different" : "Same" }
        return "Hi, Sam."
    }
    check(twoSameSample?.same == true && twoSameSample?.samplePreviews == stored, "when any two of the sample's previews read alike, the stored samples stand in for every style")

    // A stale pass (dictation or picks changed mid-flight) drops its result.
    var calls = 0
    let stale = await pass("um hi", { text, _ in "\(text) ok" }, current: { calls += 1; return calls < 2 })
    check(stale == nil, "a pass whose source changed between awaits drops its result")

    // A cancelled pass drops its result too.
    let task = Task { () -> WelcomeGuide.PreviewOutcome<String>? in
        await WelcomeGuide.previewPass(raw: "um hi", styles: styles, sample: sample, stored: stored,
            preview: { text, _ in try? await Task.sleep(nanoseconds: 20_000_000); return "\(text) ok" }, isCurrent: { true })
    }
    task.cancel()
    let cancelled = await task.value
    check(cancelled == nil, "a cancelled pass drops its result")
}

@main struct AppServicesChecks {
    static func main() async throws {
        checkModelRow()
        checkLiveWordsSplit()
        checkWelcomeGuide()
        await checkPreviewPass()
        checkSettingsSearch()
        checkLoginItemOptIn()
        try checkHistoryRouter()
        checkExpiryAndText()
        try checkWipe(); try checkBackup()
        checkUpdates()
        if failures > 0 { print("\(failures) app services check(s) failed."); exit(1) }
        print("App services checks passed (model row, gates, history-off routing, retention, wipe reload, update text).")
    }
}
