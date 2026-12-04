import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            Tab("Home", systemImage: "house") { HomeView() }
            Tab("History", systemImage: "clock") { HistoryView() }
            Tab("Dictionary", systemImage: "character.book.closed") { DictionaryView() }
            Tab("Settings", systemImage: "gearshape") { SettingsView() }
        }
    }
}

/// Synthetic entries for UI tests; real History comes from SharedStore.
enum Fixtures {
    static let history: [DictationResult] = GuideText.uses.map { DictationResult(raw: $0.samples[0], cleaned: $0.samples[2], style: .polish) }
}

@MainActor func loadHistory() -> [DictationResult] { AppEnv.uitest ? Fixtures.history : HistoryManager.shared.load() }

private func copy(_ text: String) { UIPasteboard.general.string = text }

struct HomeView: View {
    @State private var history: [DictationResult] = []
    @State private var dictating = false
    @AppStorage("historyEnabled") private var historyEnabled = true
    @ObservedObject private var session = ListeningSession.shared
    @ObservedObject private var historyManager = HistoryManager.shared
    var body: some View {
        let items = history.map { InsightsItem(recordedAt: $0.at, rawText: $0.raw, finalText: $0.cleaned, seconds: nil, app: nil) }
        let insight = Insights.compute(items, historyOn: historyEnabled, now: Date(), calendar: .current)
        let stats: Insights.Stats? = { if case .stats(let value) = insight { return value }; return nil }()
        let words = stats?.words ?? 0
        let days = stats?.currentStreak ?? 0
        ScrollView {
            VStack(spacing: 18) {
                if let error = historyManager.error { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
                if let error = session.lastError { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
                ForEach(session.recoverable, id: \.self) { id in
                    HStack {
                        Text(session.isRecordingIncomplete(id) ? "Incomplete recording" : "Saved recording").font(Fonts.body(14))
                        Spacer()
                        Button("Recover") { session.retryRecording(id) }
                        Button("Discard", role: .destructive) { session.discardRecording(id) }
                    }.row().disabled(session.state == .dictating || session.state == .processing)
                }
                Button { dictating = true } label: {
                    VStack(spacing: 6) {
                        MicIllustration().padding(18).frame(width: 150, height: 150)
                            .background(Palette.card, in: Circle()).overlay(Circle().strokeBorder(Palette.line))
                            .shadow(color: Palette.blue.opacity(0.2), radius: 12, y: 6)
                        Text("Tap to talk").font(Fonts.body(14)).foregroundStyle(Palette.muted)
                    }
                }.buttonStyle(.plain).accessibilityLabel("Tap to talk").accessibilityIdentifier("talk")
                HStack(spacing: 8) {
                    stat("—", "typing saved"); stat(words.formatted(), "words"); stat("\(days) \(days == 1 ? "day" : "days")", "in a row")
                }
                VStack(spacing: 8) {
                    if history.isEmpty && historyManager.error == nil { Text("Nothing yet. Your dictations appear here and in History.").font(Fonts.body(14)).foregroundStyle(Palette.muted).frame(maxWidth: .infinity, alignment: .leading) }
                    ForEach(history.prefix(3)) { r in entry(r) }
                }
            }.padding(20)
        }
        .background(Palette.ground.ignoresSafeArea())
        .onAppear { history = loadHistory() }
        .fullScreenCover(isPresented: $dictating, onDismiss: { history = loadHistory() }) { DictationView() }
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

struct HistoryView: View {
    @State private var history: [DictationResult] = []
    @State private var copied: UUID?
    @State private var editing: DictationResult?
    @State private var editText = ""
    @ObservedObject private var dictionary = PhoneDictionary.shared
    @ObservedObject private var historyManager = HistoryManager.shared
    var body: some View {
        NavigationStack {
            List {
                if let error = historyManager.error { Text(error).foregroundStyle(.red) }
                ForEach(history) { r in
                    Button { copy(r.cleaned); copied = r.id } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.cleaned).font(Fonts.body(15)).foregroundStyle(Palette.ink)
                            Text(copied == r.id ? "Copied" : r.at.formatted(date: .abbreviated, time: .shortened)).font(Fonts.body(12)).foregroundStyle(copied == r.id ? Palette.blue : Palette.muted)
                        }
                    }.contextMenu { Button("Edit") { editing = r; editText = r.cleaned } }.listRowBackground(Palette.card)
                }.onDelete { idx in
                    let ids = Set(idx.map { history[$0].id }); HistoryManager.shared.delete(ids: ids); history = loadHistory()
                }
            }
            .scrollContentBackground(.hidden).background(Palette.ground)
            .overlay { if history.isEmpty && historyManager.error == nil { VStack(spacing: 8) { Text("Your dictation appears here").font(Fonts.body(20, .semibold)); Text("Completed transcripts are saved here before they are inserted.").font(Fonts.body(14)).foregroundStyle(Palette.muted) }.multilineTextAlignment(.center).padding() } }
            .navigationTitle("History").toolbarTitleDisplayMode(.large)
        }.onAppear { history = loadHistory() }
        .sheet(item: $editing) { item in
            NavigationStack {
                VStack {
                    if let error = historyManager.error { Text(error).foregroundStyle(.red).padding() }
                    TextEditor(text: $editText).padding()
                }.navigationTitle("Edit transcript")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } }
                        ToolbarItem(placement: .confirmationAction) { Button("Save") {
                            var updated = item; updated.cleaned = editText
                            guard HistoryManager.shared.replace(updated) else { return }
                            dictionary.learnEdit(original: item.cleaned, edited: editText)
                            history = loadHistory(); editing = nil
                        } }
                    }
            }
        }
    }
}

struct DictionaryView: View {
    @ObservedObject private var dictionary = PhoneDictionary.shared
    @State private var preferred = ""
    @State private var variants = ""
    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("", text: $preferred, prompt: Text("Preferred spelling").foregroundColor(Palette.muted)).accessibilityLabel("Preferred spelling").textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("", text: $variants, prompt: Text("Heard as (optional, comma-separated)").foregroundColor(Palette.muted)).accessibilityLabel("Heard as, optional").textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Add") { dictionary.add(preferred, variants: variants); if dictionary.error == nil { preferred = ""; variants = "" } }
                        .disabled(preferred.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: { Text("Add names and terms you want Murmur to spell correctly.") }
                if let error = dictionary.error { Text(error).foregroundStyle(.red) }
                Section {
                    if dictionary.entries.isEmpty { Text("No dictionary entries yet.").foregroundStyle(Palette.muted) }
                    ForEach(dictionary.entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.preferred)
                            if !entry.variants.isEmpty { Text("Heard as: " + entry.variants.joined(separator: ", ")).font(Fonts.body(13)).foregroundStyle(Palette.muted) }
                        }
                    }.onDelete { offsets in dictionary.delete(Set(offsets.map { dictionary.entries[$0].id })) }
                }
            }.font(Fonts.body(16)).scrollContentBackground(.hidden).background(Palette.ground)
                .navigationTitle("Dictionary").toolbarTitleDisplayMode(.large)
        }
    }
}

struct SettingsView: View {
    @AppStorage("style") private var styleRaw = Style.polish.rawValue
    @AppStorage("keepListeningMinutes") private var keep = 5
    @State private var confirmClear = false
    @AppStorage("historyEnabled") private var historyEnabled = true
    @AppStorage("historyRetention") private var historyRetention = PhoneHistoryRetention.thirtyDays.rawValue
    var body: some View {
        NavigationStack {
            Form {
                Picker("Voice", selection: $styleRaw) {
                    ForEach(Array(zip(Style.allCases, GuideText.tone)), id: \.0.rawValue) { Text($0.1).tag($0.0.rawValue) }
                }.onChange(of: styleRaw) { _, v in
                    // The keyboard reads the style from the shared session state.
                    if !AppEnv.uitest { var s = SharedStore().session; s.style = Style(rawValue: v) ?? .polish; SharedStore().session = s }
                }
                Picker("Keep listening for", selection: $keep) {
                    Text("Off").tag(0); Text("5 minutes").tag(5); Text("15 minutes").tag(15); Text("60 minutes").tag(60)
                }
                Section("Transcript history") {
                    Toggle("Save on this iPhone", isOn: $historyEnabled)
                    Text(historyEnabled ? "Saved on this iPhone only." : "New history stays in memory until Murmur quits. Existing history stays saved. Pending keyboard text and recovery audio may be saved until delivered.").font(Fonts.body(13)).foregroundStyle(Palette.muted)
                    if historyEnabled {
                        Picker("Keep history for", selection: $historyRetention) {
                            ForEach(PhoneHistoryRetention.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                        }
                    }
                }
                NavigationLink("Diagnostics") { BenchmarkView() }
                Button("Clear History", role: .destructive) { confirmClear = true }
            }
            .font(Fonts.body(16)).scrollContentBackground(.hidden).background(Palette.ground)
            .navigationTitle("Settings").toolbarTitleDisplayMode(.large)
            .confirmationDialog("Clear all History?", isPresented: $confirmClear) {
                Button("Clear History", role: .destructive) { HistoryManager.shared.clear() }
            }
        }
    }
}
