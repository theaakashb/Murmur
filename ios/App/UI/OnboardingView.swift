import SwiftUI
import AVFoundation

/// Six pages: the Mac's four (wording from GuideText) with the iPhone keyboard page and the first-message walkthrough.
/// Page 2 gives a sentence to read aloud and waits, with progress, for the speech model; the first dictation is shown in Tidy,
/// and page 3 offers the same sentence in each style the phone can run (Tidy alone without the cleanup model).
struct OnboardingView: View {
    var finish: () -> Void
    @AppStorage("iosGuidePage") private var page = 0
    @AppStorage("iosGuidePicks") private var picksRaw = ""
    @AppStorage("iosGuideDetails") private var details = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheet: GuideInfoSheet?
    @State private var downloadTask: Task<Void, Never>?
    @ObservedObject private var store = ModelStore.shared
    @ObservedObject private var speech = SpeechModel.shared
    @ObservedObject private var voice = VoicePreference.shared
    @State private var guide = GuidePreviewState()
    @State private var recorder = GuideRecorder()
    @State private var recordError: String?
    private var picks: Set<String> { Set(picksRaw.split(separator: "\n").map(String.init)) }
    @AppStorage("keyboardAdded") private var keyboardAdded = false
    @State private var kb = KeyboardFlags()
    @State private var setupError: String?
    @State private var mic: MicState = AppEnv.uitest ? .granted : .unknown
        private enum MicState { case unknown, granted, denied }
    private let pages = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 5) {
                ForEach(0..<4) { Capsule().fill($0 < (page <= 3 ? page + 1 : 4) ? Palette.blue : Palette.line).frame(height: 3) }
            }.accessibilityElement().accessibilityLabel("Step \(min(page + 1, 4)) of 4")
            switch page {
            case 0: uses
            case 1: say
            case 2: voicePage
            case 3: everywhere
            case 4: sayIn
            default: win
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 16)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: page)
        .sheet(item: $sheet) { GuideInfoView(sheet: $0) }
    }

    private func next() { page = min(page + 1, pages - 1) }
    private func togglePick(_ key: String) { var values = picks; if values.contains(key) { values.remove(key) } else { values.insert(key) }; picksRaw = values.sorted().joined(separator: "\n") }
    private var sample: GuideText.Use { GuideText.use(picks.sorted().first) }

    // 1. Your writing
    private var uses: some View {
        VStack(alignment: .leading, spacing: 18) {
            guideHeader(GuideText.pickTitle, line: GuideText.pickShort, more: GuideText.pickMore)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(GuideText.uses, id: \.key) { u in
                        Button { togglePick(u.key) } label: {
                            Text(u.pain).font(Fonts.body(16, .medium)).foregroundStyle(Palette.ink).row(on: picks.contains(u.key))
                        }.buttonStyle(.plain).accessibilityAddTraits(picks.contains(u.key) ? .isSelected : [])
                    }
                }
            }
            Spacer(minLength: 0)
            Button("Continue") { WelcomeGuide.acceptTerms(); next() }.buttonStyle(PillButton()).disabled(picks.isEmpty)
            HStack(spacing: 4) { Text("By continuing, you accept the"); Button("Terms") { sheet = .terms }.underline().foregroundStyle(Palette.blue); Text("and"); Button("model licences") { sheet = .licences }.underline().foregroundStyle(Palette.blue) }.font(Fonts.body(12)).foregroundStyle(Palette.muted).frame(maxWidth: .infinity).accessibilityElement(children: .contain)
        }
    }

    // 2. First words: a sentence to read aloud, the speech model's readiness, then a real recording written in Tidy.
    private var readiness: GuideReadiness {
        if AppEnv.uitest { return GuideReadiness.of(UITestFixture.speechState, mic: true, downloading: true, downloadError: nil) }
        return GuideReadiness.of(speech.state, mic: mic == .unknown ? nil : mic == .granted, downloading: downloadTask != nil, downloadError: setupError)
    }

    private var say: some View {
        let pace = guide.pace
        let ready = readiness
        return VStack(alignment: .leading, spacing: 14) {
            guideHeader(pace.map { $0.isWin ? GuideText.winTitle($0.times, own: false) : GuideText.coachTitle } ?? GuideText.sayTitle,
                        line: guide.captureNotice ?? (pace == nil ? GuideText.readShort : nil),
                        more: "iOS asks for the microphone once. Audio stays on this iPhone and is not saved. " + GuideText.sayMoreDownloading + " Your first dictation is written in Tidy: the local rules, no cleanup model.")
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(GuideText.readLabel).font(Fonts.body(13, .medium)).foregroundStyle(Palette.muted)
                        Text("“\(sample.samples[0])”").font(Fonts.body(18, .medium)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).row(on: guide.capture == .recording)
                        .accessibilityElement(children: .combine).accessibilityIdentifier("sampleSentence")
                    // The one place the user's words land, so page 2 never leaves them guessing.
                    VStack(alignment: .leading, spacing: 4) {
                        if let tidy = guide.tidyText {
                            Text(GuideText.tidyLabel).font(Fonts.body(13, .medium)).foregroundStyle(Palette.muted)
                            RevealText(text: tidy).font(Fonts.body(17)).foregroundStyle(Palette.ink)
                        } else {
                            Text(guide.capture == .recording ? "Recording…" : guide.capture == .transcribing ? "Transcribing…" : "Your words appear here, written in Tidy.")
                                .font(Fonts.body(17)).foregroundStyle(Palette.muted).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).row().accessibilityElement(children: .combine).accessibilityIdentifier("heard")
                    if let pace {
                        ProgressView(value: pace.saidShare).tint(Palette.blue).accessibilityLabel("Speaking time compared with the phone typing study average")
                        Text(pace.isWin ? "Said: \(pace.saidSeconds) seconds · phone typing average: \(pace.typedSeconds) seconds" : "You said \(pace.wordCount) words.").font(Fonts.body(13)).foregroundStyle(Palette.muted)
                        Button("Sources") { sheet = .sources }.font(Fonts.body(13)).foregroundStyle(Palette.blue)
                    }
                }
            }
            if !ready.canStart || guide.heardText == nil { ReadinessLine(readiness: ready) }
            if let recordError { Text(recordError).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
            Button(guide.capture == .recording ? "Finish dictation" : guide.capture == .transcribing ? "Transcribing…" : ready.kind == .waiting && guide.capture == .idle ? GuideText.waitingButton : guide.heardText == nil ? "Start dictating" : "Try again") { toggleRecording() }
                .buttonStyle(PillButton(kind: .blue)).disabled(!GuideRecorder.buttonEnabled(capture: guide.capture, micGranted: mic == .granted, state: speech.state) || AppEnv.uitest)
                .accessibilityIdentifier("dictate")
            HStack(spacing: 16) {
                if downloadTask != nil, !ready.canStart { Button("Cancel download") { downloadTask?.cancel() }.accessibilityHint("Stops model downloads") }
                if mic == .denied { Button("Open Settings") { openSettings() } }
                if ready.canRetry { Button("Retry download") { if downloadTask == nil { startDownloads() } else { SpeechModel.shared.startPreparing() } } }
            }.font(Fonts.body(14)).foregroundStyle(Palette.blue).frame(maxWidth: .infinity)
            if guide.heardText == nil {
                Button(GuideText.skipToSample) { leaveSay(); guide.useSample(); next() }.font(Fonts.body(14)).foregroundStyle(Palette.blue).frame(maxWidth: .infinity, minHeight: 44)
            }
            Button("Continue") { if guide.heardText == nil { guide.useSample() }; next() }.buttonStyle(PillButton()).disabled((mic == .unknown && !AppEnv.uitest) || guide.isBusy)
        }
        .task {
            if AppEnv.uitest { if UITestFixture.heard { guide.finish(text: sample.samples[0], seconds: sample.secs) }; return }
            let ok = await AVAudioApplication.requestRecordPermission()
            mic = ok ? .granted : .denied
            startDownloads()
        }
        // Leaving the recording page by any route (a sample sentence, another page, closing the guide) stops the mic.
        .onDisappear { leaveSay() }
    }

    /// Stops a recording in progress and discards it: nothing is transcribed or kept.
    private func leaveSay() { leaveGuideRecording(guide: &guide, recorder: recorder) }

    private func toggleRecording() {
        recordError = nil
        if guide.capture == .recording {
            guide.stopRecording()
            Task {
                do {
                    let r = try await recorder.stop()
                    guard guide.capture == .transcribing else { return } // Left the page while transcribing: discard the result.
                    guide.finish(text: r.text, seconds: r.seconds)
                } catch {
                    guard guide.capture == .transcribing else { return }
                    guide.failTranscription()
                }
            }
        } else {
            do { try recorder.start(); guide.startRecording() } catch { recordError = error.localizedDescription }
        }
    }

    private func startDownloads() {
        guard downloadTask == nil else { return }
        setupError = nil
        downloadTask = Task { @MainActor in
            do {
                // Speech downloads, then prepares in the background while the cleanup model downloads.
                // A phone that cannot run the cleanup model never downloads it.
                try await SpeechModel.shared.downloadIfNeeded()
                try Task.checkCancellation()
                if CleanupModelSupport.isSupported, ModelStore.shared.localURL(.murmurCleanupQ8) == nil { try await ModelStore.shared.download(.murmurCleanupQ8) }
            } catch is CancellationError { setupError = "Download cancelled." }
            catch { setupError = error.localizedDescription }
            downloadTask = nil
        }
    }

    // 3. Your voice: the same sentence in each style the phone can run. Tidy always; Natural, Polish and Professional
    // need the cleanup model, so without it the page offers Tidy alone and says why.
    private var cleanupSupported: Bool { CleanupModelSupport.isSupported }
    private var cleanupReady: Bool { cleanupSupported && (AppEnv.uitest ? UITestFixture.cleanupReady : store.localURL(.murmurCleanupQ8) != nil) }
    private var cleanupDownloading: Bool { !AppEnv.uitest && cleanupSupported && !cleanupReady && downloadTask != nil }

    private var voicePage: some View {
        let tones = Dictionary(uniqueKeysWithValues: zip(Style.allCases, GuideText.tone))
        let offered = guide.offeredStyles(cleanupAvailable: cleanupReady || cleanupDownloading)
        // The row shown as picked is the style Continue saves: Tidy when the stored style is not offered here or the
        // cleanup model is not ready yet (still downloading, or failed to load).
        let picked = guide.savedStyle(voice.style, offered: offered, cleanupReady: cleanupReady)
        return VStack(alignment: .leading, spacing: 18) {
            guideHeader(GuideText.voiceTitle, line: guide.header, more: GuideText.voiceMore + (guide.heardText == nil ? " " + GuideText.sampleShort : ""))
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(offered, id: \.self) { style in
                        let ready = { if case .ready = guide.preview(style) { true } else { false } }()
                        Button { voice.select(style) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(style.label).font(Fonts.body(16, .medium))
                                Text(tones[style] ?? "").font(Fonts.body(12)).foregroundStyle(Palette.muted)
                                RevealText(text: previewText(style)).font(Fonts.body(14)).foregroundStyle(Palette.muted)
                                    .lineLimit(picked == style ? nil : 2)
                            }.foregroundStyle(Palette.ink).row(on: picked == style)
                        }.buttonStyle(.plain).disabled(!ready).accessibilityIdentifier("style-" + style.label)
                            .accessibilityAddTraits(picked == style ? .isSelected : [])
                    }
                }
            }
            if let note = guide.notice(cleanupReady: cleanupReady, cleanupDownloading: cleanupDownloading, cleanupPercent: store.progress[.murmurCleanupQ8].map { Int(($0 * 100).rounded()) }, cleanupSupported: cleanupSupported) {
                Text(note).font(Fonts.body(14)).foregroundStyle(Palette.muted).accessibilityIdentifier("previewNotice")
                if !AppEnv.uitest, cleanupSupported, !cleanupDownloading, offered.count < Style.allCases.count {
                    Button(cleanupReady ? "Retry" : "Download the cleanup model") {
                        if !cleanupReady { startDownloads() }
                        guide.begin(rules: guide.heardText.map(GuidePreviews.instant) ?? GuidePreviews.sample(sample, cleanupReady: false))
                        Task { await loadPreviews() }
                    }.font(Fonts.body(14)).foregroundStyle(Palette.blue)
                }
            }
            Button("Continue") { voice.select(picked); next() }.buttonStyle(PillButton())
        }
        .task(id: cleanupReady) { await loadPreviews() }
    }

    private func previewText(_ style: Style) -> String {
        switch guide.preview(style) { case .ready(let t): t; case .loading: "…"; case .failed: "Not available" }
    }

    private func loadPreviews() async {
        if guide.capture == .idle || guide.capture == .nothingHeard { guide.useSample() }
        guard let raw = guide.heardText else {
            // The sample's written-out styles stand in only once the cleanup model loads on this phone; a model that
            // cannot load fails them, so the page offers Tidy alone and Continue saves Tidy.
            if AppEnv.uitest { guide.begin(rules: GuidePreviews.sample(sample, cleanupReady: cleanupReady)); return }
            guide.begin(rules: GuidePreviews.sample(sample, cleanupReady: false))
            guard cleanupReady else { return }
            let loads = await DictationCleanup.shared.prepareModel()
            guard !Task.isCancelled else { return }
            let written = GuidePreviews.sample(sample, cleanupReady: true)
            for style in GuidePreviewState.modelStyles { guide.set(style, loads ? written[style] : nil) }
            return
        }
        if guide.previews.isEmpty || guide.previews.values.contains(.failed) { guide.begin(rules: GuidePreviews.instant(raw)) }
        if AppEnv.uitest {
            if cleanupReady { for (i, style) in GuidePreviewState.modelStyles.enumerated() { guide.set(style, sample.samples[i + 1]) } }
            return
        }
        // The model styles wait for the cleanup model while it downloads; leaving the page cancels the wait at once.
        do {
            try await GuidePreviews.waitForCleanupModel(ready: { store.localURL(.murmurCleanupQ8) != nil }, downloading: { downloadTask != nil })
        } catch { return }
        guard store.localURL(.murmurCleanupQ8) != nil else { return }
        for style in GuidePreviewState.modelStyles where guide.preview(style) == .loading {
            guard !Task.isCancelled else { return }
            let text = await GuidePreviews.model(raw, style: style)
            guard !Task.isCancelled else { return }
            guide.set(style, text)
        }
    }

    // 4. Everywhere: keyboard and Full Access
    private var everywhere: some View {
        VStack(alignment: .leading, spacing: 18) {
            guideHeader(GuideText.nowTitle("Messages"), line: "Two switches in Settings.", more: "Full Access only links the keyboard to the app. Your words never leave this iPhone.")
            VStack(spacing: 9) {
                todo(done: kb.seen || keyboardAdded, n: 1, "Add the Murmur keyboard", action: kb.seen || keyboardAdded ? nil : ("I’ve added it", { keyboardAdded = true }))
                todo(done: kb.fullAccess, n: 2, "Allow Full Access", action: kb.fullAccess ? nil : ("Open", { openSettings() }))
            }
            Spacer(minLength: 0)
            Button("Open Settings") { openSettings() }.buttonStyle(PillButton(kind: .blue))
            Button("Skip. Use the Action Button instead.") { next() }.font(Fonts.body(13)).foregroundStyle(Palette.muted).frame(maxWidth: .infinity, minHeight: 44)
            Button("Next") { next() }.buttonStyle(PillButton()).accessibilityIdentifier("next")
        }
        .onAppear { refreshKeyboard() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in refreshKeyboard() }
    }
    /// The keyboard writes keyboard.json into the App Group each time it loads; the session worker owns that writer.
    private func refreshKeyboard() {
        if AppEnv.uitest { return }
        kb = (try? JSONDecoder().decode(KeyboardFlags.self, from: Data(contentsOf: SharedStore().dir.appendingPathComponent("keyboard.json")))) ?? KeyboardFlags()
    }

    // 5. The first message, step by step: keyboard, mic, Murmur, back, finish.
    private var sayIn: some View {
        VStack(alignment: .leading, spacing: 14) {
            guideHeader(GuideText.sendTitle, line: GuideText.sendShort, more: GuideText.sendMore)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Array(GuideText.sendSteps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 11) {
                            Text("\(i + 1)").font(Fonts.body(13, .semibold)).foregroundStyle(Palette.ground)
                                .frame(width: 26, height: 26).background(Palette.ink, in: Circle()).accessibilityHidden(true)
                            Text(step).font(Fonts.body(15)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }.row().accessibilityElement(children: .combine).accessibilityLabel("Step \(i + 1). \(step)")
                    }
                }
            }
            if let setupError { Text(setupError).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
            Button("Open Messages") { if let u = URL(string: "sms:") { UIApplication.shared.open(u) } }.buttonStyle(PillButton(kind: .blue))
            Text("This page stays open while you do it.").font(Fonts.body(12)).foregroundStyle(Palette.muted).frame(maxWidth: .infinity)
            Button("Next") { next() }.buttonStyle(PillButton()).accessibilityIdentifier("next")
        }
        .task { if !AppEnv.uitest { do { try await ListeningSession.shared.start() } catch { setupError = error.localizedDescription } } }
    }

    // 6. The win
    private var win: some View {
        let u = GuideText.use(picks.sorted().first)
        let isSample = guide.heardText == nil
        let pace = GuidePace(text: guide.heardText ?? u.samples[2], seconds: isSample ? u.secs : guide.seconds)
        return VStack(alignment: .leading, spacing: 18) {
            guideHeader(!isSample && pace.isWin ? GuideText.backTitle(pace.minutesBack) : "Ready to dictate.", line: !isSample && pace.isWin ? GuideText.backShort : GuideText.sampleShort, more: !isSample && pace.isWin ? GuideText.backMore(wpm: pace.wpmShown, daily: GuidePace.dailyWords) : "The sample is illustrative. Phone typing averaged 36.2 words per minute in the cited study.") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(isSample ? "Sample comparison" : "Your dictation compared with phone typing").font(Fonts.body(14, .medium))
                    ProgressView(value: pace.saidShare).tint(Palette.blue).accessibilityLabel("Sample speaking time relative to typing")
                    Text("Said: about \(pace.saidSeconds) seconds · Typed at the study average: about \(pace.typedSeconds) seconds").font(Fonts.body(13)).foregroundStyle(Palette.muted)
                    Button("Sources") { sheet = .sources }.font(Fonts.body(13)).foregroundStyle(Palette.blue)
                }
            }
            todo(done: false, n: 0, "Put Murmur on the Action Button", action: ("Set up", { openSettings() }))
            Spacer(minLength: 0)
            Button("Done") { WelcomeGuide.complete(); page = 0; picksRaw = ""; finish() }.buttonStyle(PillButton()).accessibilityIdentifier("done")
        }
    }

    private func guideHeader(_ title: String, line: String? = nil, more: String? = nil, @ViewBuilder extra: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Fonts.title(34)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if let line { Text(line).font(Fonts.body(15)).foregroundStyle(Palette.muted) }
            if let more {
                Button(details ? "Hide details" : "Show details") { details.toggle() }
                    .font(Fonts.body(13)).foregroundStyle(Palette.blue).accessibilityValue(details ? "Showing" : "Hidden")
                if details { Text(more).font(Fonts.body(13)).foregroundStyle(Palette.muted); extra() }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func todo(done: Bool, n: Int, _ text: String, action: (String, () -> Void)? = nil) -> some View {
        HStack(spacing: 11) {
            ZStack {
                Circle().fill(done ? Palette.blue : Palette.ink).frame(width: 26, height: 26)
                if done { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) }
                else { Text(n == 0 ? "+" : "\(n)").font(Fonts.body(13, .semibold)).foregroundStyle(Palette.ground) }
            }.accessibilityHidden(true)
            Text(text).font(Fonts.body(16, .medium)).foregroundStyle(Palette.ink)
            Spacer(minLength: 8)
            if let action { Button(action.0, action: action.1).font(Fonts.body(14, .medium)).foregroundStyle(Palette.blue) }
        }.row().accessibilityElement(children: .contain).accessibilityValue(done ? "Done" : "")
    }
    private func openSettings() { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
}

/// Page 2's readiness: a bar while the speech model downloads, a spinner while it prepares, and the line that says what happens next.
private struct ReadinessLine: View {
    let readiness: GuideReadiness
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if readiness.kind == .waiting {
                if let progress = readiness.progress { ProgressView(value: progress).tint(Palette.blue) }
                else { ProgressView().tint(Palette.blue).frame(maxWidth: .infinity, alignment: .leading) }
            }
            Text(readiness.line).font(Fonts.body(14)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier("readiness")
    }
}

/// UI-test launch arguments for the guide's states: `-guideHeard` (a finished first dictation), `-cleanupReady`
/// (the cleanup model present), `-speechReady` (the speech model ready instead of 62% downloaded).
enum UITestFixture {
    private static func has(_ flag: String) -> Bool { ProcessInfo.processInfo.arguments.contains(flag) }
    static var heard: Bool { has("-guideHeard") }
    static var cleanupReady: Bool { has("-cleanupReady") }
    static var speechState: SpeechModelState { has("-speechReady") || heard ? .ready : .downloading(progress: 0.62) }
}

struct KeyboardFlags: Codable { var seen = false, fullAccess = false }

private enum GuideInfoSheet: String, Identifiable { case terms, licences, sources; var id: String { rawValue } }
private struct GuideInfoView: View {
    let sheet: GuideInfoSheet
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch sheet {
                    case .terms:
                        ForEach(Array(GuideText.termsBody.enumerated()), id: \.offset) { _, item in Text(item.0 + " " + item.1) }
                    case .licences:
                        ForEach(GuideText.licencesList, id: \.self) { Text($0) }
                    case .sources:
                        Text("Phone typing average: 36.2 words per minute, Palin et al., MobileHCI 2019, 37,370 volunteers.")
                        Text("Daily words are an estimate, not a measurement of your use.")
                    }
                }.font(Fonts.body(15)).foregroundStyle(Palette.ink).padding()
            }.background(Palette.ground).navigationTitle(sheet == .terms ? GuideText.termsTitle : sheet == .licences ? GuideText.licencesTitle : GuideText.sourcesTitle)
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}

/// Text arriving word by word. The hidden full text holds the final size so nothing jumps.
private struct RevealText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0
    var body: some View {
        let words = text.split(separator: " ")
        Text(text).hidden().frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) { Text(words.prefix(reduceMotion ? words.count : shown).joined(separator: " ")) }
            .accessibilityElement().accessibilityLabel(text)
            .task(id: text) {
                shown = 0
                for i in 0...words.count { shown = i; try? await Task.sleep(for: .milliseconds(55)); if Task.isCancelled { return } }
            }
    }
}
