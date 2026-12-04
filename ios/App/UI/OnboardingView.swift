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
    @ObservedObject private var session = ListeningSession.shared
    @State private var recordingStarted: Date?
    @State private var spokenSeconds: Double = 0
    @State private var firstText = ""
    private var picks: Set<String> { Set(picksRaw.split(separator: "\n").map(String.init)) }
    @AppStorage("style") private var styleRaw = Style.polish.rawValue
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
            case 2: voice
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

    // 2. First words: microphone prompt, model download
    private var say: some View {
        VStack(alignment: .leading, spacing: 18) {
            guideHeader(firstText.isEmpty ? GuideText.sayTitle : (GuidePace(text: firstText, seconds: spokenSeconds).isWin ? GuideText.winTitle(GuidePace(text: firstText, seconds: spokenSeconds).times, own: false) : GuideText.coachTitle), line: firstText.isEmpty ? GuideText.sayShort : "An estimate using the 36.2 wpm phone typing study average.", more: "iOS asks for the microphone once. Audio stays on this iPhone. " + GuideText.sayMoreDownloading)
            Spacer()
            ZStack {
                Circle().fill(Palette.pane).frame(width: 140, height: 140)
                Circle().fill(Palette.blue).frame(width: 96, height: 96)
                LogoBars().fill(.white).frame(width: 44, height: 44)
            }.frame(maxWidth: .infinity).accessibilityElement().accessibilityLabel("Microphone")
            Spacer()
            if !firstText.isEmpty {
                let pace = GuidePace(text: firstText, seconds: spokenSeconds)
                ProgressView(value: pace.saidShare).tint(Palette.blue).accessibilityLabel("Speaking time compared with the phone typing study average")
                Text("Said: \(pace.saidSeconds) seconds · phone typing average: \(pace.typedSeconds) seconds").font(Fonts.body(13)).foregroundStyle(Palette.muted)
                Button("Sources") { sheet = .sources }.font(Fonts.body(13)).foregroundStyle(Palette.blue)
            }
            if !AppEnv.uitest {
                Button(session.state == .dictating ? "Finish dictation" : "Start dictating") {
                    if session.state == .dictating {
                        spokenSeconds = recordingStarted.map { Date().timeIntervalSince($0) } ?? 0
                        session.finishDictation()
                    } else {
                        recordingStarted = Date()
                        Task { await session.beginDictation() }
                    }
                }.buttonStyle(PillButton(kind: .blue)).disabled(session.state == .processing)
            }
            if let error = session.lastError { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
            if mic == .denied { Text(GuideText.micDenied.replacingOccurrences(of: "System Settings", with: "Settings")).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
            ModelLine().frame(maxWidth: .infinity)
            if downloadTask != nil { Button("Cancel download") { downloadTask?.cancel() }.font(Fonts.body(13)).accessibilityHint("Stops model downloads") }
            if let setupError {
                Text(setupError).font(Fonts.body(14)).foregroundStyle(Palette.muted)
                if downloadTask == nil { Button("Retry download") { startDownloads() }.font(Fonts.body(14)).foregroundStyle(Palette.blue) }
            }
            Button("Use a Sample Sentence") { next() }.font(Fonts.body(14)).foregroundStyle(Palette.blue).frame(maxWidth: .infinity, minHeight: 44)
            Button("Continue") { next() }.buttonStyle(PillButton()).disabled(mic == .unknown)
        }
        .onChange(of: session.lastResult?.id) { _, _ in
            if spokenSeconds > 0, let result = session.lastResult { firstText = result.cleaned }
        }
        .task {
            if AppEnv.uitest { return }
            let ok = await AVAudioApplication.requestRecordPermission()
            mic = ok ? .granted : .denied
            startDownloads()
        }
    }

    private func startDownloads() {
        guard downloadTask == nil else { return }
        setupError = nil
        downloadTask = Task { @MainActor in
            do {
                if !ModelStore.shared.parakeetReady { try await ModelStore.shared.downloadParakeet() }
                try Task.checkCancellation()
                if ModelStore.shared.localURL(.murmurCleanupQ8) == nil { try await ModelStore.shared.download(.murmurCleanupQ8) }
            } catch is CancellationError { setupError = "Download cancelled." }
            catch { setupError = error.localizedDescription }
            downloadTask = nil
        }
    }

    // 3. Your voice
    private var voice: some View {
        let styles = Array(zip(Style.allCases, GuideText.tone).enumerated()).map { (label: $0.element.1, style: $0.element.0, i: $0.offset) }
        return VStack(alignment: .leading, spacing: 18) {
            guideHeader(GuideText.voiceTitle, line: GuideText.voiceShort(sample: true, styles: 4), more: GuideText.voiceMore + " " + GuideText.sampleShort)
            VStack(spacing: 8) {
                ForEach(styles, id: \.i) { s in
                    Button { styleRaw = s.style.rawValue } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.label).font(Fonts.body(16, .medium))
                            Text(sample.samples[s.i]).font(Fonts.body(13)).foregroundStyle(Palette.muted)
                                .lineLimit(styleRaw == s.style.rawValue ? nil : 1)
                        }.foregroundStyle(Palette.ink).row(on: styleRaw == s.style.rawValue)
                    }.buttonStyle(.plain).accessibilityAddTraits(styleRaw == s.style.rawValue ? .isSelected : [])
                }
            }
            Spacer(minLength: 0)
            Button("Continue") { next() }.buttonStyle(PillButton())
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
        let isSample = firstText.isEmpty
        let pace = GuidePace(text: isSample ? u.samples[2] : firstText, seconds: isSample ? u.secs : spokenSeconds)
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
            Text(title).font(Fonts.title(34)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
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

/// "Speech model, 62%" under the mic; the figure comes from ModelStore.
private struct ModelLine: View {
    @ObservedObject private var store = ModelStore.shared
    var body: some View {
        let pct = AppEnv.uitest ? 62 : Int(((store.parakeetProgress ?? 0) * 100).rounded())
        Text(GuideText.modelLine(percent: pct, ready: !AppEnv.uitest && store.parakeetReady, failed: false) + " · 0.5 GB")
            .font(Fonts.body(14)).foregroundStyle(Palette.muted).accessibilityIdentifier("modelLine")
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
