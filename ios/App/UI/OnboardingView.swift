import SwiftUI
import AVFoundation

/// Six pages: the Mac's four (same wording from GuideText) with the iPhone keyboard and Action Button pages.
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

    // 2. First words: microphone prompt, model download, a real recording
    private var say: some View {
        let pace = guide.pace
        return VStack(alignment: .leading, spacing: 18) {
            guideHeader(pace.map { $0.isWin ? GuideText.winTitle($0.times, own: false) : GuideText.coachTitle } ?? GuideText.sayTitle,
                        line: guide.captureNotice ?? (pace == nil ? GuideText.sayShort : nil),
                        more: "iOS asks for the microphone once. Audio stays on this iPhone and is not saved. " + GuideText.sayMoreDownloading)
            Spacer()
            ZStack {
                Circle().fill(Palette.pane).frame(width: 140, height: 140)
                Circle().fill(Palette.blue).frame(width: 96, height: 96)
                LogoBars().fill(.white).frame(width: 44, height: 44)
            }.frame(maxWidth: .infinity).accessibilityElement().accessibilityLabel("Microphone")
            Spacer()
            // The one place the user's words land, so page 2 never leaves them guessing.
            ScrollView {
                if let heard = guide.heardText { RevealText(text: heard).foregroundStyle(Palette.ink) }
                else {
                    Text(guide.capture == .recording ? "Listening…" : guide.capture == .transcribing ? "Transcribing…" : "Your words appear here.")
                        .foregroundStyle(Palette.muted).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.font(Fonts.body(17)).frame(maxHeight: 110).row().accessibilityIdentifier("heard")
            if let pace {
                ProgressView(value: pace.saidShare).tint(Palette.blue).accessibilityLabel("Speaking time compared with the phone typing study average")
                Text(pace.isWin ? "Said: \(pace.saidSeconds) seconds · phone typing average: \(pace.typedSeconds) seconds" : "You said \(pace.wordCount) words.").font(Fonts.body(13)).foregroundStyle(Palette.muted)
                Button("Sources") { sheet = .sources }.font(Fonts.body(13)).foregroundStyle(Palette.blue)
            }
            if !AppEnv.uitest {
                Button(guide.capture == .recording ? "Finish dictation" : guide.capture == .transcribing ? "Transcribing…" : "Start dictating") { toggleRecording() }
                    .buttonStyle(PillButton(kind: .blue)).disabled(guide.capture == .transcribing || mic != .granted || speech.state != .ready)
            }
            if let recordError { Text(recordError).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
            if mic == .denied { Text(GuideText.micDenied.replacingOccurrences(of: "System Settings", with: "Settings")).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
            ModelLine().frame(maxWidth: .infinity)
            if downloadTask != nil { Button("Cancel download") { downloadTask?.cancel() }.font(Fonts.body(13)).accessibilityHint("Stops model downloads") }
            if let setupError {
                Text(setupError).font(Fonts.body(14)).foregroundStyle(Palette.muted)
                if downloadTask == nil { Button("Retry download") { startDownloads() }.font(Fonts.body(14)).foregroundStyle(Palette.blue) }
            }
            Button("Use a Sample Sentence") { guide.useSample(); next() }.font(Fonts.body(14)).foregroundStyle(Palette.blue).frame(maxWidth: .infinity, minHeight: 44)
            Button("Continue") { if guide.heardText == nil { guide.useSample() }; next() }.buttonStyle(PillButton()).disabled(mic == .unknown || guide.isBusy)
        }
        .task {
            if AppEnv.uitest { return }
            let ok = await AVAudioApplication.requestRecordPermission()
            mic = ok ? .granted : .denied
            startDownloads()
        }
    }

    private func toggleRecording() {
        recordError = nil
        if guide.capture == .recording {
            guide.stopRecording()
            Task {
                do { let r = try await recorder.stop(); guide.finish(text: r.text, seconds: r.seconds) }
                catch { guide.failTranscription() }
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
                try await SpeechModel.shared.downloadIfNeeded()
                try Task.checkCancellation()
                if ModelStore.shared.localURL(.murmurCleanupQ8) == nil { try await ModelStore.shared.download(.murmurCleanupQ8) }
            } catch is CancellationError { setupError = "Download cancelled." }
            catch { setupError = error.localizedDescription }
            downloadTask = nil
        }
    }

    // 3. Your voice: the sentence in three styles, or Word for word when cleanup is unavailable
    private var voicePage: some View {
        let styles = Array(zip(Style.allCases, GuideText.tone))
        let cleanupReady = store.localURL(.murmurCleanupQ8) != nil
        let rawSentence = guide.heardText ?? sample.samples[0]
        let offersWordForWord = GuidePreviews.offersWordForWord(cleanupReady: cleanupReady, downloading: downloadTask != nil)
        return VStack(alignment: .leading, spacing: 18) {
            guideHeader(GuideText.voiceTitle, line: guide.header, more: GuideText.voiceMore + " " + GuideText.sampleShort)
            VStack(spacing: 8) {
                ForEach(styles, id: \.0) { style, tone in
                    Button { selectStyle(style) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(style.label).font(Fonts.body(16, .medium))
                            Text(tone).font(Fonts.body(12)).foregroundStyle(Palette.muted)
                            RevealText(text: previewText(style)).font(Fonts.body(14)).foregroundStyle(Palette.muted)
                                .lineLimit(voice.style == style && !voice.isWordForWord ? nil : 2)
                        }.foregroundStyle(Palette.ink).row(on: voice.style == style && !voice.isWordForWord)
                    }.buttonStyle(.plain).accessibilityAddTraits(voice.style == style && !voice.isWordForWord ? .isSelected : [])
                }
                if offersWordForWord {
                    Button { selectWordForWord() } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(GuideText.wordForWord).font(Fonts.body(16, .medium))
                            Text(GuideText.wordForWordTone).font(Fonts.body(12)).foregroundStyle(Palette.muted)
                            RevealText(text: rawSentence).font(Fonts.body(14)).foregroundStyle(Palette.muted)
                                .lineLimit(voice.isWordForWord ? nil : 2)
                        }.foregroundStyle(Palette.ink).row(on: voice.isWordForWord)
                    }.buttonStyle(.plain).accessibilityAddTraits(voice.isWordForWord ? .isSelected : [])
                }
            }
            if let note = guide.notice(cleanupReady: cleanupReady, cleanupPercent: store.progress[.murmurCleanupQ8].map { Int(($0 * 100).rounded()) }) {
                Text(note).font(Fonts.body(14)).foregroundStyle(Palette.muted).accessibilityIdentifier("previewNotice")
                if guide.preview(.polish) == .failed || guide.preview(.professional) == .failed {
                    Button("Retry") {
                        if !cleanupReady { startDownloads() }
                        guide.begin(rules: GuidePreviews.instant(guide.heardText ?? ""))
                        Task { await loadPreviews() }
                    }.font(Fonts.body(14)).foregroundStyle(Palette.blue)
                }
            }
            Spacer(minLength: 0)
            Button("Continue") { next() }.buttonStyle(PillButton())
        }
        .task { await loadPreviews() }
    }

    private func selectStyle(_ style: Style) {
        voice.select(style)
    }

    private func selectWordForWord() {
        voice.selectWordForWord()
    }

    private func previewText(_ style: Style) -> String {
        switch guide.preview(style) { case .ready(let t): t; case .loading: "…"; case .failed: "Not available" }
    }

    private func loadPreviews() async {
        if guide.capture == .idle || guide.capture == .nothingHeard { guide.useSample() }
        guard let raw = guide.heardText else {
            if guide.previews.isEmpty { guide.begin(rules: Dictionary(uniqueKeysWithValues: zip(Style.allCases, sample.samples.dropFirst()))) }
            return
        }
        if guide.previews.isEmpty { guide.begin(rules: GuidePreviews.instant(raw)) }
        // Polish and Professional wait for the cleanup model while it downloads; leaving the page cancels the wait at once.
        do {
            try await GuidePreviews.waitForCleanupModel(ready: { store.localURL(.murmurCleanupQ8) != nil }, downloading: { downloadTask != nil })
        } catch { return }
        for style in [Style.polish, .professional] where guide.preview(style) == .loading {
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

    // 5. Now say it in Messages
    private var sayIn: some View {
        VStack(alignment: .leading, spacing: 18) {
            guideHeader(GuideText.sayInTitle("Messages"), line: "Tap the mic on the Murmur keyboard.", more: GuideText.sayInMore + " Listening is already on, so the first try has no hop.")
            Spacer()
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

/// "Speech model, 62%" under the mic; the figure comes from the shared SpeechModel's readiness.
private struct ModelLine: View {
    @ObservedObject private var speech = SpeechModel.shared
    var body: some View {
        let line = AppEnv.uitest ? GuideText.modelLine(percent: 62, ready: false, failed: false) + " · 0.5 GB" : GuideText.speechLine(speech.state)
        Text(line).font(Fonts.body(14)).foregroundStyle(Palette.muted).accessibilityIdentifier("modelLine")
    }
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
