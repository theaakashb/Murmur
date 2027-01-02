import SwiftUI

struct RootView: View {
    @ObservedObject private var session = ListeningSession.shared
    var body: some View {
        if AppEnv.uitest, let state = UserDefaults.standard.string(forKey: "kbstate") { KeyboardShot(state: state) } else if AppEnv.uitest, ProcessInfo.processInfo.arguments.contains("-activitystate") { ActivityShot() } else {
        TabView {
            Tab("Home", systemImage: "house") { HomeView() }
            Tab("History", systemImage: "clock") { HistoryView() }
            Tab("Dictionary", systemImage: "character.book.closed") { DictionaryView() }
            Tab("Settings", systemImage: "gearshape") { SettingsView() }
        }
        .fullScreenCover(isPresented: $session.cameFromKeyboard) { GoBackView() }
        }
    }
}

/// Synthetic entries for UI tests; real History comes from SharedStore.
enum Fixtures {
    static let history: [DictationResult] = GuideText.uses.map { DictationResult(raw: $0.samples[0], cleaned: $0.samples[2], style: .polish) }
}

/// History and its Insights as last published by HistoryManager, which reads and writes off the main thread.
@MainActor func shownHistory(_ manager: HistoryManager) -> [DictationResult] { AppEnv.uitest ? Fixtures.history : manager.entries }
@MainActor func shownInsights(_ manager: HistoryManager, historyOn: Bool) -> Insights? {
    AppEnv.uitest ? HistoryFile.insights(Fixtures.history, historyOn: historyOn) : (historyOn ? manager.insights : .historyOff)
}

private func copy(_ text: String) { UIPasteboard.general.string = text }

/// What Home and the go-back screen say about readiness: "Ready" only when the session is alive and the speech
/// model is loaded. While it loads, recording stays allowed and the copy says the text will take longer.
enum ReadyWording {
    static func homeTitle(state: ListeningSession.State, interrupted: Bool, speech: SpeechModelState) -> String {
        if interrupted { return "Paused" }
        switch state {
        case .off: return "Not ready in the background"
        case .listening:
            switch speech.readiness {
            case .ready: return "Ready in the background"
            case .loading: return "Getting ready…"
            case .unavailable: return "Not ready yet"
            }
        case .dictating: return "Recording"
        case .processing: return "Writing it down"
        }
    }
    static func homeDetail(state: ListeningSession.State, interrupted: Bool, speech: SpeechModelState) -> String {
        if interrupted { return "Another app is using the microphone. Murmur is ready again when it is free." }
        switch state {
        case .off: return "Turn on to dictate from the Murmur keyboard without opening Murmur."
        case .listening:
            switch speech {
            case .ready: return "Nothing is recorded until you tap the record button."
            case .preparing, .downloading: return "The speech model is loading. You can record now, but the text will take longer."
            case .unloaded: return "The speech model reloads when you dictate."
            case .failed: return "The speech model couldn't load. Record again, or download it again in Settings."
            case .notDownloaded: return "Download the speech model in Settings to dictate."
            }
        case .dictating: return speech.readiness == .loading ? "The speech model is loading, so the text will take longer. Tap Finish here, in the keyboard or in the Live Activity." : "Tap Finish here, in the keyboard or in the Live Activity."
        case .processing: return speech.readiness == .loading ? "The speech model is loading, so the text will take longer." : "Your text is on its way."
        }
    }
    static func goBackTitle(recording: Bool, speech: SpeechModelState) -> String {
        if recording { return "Recording." }
        switch speech.readiness {
        case .ready: return "Ready in the background."
        case .loading: return "Getting ready…"
        case .unavailable: return "Not ready yet."
        }
    }
    static func goBackBody(recording: Bool, speech: SpeechModelState) -> String {
        if recording {
            return "Keep talking. Tap Stop, then go back to where you were typing: the keyboard asks before it adds your text. Or tap the back control at the top left to finish in the keyboard."
                + (speech.readiness == .loading ? " The speech model is loading, so the text will take longer." : "")
        }
        switch speech.readiness {
        case .ready:
            return "Tap the back control at the top left to go back, then tap the record button."
        case .loading:
            return "Tap the back control at the top left to go back, then tap the record button. The speech model is loading, so the text will take longer."
        case .unavailable:
            return "Tap the back control at the top left to go back, then tap the record button. The speech model isn't loaded; Murmur tries to load it while you talk."
        }
    }
}

struct HomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dictating = false
    @State private var showingRecordings = false
    @AppStorage("historyEnabled") private var historyEnabled = true
    @ObservedObject private var session = ListeningSession.shared
    @ObservedObject private var historyManager = HistoryManager.shared
    var body: some View { NavigationStack { home } }
    @ViewBuilder private var home: some View {
        let history = shownHistory(historyManager)
        let insight = shownInsights(historyManager, historyOn: historyEnabled)   // cached: computed once per change, not per redraw
        let stats: Insights.Stats? = { if case .stats(let value)? = insight { return value }; return nil }()
        let words = stats?.words ?? 0
        let days = stats?.currentStreak ?? 0
        let busy = session.state == .dictating || session.state == .processing
        ScrollView {
            VStack(spacing: 18) {
                if let error = historyManager.error { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
                if let error = session.lastError { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
                ListeningCard(session: session)
                if !busy {   // one recording at a time, whoever started it: its controls are in the card above
                    Button { dictating = true } label: {
                        VStack(spacing: 6) {
                            MicIllustration().padding(18).frame(width: 150, height: 150)
                                .background(Palette.card, in: Circle()).overlay(Circle().strokeBorder(Palette.line))
                                .shadow(color: Palette.blue.opacity(0.2), radius: 12, y: 6)
                            Text("Tap to talk").font(Fonts.body(14)).foregroundStyle(Palette.muted)
                        }
                    }.buttonStyle(.plain).accessibilityLabel("Tap to talk").accessibilityIdentifier("talk")
                    if !session.recoverable.isEmpty {
                        Button { showingRecordings = true } label: {
                            HStack(spacing: 6) {
                                Text(RecordingsWording.line(session.recoverable, notInHistory: session.notInHistory)).font(Fonts.body(14)).multilineTextAlignment(.center)
                                Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
                            }.foregroundStyle(Palette.muted).frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("recordingsWithoutText")
                    }
                }
                if insight == nil {
                    EmptyView()   // the first read is still running off the main thread
                } else if let stats {
                    HStack(spacing: 8) {
                        stat(stats.dictations.formatted(), "dictations"); stat(words.formatted(), "words dictated"); stat("\(days) \(days == 1 ? "day" : "days")", "current streak")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(historyEnabled ? "Nothing to count" : "History is off").font(Fonts.title(24))
                        Text(historyEnabled ? "Insights counts only what History still has." : "Turn on History in Settings to see counts.").font(Fonts.body(13)).foregroundStyle(Palette.muted)
                    }.foregroundStyle(Palette.ink).padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Palette.pane, in: RoundedRectangle(cornerRadius: 12)).accessibilityElement(children: .combine)
                }
                VStack(spacing: 8) {
                    if history.isEmpty && historyManager.error == nil && (historyManager.loaded || AppEnv.uitest) { Text("Nothing yet. Your dictations appear here and in History.").font(Fonts.body(14)).foregroundStyle(Palette.muted).frame(maxWidth: .infinity, alignment: .leading) }
                    ForEach(history.prefix(3)) { r in entry(r) }
                }
            }.padding(20)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: session.state)
        }
        .background(Palette.ground.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $showingRecordings) { RecordingsView(session: session) }
        .onAppear { if !AppEnv.uitest { historyManager.refresh() } }
        .onChange(of: historyEnabled) { if !AppEnv.uitest { historyManager.refresh() } }
        .fullScreenCover(isPresented: $dictating) { DictationView() }
    }
    private func stat(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(big).font(Fonts.title(24)).minimumScaleFactor(0.6).lineLimit(1)
            Text(small).font(Fonts.body(11)).foregroundStyle(Palette.muted)
        }.foregroundStyle(Palette.ink).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.pane, in: RoundedRectangle(cornerRadius: 12)).accessibilityElement(children: .combine)
    }
    private func entry(_ r: DictationResult) -> some View {
        Button { copy(r.cleaned) } label: {
            HStack(alignment: .top) {
                Text(r.cleaned).font(Fonts.body(14)).lineLimit(2).foregroundStyle(Palette.ink).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text("Copy").font(Fonts.body(12)).foregroundStyle(Palette.blue)
            }.row()
        }.buttonStyle(.plain).accessibilityHint("Copies this text")
    }
}

enum RecordingsWording {
    static func line(_ count: Int) -> String { "\(count) \(count == 1 ? "recording" : "recordings") without text" }
    /// Home's one line. A dictation missing from History did give its text, so it is never counted as without text.
    static func line(_ recordings: [UUID], notInHistory: Set<UUID>) -> String {
        let missing = recordings.filter(notInHistory.contains).count, withoutText = recordings.count - missing
        if missing == 0 { return line(withoutText) }
        if withoutText == 0 { return "\(missing) \(missing == 1 ? "dictation" : "dictations") not in History" }
        return line(withoutText) + ", \(missing) not in History"
    }
    static func detail(_ r: SavedRecording) -> String {
        length(r.seconds) + (r.incomplete ? ", incomplete" : "") + (r.notInHistory ? ", not in History" : "")
    }
    static func length(_ seconds: Double) -> String {
        seconds < 1 ? "Under 1 second" : Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    }
}

/// The recordings behind Home's one line. Recover goes back to Home, which shows the progress, the text or the error.
private struct RecordingsView: View {
    @ObservedObject var session: ListeningSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let busy = session.state == .dictating || session.state == .processing
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Header(session.notInHistory.isEmpty ? "Recordings without text" : "Recordings").padding(.bottom, 12)
                ForEach(session.savedRecordings()) { recording in
                    let time = recording.at.formatted(date: .abbreviated, time: .shortened)
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(time).font(Fonts.body(16)).foregroundStyle(Palette.ink)
                            Text(RecordingsWording.detail(recording)).font(Fonts.body(13)).foregroundStyle(Palette.muted)
                        }.accessibilityElement(children: .combine).accessibilityIdentifier("recording")
                        HStack(spacing: 24) {
                            Button("Recover") { session.retryRecording(recording.id); dismiss() }
                                .foregroundStyle(Palette.blue).frame(minWidth: 44, minHeight: 44).accessibilityLabel("Recover \(time)").accessibilityIdentifier("recover")
                            Button("Discard", role: .destructive) { session.discardRecording(recording.id) }
                                .foregroundStyle(Palette.muted).frame(minWidth: 44, minHeight: 44).accessibilityLabel("Discard \(time)").accessibilityIdentifier("discard")
                        }.font(Fonts.body(15, .semibold)).lineLimit(1).minimumScaleFactor(0.6).disabled(busy).opacity(busy ? 0.4 : 1)
                    }.ruledRow()
                }
            }.padding(.horizontal, 20).padding(.bottom, 24)
        }
        .background(Palette.ground.ignoresSafeArea()).navigationBarTitleDisplayMode(.inline)
        .onChange(of: session.recoverable.isEmpty) { _, empty in if empty { dismiss() } }
    }
}

/// Background-ready state on Home: what the keyboard can rely on and the controls to start or stop it here.
/// No countdown: a ticking timer read as if Murmur were recording. Nothing is recorded until a tap.
private struct ListeningCard: View {
    @ObservedObject var session: ListeningSession
    @ObservedObject private var speech = SpeechModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Circle().fill(session.state == .off ? Palette.muted : Palette.blue).frame(width: 10, height: 10).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Fonts.body(16, .semibold)).foregroundStyle(Palette.ink)
                    Text(detail).font(Fonts.body(13)).foregroundStyle(Palette.muted).monospacedDigit()
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("listeningState")
                Spacer(minLength: 8)
                switch session.state {
                case .off:
                    Button("Turn on") { AudioLog.add("home: turn on tapped"); Task { await session.startListening() } }
                        .font(Fonts.body(15, .semibold)).foregroundStyle(Palette.blue).frame(minHeight: 44).accessibilityLabel("Turn on, stay ready in the background").accessibilityIdentifier("startListening")
                case .listening:
                    Button("Stop") { AudioLog.add("home: stop tapped"); session.stopStayingReady() }
                        .font(Fonts.body(15, .semibold)).foregroundStyle(Palette.blue).frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Stop staying ready").accessibilityIdentifier("stopListening")
                case .dictating, .processing: EmptyView()
                }
            }
            // A recording is shown and controlled here whoever started it: the Control Center control, the Live
            // Activity, the keyboard or "Tap to talk".
            if session.state == .dictating {
                HStack(spacing: 12) {
                    Button("Cancel") {
                        AudioLog.add("home: cancel tapped (session \(session.state))")
                        session.cancelDictation()
                    }
                    .font(Fonts.body(15, .semibold)).foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.6).frame(minWidth: 64, minHeight: 44)
                    .accessibilityLabel("Cancel recording").accessibilityIdentifier("cancelRecording")
                    Spacer(minLength: 8)
                    Button("Finish") {
                        AudioLog.add("home: finish tapped (session \(session.state))")
                        session.finishDictation()
                    }
                    .font(Fonts.body(15, .semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .background(Palette.blue, in: Capsule())
                    .accessibilityLabel("Finish recording").accessibilityIdentifier("finishRecording")
                }
            }
        }.row()
    }
    private var title: String { ReadyWording.homeTitle(state: session.state, interrupted: session.interrupted, speech: speech.state) }
    private var detail: String { ReadyWording.homeDetail(state: session.state, interrupted: session.interrupted, speech: speech.state) }
}

struct HistoryView: View {
    @State private var copied: UUID?
    @State private var editing: DictationResult?
    @State private var editText = ""
    @State private var saving = false
    @ObservedObject private var dictionary = PhoneDictionary.shared
    @ObservedObject private var historyManager = HistoryManager.shared
    var body: some View {
        let history = shownHistory(historyManager)
        NavigationStack {
            Screen("History", line: "Tap a transcript to copy it.") {
                if let error = historyManager.error { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted).padding(.bottom, 8) }
                if history.isEmpty && historyManager.error == nil && (historyManager.loaded || AppEnv.uitest) {
                    Text("Completed transcripts are saved here before they are inserted.").font(Fonts.body(15)).foregroundStyle(Palette.muted).ruledRow()
                }
                ForEach(history) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        Button { copy(r.cleaned); copied = r.id } label: {
                            Text(r.cleaned).font(Fonts.body(16)).foregroundStyle(Palette.ink).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain).accessibilityHint("Copies this text")
                        HStack(spacing: 16) {
                            Text(copied == r.id ? "Copied" : r.at.formatted(date: .abbreviated, time: .shortened)).font(Fonts.body(13)).foregroundStyle(copied == r.id ? Palette.blue : Palette.muted)
                            Spacer()
                            Button("Edit") { editing = r; editText = r.cleaned }.font(Fonts.body(14, .medium)).foregroundStyle(Palette.blue).frame(minHeight: 44)
                            Button { historyManager.delete(ids: [r.id]) } label: { Image(systemName: "trash").frame(minWidth: 44, minHeight: 44) }
                                .foregroundStyle(Palette.muted).accessibilityLabel("Delete")
                        }
                    }.ruledRow()
                }
            }
        }.onAppear { if !AppEnv.uitest { historyManager.refresh() } }
        .sheet(item: $editing) { item in
            NavigationStack {
                VStack {
                    if let error = historyManager.error { Text(error).foregroundStyle(.red).padding() }
                    TextEditor(text: $editText).font(Fonts.body(16)).padding()
                }.background(Palette.ground).navigationTitle("Edit transcript").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } }
                        ToolbarItem(placement: .confirmationAction) { Button("Save") {
                            var updated = item; updated.cleaned = editText
                            let edited = editText
                            saving = true
                            Task {
                                defer { saving = false }
                                guard await historyManager.replace(updated) else { return }
                                dictionary.learnEdit(original: item.cleaned, edited: edited)
                                editing = nil
                            }
                        }.disabled(saving) }
                    }
            }
        }
    }
}

struct DictionaryView: View {
    @ObservedObject private var dictionary = PhoneDictionary.shared
    @State private var preferred = ""
    @State private var variants = ""
    @FocusState private var focused: Bool
    @State private var editingID: UUID?
    @State private var editPreferred = ""
    @State private var editVariants = ""
    private var blank: Bool { preferred.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var body: some View {
        NavigationStack {
            Screen("Dictionary", line: "Names and terms Murmur should spell correctly.") {
                VStack(spacing: 8) {
                    TextField("", text: $preferred, prompt: Text("Preferred spelling").foregroundColor(Palette.muted)).inputField().focused($focused)
                        .accessibilityLabel("Preferred spelling").textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("", text: $variants, prompt: Text("Heard as (optional)").foregroundColor(Palette.muted)).inputField().focused($focused)
                        .accessibilityLabel("Heard as, optional, comma-separated").textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Add") { focused = false; dictionary.add(preferred, variants: variants); if dictionary.error == nil { preferred = ""; variants = "" } }
                        .buttonStyle(PillButton(kind: .blue)).disabled(blank).accessibilityIdentifier("addEntry")
                }.padding(.bottom, 16)
                if let error = dictionary.error { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted).padding(.bottom, 8) }
                if dictionary.entries.isEmpty { Text("No words yet. Add names and jargon Murmur gets wrong.").font(Fonts.body(15)).foregroundStyle(Palette.muted).ruledRow() }
                ForEach(dictionary.entries) { entry in
                    if editingID == entry.id { editRow(entry) } else { row(entry) }
                }
            }
        }
    }
    private func row(_ entry: DictionaryEntry) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.preferred).font(Fonts.body(16, .semibold)).foregroundStyle(Palette.ink)
                if !entry.variants.isEmpty { Text("Heard as " + entry.variants.joined(separator: ", ")).font(Fonts.body(13)).foregroundStyle(Palette.muted) }
            }
            Spacer(minLength: 8)
            Button("Edit") { editPreferred = entry.preferred; editVariants = entry.variants.joined(separator: ", "); editingID = entry.id }
                .font(Fonts.body(14, .medium)).foregroundStyle(Palette.blue).frame(minHeight: 44).accessibilityLabel("Edit \(entry.preferred)")
            Button { dictionary.delete([entry.id]) } label: { Image(systemName: "trash").frame(minWidth: 44, minHeight: 44) }
                .foregroundStyle(Palette.muted).accessibilityLabel("Delete \(entry.preferred)")
        }.ruledRow()
    }
    private func editRow(_ entry: DictionaryEntry) -> some View {
        VStack(spacing: 8) {
            TextField("", text: $editPreferred, prompt: Text("Preferred spelling").foregroundColor(Palette.muted)).inputField().textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("", text: $editVariants, prompt: Text("Heard as (optional)").foregroundColor(Palette.muted)).inputField().textInputAutocapitalization(.never).autocorrectionDisabled()
            HStack {
                Button("Cancel") { editingID = nil }.font(Fonts.body(15)).foregroundStyle(Palette.muted).frame(minHeight: 44)
                Spacer()
                Button("Save") {
                    // The store has no update call: add the new spelling first so a failure keeps the old entry.
                    dictionary.add(editPreferred, variants: editVariants)
                    if dictionary.error == nil { dictionary.delete([entry.id]); editingID = nil }
                }.font(Fonts.body(15, .semibold)).foregroundStyle(Palette.blue).frame(minHeight: 44).disabled(editPreferred.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.ruledRow()
    }
}

enum SettingsCopy {
    /// Must stay true: the microphone is open (iOS shows the orange dot) and only a 0.5 s pre-roll is kept, in memory.
    static let stayReadyNote = "While Murmur is ready, the microphone stays open and iOS shows the orange dot. Only the last half second is kept, in memory, and nothing is recorded until you tap the record button. Staying ready uses some extra battery, so a shorter time or Off saves it."
}

struct SettingsView: View {
    @ObservedObject private var voice = VoicePreference.shared
    @AppStorage("keepListeningMinutes") private var keep = 15
    @AppStorage(ColdStartFeature.defaultsKey, store: ColdStartFeature.groupDefaults) private var coldStartControl = false
    @State private var confirmClear = false
    @AppStorage("historyEnabled") private var historyEnabled = true
    @AppStorage("historyRetention") private var historyRetention = PhoneHistoryRetention.thirtyDays.rawValue
    @ObservedObject private var models = ModelStore.shared
    @ObservedObject private var speech = SpeechModel.shared
    @State private var kb = KeyboardFlags()
    @State private var modelRev = 0
    @State private var modelError: String?
    private var style: Style { voice.style }
    private var speechValue: String {
        if AppEnv.uitest { return "Ready, 0.5 GB" }
        switch speech.state {
        case .notDownloaded: return "Not downloaded"
        case .downloading(let p): return "\(Int(((p ?? 0) * 100).rounded()))%"
        case .preparing: return "Preparing…"
        case .ready: return "Ready, 0.5 GB"
        case .unloaded: return "Reloads on next use"
        case .failed: return "Stopped"
        }
    }
    private var speechCanRetry: Bool {
        if AppEnv.uitest { return false }
        switch speech.state {
        case .failed, .notDownloaded: return true
        case .downloading, .preparing, .ready, .unloaded: return false
        }
    }
    private var keepLabel: String { keep == 0 ? "Off" : keep < 0 ? "Until I turn it off" : "\(keep) minutes" }
    private var retentionLabel: String { PhoneHistoryRetention(rawValue: historyRetention)?.label ?? "" }
    private var keyboardValue: String { !kb.seen ? "Not added" : kb.fullAccess ? "On" : "Full Access off" }
    private var cleanupSupported: Bool { CleanupModelSupport.isSupported }
    private var cleanupReady: Bool { _ = modelRev; return cleanupSupported && (AppEnv.uitest || models.localURL(.murmurCleanupQ8) != nil) }
    var body: some View {
        NavigationStack {
            Screen("Settings") {
                if cleanupSupported {
                    Menu {
                        Picker("Cleanup style", selection: styleBinding) { ForEach(Style.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) } }
                    } label: { SettingRow(label: "Cleanup style", value: style.label, chevron: "chevron.up.chevron.down") }.ruledRow()
                    Text(style.help).font(Fonts.body(13)).foregroundStyle(Palette.muted).ruledRow()
                } else {
                    // This iPhone cannot run the cleanup model: Tidy is the only style, and the row says why.
                    SettingRow(label: "Cleanup style", value: Style.tidy.label, chevron: nil).ruledRow()
                    Text(GuideText.tidyOnlyDevice).font(Fonts.body(13)).foregroundStyle(Palette.muted).ruledRow().accessibilityIdentifier("cleanupStyleNote")
                }
                Menu {
                    Picker("Stay ready for", selection: $keep) { Text("Off").tag(0); Text("5 minutes").tag(5); Text("15 minutes").tag(15); Text("Until I turn it off").tag(-1) }
                } label: { SettingRow(label: "Stay ready for", value: keepLabel, chevron: "chevron.up.chevron.down") }.ruledRow()
                    .onChange(of: keep) { _, _ in ListeningSession.shared.applyKeepListening() }   // a running session takes the new limit now
                Text(SettingsCopy.stayReadyNote).font(Fonts.body(13)).foregroundStyle(Palette.muted).ruledRow()
                Button { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } } label: {
                    SettingRow(label: "Keyboard", value: keyboardValue)
                }.buttonStyle(.plain).ruledRow().accessibilityHint(keyboardValue == "On" ? "" : "Opens Settings to add the keyboard and allow Full Access")
                HStack(spacing: 0) {
                    SettingRow(label: "Action Button", value: "Set up", chevron: nil)
                    InfoButton(text: "Settings, then Action Button, then Shortcut. Choose Murmur and Start dictation.")
                }.ruledRow()
                HStack(spacing: 0) {
                    Toggle("Control Center recording", isOn: $coldStartControl).font(Fonts.body(16)).foregroundStyle(Palette.ink).tint(Palette.blue)
                    InfoButton(text: "Prototype, off by default. Adds a Murmur Recording toggle that starts recording without opening the app and stays on while recording; tap it again to finish and deliver the text. Turn this on first, then add Murmur Recording in Control Center, or set Action Button to Controls, then Murmur Recording. The keyboard asks before inserting.")
                }.ruledRow()
                    .onChange(of: coldStartControl) { _, on in
                        ColdStartFeature.setEnabled(on)
                        ColdStartController.refreshControls()
                    }
                HStack(spacing: 0) {
                    Toggle("Save on this iPhone", isOn: $historyEnabled).font(Fonts.body(16)).foregroundStyle(Palette.ink).tint(Palette.blue)
                    if !historyEnabled { InfoButton(text: "New history stays in memory until Murmur quits. Existing history stays saved. Pending keyboard text and recovery audio may be saved until delivered.") }
                }.ruledRow()
                if historyEnabled {
                    Menu {
                        Picker("Keep history for", selection: $historyRetention) { ForEach(PhoneHistoryRetention.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) } }
                    } label: { SettingRow(label: "Keep history for", value: retentionLabel, chevron: "chevron.up.chevron.down") }.ruledRow()
                }
                if speechCanRetry {
                    Menu {
                        Button("Download again") { Task { try? await speech.retryDownload() } }   // a failure shows as "Stopped"
                    } label: { SettingRow(label: "Speech model", value: speechValue, chevron: "chevron.up.chevron.down") }.ruledRow()
                } else {
                    SettingRow(label: "Speech model", value: speechValue, chevron: nil).ruledRow()
                }
                if cleanupSupported {
                    Menu {
                        Button("Download again") { redownload() }
                        if cleanupReady { Button("Delete", role: .destructive) { models.delete(.murmurCleanupQ8); modelRev += 1 } }
                    } label: {
                        SettingRow(label: "Cleanup model", value: models.progress[.murmurCleanupQ8].map { "\(Int($0 * 100))%" } ?? (cleanupReady ? "Ready, 1.25 GB" : "Not downloaded"), chevron: "chevron.up.chevron.down")
                    }.ruledRow()
                    if let modelError { Text(modelError).font(Fonts.body(13)).foregroundStyle(Palette.muted).ruledRow() }
                } else {
                    SettingRow(label: "Cleanup model", value: "Not available on this iPhone", chevron: nil).ruledRow()
                }
                NavigationLink { BenchmarkView() } label: { SettingRow(label: "Diagnostics", value: "") }.buttonStyle(.plain).accessibilityLabel("Diagnostics").ruledRow()
                // Its own section, set apart from the rows above, so a mis-tap near "Keep history for" cannot reach it.
                Button(role: .destructive) { confirmClear = true } label: { Text("Clear History").font(Fonts.body(16)).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
                    .padding(.top, 26).padding(.vertical, 10).frame(minHeight: 48)
                Rule()
            }
            .confirmationDialog("Clear all History?", isPresented: $confirmClear) {
                Button("Clear History", role: .destructive) { HistoryManager.shared.clear() }
            }
        }
        .onAppear { refreshKeyboard(); voice.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in refreshKeyboard(); voice.refresh() }
    }
    /// Only a pick in the style menu runs `select`, which persists the style to the shared session.
    private var styleBinding: Binding<String> {
        Binding(get: { style.rawValue }, set: { v in
            _ = voice.select(Style.stored(v))
        })
    }
    private func refreshKeyboard() {
        if AppEnv.uitest { kb = KeyboardFlags(seen: true, fullAccess: true); return }
        kb = (try? JSONDecoder().decode(KeyboardFlags.self, from: Data(contentsOf: SharedStore().dir.appendingPathComponent("keyboard.json")))) ?? KeyboardFlags()
    }
    private func redownload() {
        guard cleanupSupported, !AppEnv.uitest else { return }
        modelError = nil
        Task { @MainActor in
            do { try await models.download(.murmurCleanupQ8) } catch { modelError = error.localizedDescription }
            modelRev += 1
        }
    }
}

/// After the keyboard opens Murmur. iOS gives apps no way to send the user back, so this shows the way:
/// the top-left back control (the "◀ <app>" breadcrumb), or a swipe from the bottom edge.
private struct GoBackView: View {
    @ObservedObject private var session = ListeningSession.shared
    @ObservedObject private var speech = SpeechModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var slide = false
    var body: some View {
        let recording = session.state == .dictating
        VStack(alignment: .leading, spacing: 10) {
            // The text scrolls at large text sizes; the buttons stay pinned below it.
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    // Points at the system's back control at the top left, in its own row so it never covers the text or
                    // the buttons at any text size. It slides left only, on one line; with Reduce Motion it stays still.
                    Image(systemName: "arrow.left").font(.system(size: 30, weight: .semibold)).foregroundStyle(Palette.blue)
                        .offset(x: reduceMotion || slide ? 0 : 36)
                        .opacity(reduceMotion ? 1 : (slide ? 1 : 0.35))
                        .frame(height: 44)
                        .accessibilityHidden(true)
                    Text(ReadyWording.goBackTitle(recording: recording, speech: speech.state)).font(Fonts.title(34)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                    Text(ReadyWording.goBackBody(recording: recording, speech: speech.state)).font(Fonts.body(17)).foregroundStyle(Palette.muted)
                    Text("You can also swipe right along the bottom edge.").font(Fonts.body(15)).foregroundStyle(Palette.muted)
                    if let error = session.lastError { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            if recording {
                // Same path as the keyboard's Finish: the session delivers the result once to the go-back request, which the
                // keyboard adopts (asking first) when the user returns to their field.
                Button("Stop") { session.finishDictation() }.buttonStyle(PillButton(kind: .blue)).accessibilityLabel("Stop recording")
                Button("Cancel recording") { session.cancelDictation() }.font(Fonts.body(15)).foregroundStyle(Palette.blue).frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Button("Start recording now") { Task { await session.beginForKeyboard() } }.buttonStyle(PillButton(kind: .blue))
                Button("Stay in Murmur") { session.cameFromKeyboard = false }.font(Fonts.body(15)).foregroundStyle(Palette.blue).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(20).background(Palette.ground.ignoresSafeArea())
        .onAppear { if !reduceMotion { withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { slide = true } } }
        .onChange(of: scenePhase) { _, phase in if phase == .background, session.state != .dictating { session.cameFromKeyboard = false } }
        .onChange(of: session.state) { _, state in if state == .processing || state == .off { session.cameFromKeyboard = false } }
    }
}
