import AppKit
import SwiftUI
import ApplicationServices
import AVFoundation
import os
import Combine
import CryptoKit
import Darwin
import Carbon
import ServiceManagement
@preconcurrency import Dispatch

extension InsertionStatus {
    init(_ result: InsertionResult.Status) {
        switch result { case .verified: self = .verified; case .unverified: self = .unverified; case .failed: self = .failed }
    }
}

/// The raw values are shown in the menu, the sidebar and the accessibility label.
enum Phase: String { case ready = "Ready", listening = "Listening", processing = "Processing", error = "Error", saved = "Saved" }

/// A screen the window should show, asked for by a menu item, a controller flow or the UI fixture.
enum ScreenRequest: Equatable {
    case home, guide, insights, meetings, history, settings
    case settingsPane(SettingsPane, anchor: String = SettingsAnchor.top)
    case historyEntry(String)
}

@MainActor final class AppController: ObservableObject {
    @Published var phase = Phase.ready
    @Published var message = "Hold your shortcut to dictate, or double-press it to dictate until you press it again."
    @Published var history: [HistoryEntry] = []
    @Published var recoveryEntryID: String?
    @Published var recoveryAudio: URL?
    @Published var modelDirectory: String
    @Published var dictationLanguages = Prefs.dictationLanguages.fallback
    @Published var shortcut = Prefs.shortcut.fallback
    @Published var showMenuBar = Prefs.showMenuBar.fallback
    /// On by default; applies as soon as it changes.
    @Published var showInDock = Prefs.showInDock.fallback
    @Published var dictationIndicator = Prefs.dictationIndicator.fallback
    @Published var meetingIndicator = Prefs.meetingIndicator.fallback
    /// Applies to meetings started after it changes.
    @Published var keepMeetingAudio = Prefs.keepMeetingAudio.fallback
    /// A screen the window should switch to, set from a menu item or the UI fixture. The window clears it once shown.
    @Published var screenRequest: ScreenRequest?
    /// CoreAudio UID of the chosen microphone; empty means the system default.
    @Published var inputDeviceUID = Prefs.inputDeviceUID.fallback
    /// Connected microphones, cached: listing them on every Settings render is a device scan.
    @Published private(set) var inputDevices = Capture.inputDevices()
    func refreshInputDevices() { inputDevices = Capture.inputDevices() }
    /// The system's login item state (SMAppService), not a stored setting; off until the user turns it on.
    @Published private(set) var openAtLogin = SMAppService.mainApp.status == .enabled
    @Published var permissionsSummary = ""
    @Published var hasRecoveryAudio = false
    var microphoneAuthorized: Bool { permission() == .authorized }
    /// Every app: Murmur dictates wherever the cursor is. On macOS 27.3 a grant for some apps only reads as needed.
    var accessibilityAuthorized: Bool { accessibilityAccess == .allowed }
    var accessibilityAccess: AccessibilityAccess { accessibilityOverride?.access ?? currentAccessibilityAccess() }
    /// The checks set these instead of reading this Mac's grants and frontmost app.
    var accessibilityOverride: (access: AccessibilityAccess, blockedApp: AccessibilityBlockedApp?)?
    var blockedAppInFront: AccessibilityBlockedApp? {
        if let accessibilityOverride { return accessibilityOverride.blockedApp }
        return blockedFrontmostApp()
    }
    /// Enough for Home's Start Dictation: with some apps allowed it works in those, and elsewhere the paste card offers Allow.
    /// Then it also needs the shortcut listener, which starts and ends that dictation and may not run without all apps.
    var accessibilityStartsDictation: Bool { accessibilityAccess == .allowed || (accessibilityAccess == .someApps && listener != nil) }
    var inputMonitoringAuthorized: Bool { CGPreflightListenEventAccess() }
    var modelAvailable: Bool { modelFilesAvailable() }
    @Published var intelligentLeadingSpace = Prefs.intelligentLeadingSpace.fallback
    @Published var automaticInsertion = Prefs.automaticInsertion.fallback
    @Published var pressToToggle = Prefs.pressToToggle.fallback
    /// Short system sounds when recording starts and stops; none on insertion.
    @Published var recordingSounds = Prefs.recordingSounds.fallback
    /// Live words in the bubble while recording; needs the optional download.
    @Published var liveWords = Prefs.liveWords.fallback
    /// Live words also while transcription runs in the cloud; off by default (user, Oct 15, 2026).
    @Published var liveWordsOnCustom = Prefs.liveWordsOnCustom.fallback
    @Published var liveWordsSlot: ModelSlot
    var liveWordsActive: Bool { live != nil || liveWordsFixture }
    /// The UI fixture's synthetic preview (check_ui.swift); never set in the app.
    var liveWordsFixture = false
    @Published var retention = Prefs.retention.fallback
    @Published var cleanupFillers = Prefs.cleanupFillers.fallback
    @Published var cleanupCorrections = Prefs.cleanupCorrections.fallback
    @Published var cleanupLists = Prefs.cleanupLists.fallback
    @Published var cleanupPunctuation = Prefs.cleanupPunctuation.fallback
    /// Polish instead of strict cleanup (`CleanupOptions.polish`).
    @Published var cleanupPolish = Prefs.cleanupPolish.fallback
    /// Professional above Polish (`CleanupOptions.professional`).
    @Published var cleanupProfessional = Prefs.cleanupProfessional.fallback
    @Published var cleanupSpoken = Prefs.cleanupSpoken.fallback
    /// Tidy: local rules only, never a model (`CleanupOptions.tidy`).
    @Published var cleanupTidy = Prefs.cleanupTidy.fallback
    /// Screen context for AI cleanup, opt-in; a writing mode can override it.
    @Published var screenContext = Prefs.screenContext.fallback
    /// Writing modes, saved as soon as they change and read at each recording start.
    /// The engine writing modes and voice edit run on (AIEngine.swift): derived from the cleanup route, never stored.
    var aiEngine: AIEngine? { AIEngine.derive(cleanup: appliedRoutes.cleanup) }
    @Published var writingModes: [WritingMode] { didSet { WritingModes.save(writingModes, to: .standard) } }
    /// Apps dictated into since launch, newest first, for the mode app picker. Memory only.
    @Published private(set) var recentApps: [String] = []
    @Published var learningEnabled = Prefs.learningEnabled.fallback
    @Published var learningRequiresReadableField = Prefs.readableLearning.fallback
    // Dictionary edits apply immediately; dictionaryMessage reports the last edit error.
    @Published var dictionaryEntries: [DictionaryEntry] = []
    /// Forms and spellings learning skips (conflicting, undone or deleted fixes), for Settings.
    @Published var blockedWords: [CorrectionLedger.Blocked] = []
    @Published var dictionaryMessage = ""
    /// Voice cues for Settings; `cueMessage` reports the last edit error.
    @Published var cues: [VoiceCue] = []
    @Published var cueMessage = ""
    @Published var dictionarySuggestions: [DictionarySuggestion] = []
    // Model downloads. Each slot's message reports the last download action, never interrupting dictation.
    @Published var modelSlot: ModelSlot
    @Published var tdtSlot: ModelSlot
    @Published var whisperSlot: ModelSlot
    @Published var dictionarySlot: ModelSlot
    /// The helper could not start dictionary support and is transcribing without it.
    @Published var dictionarySupportFailed = false
    /// The managed local cleanup model (Murmur Cleanup 1.2B): downloaded only after the user asks, in the app's own model folder.
    @Published var localSlot: ModelSlot
    var modelSlots: [ReferenceWritableKeyPath<AppController, ModelSlot>] { [\.modelSlot, \.tdtSlot, \.whisperSlot, \.dictionarySlot, \.liveWordsSlot, \.localSlot] }
    var usesCustomModelFolder: Bool { modelSlot.downloader.map { URL(fileURLWithPath: modelDirectory).standardizedFileURL.path != $0.target.path } ?? false }
    // History-off mode and the size cap. History-off and update checks apply as soon as they change.
    @Published var historyMode = Prefs.historyMode.fallback
    @Published var historyCapWarning: String?
    /// Set at launch when damaged history files were moved aside.
    @Published var historyNotice: String?
    /// While the first-run screen is open, a dictation made with Murmur in front lands here instead of being refused.
    var setupShowing = false
    /// The guide's last test dictation: the text, the raw transcript and the measured recording length.
    @Published var setupResult: SetupResult?
    struct SetupResult: Equatable { var id = UUID(); let text: String, raw: String, seconds: Double? }
    @Published var sessionOnlyIDs: Set<String> = []
    /// Home and Insights, from the History kept on disk only.
    @Published var insights: Insights = .empty
    let insightsMemo = Insights.Memo()
    var historySummary: String { HistoryText.summary(mode: appliedHistoryMode, count: history.count, sessionOnly: sessionOnlyIDs.count) }
    // Sparkle owns update dialogs, installation and the automatic schedule.
    @Published var updateChecksEnabled = Prefs.updateChecks.fallback
    @Published var updateStatus = ""
    @Published var installUpdatesAutomatically = false
    private lazy var sparkleUpdater = AppUpdater(isBusy: { [weak self] in
        guard let self else { return true }
        return self.isBusy || self.meetingRecorder.hasPendingUpdateWork
    }, preferencesChanged: { [weak self] checks, installs in
        self?.updateChecksEnabled = checks
        self?.installUpdatesAutomatically = installs
    })
    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }
    // Processing routes apply as soon as they change.
    // API keys save immediately to the Keychain; only their presence is published.
    @Published var transcriptionRoute: TranscriptionRoute
    @Published var cleanupChoice: CleanupChoice
    @Published var customAPIBaseURL: String
    @Published var customTranscriptionAPIBaseURL: String
    @Published var customAPIModel: String
    @Published var customTranscriptionModel: String
    @Published var customAPIReasoningEffort: String
    @Published var savedKeys: Set<ProviderID> = []
    @Published var keyMessages: [ProviderID: String] = [:]
    var routeSettings: RouteSettings { RouteSettings(transcription: transcriptionRoute, cleanup: cleanupChoice, customAPIBaseURL: customAPIBaseURL, customTranscriptionAPIBaseURL: customTranscriptionAPIBaseURL, customAPIModel: customAPIModel, customTranscriptionModel: customTranscriptionModel, customAPIReasoningEffort: customAPIReasoningEffort) }
    var appliedTranscriptionIsLocal: Bool { appliedRoutes.transcription == .local }
    /// What a stage would send off this Mac with the settings as edited, or nil when nothing leaves.
    /// Reads no key (SwiftUI calls it on every render); shows the configured route's disclosure.
    func routeDisclosure(_ stage: ProcessingStage) -> String? { RoutePlan.make(routeSettings, cleanupSendsText: true) { _ in nil }.stages.first { $0.stage == stage }?.summary }
    var canCancelRequest: Bool { providerRequest.isActive }
    var isBusy: Bool { phase == .listening || phase == .processing || (sessionAvailable && session.state != .idle) }
    var openSettings: (() -> Void)?
    var updateMenu: (() -> Void)?
    lazy var bubble = BubblePresenter(controller: self)
    /// Meeting detection: offers meeting notes when a call app or browser uses the microphone.
    lazy var callOffers = CallOfferPresenter(controller: self)
    lazy var tips = TipPresenter(controller: self)
    /// Meeting notes: its own capture and store, sharing the warm helper.
    let meetingRecorder = MeetingRecorder()
    /// Voice level and live words, observed only by the bubble. One object with the meeting meters: it is the recorder's, so a meeting's clock needs no controller.
    var meter: LiveMeter { meetingRecorder.meter }
    /// Settings → Meetings → speaker separation: the switch and its optional download.
    let speakerSettings = SpeakerModelSettings()
    var store: HistoryStore?
    /// All history reads and writes; it keeps entries in memory only when history is off.
    var records: HistoryRouter<HistoryEntry>?
    var appliedHistoryMode: HistoryMode
    var dataDirectory: URL? // Internal so the isolated UI fixture can seed only its temporary history.
    /// Set once the live folder's hashes were checked this launch (and the model compiled).
    var liveWordsVerified = false
    var live: LiveStream?
    /// The private vocabulary file the helper reads with dictionary support (the pinned CTC model, `dictionarySlot`).
    var vocabularyFile: URL?
    /// Set by start(); until then dictionary refreshes do not pre-warm, so launch hashes the model once.
    var started = false
    let dictionaryModelDirectory = ModelFacts.dictionary.directory(FileManager.default.homeDirectoryForCurrentUser)
    var retry: RetryAudio?
    var processing: ProcessingCoordinator?
    var appliedRoutes: RouteSettings
    // The fixture and the developer probe never touch the login Keychain (`AppEnvironment`).
    let professionalHint = ProfessionalHint(defaults: .standard)
    lazy var credentials: CredentialStore = environment.makeCredentials()
    let providerRequest = ProviderRequest()
    var requestDone: (() -> Void)?
    var requestStage: ProcessingStage?
    /// Voice edit (VoiceEdit.swift): armed by the chord, adopted by the next start, spent by this recording's transcript.
    var pendingVoiceEdit: VoiceEditSession?
    var voiceEdit: VoiceEditSession?
    var voiceEditPressedAt: TimeInterval = 0
    /// `EditTrigger.sameKey`: the dictation key, when text is selected. `EditTrigger.off`: never. Otherwise a recorded `CustomShortcut`.
    @Published var voiceEditShortcut = Prefs.voiceEditShortcut.fallback
    var capture: Capture?
    /// The dictation in progress or last finished; a new one replaces it at start (`DictationSession.swift`).
    var dictation = DictationSession()
    private var shortcutGeneration = UUID()
    var listener: ShortcutListener?
    private var source: CFRunLoopSource?
    private var tapThread: TapThread?
    let prestart = PreStart()
    /// Recording continues this long after release so the last word survives.
    nonisolated private static let releaseTail: TimeInterval = 0.2
    /// Uptime of the last hold's key-release event, stamped on the tap thread and consumed by the main
    /// thread's finish, so timing and the tail start at the release, not when a busy main thread got to it.
    nonisolated private static let holdRelease = ReleaseStamp()
    private final class ReleaseStamp: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TimeInterval?
        func set(_ uptime: TimeInterval) { lock.withLock { value = uptime } }
        func take() -> TimeInterval? { lock.withLock { defer { value = nil }; return value } }
    }
    let warm = WarmRunner()
    /// Meetings whose languages need a different model than dictation keep their own helper, so neither reloads the other's.
    let meetingWarm = WarmRunner()
    /// Chunk transcripts of local recordings, keyed by each recording's audio file.
    var chunkJobs: [URL: ChunkJob] = [:]
    private var noNap: NSObjectProtocol?
    private var monitor: Timer?
    private var expiry: Timer?
    private var runner: Process?
    var generation = UUID()
    var appliedRetention: HistoryRetention
    private var phaseBeforeEarly: (Phase, String)?
    private var statusShown = UUID()
    private var applyScheduled = false
    /// A settings change arrived while a dictation was running; it applies once the status settles.
    private var settingsPending = false
    private var folderWatch: AnyCancellable?
    private var notificationObservers: [NSObjectProtocol] = []
    let environment: AppEnvironment
    let readyNotifier = ModelReadyNotifier()
    /// Whether the welcome guide's screen is active in the main window; the notifier also checks the window is on screen.
    var guideShowing = false
    /// Called as the guide screen opens and closes. A notice held back while the guide was on screen posts once it leaves.
    func setGuideShowing(_ showing: Bool) {
        guideShowing = showing
        if !showing { readyNotifier.guideClosed() }
    }
    /// The checks replace the microphone with this; nil in the app.
    var captureFake: (start: (URL) throws -> Void, stop: () -> Bool)?
    /// Checks only: a dictation starts without microphone permission or a downloaded model, and processing waits for the check to finish it.
    var skipStartGates = false
    var processFake: ((URL, @escaping () -> Void) -> Void)?
    lazy var session: CaptureSession = {
        let session = CaptureSession(store: retry!, start: { [weak self] url in
            guard let self else { throw CaptureError("Application stopped") }
            if let fake = self.captureFake { try fake.start(url); self.setPhase(.listening, self.listeningMessage); return }
            let recording = Capture(); self.capture = recording
            try recording.start(url: url)
            self.setPhase(.listening, self.listeningMessage)
        }, stop: { [weak self] in
            guard let self else { return false }
            if let fake = self.captureFake { return fake.stop() }
            self.capture?.stop()
            self.dictation.recordingFailed = self.dictation.recordingFailed || self.capture?.failed == true
            let hasAudio = (self.capture?.frames ?? 0) > 0
            self.capture = nil
            return hasAudio
        }, process: { [weak self] url, done in
            guard let self else { done(); return }
            if let hold = self.processFake { hold(url, done); return }
            if self.dictation.recordingFailed {
                self.chunkJobs.removeValue(forKey: url)?.discard()
                self.setPhase(.error, "Recording was interrupted. Partial audio is saved for retry.")
                done()
            } else { self.transcribe(url, done: done) }
        })
        // ponytail: fixed tail (`releaseTail`); measured: long dictations lost the last word with none.
        session.releaseTail = Self.releaseTail
        session.takePrestarted = { [weak self] in
            guard let self, let (capture, url) = self.prestart.take() else { return nil }
            self.capture = capture; return url
        }
        session.resumeCapture = { [weak self] in guard let self else { return }; self.setPhase(.listening, self.listeningMessage) }
        session.willDeleteCanceled = { [weak self] url in self?.holdForUndo(url) }
        session.finishRecording = { [weak self] in timingLog.notice("capture-cap reached"); guard let self, let listener = self.listener else { return }; listener.emit(listener.machine.finish()) }
        session.resetShortcut = { [weak self] in guard let self, let listener = self.listener else { return }; listener.emit(listener.machine.eventStreamLost()); listener.machine.processingFinished() }
        return session
    }()

    // Stored properties of the per-feature extensions (Controller+*.swift), which cannot declare their own.
    /// Settings → Meetings: where meeting audio is transcribed (decision of October 15, 2026). Applies
    /// to meetings started after it changes; a meeting keeps the route it started with.
    /// Settings → Meetings: the languages meetings are held in, separate from dictation. Empty until the
    /// Meetings page's first-time setup (or Settings) saves them; until then they follow the dictation languages.
    @Published var meetingLanguages = UserDefaults.standard.stringArray(forKey: "meetingLanguages") ?? [] {
        didSet { UserDefaults.standard.set(meetingLanguages, forKey: "meetingLanguages") }
    }
    @Published var meetingTranscription = MeetingTranscription.load(.standard) {
        didSet { UserDefaults.standard.set(meetingTranscription.rawValue, forKey: MeetingTranscription.key) }
    }
    /// Settings → Meetings → Meeting notes. Nil until the first Stop asks, with None preselected.
    // Unset defaults to Apple Intelligence when it is ready on this Mac; otherwise the first Stop asks.
    @Published var meetingNotesRoute = MeetingNotesRoute.load(.standard) ?? (AppleSystemModel.status() == nil ? .appleIntelligence : nil) {
        didSet {
            if let route = meetingNotesRoute { UserDefaults.standard.set(route.rawValue, forKey: MeetingNotesRoute.key) }
            else { UserDefaults.standard.removeObject(forKey: MeetingNotesRoute.key) }
        }
    }
    @Published var modeRecovery: ModeRecovery?
    /// Latest insertable dictation, including verified deliveries, kept in memory for ⌃⌘V.
    @Published var lastDictationText: String?
    var watch: Watch?
    var watchTimer: Timer?
    var keyTap: CFMachPort?
    var preparingLiveWords = false
    /// Shows or hides the live meeting panel; set by the app delegate.
    var meetingPanelChanged: (() -> Void)?
    lazy var meetingConsent = MeetingConsentPresenter()

    init(environment: AppEnvironment = .live()) {
        let defaults = UserDefaults.standard
        let home = FileManager.default.homeDirectoryForCurrentUser, pins = BundledModels.pins
        modelSlot = ModelSlot(.batch, pins: pins, home: home)
        tdtSlot = ModelSlot(.multilingualTDT, pins: pins, home: home)
        whisperSlot = ModelSlot(.multilingualWhisper, pins: pins, home: home)
        dictionarySlot = ModelSlot(.dictionary, pins: pins, home: home)
        liveWordsSlot = ModelSlot(.liveWords, pins: pins, home: home)
        let local = ModelSlot(.localCleanup, pins: pins, home: home)
        localSlot = local
        modelDirectory = defaults[Prefs.modelDirectory]
        if let downloader = local.downloader {
            // The first launch of the helper in a session checks every file's size and checksum against the pins.
            LocalCleanupRunner.verifier = { downloader.verifyInstalled() == .ready }
        }
        let inputDevice = defaults[Prefs.inputDeviceUID]
        Capture.preferredInputUID = inputDevice.isEmpty ? nil : inputDevice
        appliedRetention = defaults[Prefs.retention]; appliedHistoryMode = defaults[Prefs.historyMode]
        writingModes = WritingModes.load(from: defaults)
        let routes = RouteSettings.load(from: defaults)
        transcriptionRoute = routes.transcription; cleanupChoice = routes.cleanup
        customAPIBaseURL = routes.customAPIBaseURL; customTranscriptionAPIBaseURL = routes.customTranscriptionAPIBaseURL; customAPIModel = routes.customAPIModel; customTranscriptionModel = routes.customTranscriptionModel; customAPIReasoningEffort = routes.customAPIReasoningEffort; appliedRoutes = routes
        self.environment = environment
        loadSettings(from: defaults)
        do {
            let base = environment.dataDirectory
            dataDirectory = base
            let locations = MurmurDataLocations.standard(base: base)
            store = try makeHistoryStore(locations.history)
            if let store { records = HistoryRouter(disk: historyDisk(store), persists: appliedHistoryMode.persistsTranscripts) }
            retry = try RetryAudio(directory: locations.retryAudio)
            // Chunk files live only while their recording is transcribed; any left by a crash go now.
            try? FileManager.default.removeItem(at: locations.chunks)
            try? makeChunkFolder(locations.chunks)
            // Dictionary/ledger corruption disables only cleanup and the dictionary: dictations are then held for review in History rather than blocking all dictation.
            vocabularyFile = locations.dictionary.appendingPathComponent("parakeet-vocabulary.json")
            do { processing = try ProcessingCoordinator.inApp(directory: locations.dictionary) }
            catch { processing = nil; dictionaryMessage = "The dictionary could not be read. Dictations are held in History until it is repaired." }
            if let retry {
                for file in try FileManager.default.contentsOfDirectory(at: retry.directory, includingPropertiesForKeys: nil) where file.lastPathComponent.hasPrefix(".result-") {
                    try FileManager.default.removeItem(at: file)
                }
            }
            // One damaged file must not stop Murmur: move it aside, say so, and still expire it on schedule.
            _ = try store?.entries()
            try store?.purge(retention: appliedRetention)
            configureMeetings(locations)
            historySaved(); refreshRecoveryAudio(); refreshDictionary(); refreshCues()
        } catch { store = nil; records = nil; retry = nil; processing = nil; phase = .error; message = "Private storage is unavailable. Murmur cannot start." }
        for slot in modelSlots { self[keyPath: slot].status = self[keyPath: slot].downloader?.status() ?? .notDownloaded }
        // An update that pins a new model leaves the old folder behind: delete it if the new model is ready, else say how to replace it.
        for slot in modelSlots where !self[keyPath: slot].retiredFolders(home: home).isEmpty {
            if self[keyPath: slot].status == .ready { self[keyPath: slot].retiredFolders(home: home).forEach { try? FileManager.default.removeItem(at: $0) } }
            else { self[keyPath: slot].message = ModelReady.updateRowMessage }
        }
        warm.onDictionaryStatus = { [weak self] failed in DispatchQueue.main.async { self?.dictionarySupportFailed = failed } }
        refreshKeys()
        // Choose Folder, Use Default and a finished download all change the folder, even with
        // Settings closed; apply each so the folder survives a relaunch.
        folderWatch = $modelDirectory.dropFirst().removeDuplicates().sink { [weak self] _ in self?.settingsChanged() }
        if phase == .ready { message = idleMessage }
    }
    func start() {
        // Writing to a warm helper that died must fail with EPIPE, not kill Murmur.
        signal(SIGPIPE, SIG_IGN)
        // App Nap would delay the shortcut; idle system sleep stays allowed.
        // Verify the model now so the first dictation does not hash 1.8 GB.
        started = true; prewarm(); if liveWords { prepareLiveWords() }
        noNap = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Respond to the dictation shortcut without delay")
        refreshPermissions()
        if environment.listensForShortcut { configureShortcut() }
        if environment.checksForUpdates {
            updateStatus = sparkleUpdater.start(checksEnabled: updateChecksEnabled)
            if Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil {
                updateChecksEnabled = sparkleUpdater.automaticallyChecksForUpdates
            }
            installUpdatesAutomatically = sparkleUpdater.automaticallyDownloadsUpdates
        }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            notificationObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshInputDevices() } })
        }
        // Returning from System Settings reactivates Murmur: re-check grants and start the shortcut once Input Monitoring is allowed.
        notificationObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshPermissions()
                if self.environment.listensForShortcut && self.listener == nil && CGPreflightListenEventAccess() { self.configureShortcut(); if self.listener != nil { self.message = "Input Monitoring allowed. The shortcut is ready." } }
            }
        })
        monitor = Timer.scheduledTimer(withTimeInterval: MeetingLimits.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.meter.voiceLevel = self.capture?.currentLevel ?? 0
                if self.environment.showsTipsAndCallOffers { self.callOffers.tick(); self.tips.tick() }
                for (audio, job) in self.chunkJobs where !FileManager.default.fileExists(atPath: audio.path) { job.discard(); self.chunkJobs[audio] = nil }
                for slot in self.modelSlots where self[keyPath: slot].inFlight {
                    if let status = self[keyPath: slot].downloader?.status(), status != self[keyPath: slot].status { self[keyPath: slot].status = status }
                }
                if self.sessionAvailable && self.session.state == .listening, let capture = self.capture,
                   // A device change stops the engine; it restarts on the current device and only
                   // an engine that cannot restart counts as an interruption.
                   (!capture.engine.isRunning && !capture.restart()) || capture.failed {
                    let running = capture.engine.isRunning, writeFailed = capture.failed
                    timingLog.notice("capture-interrupted engine-running=\(running, privacy: .public) write-error=\(writeFailed, privacy: .public)")
                    self.dictation.recordingFailed = true; self.stopRecording()
                }
            }
        }
        if let monitor { RunLoop.main.add(monitor, forMode: .common) }
        expiry = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                do {
                    try self.purgeExpired(sweepingAll: true); self.refreshHistory(); self.refreshRecoveryAudio()
                }
                catch {
                    if self.isBusy { self.message = "Data expiry failed. Open History after this dictation to review saved data." }
                    else { self.setPhase(.error, "Data expiry failed. Open History to review saved data.") }
                }
            }
        }
    }
    var sessionAvailable: Bool { retry != nil && store != nil }
    func setOpenAtLogin(_ on: Bool) {
        guard environment.managesLoginItem else { openAtLogin = on; return }
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { message = on ? "Murmur could not be added to Login Items. Add it in System Settings → General → Login Items." : "Murmur could not be removed from Login Items. Remove it in System Settings → General → Login Items." }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
    func refreshPermissions() {
        // Login Items can be changed in System Settings; this runs whenever Murmur is reactivated.
        if environment.managesLoginItem { openAtLogin = SMAppService.mainApp.status == .enabled }
        permissionsSummary = "Microphone: \(permission().rawValue) · Accessibility: \(accessibilityAccess.rawValue) · Input Monitoring: \(CGPreflightListenEventAccess() ? "allowed" : "needed")"
    }
    func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in DispatchQueue.main.async { self?.refreshPermissions() } }
    }
    func requestPermission(_ permission: Permission) {
        guard environment.promptsForPermissions else { return }
        switch permission {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { requestMicrophone() }
            else { openPermissionSettings(.microphone) }
        case .accessibility:
            var options: [CFString: CFTypeRef] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): kCFBooleanTrue]
            // On macOS 27.3 the prompt without a target is skipped once any one app is allowed; this asks for all apps.
            if #available(macOS 27.3, *) { options[kAXTrustedCheckOptionTargetBundleIdentifier] = kAXTrustedCheckTargetAllApplications }
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        case .inputMonitoring:
            if CGRequestListenEventAccess() { refreshPermissionsAndShortcut() }
        }
    }

    /// The button beside a refusal in an app Murmur may not control (macOS 27.3+): asks to allow that app. macOS cannot
    /// ask for an app without a bundle identifier, so that opens System Settings.
    func requestAccessibility(for app: AccessibilityBlockedApp) {
        guard environment.promptsForPermissions else { return }
        if #available(macOS 27.3, *), let bundleID = app.bundleID {
            let options: [CFString: CFTypeRef] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): kCFBooleanTrue,
                                                  kAXTrustedCheckOptionTargetBundleIdentifier: bundleID as CFString]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        } else { openPermissionSettings(.accessibility) }
    }

    func openPermissionSettings(_ permission: Permission) {
        guard environment.promptsForPermissions else { return }
        let pane = switch permission { case .inputMonitoring: "Privacy_ListenEvent"; case .microphone: "Privacy_Microphone"; case .accessibility: "Privacy_Accessibility" }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
    func chooseModelDirectory() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false; panel.message = "Choose the pinned Parakeet Unified model folder."
        if panel.runModal() == .OK, let url = panel.url { modelDirectory = url.path }
    }
    /// Settings apply as soon as they change; there is no Apply button. Changes made in the same
    /// moment (choosing a cleanup style sets several flags) apply once. Confirmations still appear,
    /// and Cancel puts the control back.
    func settingsChanged() {
        guard !applyScheduled else { return }
        applyScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyScheduled = false
            self.applySettings()
        }
    }
    func refreshPermissionsAndShortcut() {
        refreshPermissions()
        if environment.listensForShortcut, listener == nil, !isBusy, CGPreflightListenEventAccess() { configureShortcut() }
    }
    func applySettings() {
        guard !isBusy else { settingsPending = true; message = "Settings will apply when this dictation ends."; return }
        settingsPending = false
        let retentionChanged = retention != appliedRetention
        let historyChanged = historyMode != appliedHistoryMode
        let expired: [HistoryEntry]
        do { expired = retentionChanged ? try store?.expired(retention: retention) ?? [] : [] }
        catch { message = "Could not review history retention. Settings were not applied."; return }
        let expiredMeetings = retention.cutoff().map { cutoff in meetingRecorder.meetings.filter { $0.recordedAt <= cutoff }.count } ?? 0
        if retention != appliedRetention, !expired.isEmpty || expiredMeetings > 0 {
            let alert = NSAlert()
            alert.messageText = expiredMeetings == 0 ? "Delete \(expired.count) expired transcripts?" : "Delete \(expired.count) expired transcripts and \(expiredMeetings) \(expiredMeetings == 1 ? "meeting" : "meetings")?"
            alert.informativeText = "Applying this retention period permanently removes these older entries."
            alert.addButton(withTitle: "Apply and Delete"); alert.addButton(withTitle: "Cancel")
            guard alert.runDestructive() == .alertFirstButtonReturn else { retention = appliedRetention; return }
        }
        if historyMode == .off && appliedHistoryMode == .on {
            let alert = NSAlert(); alert.messageText = "Turn history off?"
            alert.informativeText = HistoryMode.offDisclosure
            alert.addButton(withTitle: "Turn Off History"); alert.addButton(withTitle: "Cancel")
            guard alert.runDestructive() == .alertFirstButtonReturn else { historyMode = appliedHistoryMode; return }
        }
        let routes = routeSettings
        if routes.cleanup == .localModel && appliedRoutes.cleanup != .localModel && !cleanupTidy { LocalModelCleanupProvider().prewarm() }
        appliedRoutes = routes; routes.save(to: .standard)
        appliedRetention = retention
        appliedHistoryMode = historyMode; records?.persistsTranscripts = historyMode.persistsTranscripts
        if meetingRecorder.persists != historyMode.persistsTranscripts { meetingRecorder.persists = historyMode.persistsTranscripts; meetingRecorder.reload() }
        let defaults = UserDefaults.standard
        defaults[Prefs.modelDirectory] = modelDirectory; saveSettings(to: defaults)
        if !voiceEditEnabled { tips.voiceEditTurnedOff() }
        if liveWords { prepareLiveWords() }
        Capture.preferredInputUID = inputDeviceUID.isEmpty ? nil : inputDeviceUID
        if let processing {
            if !learningEnabled || (learningRequiresReadableField && watch?.keys != nil) {
                if let watch { try? processing.ledger.revert(sessionID: watch.observation.sessionID) }
                stopWatching()
            }
            var next = processing.settings
            next.options = cleanupOptions
            next.learningEnabled = learningEnabled
            next.screenContext = screenContext
            do { try processing.update(next) } catch { setPhase(.error, "Could not save cleanup and learning settings.") }
        }
        if environment.checksForUpdates { sparkleUpdater.setPreferences(checks: updateChecksEnabled, installs: installUpdatesAutomatically) }
        // Unrelated switches must not scan disk and recompute Insights during their animation.
        if retentionChanged {
            do { try purgeExpired(sweepingAll: false) }
            catch { setPhase(.error, "Could not apply history retention.") }
        }
        if retentionChanged || historyChanged { refreshHistory() }
        refreshPermissions(); if environment.listensForShortcut { configureShortcut() }
        // A status still on screen (an insertion result, Undo) stays; only the idle hint follows the shortcut mode.
        if phase == .ready, !hasStatusToShow { message = idleMessage }
        updateMenu?()
    }
    /// The route plan at dictation start. `sendsCleanup` is false for a voice edit or dictation other than English.
    /// A mode's rewrite runs on the cleanup route's provider when that has a fixed prompt (the Local model), so the provider is built for
    /// any enabled rewrite mode, under Tidy too, once the Local model is downloaded (before that the presets stay on the engine, Apple
    /// Intelligence, as on the removed Local rules route). Dictation that would send nothing else is never refused because that provider is not set up.
    func dictationPlan(sendsCleanup: Bool) -> RoutePlan {
        let sendsText = sendsCleanup && ((processing?.settings.options.usesRoute ?? false) || writingModes.contains { $0.enabled && $0.options?.usesRoute == true })
        let rewrites = sendsCleanup && (appliedRoutes.cleanup != .localModel || localSlot.row.isReady) && writingModes.contains { $0.enabled && $0.transform != nil }
        let plan = routePlan(appliedRoutes, cleanupSendsText: sendsText || rewrites)
        return plan.refusal != nil && !sendsText ? routePlan(appliedRoutes, cleanupSendsText: false) : plan
    }
    func routePlan(_ routes: RouteSettings, cleanupSendsText: Bool) -> RoutePlan {
        var refusal: String?
        let plan = RoutePlan.make(routes, cleanupSendsText: cleanupSendsText) { provider in
            do { return try CustomAPIKeyBinding.readKey(for: provider, routes: routes, defaults: .standard, credentials: self.credentials) } catch {
                refusal = (error as? CredentialError)?.description ?? KeyText.unreadable
                return nil
            }
        }
        return RoutePlan(transcriber: plan.transcriber, cleaner: refusal == nil ? plan.cleaner : nil, refusal: refusal ?? plan.refusal, stages: plan.stages)
    }
    private func configureShortcut() {
        removeShortcut()
        guard sessionAvailable else { return }
        guard CGPreflightListenEventAccess() else { message = "Allow Input Monitoring, then click Refresh Permissions to enable the shortcut."; return }
        let binding = ShortcutBinding(stored: shortcut)
        let token = shortcutGeneration
        let next = ShortcutListener(binding: binding, onAction: { [weak self] action, done in
            guard let self, self.shortcutGeneration == token else { done(); return }
            self.handle(action, done: done)
        })
        guard let tap = next.createTap(), let nextSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { message = "The shortcut could not start. Check Input Monitoring and Accessibility."; return }
        next.onEscapeWhileProcessing = { [weak self] in self?.cancelProviderRequest() }
        next.onCopyChord = { [weak self] in self?.copyLatestRawTranscript() }
        next.onPasteChord = { [weak self] in self?.pasteLastDictation() }
        next.onRevertChord = { [weak self] in self?.revertToRaw() }
        next.revertOffered = { [weak self] in self?.revertOffered == true }
        if let edit = VoiceEditTrigger(stored: voiceEditShortcut).separateShortcut {
            next.editBinding = edit; next.editSelectionProbe = editSelectionReadable
            next.onEditPress = { [weak self] in self?.voiceEditPressed() }
            next.onEditRelease = { [weak self] in self?.voiceEditReleased() }
            next.onEditPassedThrough = { [weak self] in self?.voiceEditPassedThrough() }
        }
        next.pressToToggle = pressToToggle
        // A press while the previous dictation processes records right away; its events replay
        // into the machine when that dictation finishes, which adopts this capture.
        next.onQueuedPress = { [weak self] in
            guard let self, self.sessionAvailable, !IsSecureEventInputEnabled() else { return false }
            let shown = (self.phase, self.message)
            guard self.session.startEarly() else { return false }
            self.phaseBeforeEarly = shown; self.cue(.start); return true
        }
        next.onQueuedCancel = { [weak self] in
            guard let self else { return }
            self.session.cancelEarly()
            if self.session.state == .processing, let (phase, message) = self.phaseBeforeEarly { self.setPhase(phase, message) }
        }
        listener = next; source = nextSource
        // A stalled main thread must not keep recording after a hold's release.
        next.onHoldRelease = { released in
            Self.holdRelease.set(released)
            Capture.current?.cut(after: released + AppController.releaseTail)
        }
        if let retry {
            next.onPressFromIdle = { [prestart] in prestart.begin(store: retry) }
            next.onPressWithoutStart = { [prestart] in prestart.discard(store: retry) }
        }
        let thread = TapThread(source: nextSource); thread.startAndWait(); tapThread = thread
        CGEvent.tapEnable(tap: tap, enable: true)
    }
    private static let idleMessages = ["Press your shortcut to dictate and press it again to finish, or hold it and release.", "Hold your shortcut to dictate, or double-press it to dictate until you press it again."]
    var idleMessage: String { Self.idleMessages[pressToToggle ? 0 : 1] }
    /// False only for the plain idle hint; failures that leave the phase at Ready still show.
    var hasStatusToShow: Bool { phase != .ready || !Self.idleMessages.contains(message) }
    private var listeningMessage: String { "Listening… \(listener?.pressToToggle == true ? "Release or press the shortcut again" : "Release") to finish, or press Escape to cancel." }
    /// The shortcut recorder needs the keys itself: the tap would swallow the current chord, and
    /// pressing it would start a dictation. `resume` restores the tap with whatever is saved.
    func pauseShortcutForRecorder() -> Bool {
        guard !isBusy else { message = "Finish the current dictation before recording a shortcut."; return false }
        removeShortcut(); return true
    }
    func resumeShortcutAfterRecorder() { if environment.listensForShortcut && listener == nil { configureShortcut() } }
    var shortcutName: String { ShortcutBinding(stored: shortcut).displayName }
    private func removeShortcut() {
        shortcutGeneration = UUID()
        tapThread?.stop(); tapThread = nil
        if let tap = listener?.tap { CFMachPortInvalidate(tap) }
        source = nil; listener = nil
    }
    private func refuse(_ message: String, done: () -> Void) { session.resetShortcut?(); setPhase(.error, message); done() }
    func handle(_ action: ShortcutMachine.Action, done: @escaping () -> Void) {
        // A refused start never adopts the capture begun on the tap thread; delete it.
        defer { if action == .start, let retry { prestart.discard(store: retry) } }
        guard sessionAvailable else { done(); return }
        if action == .start {
            undo.discard()
            guard skipStartGates || !IsSecureEventInputEnabled() else { refuse("Dictation is unavailable while Secure Input is active.", done: done); return }
            guard skipStartGates || permission() == .authorized else { refuse("Allow Microphone access in Settings before dictating.", done: done); return }
            // An unconfigured Custom Provider route refuses; it never falls back to local.
            // A mode may turn cleanup on even when the Cleanup settings have it all off.
            // With the dictation key and a readable selection this recording is a voice edit; with none, it dictates as before.
            if pendingVoiceEdit == nil, let edit = voiceEditForDictationKey() {
                switch edit {
                case .success(let session): pendingVoiceEdit = session
                case .failure(let refusal): refuse(refusal.message, done: done); return
                }
            }
            let editing = pendingVoiceEdit != nil // An edit sends no dictation cleanup and reads no screen context.
            guard let languages = DictationLanguages(codes: Set(dictationLanguages)) else {
                refuse("Choose at least one supported dictation language.", done: done); return
            }
            let plan = dictationPlan(sendsCleanup: !editing && languages == .english)
            if let refusal = plan.refusal { refuse(refusal, done: done); return }
            let modelPath = speechModelPath(for: languages.localModel)
            if !skipStartGates, plan.usesLocalModel, let refusal = ModelGate.startRefusal(modelAvailable: speechModelReady(languages.localModel), runtimeAvailable: BundledModels.helper != nil, downloadingActiveModel: speechModelInFlight(languages.localModel)) {
                refuse(refusal, done: done); return
            }
            var next = DictationSession(languages: languages, transcriber: plan.transcriber)
            next.providers = CleanupProviders(route: appliedRoutes.cleanup.processingRoute, custom: plan.cleaner, engine: engineProvider())
            next.destination = try? captureFocus()
            if next.destination?.secure == true { refuse("Password fields cannot receive dictation.", done: done); return }
            if next.destination?.pid == getpid() { next.destination = nil }
            next.insert = automaticInsertion; next.leadingSpace = intelligentLeadingSpace; next.modelDirectory = modelPath ?? modelDirectory
            generation = UUID(); recoveryEntryID = nil; setupDiscard = nil
            // Only an idle session starts a new dictation, so only then can the guide own one; a busy start leaves the owner alone.
            if session.state == .idle { guideDictation = setupShowing && murmurIsFrontmost() ? generation : nil }
            voiceEdit = pendingVoiceEdit.map { var edit = $0; edit.generation = generation; return edit }; pendingVoiceEdit = nil
            next.screen = screenForDestination(next.destination)
            dictation = next
            if languages == .english { captureModeAndContext(aiCleanup: plan.cleaner != nil && voiceEdit == nil) }
            // Preloaded only when this dictation can use it: plain Tidy dictation does not (`DictationStyle.preloadsModel`).
            if let local = plan.cleaner as? LocalModelCleanupProvider, let settings = processing?.settings,
               DictationStyle.preloadsModel(startMode: dictation.mode, modes: writingModes, settings: settings) { local.prewarm() }
        }
        let wasListening = session.state == .listening
        if wasListening, action == .finish {
            let now = ProcessInfo.processInfo.systemUptime
            dictation.finishedAt = Self.holdRelease.take().flatMap { now - $0 < 3 ? $0 : nil } ?? now
            session.releasedAt = dictation.finishedAt
        }
        // An early capture already played its start sound when it began (onQueuedPress).
        let adoptsEarly = session.early != nil
        session.receive(action, completed: done)
        if action == .start, session.state == .listening, !adoptsEarly { cue(.start) }
        if action == .start, session.state == .listening, dictation.languages == .english { startLiveWords() }
        if session.state != .listening { stopLiveWords() }
        if wasListening, action == .finish || (action == .cancel && listener?.cancelIsExplicit == true) { cue(.stop) }
        // Show processing at release, not after the release tail, so the stop feels immediate.
        if wasListening, action == .finish, session.state == .processing { setPhase(.processing, "Finishing recording…") }
        if action == .start, session.state == .listening, dictation.transcriber == nil, dictation.languages.localModel == .parakeetEnglish, let capture, let audio = session.audio { attachChunks(capture, audio: audio) }
        if action == .cancel {
            dictation.destination = nil; guideDictation = nil
            if undo.isOpen {
                setPhase(.ready, "Recording canceled. Undo is available for \(Int(undo.lifetime)) seconds.")
                bubble.showUndo(screen: dictation.screen)
                DispatchQueue.main.asyncAfter(deadline: .now() + undo.lifetime) { [weak self] in if self?.undo.isOpen == false { self?.undo.discard() } }
            } else { setPhase(.ready, "Recording canceled."); bubble.hide() }
        }
        else if action == .start && session.state == .idle { setPhase(.error, "The microphone could not start. Check the selected input device.") }
        else if action == .finish && session.state == .idle && phase == .listening {
            dictation.destination = nil; guideDictation = nil; setPhase(.error, "No audio was captured. Check your microphone and try again.")
        }
    }
    /// Writing mode for the app (and page) focused at start, and screen context when an AI route will
    /// use it. The page URL is read through Accessibility (no Automation prompt), only when an enabled
    /// mode lists a website, and is used here and dropped. Screen text is read only with screen context
    /// on (globally or in a mode) and only when the dictation can send it (never under Tidy), never under
    /// Secure Input or in a secure field, and stays in memory.
    private func captureModeAndContext(aiCleanup: Bool) {
        dictation.mode = nil; dictation.context = nil
        let front = NSWorkspace.shared.frontmostApplication
        let pid = dictation.destination?.pid ?? front?.processIdentifier
        guard let pid, pid != getpid() else { return }
        let modes = writingModes
        if modes.contains(where: \.enabled) {
            let url = WritingModes.needsURL(modes) ? focusedPageURL(pid: pid, from: dictation.destination?.element) : nil
            dictation.mode = WritingModes.match(modes, bundleID: dictation.destination?.bundleID ?? front?.bundleIdentifier, url: url)
        }
        // Read only if this dictation could use it: the start mode (or the global setting) has it on,
        // or a mode that a trigger word could still pick does.
        guard aiCleanup || dictation.providers.engine != nil, let settings = processing?.settings,
              DictationStyle.needsScreenContext(mode: dictation.mode, modes: modes, settings: settings, cleanup: dictation.providers.custom?.shape),
              !IsSecureEventInputEnabled(), dictation.destination?.secure != true else { return }
        let pasteboard = NSPasteboard.general
        let types = pasteboard.types?.map(\.rawValue) ?? []
        // Never read the string of an item marked as a password or otherwise private.
        let clipboard = types.contains(where: ScreenContext.privateTypes.contains) ? nil : pasteboard.string(forType: .string)
        let selected = dictation.destination.flatMap { focusedSelectedText($0.element) }
        let token = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let window = focusedWindowText(pid: pid, limit: ScreenContext.windowLimit)
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.dictation.context = ScreenContext.make(selected: selected, clipboard: clipboard, clipboardTypes: types, window: window,
                                                            secureInput: IsSecureEventInputEnabled(), secureField: self.dictation.destination?.secure == true)
            }
        }
    }
    private func attachChunks(_ capture: Capture, audio: URL) {
        let models = URL(fileURLWithPath: dictation.modelDirectory)
        guard let runtime = helperRuntime else { return }
        let warm = warm
        let job = ChunkJob { url, boundary, done in
            runtime.launch(models: models, qos: .userInitiated) { launch in
                guard let launch else { done(nil); return }
                // Without dictionary support there is nothing to repair at a cut.
                if boundary && launch.dictionaryArguments.isEmpty { done(nil); return }
                warm.transcribe(url, helper: runtime.helper, launch: launch, boundary: boundary, completion: done)
            }
        }
        if capture.attachChunks({ job.receive($0) }) { chunkJobs[audio] = job }
    }
    func modelFilesAvailable() -> Bool {
        guard let files = modelSlot.downloader?.manifest.files else { return false }
        let folder = URL(fileURLWithPath: modelDirectory)
        return files.allSatisfy { ((try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent($0.rfilename).path))?[.size] as? NSNumber)?.int64Value == $0.size }
    }
    func screenForDestination(_ destination: FocusSnapshot?) -> NSScreen? {
        if let destination {
            var rawPosition: CFTypeRef?, rawSize: CFTypeRef?
            if AXUIElementCopyAttributeValue(destination.element, kAXPositionAttribute as CFString, &rawPosition) == .success,
               AXUIElementCopyAttributeValue(destination.element, kAXSizeAttribute as CFString, &rawSize) == .success,
               let rawPosition, let rawSize,
               CFGetTypeID(rawPosition) == AXValueGetTypeID(), CFGetTypeID(rawSize) == AXValueGetTypeID() {
                var point = CGPoint.zero; var size = CGSize.zero
                if AXValueGetValue(unsafeBitCast(rawPosition, to: AXValue.self), .cgPoint, &point),
                   AXValueGetValue(unsafeBitCast(rawSize, to: AXValue.self), .cgSize, &size) {
                    let center = NSPoint(x: point.x + size.width / 2, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y - size.height / 2)
                    if let screen = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }) { return screen }
                }
            }
        }
        return NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
    }
    func liveVoiceLevel() -> Double {
        capture?.currentLevel ?? 0
    }
    /// Home's Start button. Murmur hides first, so focus returns to the app you were in and
    /// the text pastes at its cursor on release, as with the shortcut; the next press or Finish ends it.
    func startDictationFromHome() {
        guard let listener, listener.machine.state == .idle, !isBusy else { return }
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let listener = self?.listener else { return }
            listener.emit(listener.machine.startToggled())
        }
    }
    /// First-run Try it button: starts or ends a dictation without hiding Murmur, so the result lands in the guide.
    func toggleSetupDictation() {
        // Without Input Monitoring there is no shortcut listener: drive the same start and finish by hand, as the shortcut would.
        guard let listener else {
            if session.state == .listening { if guideOwnsDictation { handle(.finish) {} } } else if !isBusy { handle(.start) {} }
            return
        }
        // The guide starts a dictation only when none is running, and stops only the one it started: never a shortcut dictation into another app.
        if listener.machine.state == .idle { if !isBusy { listener.emit(listener.machine.startToggled()) } } else if guideOwnsDictation { stopRecording() }
    }
    func stopRecording() { guard let listener else { return }; listener.emit(listener.machine.finish()) }
    /// Set when the guide closes during a dictation: whatever it yields is deleted and delivered nowhere.
    /// The generation of the guide dictation closed mid-processing; only that dictation's result is discarded.
    private(set) var setupDiscard: UUID?
    /// The generation of the one dictation the guide started (its own Start Dictating). Cleared when that dictation ends or is canceled; a
    /// dictation from the shortcut, History or Home never matches it, so closing the guide never touches those.
    private(set) var guideDictation: UUID?
    var guideOwnsDictation: Bool { guideDictation != nil && guideDictation == generation }
    /// Counts pastes and field inserts attempted; the checks assert it stays 0 when a dictation is discarded.
    private(set) var insertionAttempts = 0
    /// The checks replace the real paste with this so a delivery can be observed without touching another app.
    var insertionOverride: ((String) -> InsertionResult)?
    /// The guide closed. A recording is dropped; one already transcribing or cleaning up is deleted from History and never inserted.
    func abandonSetupDictation() {
        // Only a dictation the guide started: one into another app (page 4) belongs to the user and is left alone.
        guard isBusy, guideOwnsDictation else { return }
        if session.state == .listening { if let listener { listener.cancelByUser() } else { handle(.cancel) {} }; return }
        setupDiscard = generation
        if providerRequest.isActive {
            let id = requestStage == .cleanup ? recoveryEntryID : nil
            cancelProviderRequest()
            if let id, let store = records, let entry = try? store.entries().first(where: { $0.id == id }) { try? store.delete(entry); recoveryEntryID = nil; refreshHistory() }
            setupDiscard = nil
        }
    }
    /// True when the guide was closed mid-dictation: the saved entry is deleted and the caller delivers nothing.
    func discardIfAbandoned(_ entry: HistoryEntry, store: HistoryRouter<HistoryEntry>) -> Bool {
        guard let token = setupDiscard, token == generation else { return false }
        setupDiscard = nil
        try? store.delete(entry); if recoveryEntryID == entry.id { recoveryEntryID = nil }
        lastDictationText = nil; setupResult = nil; refreshHistory()
        setPhase(.ready, "Canceled."); bubble.hide()
        return true
    }
    func cancelRecording() {
        if providerRequest.isActive { cancelProviderRequest(); return }
        guard let listener else { return }; listener.cancelByUser()
    }
    /// A canceled recording kept for Undo: 16 kHz mono samples in memory, never on disk,
    /// plus what its start captured, so Undo processes it as if it had finished normally.
    private struct Canceled {
        let session: DictationSession, samples: [Float]
    }
    private let undo = UndoWindow<Canceled>()
    /// Only a cancel the user asked for (Escape, the menu) can be undone; a lone tap records nothing.
    private func holdForUndo(_ url: URL) {
        guard listener?.cancelIsExplicit == true, let samples = Self.samples16k(url), !samples.isEmpty else { return }
        undo.hold(Canceled(session: dictation, samples: samples))
    }
    /// The recording as 16 kHz mono floats, the helper's input rate (a five-minute recording is about 19 MB).
    static func samples16k(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioFormat.sampleRate), channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: input)) != nil, let converter = AVAudioConverter(from: file.processingFormat, to: target) else { return nil }
        // One call with a buffer for the whole clip returned only part of it; drain in blocks.
        var samples: [Float] = [], fed = false
        while let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 16_384) {
            let status = converter.convert(to: output, error: nil) { _, state in
                if fed { state.pointee = .endOfStream; return nil }
                fed = true; state.pointee = .haveData; return input
            }
            guard status != .error, let data = output.floatChannelData else { return nil }
            samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
            if status != .haveData { return samples }
        }
        return nil
    }
    func undoCancel() {
        guard let listener, listener.machine.state == .idle, sessionAvailable, !isBusy, let item = undo.take() else { bubble.hide(); return }
        _ = listener.runAsProcessing { [weak self] done in
            guard let self else { done(); return }
            self.dictation = item.session; self.dictation.finishedAt = 0
            self.dictation.providers.engine = self.engineProvider()
            // Undo runs under the cleanup route in force now, as before: a route switched off during the window is not used.
            self.dictation.providers.route = self.appliedRoutes.cleanup.processingRoute
            self.generation = UUID(); self.recoveryEntryID = nil
            self.transcribe(nil, held: item.samples, done: done)
        }
    }
    private enum Cue: String { case start = "Tink", stop = "Pop" }
    /// Measured October 15, 2026: both cues mixed at full level into a recording added no words,
    /// and a recording of only the cues transcribed as empty, so the stop cue can play at release.
    private func cue(_ cue: Cue) { if recordingSounds && environment.playsSounds { NSSound(named: cue.rawValue)?.play() } }
    /// Escape or Cancel during a cloud request cancels its Task (and HTTP request); nothing from
    /// this session is inserted. Audio is deleted, as for a canceled recording; a transcript that
    /// was already saved stays in History.
    func cancelProviderRequest() {
        guard providerRequest.isActive, let done = requestDone else { return }
        generation = UUID(); guideDictation = nil; providerRequest.cancel(); requestDone = nil
        let stage = requestStage; requestStage = nil
        if stage == .transcription, let audio = session.audio { try? FileManager.default.removeItem(at: audio) }
        dictation.destination = nil
        let editing = voiceEdit != nil; voiceEdit = nil
        setPhase(.ready, editing && stage != .transcription ? "Edit canceled. Your text was not changed." : stage == .transcription ? ProviderTranscription.message(.cancelled) ?? "Canceled." : "Canceled. The raw transcript is saved in History and was not inserted.")
        bubble.hide(); historySaved(); done()
    }
    /// A dictation that could not be pasted, shown in the bubble with Copy. Any other status replaces it.
    /// `title` names why: a failed paste, or a paste Murmur did not attempt.
    struct PasteFailure: Equatable {
        let entryID: String?; let text: String; var title = "Couldn’t paste here"
    }
    /// macOS 27.3+: the status shown is a refusal in this app; the bubble offers the way to allow it.
    @Published private(set) var blockedApp: AccessibilityBlockedApp?
    @Published private(set) var pasteFailure: PasteFailure?
    /// Voice edit's processing bubble shows where the text goes; other processing bubbles stay as dots.
    private(set) var processingLabel: String?
    /// `quick`: a status that needs no action ("No speech") goes after 2 s instead of 8.
    func setPhase(_ phase: Phase, _ message: String, announcement: String? = nil, pasteFailure: PasteFailure? = nil, blockedApp: AccessibilityBlockedApp? = nil, quick: Bool = false, showsMessage: Bool = false) {
        processingLabel = showsMessage && phase == .processing ? message : nil
        self.phase = phase; self.message = message; self.pasteFailure = pasteFailure; self.blockedApp = blockedApp
        if phase == .listening || phase == .processing { clearModeRecovery() }
        // Every finished status leaves on its own unless replaced: text stays in History and retry audio
        // stays on disk. "No speech" needs no action (2 s); errors get longer to read (8 s); a text to
        // copy 30 s; the rest 5 s.
        let shown = UUID(); statusShown = shown
        let dismissAfter: TimeInterval? = phase == .listening || phase == .processing || !hasStatusToShow ? nil :
            pasteFailure != nil ? 30 : phase != .error ? 5 : quick ? 2 : 8
        if let dismissAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + dismissAfter) { [weak self] in
                guard let self, self.statusShown == shown else { return }
                self.dismissStatus()
            }
        }
        // Errors raised while processing leave that session's audio retained for retry.
        // Audio already deleted after a usable transcript (e.g. a held cleanup) is not offered.
        recoveryAudio = phase == .error && sessionAvailable && session.state == .processing ? session.audio.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } : nil
        refreshRecoveryAudio()
        updateMenu?()
        bubble.show(phase: phase, message: message, screen: dictation.screen)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: announcement ?? message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        // After the hop the session has gone idle; if it has not, the status dismissal retries.
        if settingsPending, phase != .listening, phase != .processing {
            DispatchQueue.main.async { [weak self] in if let self, self.settingsPending, !self.isBusy { self.applySettings() } }
        }
    }
    nonisolated private static func audioSeconds(_ url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }
    /// `held`: an undone cancel's samples, in memory only. There is then no file: no chunks,
    /// no one-shot fallback and no retry audio.
    func transcribe(_ audio: URL?, held: [Float]? = nil, done: @escaping () -> Void) {
        dictation.seconds = held.map { Double($0.count) / Double(AudioFormat.sampleRate) } ?? audio.flatMap(Self.audioSeconds)
        dictation.transcribeStartedAt = ProcessInfo.processInfo.systemUptime
        if let provider = dictation.transcriber { transcribeWithProvider(audio, held: held, with: provider, done: done); return }
        setPhase(.processing, "Transcribing on this Mac…")
        let token = generation; let models = URL(fileURLWithPath: dictation.modelDirectory)
        guard let runtime = helperRuntime, let store = records else { setPhase(.error, "The model runtime is unavailable. Audio is saved for retry."); done(); return }
        let timestamp = dictation.started
        let began = ProcessInfo.processInfo.systemUptime
        runtime.launch(models: models, model: dictation.languages.localModel, qos: .userInitiated) { [weak self] launch in
            let helper = runtime.helper
            defer { timingLog.notice("model-verify took=\(ProcessInfo.processInfo.systemUptime - began, format: .fixed(precision: 3))") }
            guard let launch
            else { DispatchQueue.main.async { guard let self, self.generation == token else { return }; self.setPhase(.error, "Model verification failed. Choose the pinned model folder. \(audio == nil ? Self.heldDiscarded : "Audio is saved for retry.")"); done() }; return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                if let audio { self.runTranscription(helper, launch: launch, audio: audio, store: store, timestamp: timestamp, token: token, done: done); return }
                self.warm.transcribe(samples: held ?? [], helper: helper, launch: launch) { [weak self] line in
                    self?.handleTranscript(line.map { .success($0) } ?? .failure(CaptureError("Transcription failed")), audio: nil, store: store, timestamp: timestamp, token: token, done: done)
                }
            }
        }
    }
    private struct NoSpeech: Error {}
    /// Warm helper first; if it cannot answer, the one-shot helper transcribes the same audio.
    private func runTranscription(_ helper: URL, launch: HelperLaunch, audio: URL, store: HistoryRouter<HistoryEntry>, timestamp: Date, token: UUID, done: @escaping () -> Void) {
        // Chunks transcribed during recording; if any failed, the full WAV goes through below.
        if let job = chunkJobs.removeValue(forKey: audio) {
            if job.isEnded {
                let began = ProcessInfo.processInfo.systemUptime
                job.result { [weak self] text in
                    timingLog.notice("chunks took=\(ProcessInfo.processInfo.systemUptime - began, format: .fixed(precision: 3)) answered=\(text != nil, privacy: .public)")
                    if let text, let line = try? JSONSerialization.data(withJSONObject: ["text": text]) {
                        self?.handleTranscript(.success(line), audio: audio, store: store, timestamp: timestamp, token: token, done: done); return
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.runTranscription(helper, launch: launch, audio: audio, store: store, timestamp: timestamp, token: token, done: done)
                    }
                }
                return
            }
            job.discard()
        }
        let began = ProcessInfo.processInfo.systemUptime
        warm.transcribe(audio, helper: helper, launch: launch) { [weak self] line in
            timingLog.notice("warm-runner took=\(ProcessInfo.processInfo.systemUptime - began, format: .fixed(precision: 3)) answered=\(line != nil, privacy: .public)")
            if let line { self?.handleTranscript(.success(line), audio: audio, store: store, timestamp: timestamp, token: token, done: done); return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.launchRunner(helper, launch: launch, audio: audio, store: store, timestamp: timestamp, token: token, done: done)
            }
        }
    }
    private func launchRunner(_ helper: URL, launch: HelperLaunch, audio: URL, store: HistoryRouter<HistoryEntry>, timestamp: Date, token: UUID, done: @escaping () -> Void) {
        let pipe = Pipe(), output = pipe.fileHandleForReading
        let task = Process(); task.executableURL = helper; task.arguments = [launch.models.path, audio.path, HelperWire.single] + launch.arguments
        task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
        do { try task.run(); runner = task; try? pipe.fileHandleForWriting.close() } catch { try? output.close(); try? pipe.fileHandleForWriting.close(); setPhase(.error, "Transcription could not start. Audio is saved for retry."); done(); return }
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate(); DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if task.isRunning { kill(task.processIdentifier, SIGKILL) } } } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 300, execute: timeout)
        let launched = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { timeout.cancel(); try? output.close() }
            let result = Result<Data, Error> {
                let data: Data
                do { data = try readHelperOutput(output) }
                catch {
                    if task.isRunning { kill(task.processIdentifier, SIGKILL) }
                    task.waitUntilExit()
                    throw error
                }
                task.waitUntilExit()
                timingLog.notice("runner took=\(ProcessInfo.processInfo.systemUptime - launched, format: .fixed(precision: 3)) status=\(task.terminationStatus)")
                guard task.terminationStatus == 0 else { throw CaptureError("Transcription failed") }
                return data
            }
            self?.handleTranscript(result, audio: audio, store: store, timestamp: timestamp, token: token, done: done)
        }
    }
    nonisolated private static let heldDiscarded = "The canceled recording was discarded."
    /// A transcript's first History entry, saved before cleanup so nothing is lost; the audio is dropped once it is saved.
    nonisolated private static func saveTranscript(_ text: String, at timestamp: Date, audio: URL?, store: HistoryRouter<HistoryEntry>, provider: TranscriptionProvider? = nil, detail: TranscriptionDetail? = nil) throws -> HistoryEntry {
        var entry = HistoryEntry(id: UUID().uuidString, recordedAt: timestamp, rawText: text, finalText: text, insertionStatus: InsertionStatus.savedNotInserted.rawValue)
        if let provider { entry.transcriptionProvider = provider.id.rawValue; entry.transcriptionModel = provider.modelID; entry.transcription = detail }
        try store.save(entry)
        if let audio { try? FileManager.default.removeItem(at: audio) }
        return entry
    }
    /// Shared by the warm and one-shot helpers: parse the last JSON line, save, then deliver. Runs off main.
    nonisolated private func handleTranscript(_ result: Result<Data, Error>, audio: URL?, store: HistoryRouter<HistoryEntry>, timestamp: Date, token: UUID, done: @escaping () -> Void) {
        do {
            let data = try result.get()
            guard let last = String(data: data, encoding: .utf8)?.split(separator: "\n").last,
                  let text = HelperWire.Answer(line: Data(last.utf8))?.text else { throw CaptureError("No usable transcript") }
            // The model ran and answered, but heard nothing; audio stays until the retry window ends.
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { throw NoSpeech() }
            let savedEntry = try Self.saveTranscript(text, at: timestamp, audio: audio, store: store)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.runner = nil
                self.deliver(savedEntry, store: store, token: token, done: done)
            }
        } catch {
            let message = error is NoSpeech ? "No speech was detected. Check your microphone and try again."
                : audio == nil ? "Transcription failed. \(Self.heldDiscarded)" : "Transcription failed. Audio is saved for retry for up to \(RetryWindow.text)."
            let quick = error is NoSpeech
            DispatchQueue.main.async { [weak self] in guard let self, self.generation == token else { return }; self.runner = nil; self.setPhase(.error, message, quick: quick); done() }
        }
    }
    /// Cloud transcription: one provider call in a cancellable Task, never the local model.
    /// The result then follows the local path: history save, processing, insertion.
    private func transcribeWithProvider(_ audio: URL?, held: [Float]?, with provider: TranscriptionProvider, done: @escaping () -> Void) {
        guard let store = records else { setPhase(.error, "Private storage is unavailable. \(audio == nil ? Self.heldDiscarded : "Audio is saved for retry.")"); done(); return }
        let token = generation; let timestamp = dictation.started
        let began = ProcessInfo.processInfo.systemUptime
        requestStage = .transcription; requestDone = done
        let heldWAV = held.map { WAVAudio.encodePCM16($0, sampleRate: AudioFormat.sampleRate) }
        let languages = dictation.languages
        let vocabulary = processing?.dictionary.transcriptionTerms ?? []
        providerRequest.start({
            if let heldWAV { return await ProviderTranscription.runDetailed(provider: provider, audioData: heldWAV, languages: languages, vocabulary: vocabulary) }
            guard let audio else { return await ProviderTranscription.runDetailed(provider: provider, audioData: Data(), languages: languages, vocabulary: vocabulary) }
            return await ProviderTranscription.runDetailed(provider: provider, audioFile: audio, languages: languages, vocabulary: vocabulary)
        }) { [weak self] (result: (outcome: ProviderTranscriptionOutcome, detail: ProviderTranscriptionDetail)) in
            guard let self, self.generation == token else { return }
            let outcome = result.outcome
            self.requestStage = nil; self.requestDone = nil
            timingLog.notice("cloud-transcribe took=\(ProcessInfo.processInfo.systemUptime - began, format: .fixed(precision: 3)) outcome=\(Self.transcriptionOutcomeName(outcome), privacy: .public)")
            let text: String
            switch outcome {
            case .transcript(let value): text = value
            case .noSpeech, .failed, .cancelled:
                if case .noSpeech = outcome { timingLog.notice("\(result.detail.noSpeechLogLine, privacy: .public)") }
                // Audio stays for retry (until the retry window ends) unless the provider error discards it.
                if case .failed(_, false) = outcome, let audio { try? FileManager.default.removeItem(at: audio) }
                var message = ProviderTranscription.message(outcome) ?? ProviderTranscription.unknownFailure
                if audio == nil, case .failed(let reason, _) = outcome { message = reason + " " + Self.heldDiscarded }
                if case .noSpeech = outcome { self.setPhase(.error, message, quick: true) } else { self.setPhase(.error, message) }
                done(); return
            }
            let entry: HistoryEntry
            do { entry = try Self.saveTranscript(text, at: timestamp, audio: audio, store: store, provider: provider, detail: Self.transcriptionDetail(result.detail)) }
            catch { self.setPhase(.error, "Could not save the transcript. \(audio == nil ? Self.heldDiscarded : "Audio is saved for retry for up to \(RetryWindow.text).")"); done(); return }
            self.deliver(entry, store: store, token: token, done: done)
        }
        setPhase(.processing, "Transcribing with \(provider.id.displayName)…")
    }
    /// Dictionary, then cleanup, for a transcript already saved to History. Local rules run here;
    /// any other cleanup route makes one provider call in a cancellable Task (no local fallback).
    func deliver(_ savedEntry: HistoryEntry, store: HistoryRouter<HistoryEntry>, token: UUID, done: @escaping () -> Void) {
        if discardIfAbandoned(savedEntry, store: store) { endDictation(done); return }
        if let edit = voiceEdit, edit.generation == token { runVoiceEdit(edit, instruction: savedEntry.rawText, entry: savedEntry, store: store, done: done); return }
        dictation.cleanupStartedAt = ProcessInfo.processInfo.systemUptime
        // Saved with the next write of this entry; no extra disk write before insertion.
        var savedEntry = savedEntry; savedEntry.seconds = dictation.seconds
        savedEntry.timing = StageTiming(transcription: dictation.cleanupStartedAt - dictation.transcribeStartedAt)
        // finishedAt is 0 until a key release is seen (a History retry, Undo): no release stage then.
        if dictation.finishedAt > 0 {
            let waited = max(0, dictation.transcribeStartedAt - dictation.finishedAt)
            savedEntry.timing?.capture = waited
            timingLog.notice("release-to-transcribe took=\(waited, format: .fixed(precision: 3))")
        }
        recoveryEntryID = savedEntry.id
        stampTranscription(&savedEntry)
        if dictation.languages != .english {
            dictation.context = nil
            let text = processing?.dictionary.apply(to: savedEntry.rawText, manualVariantsOnly: true) ?? savedEntry.rawText
            complete(ProcessingResult(outcome: .insert(text), cleanupPath: .off), entry: savedEntry, store: store, done: done)
            return
        }
        // A trigger word beats the app or website matched at start; it is cut from the text, not from History's raw transcript.
        let trigger = WritingModes.trigger(writingModes, in: savedEntry.rawText)
        let text = trigger?.text ?? savedEntry.rawText
        let style = processing.map { DictationStyle(mode: trigger?.mode ?? dictation.mode, settings: $0.settings, context: dictation.context) }
        dictation.context = nil
        // Provenance: identifiers and settings only, never text, context or keys.
        let mode = trigger?.mode ?? dictation.mode, info = Bundle.main.infoDictionary
        savedEntry.cleanupOptions = style?.options; savedEntry.writingModeID = mode?.id.uuidString; savedEntry.writingModeName = mode?.name
        savedEntry.appVersion = (info?["CFBundleShortVersionString"] as? String).map { v in (info?["CFBundleVersion"] as? String).map { "\(v) (\($0))" } ?? v }
        // Counts and the app only, never the screen text; `complete` keeps them only when the result says the context was sent.
        var detail = CleanupDetail(contextUsed: false)
        if let context = style?.context {
            detail.contextApp = dictation.destination?.bundleID
            detail.contextChars = ["selected": context.selected.count, "clipboard": context.clipboard.count, "window": context.window.count]
        }
        savedEntry.cleanup = detail
        let providers = dictation.providers
        // Tidy runs local rules here on every route, so it never waits on or names a provider.
        guard let processing, (providers.route != .local && style?.options.tidy != true) || style?.usesEngine == true else {
            complete(processing?.process(text, style: style, providers: providers) ?? ProcessingResult(outcome: .heldForRecovery(raw: text, reason: .cleanerFailed)), entry: savedEntry, store: store, done: done); return
        }
        requestStage = .cleanup; requestDone = done
        providerRequest.start({ await processing.processAsync(text, style: style, providers: providers) }) { [weak self] outcome in
            guard let self, self.generation == token else { return }
            self.requestStage = nil; self.requestDone = nil
            self.complete(outcome, entry: savedEntry, store: store, done: done)
        }
        setPhase(.processing, "Cleaning up with \(providers.custom?.id.displayName ?? "the cleanup provider")…")
    }
    /// Which transcriber heard this dictation: identifiers only.
    private func stampTranscription(_ entry: inout HistoryEntry) {
        entry.transcriptionProvider = dictation.transcriber?.id.rawValue ?? "local"
        entry.transcriptionModel = dictation.transcriber?.modelID ?? dictation.languages.localModel.facts.repository
    }
    private static func transcriptionDetail(_ detail: ProviderTranscriptionDetail) -> TranscriptionDetail {
        TranscriptionDetail(
            segments: detail.segments?.map { SegmentDetail(text: $0.text, start: $0.start, end: $0.end, avgLogprob: $0.avgLogprob, noSpeechProb: $0.noSpeechProb,
                                                           compressionRatio: $0.compressionRatio, loudWindows: $0.loudWindows, dropped: $0.dropped) },
            clipSeconds: detail.clipSeconds, peakP50: detail.peakP50.map(Double.init), peakP90: detail.peakP90.map(Double.init),
            silencePeak: detail.silencePeak.map(Double.init), silenceThreshold: detail.silencePeak == nil ? nil : Double(AudioFormat.silencePeak),
            precheck: detail.precheck.rawValue)
    }
    /// Content-free outcome name for the timing log.
    private static func transcriptionOutcomeName(_ outcome: ProviderTranscriptionOutcome) -> String {
        switch outcome {
        case .transcript: return "transcript"
        case .noSpeech: return "noSpeech"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        }
    }
    /// Whether Murmur itself is the frontmost app; the checks replace it.
    var murmurIsFrontmost: () -> Bool = { NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() }
    func complete(_ result: ProcessingResult, entry savedEntry: HistoryEntry, store: HistoryRouter<HistoryEntry>, done: @escaping () -> Void) {
        if discardIfAbandoned(savedEntry, store: store) { endDictation(done); return }
        let outcome = result.outcome
        var entry = savedEntry
        // Consumed here for every outcome, so a later retry never measures from an old key release.
        let released = dictation.finishedAt; dictation.finishedAt = 0
        entry.cleanupOutcome = result.cleanupPath
        entry.cues = result.cues > 0 ? result.cues : nil
        entry.timing?.cleanup = ProcessInfo.processInfo.systemUptime - dictation.cleanupStartedAt
        if processing != nil {
            var detail = entry.cleanup ?? CleanupDetail()
            detail.contextUsed = result.contextUsed
            if !result.contextUsed { detail.contextApp = nil; detail.contextChars = nil }
            detail.modelOutput = result.modelOutput; detail.guardVerdict = result.guardVerdict; detail.promptHash = result.promptHash
            detail.dictionaryTerms = result.terms.isEmpty ? nil : result.terms; detail.input = result.cleanupInput
            detail.providerError = result.providerError?.kind
            entry.cleanup = detail
        }
        timingLog.notice("cleanup took=\(ProcessInfo.processInfo.systemUptime - self.dictation.cleanupStartedAt, format: .fixed(precision: 3)) path=\(result.cleanupPath?.rawValue ?? "none", privacy: .public)")
        // A writing-mode dictation ran on the AI engine, whatever the cleanup route is.
        if dictation.languages == .english {
            // Rules on this Mac (Tidy, or Natural off the Local model) sent nothing, even when a provider was built for a mode's rewrite.
            let rulesOnly = result.engine == nil && (dictation.providers.route == .local || result.cleanupPath == .localRoute)
            entry.cleanupProvider = result.engine?.rawValue ?? (rulesOnly ? "local-rules" : dictation.providers.custom?.id.rawValue)
            entry.cleanupModel = result.engine != nil ? dictation.providers.engine?.modelID : rulesOnly ? nil : dictation.providers.custom?.modelID
        }
        entry.contextUsed = result.contextUsed
        let text = entry.rawText
        let saved = HistoryText.saved(persists: !store.sessionOnlyIDs.contains(entry.id))
        recordCleanup(outcome: result.cleanupPath, fallback: result.fallback, error: result.providerError)
        guard case .insert(let processed) = outcome else {
            let reason = result.providerError.map { " " + $0.userMessage } ?? ""
            // Content-free: the guard's category, never the text.
            if case .heldForRecovery(_, let why) = outcome {
                timingLog.notice("cleanup-held reason=\(why.rawValue, privacy: .public) provider-error=\(result.providerError?.kind ?? "none", privacy: .public)")
            }
            entry = entry.with(finalText: "", status: .heldCleanup)
            do { try store.save(entry); setPhase(.error, "Cleanup was held for review.\(reason) The raw transcript is in History. Press ⌃⌘C to copy it.") }
            catch { setPhase(.error, "Cleanup was held for review.\(reason) The raw transcript is in History; its status could not be saved.") }
            endDictation(done); return
        }
        // Content-free: why the full cleanup was not used (the punctuation transfer or local rules was).
        let fallback = result.fallback?.rawValue, rejected = result.rejectedOutput
        if let why = result.fallback {
            timingLog.notice("cleanup-fallback entry=\(savedEntry.id, privacy: .public) reason=\(why.rawValue, privacy: .public) provider-error=\(result.providerError?.kind ?? "none", privacy: .public)")
        }
        // Only filler words were heard: keep the raw transcript, insert nothing, show no error.
        if processed.isEmpty {
            entry = entry.with(finalText: "", status: .savedNotInserted, fallback: fallback, rejected: rejected)
            try? store.save(entry)
            setPhase(.ready, "Only filler words were heard, so nothing was inserted.")
            endDictation(done); return
        }
        if processed != text || fallback != nil {
            entry = entry.with(finalText: processed, fallback: fallback, rejected: rejected)
            do { try store.save(entry) } catch { setPhase(.error, "Could not save the processed transcript. The raw transcript is in History."); endDictation(done); return }
        }
        // First-run test dictation: Murmur never types into itself, so show the result on the setup screen.
        if setupShowing && guideOwnsDictation {
            // ⌃⌘V still works if this flag was left on with no setup window visible.
            lastDictationText = processed
            setupResult = SetupResult(text: processed, raw: text, seconds: dictation.seconds)
            setPhase(.ready, "Test dictation worked."); bubble.hide()
            endDictation(done); return
        }
        lastDictationText = processed
        professionalHint.consider(entryID: entry.id, raw: text, professionalActive: cleanupProfessional)
        if environment.showsTipsAndCallOffers { tips.recordDictation(final: processed, seconds: entry.seconds) }
        if dictation.insert {
            // Murmur never pastes into itself, but a text view in its own window (the Report an Issue box) takes the text directly.
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(), let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable, !editor.isFieldEditor {
                editor.insertText(processed, replacementRange: editor.selectedRange())
                entry = entry.with(finalText: processed, status: .verified, fallback: fallback, rejected: rejected)
                try? store.save(entry)
                lastDictationText = processed
                showInsertionResult(InsertionResult(status: .verified, detail: "inserted into a text view in Murmur", snapshot: nil), entryID: entry.id, text: processed)
                endDictation(done); return
            }
            watchTick(ending: true)
            // Insert where the cursor is now, even if focus moved while recording or processing.
            let target = (try? captureFocus()).flatMap { $0.pid == getpid() ? nil : $0 }
            // Persist uncertainty before the one permitted delivery attempt.
            let insertionText = textWithLeadingSpace(processed, value: target?.value, selection: target?.selection, enabled: dictation.leadingSpace)
            entry = entry.with(finalText: insertionText, fallback: fallback, rejected: rejected)
            let delivery = Delivery.deliver(&entry, status: \.insertionStatus, pending: InsertionStatus.insertionPending.rawValue, save: { try store.save($0) }) { entry in
                // The text appearing is the signal; insertion's verification waits block the main
                // thread, so take the indicator down first instead of freezing it.
                bubble.hide()
                let inserting = ProcessInfo.processInfo.systemUptime
                // A readable text field is pasted into and read back; anything else (a web editor, a
                // custom text view, no accessible focus) gets a plain paste.
                let readable = target.map { insertionTextRole($0.role) && $0.value != nil && $0.selection != nil } ?? false
                let cleanupTook = entry.timing?.cleanup ?? 0
                entry.timing?.handoff = inserting - (dictation.cleanupStartedAt + cleanupTook)
                insertionAttempts += 1
                let insertion = insertionOverride?(entry.finalText) ?? (readable ? insertText(entry.finalText, into: target!) : pasteIntoFrontmostApp(entry.finalText))
                timingLog.notice("insert app=\(target?.bundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none", privacy: .public) role=\(target?.role ?? "none", privacy: .public) status=\(insertion.status.rawValue, privacy: .public) took=\(ProcessInfo.processInfo.systemUptime - inserting, format: .fixed(precision: 3)) detail=\(insertion.detail, privacy: .public)")
                let inserted = ProcessInfo.processInfo.systemUptime
                // The text is visible when ⌘V is posted or the field first reads back matching; the
                // read-back's remaining wait and the clipboard restore come after and are not the user's wait.
                let visible = insertion.visibleAt ?? inserted
                entry.timing?.insertion = visible - inserting
                entry.timing?.insertionDone = inserted - inserting
                timingLog.notice("text-visible took=\(visible - inserting, format: .fixed(precision: 3))")
                // finishedAt is 0 until a key release is seen (a History retry, Undo); the line would then be uptime.
                if released > 0 {
                    entry.timing?.total = visible - released
                    timingLog.notice("dictation took=\(visible - released, format: .fixed(precision: 3))")
                }
                if let app = target?.bundleID, !app.isEmpty { recentApps = [app] + recentApps.filter { $0 != app }.prefix(9) }
                lastDictationText = entry.finalText
                if insertion.status != .failed { entry.app = target?.bundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
                return (InsertionStatus(insertion.status).rawValue, insertion)
            }
            switch delivery {
            case .delivered(let insertion):
                // An expansion is the user's stored text, not a dictation to learn spellings from.
                if dictation.languages == .english, entry.cues == nil { watchCorrections(insertion, text: entry.finalText, entryID: entry.id, at: target?.selection?.location, pid: target?.pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier) }
                showInsertionResult(insertion, entryID: entry.id, text: entry.finalText)
                if insertion.status != .failed { offerModeRecovery(entry: entry, inserted: entry.finalText, insertion: insertion, target: target) }
                // A provider failure is not silent: a bad key or quota would otherwise degrade every dictation.
                if insertion.status != .failed, let error = result.providerError {
                    setPhase(.ready, "Inserted with local cleanup. \(error.userMessage)")
                }
            case .statusSaveFailed:
                // After an attempt the paste may have landed, so no card offers the text again.
                setPhase(.error, Delivery.statusSaveFailureMessage(saved: saved))
            case .pendingSaveFailed:
                showNotPasted(.unsaved, saved: saved, entryID: entry.id, text: processed)
            }
        } else {
            try? store.save(entry) // Records the recording length, which only later saves would carry.
            showNotPasted(.insertionOff, saved: saved, entryID: entry.id, text: processed)
        }
        endDictation(done)
    }
    /// The end of every path through `complete`: nothing is pending for this dictation's field, History is current, the press is released.
    private func endDictation(_ done: () -> Void) { dictation.destination = nil; guideDictation = nil; historySaved(); done() }
    // Keep the warning visible until a later dictation confirms recovery or uses an intentional local route.
    @Published private(set) var cleanupWarning = false
    func recordCleanup(outcome: CleanupPath?, fallback: CleanupFailureReason?, error: ProviderError? = nil) {
        let previous = cleanupWarning
        if outcome == .modelAccepted || outcome == .localRoute { cleanupWarning = false }
        else if fallback == .cleanerFailed || error != nil { cleanupWarning = true }
        if previous != cleanupWarning { updateMenu?() }
    }
    func refreshRecoveryAudio() {
        guard let retry else { hasRecoveryAudio = false; return }
        hasRecoveryAudio = ((try? FileManager.default.contentsOfDirectory(at: retry.directory, includingPropertiesForKeys: nil)) ?? []).contains { $0.pathExtension == "wav" }
    }
    /// Starts (or restarts, when what it loads changed) the warm helper in the background, so the
    /// next dictation does not wait for a model load.
    func prewarm() {
        let model = requiredSpeechModel
        guard environment.runsHelper, let runtime = helperRuntime, let path = speechModelPath(for: model),
              model == .parakeetEnglish || requiredSpeechSlot.row.isReady else { return }
        let warm = warm
        runtime.launch(models: URL(fileURLWithPath: path), model: model, qos: .utility) { launch in
            guard let launch else { return }
            warm.prepare(helper: runtime.helper, launch: launch)
        }
    }
    /// The helper and what launching it needs, or nil when this build has no helper or model pins.
    var helperRuntime: HelperRuntime? {
        guard let helper = BundledModels.helper, let manifest = BundledModels.pins else { return nil }
        return HelperRuntime(helper: helper, manifest: manifest, vocabulary: vocabularyFile, dictionaryModel: dictionaryModelDirectory)
    }
    func dismissStatus() {
        guard !isBusy, modeRecovery == nil else { return }
        if sessionAvailable {
            setPhase(.ready, idleMessage)
        } else {
            phase = .error; message = "Private storage is unavailable. Murmur cannot start."
            updateMenu?()
        }
        bubble.hide()
    }
    func showSettings() { openSettings?() }
    /// Selects this error's retained audio when known; otherwise opens the retry folder holding older retained audio.
    func revealRecoveryAudio() {
        if let recoveryAudio, FileManager.default.fileExists(atPath: recoveryAudio.path) { NSWorkspace.shared.activateFileViewerSelecting([recoveryAudio]) }
        else if hasRecoveryAudio, let retry { NSWorkspace.shared.open(retry.directory) }
    }




    // MARK: Update checks

    func checkForUpdates() {
        guard environment.checksForUpdates else { return }
        updateStatus = sparkleUpdater.checkForUpdates()
    }

    func shutdown() {
        notificationObservers.forEach(NotificationCenter.default.removeObserver); notificationObservers = []
        undo.discard(); stopLiveWords(); liveWordsSlot.downloader?.cancel()
        generation = UUID(); providerRequest.cancel(); monitor?.invalidate(); expiry?.invalidate(); removeShortcut()
        watchTick(ending: true)
        flushClipboardRestore()
        modelSlot.downloader?.cancel()  // Verified and partial files stay staged; Retry resumes them.
        tdtSlot.downloader?.cancel(); whisperSlot.downloader?.cancel()
        dictionarySlot.downloader?.cancel(); localSlot.downloader?.cancel()
        Task { await LocalCleanupRunner.shared.shutdown() }
        if sessionAvailable { session.shutdown() }
        meetingRecorder.shutdown()
        if let runner, runner.isRunning {
            runner.terminate()
            // Closing the app cancels this one local helper; reap it before process exit.
            if runner.isRunning { kill(runner.processIdentifier, SIGKILL) }
            runner.waitUntilExit()
        }
        warm.stopNow(); meetingWarm.stopNow()
        bubble.hide()
        if environment.deletesDataOnQuit, let dataDirectory { try? FileManager.default.removeItem(at: dataDirectory) }
    }
}
