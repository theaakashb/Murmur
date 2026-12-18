import AppKit
import AVFoundation
import Combine
import SwiftUI

// The four-page welcome guide: what you would rather say, your first words, your voice, and your first app.

enum GuideModel: Equatable { case idle, ready, downloading(Int?), failed(Int?), cancelled }
enum GuideSheet: String, Identifiable { case terms, licences, sources; var id: String { rawValue } }
enum GuidePerm { case idle, wait, ok }
enum GuideReal { case idle, wait, done }

extension GuideState {
    /// The sample sentence: Murmur's text, shown as if heard. Touches no controller, History or Insights.
    mutating func takeSample(_ use: GuideText.Use) {
        heard = true; sample = true; cheer = false; listening = false; notice = nil
        text = use.samples[0]; seconds = use.secs
        previewGen += 1
    }
}

/// Everything the guide shows that is not saved. The optional fields stand in for live state in the UI fixtures.
struct GuideState {
    var page = WelcomeGuide.Page.uses
    var progress = WelcomeGuide.Progress()
    var heard = false, sample = false, listening = false, cheer = false, fresh = false
    /// Words of the first dictation shown so far while they land one at a time; nil once all are.
    var typed: Int?
    /// The first dictation's final text and measured recording length.
    var text = "", seconds = 0.0
    var tries = 0
    /// The first dictation was slow and a second try is coached; fixed when the words land, so editing your typing speed cannot flip it.
    var coaching = false
    var notice: String?
    var tip: String?
    var app: String?
    var style: CleanupStyle?
    var previews: [CleanupStyle: String] = [:]
    /// The user's own previews came out the same, so the styles' list shows the sample sentence instead.
    var previewsSame = false
    /// The sample sentence as each style writes it, loaded like the user's own when theirs came out the same.
    var samplePreviews: [CleanupStyle: String] = [:]
    var real = GuideReal.idle
    var requested: Set<Permission> = []
    /// Installed apps for the last page's chips; nil until the page has looked. Never saved.
    var detected: [String]?
    /// Fixtures: the burst frozen at this point (0 to 1), and reduced motion forced on.
    var burstT: Double?, calm = false
    /// Fixtures: a sheet already open.
    var sheet: GuideSheet?
    /// The cleanup provider could not preview the sentence (no key, offline, model missing).
    var previewFailed = false
    /// Bumped whenever the previews are cleared, so a pass still in flight for the old sentence or picks is dropped when it returns.
    var previewGen = 0
    /// Forgets the last sentence's previews and drops any pass still in flight.
    mutating func clearPreviews() {
        previewGen += 1; previews = [:]; samplePreviews = [:]; previewsSame = false; previewFailed = false
    }
    /// Fixtures: whether "Open <app>" would launch the chosen app on this Mac.
    var opens: Bool?
    var micDenied: Bool?, model: GuideModel?, ax: GuidePerm?, im: GuidePerm?, cleanup: GuideModel?, styles: [CleanupStyle]?
}

extension AppController {
    /// Murmur's two background models as the guide's left pane shows them.
    fileprivate func guideModel(_ slot: ModelSlot) -> GuideModel {
        let percent = slot.row.progress.map { Int(($0 * 100).rounded()) }
        if case .failed(.cancelled) = slot.status { return .cancelled }
        return slot.row.isReady ? .ready : slot.row.isWorking ? .downloading(percent) : slot.row.actions.contains(.retry) ? .failed(percent) : .idle
    }
}

struct WelcomeGuideView: View {
    @ObservedObject var controller: AppController
    let close: () -> Void
    var changeLanguage: () -> Void = {}
    @State private var s: GuideState
    @State private var burst: (count: Int, seed: Int, t: Double)?
    @State private var cheering = false
    @State private var grown = false
    @State private var baseline: String?
    @State private var sheet: GuideSheet?
    @State private var awaiting = false
    private let fixed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var calm: Bool { reduceMotion || s.calm }
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(controller: AppController, close: @escaping () -> Void, changeLanguage: @escaping () -> Void = {}, fixture: GuideState? = nil) {
        self.controller = controller; self.close = close; self.changeLanguage = changeLanguage; fixed = fixture != nil
        var start = fixture ?? GuideState(page: WelcomeGuide.startPage(), progress: WelcomeGuide.progress())
        if fixture == nil {
            start.style = CleanupStyle.allCases.first { $0.label == start.progress.style }
            // A saved style that is not on offer now (the cleanup model is not ready) is cleared, not shown selected.
            start.style = GuideText.restoredStyle(start.style?.label, offered: controller.guideStyles.map(\.label)).flatMap { l in CleanupStyle.allCases.first { $0.label == l } }
            // What was dictated is never kept, so a guide reopened past page 2 continues on the sample sentence.
            if start.page.rawValue > WelcomeGuide.Page.firstWords.rawValue {
                let use = GuideText.use(start.progress.first ?? start.progress.uses.first)
                start.heard = true; start.sample = true; start.text = use.samples[0]; start.seconds = use.secs
            }
        }
        if start.progress.first == nil { start.progress.first = start.progress.uses.first }
        if start.app == nil { start.app = start.progress.app }
        _s = State(initialValue: start); _burst = State(initialValue: start.burstT.map { (18, 18, $0) }); _cheering = State(initialValue: start.burstT != nil); _sheet = State(initialValue: start.sheet); _grown = State(initialValue: fixture != nil)
    }

    // MARK: Derived

    private var use: GuideText.Use { GuideText.use(s.progress.first) }
    private var pace: GuidePace { GuidePace(text: s.text, seconds: s.seconds, ownWPM: s.progress.wpm) }
    private var win: Bool { pace.isWin(sample: s.sample) }
    private var tooShort: Bool { !pace.hasEnoughWords }
    private var coach: Bool { s.cheer && s.coaching }
    private var own: Bool { s.progress.wpm != nil }
    private var speech: GuideModel { s.model ?? (controller.transcriptionRoute != .local ? .ready : controller.guideModel(controller.requiredSpeechSlot)) }
    private var cleanup: GuideModel? { s.cleanup ?? (controller.cleanupModelUsable ? controller.guideModel(controller.localSlot) : nil) }
    private var styles: [CleanupStyle] { s.styles ?? controller.guideStyles }
    private var micDenied: Bool { s.micDenied ?? [.denied, .restricted].contains(permission()) }
    private func perm(_ p: Permission) -> GuidePerm {
        if let fixed = p == .accessibility ? s.ax : s.im { return fixed }
        let ok = p == .accessibility ? controller.accessibilityAuthorized : controller.inputMonitoringAuthorized
        return ok ? .ok : s.requested.contains(p) ? .wait : .idle
    }
    private var more: Bool { s.progress.more }
    private var voiced: Bool { s.listening || s.heard || s.page.rawValue > 1 }
    private var inked: Bool { s.heard || s.page.rawValue > 1 }
    private var apps: [String] { (s.detected ?? []) + [GuideText.anyApp] }
    private var named: Bool { s.app != nil && s.app != GuideText.anyApp }

    // MARK: Layout

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                leftPane.padding(24).frame(width: geometry.size.width * 5 / 12, alignment: .leading).frame(maxHeight: .infinity, alignment: .top)
                    .background(SetupPalette.pane)
                VStack(alignment: .leading, spacing: 0) {
                    ScrollView { page.frame(maxWidth: .infinity, alignment: .leading) }
                    footer
                }
                .padding(24).background(SetupPalette.ground)
            }
            .foregroundStyle(SetupPalette.ink).tint(SetupPalette.blue)
        }
        .sheet(item: fixed ? .constant(nil) : $sheet) { which in GuideSheetView(kind: which, controller: controller) }
        // A snapshot cannot capture a sheet's own window, so the UI fixtures show it inline.
        .overlay { if fixed, let which = sheet { GuideSheetView(kind: which, controller: controller).shadow(radius: 20) } }
        .onAppear {
            controller.setupShowing = true; if s.page == .everywhere { detectApps() }
            // A guide reopened after terms were accepted carries on with the downloads it had started.
            if !fixed, s.page != .uses { controller.startGuideDownloads(resumingCancelled: false) }
        }
        .onDisappear { controller.abandonSetupDictation(); controller.setupShowing = false; controller.setupResult = nil }
        .onChange(of: s.page) { WelcomeGuide.save(s.page) }
        .onChange(of: s.progress) { WelcomeGuide.save(s.progress) }
        .onChange(of: controller.setupResult) { if let result = controller.setupResult { land(result) } }
        .onChange(of: controller.phase) {
            guard !fixed else { return }
            if controller.phase != .listening { s.listening = false } else if s.page == .firstWords { s.listening = true }
            // Back to ready or an error with no result: say so instead of staying silent.
            if awaiting, controller.phase == .ready || controller.phase == .error {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if awaiting { awaiting = false; s.notice = GuideText.nothingHeard; announce(GuideText.nothingHeard) } }
            }
        }
        .onChange(of: controller.lastDictationText) {
            // A wipe or a deleted entry with the guide open: forget the words shown and their previews.
            if controller.lastDictationText == nil, !s.sample, s.heard { s.text = ""; s.clearPreviews(); if s.page == .firstWords { s.heard = false; s.cheer = false } }
            dictatedInApp()
        }
        .onReceive(poll) { _ in if s.page == .everywhere { controller.refreshPermissionsAndShortcut() } else { controller.refreshPermissions() }; tick() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in controller.refreshPermissionsAndShortcut() }
    }
    @State private var ticks = 0
    private func tick() { ticks += 1 }

    private func go(_ page: WelcomeGuide.Page) {
        s.page = page; s.tip = nil; burst = nil; s.fresh = false; awaiting = false
        if page == .everywhere { detectApps() }
        announce(page.title)
    }
    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    /// Looks only at which of the candidate apps are installed, on this Mac; nothing is sent, logged or saved.
    private func detectApps() {
        guard !fixed else { return }
        s.detected = GuideText.appChips(uses: s.progress.uses) { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    private func animate(_ body: @escaping () -> Void) { if calm { body() } else { withAnimation(.easeOut(duration: 0.9)) { body() } } }

    // MARK: Left pane

    private var leftPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(s.page.phase).font(WindowType.body(12, weight: .medium)).foregroundStyle(SetupPalette.muted)
            Text("murmur").font(WindowType.body(40, weight: .medium)).tracking(-1.6).padding(.top, 16)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(WelcomeGuide.Page.allCases, id: \.self) { page in
                    let current = page == s.page
                    Button { if page.rawValue <= s.page.rawValue { go(page) } } label: {
                        HStack(spacing: 12) {
                            Text("0\(page.rawValue + 1)").font(WindowType.body(13)).foregroundStyle(SetupPalette.muted)
                            Text(page.title).font(WindowType.body(14, weight: current ? .semibold : .regular))
                            Spacer()
                            if page.rawValue < s.page.rawValue { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(SetupPalette.blue).accessibilityLabel("Done") }
                        }
                        .frame(height: 40).contentShape(Rectangle())
                        .overlay(alignment: .bottom) { Rectangle().fill(current ? SetupPalette.blue : .clear).frame(height: 2) }
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
                }
            }.padding(.top, 28)
            Spacer(minLength: 8)
            drawing
            Spacer(minLength: 8)
            if s.page == .uses { termsLine.padding(.bottom, 12) }
            if let bytes = controller.guideBytes(speechPending: speech != .ready, cleanupPending: cleanup != nil && cleanup != .ready), bytes > 0 {
                Text(GuideText.sizeLine(ModelFacts.formatBytes(bytes))).font(WindowType.body(12)).foregroundStyle(SetupPalette.muted)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.bottom, 4)
            }
            HStack(alignment: .bottom, spacing: 16) {
                Mark(cheering: cheering, calm: calm).frame(width: 48, height: 48).accessibilityHidden(true)
                VStack(alignment: .trailing, spacing: 4) {
                    if speech != .idle { meter(GuideText.modelLine(percent: speech.percent, ready: speech == .ready, failed: speech.failed, cancelled: speech == .cancelled), speech) }
                    if let cleanup, cleanup != .idle { meter(GuideText.cleanupLine(percent: cleanup.percent, ready: cleanup == .ready, failed: cleanup.failed, cancelled: cleanup == .cancelled), cleanup) }
                }
            }
        }
    }
    private var termsLine: some View {
        var text = AttributedString(GuideText.termsAccept)
        for (word, link) in [(GuideText.termsLink, "terms"), (GuideText.licencesLink, "licences")] {
            if let range = text.range(of: word) { text[range].link = URL(string: "guide://\(link)"); text[range].underlineStyle = .single }
        }
        return Text(text).font(WindowType.body(12)).foregroundStyle(SetupPalette.muted).tint(SetupPalette.ink)
            .environment(\.openURL, OpenURLAction { url in sheet = GuideSheet(rawValue: url.host ?? ""); return .handled })
    }
    private func meter(_ text: String, _ state: GuideModel) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(text).font(WindowType.body(12)).foregroundStyle(SetupPalette.muted)
            Rectangle().fill(SetupPalette.ink.opacity(0.16)).frame(height: 2)
                .overlay(alignment: .leading) { GeometryReader { g in Rectangle().fill(SetupPalette.blue).frame(width: g.size.width * (state == .ready ? 1 : Double(state.percent ?? 0) / 100)) } }
        }.frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// The site's drawing in two layers: the paper waits faint, the ribbon draws in when you speak, the paper inks in when your words land.
    private var drawing: some View {
        ZStack {
            layer("hero-ink", SetupPalette.ink).opacity(inked ? 1 : 0.26).animation(calm ? nil : .easeOut(duration: 0.7), value: inked)
            layer("hero-ribbon", SetupPalette.blue)
                .mask(alignment: .leading) { GeometryReader { g in Rectangle().frame(width: voiced ? g.size.width : 0) } }
                .animation(calm ? nil : .easeOut(duration: 1.5), value: voiced)
            if let burst, !calm { Burst(count: burst.count, seed: burst.seed, t: burst.t).frame(width: 1, height: 1).offset(x: 20, y: 10) }
        }
        .frame(maxWidth: 330).aspectRatio(1, contentMode: .fit).frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(inked ? "A blue voice ribbon becomes ink lines on a curling sheet of paper." : voiced ? "A blue voice ribbon reaches a faint sheet of paper." : "A faint sheet of paper, waiting.")
    }
    @ViewBuilder private func layer(_ name: String, _ color: Color) -> some View {
        if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Images"), let art = NSImage(contentsOf: url) {
            Image(nsImage: art).renderingMode(.template).resizable().scaledToFit().foregroundStyle(color)
        }
    }

    private func celebrate(_ count: Int) {
        cheering = false; burst = nil
        guard !calm else { return }
        burst = (count, count, 0); cheering = true
        withAnimation(.easeOut(duration: 1.3)) { burst?.t = 1 }
    }

    // MARK: Pieces

    /// Title, one short line, and the rest behind Show details. The choice carries to the next pages.
    private func head(_ title: String, _ short: String, _ extra: String? = nil, extraView: AnyView? = nil, shortView: AnyView? = nil, sources: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(WindowType.body(40, weight: .medium)).tracking(-1.2).fixedSize(horizontal: false, vertical: true)
                .id(title).transition(calm ? .identity : .opacity.combined(with: .offset(y: 10)))
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let shortView { shortView } else if !short.isEmpty { helpText(short, size: 13, color: SetupPalette.muted) }
                Spacer(minLength: 0)
                if extra != nil || extraView != nil {
                    Button(more ? "Hide details" : "Show details") { s.progress.more.toggle() }
                        .buttonStyle(.plain).font(WindowType.body(13)).foregroundStyle(SetupPalette.muted).underline()
                        .accessibilityValue(more ? "showing" : "hidden")
                }
            }.padding(.top, 10)
            if more, let extra, !extra.isEmpty { helpText(extra, size: 13, color: SetupPalette.muted).padding(.top, 8) }
            if more, let extraView { extraView.padding(.top, 8) }
            if more && sources { Button(GuideText.sourcesLink) { sheet = .sources }.buttonStyle(.plain).font(WindowType.body(13)).foregroundStyle(SetupPalette.muted).underline().padding(.top, 6) }
        }
    }

    private func option(_ title: String, detail: String? = nil, on: Bool, square: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: square ? 5 : 9).strokeBorder(on ? Palette.accent : SetupPalette.muted, lineWidth: 1.5).frame(width: 18, height: 18)
                    if on { if square { RoundedRectangle(cornerRadius: 5).fill(Palette.accent).frame(width: 18, height: 18); Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) }
                            else { Circle().fill(Palette.accent).frame(width: 10, height: 10) } }
                }
                Text(title).font(WindowType.body(15, weight: on ? .semibold : .medium))
                Spacer()
                if let detail { Text(detail).font(WindowType.body(13)).foregroundStyle(on ? SetupPalette.ink : SetupPalette.muted) }
            }
            .frame(minHeight: 58).padding(.horizontal, 2).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(SetupPalette.ink.opacity(0.16)).frame(height: 1) }
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func chip(_ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { ChipFace(label: label, on: on) }
            .buttonStyle(.plain).focusEffectDisabled().padding(.horizontal, 4).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var listeningBars: some View {
        HStack(spacing: 3) { ForEach(0..<5, id: \.self) { i in Capsule().fill(SetupPalette.blue).frame(width: 3, height: calm ? 14 : (cheering || s.listening ? [14, 22, 10, 22, 16][i] : 6)).animation(calm ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true).delay(Double(i) * 0.1), value: s.listening) } }
            .frame(height: 22).accessibilityHidden(true)
    }

    /// Said against typed, to scale.
    private func race(_ said: String, _ saidShare: Double, _ typedLabel: String, _ typedValue: String, _ saidValue: String) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("Said").foregroundStyle(SetupPalette.muted)
                bar(saidShare, SetupPalette.blue, opacity: 1, duration: 0.9)
                Text(saidValue).fontWeight(.medium)
            }
            GridRow {
                Text(typedLabel).foregroundStyle(SetupPalette.muted)
                bar(1, SetupPalette.muted, opacity: 0.55, duration: 1.6)
                Text(typedValue).fontWeight(.medium)
            }
        }
        .font(WindowType.body(13)).padding(.top, 18)
        .accessibilityElement(children: .ignore).accessibilityLabel(said)
    }
    private func bar(_ share: Double, _ color: Color, opacity: Double, duration: Double) -> some View {
        GeometryReader { g in
            RoundedRectangle(cornerRadius: 4).fill(color).opacity(opacity).frame(width: g.size.width * share * (grown || calm ? 1 : 0), height: 8).frame(maxHeight: .infinity, alignment: .center)
                .animation(calm ? nil : .easeOut(duration: duration), value: grown)
        }.frame(height: 8)
    }

    private func permRow(_ p: Permission, _ title: String, _ name: String, _ why: String) -> some View {
        let state = perm(p), open = more || s.tip == p.title
        return HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(WindowType.body(15, weight: .medium))
                    Button { s.tip = s.tip == p.title ? nil : p.title } label: { Image(systemName: "info.circle").font(.system(size: 14)).foregroundStyle(open ? SetupPalette.blue : SetupPalette.muted) }
                        .buttonStyle(.plain).accessibilityLabel("Why Murmur needs \(name)").accessibilityValue(open ? "showing" : "hidden")
                }
                if state == .wait { helpText(GuideText.settings, size: 13, color: SetupPalette.muted) }
                else if open { helpText("\(name). \(why)", size: 13, color: SetupPalette.muted) }
            }
            Spacer()
            switch state {
            case .ok: HStack(spacing: 6) { Image(systemName: "checkmark").foregroundStyle(SetupPalette.blue); Text("Ready") }.font(WindowType.body(14, weight: .semibold)).accessibilityElement(children: .combine)
            case .wait: HStack(spacing: 8) { listeningBars; Text("Waiting for macOS…").font(WindowType.body(14, weight: .semibold)) }
            case .idle: Button("Open Settings") { s.requested.insert(p); controller.requestPermission(p) }.buttonStyle(InkButtonStyle(guide: true))
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 2).frame(minHeight: 60)
        .overlay(alignment: .bottom) { Rectangle().fill(SetupPalette.ink.opacity(0.16)).frame(height: 1) }
    }

    // MARK: Pages

    @ViewBuilder private var page: some View {
        switch s.page {
        case .uses: usesPage
        case .firstWords: wordsPage
        case .voice: voicePage
        case .everywhere: everywherePage
        }
    }

    private var usesPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            head(GuideText.pickTitle, GuideText.pickShort, GuideText.pickMore)
            VStack(spacing: 0) {
                ForEach(GuideText.uses, id: \.key) { u in
                    option(u.pain, detail: more ? u.sub : nil, on: s.progress.uses.contains(u.key), square: true) { pick(u.key) }
                }
            }
            .overlay(alignment: .top) { Rectangle().fill(SetupPalette.ink.opacity(0.16)).frame(height: 1) }
            .padding(.top, 24).accessibilityElement(children: .contain).accessibilityLabel("What you would rather say than type")
        }
    }

    private func pick(_ key: String) {
        let uses = s.progress.uses
        s.progress.uses = uses.contains(key) ? uses.filter { $0 != key } : uses + [key]
        if !s.progress.uses.contains(s.progress.first ?? "") { s.progress.first = s.progress.uses.first }
        resetDictation(); s.app = nil
    }
    private func resetDictation() {
        s.heard = false; s.sample = false; s.cheer = false; s.style = nil; s.tries = 0; s.text = ""; s.seconds = 0
        s.clearPreviews()
    }

    private var wordsPage: some View {
        let g = pace, downloading = speech != .ready, working = speech.isWorking || cleanup?.isWorking == true
        let top: AnyView
        if coach { top = AnyView(head(GuideText.coachTitle, "", GuideText.stayed)) }
        else if s.cheer && tooShort { top = AnyView(head(GuideText.tooShortTitle, GuideText.tooShortShort)) }
        else if s.cheer {
            let extra = win ? GuideText.winMore(wpm: g.wpmShown, own: own) : GuideText.stayed
            top = AnyView(head(win ? GuideText.winTitle(g.times, own: own) : GuideText.slowTitle(g.wordCount), "", extra.isEmpty && !win ? nil : extra,
                               extraView: win || own ? AnyView(wpmField) : nil, sources: win))
        } else if s.sample { top = AnyView(head(GuideText.sayTitle, GuideText.sampleShort)) }
        else { top = AnyView(head(GuideText.sayTitle, GuideText.sayShort, downloading ? GuideText.sayMoreDownloading : GuideText.sayMore, extraView: working ? AnyView(cancelButton) : nil)) }
        let shown = s.typed.map { n in s.text.split(separator: " ").prefix(n).joined(separator: " ") } ?? s.text
        return VStack(alignment: .leading, spacing: 0) {
            top
            VStack(alignment: .leading, spacing: 0) {
                if s.progress.uses.count > 1 && !s.heard {
                    HStack(spacing: 8) {
                        Text("Start with").font(WindowType.body(13)).foregroundStyle(SetupPalette.muted)
                        ForEach(s.progress.uses, id: \.self) { k in chip(GuideText.use(k).name, on: use.key == k) { s.progress.first = k; resetDictation() } }
                    }.accessibilityElement(children: .contain).accessibilityLabel("Start with")
                }
                HStack {
                    Text(use.to).font(WindowType.body(14, weight: .medium))
                    Spacer()
                    if !s.heard {
                        Button { changeLanguage() } label: { Text("\(controller.dictationLanguages == ["en"] ? GuideText.englishLine : "Languages") · \(GuideText.changeLink)") }
                            .buttonStyle(.plain).font(WindowType.body(13)).foregroundStyle(SetupPalette.muted).underline()
                    }
                }.padding(.top, s.progress.uses.count > 1 && !s.heard ? 20 : 0).padding(.bottom, 8)
                ZStack(alignment: .topLeading) {
                    Text(s.heard ? shown : s.listening ? "Listening…" : "Waiting for your voice…").font(WindowType.body(16)).lineSpacing(3)
                        .foregroundStyle(s.heard ? SetupPalette.ink : SetupPalette.muted).padding(.horizontal, 14).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
                }
                .inputBox(SetupPalette.ink.opacity(0.16))
                .accessibilityElement(children: .ignore).accessibilityLabel(use.to).accessibilityValue(s.heard ? s.text : "Empty")
                if win && s.cheer {
                    race("Saying it took \(g.saidSeconds) seconds. Typing it takes about \(g.typedSeconds).", g.saidShare, own ? "Typed" : "Typed, on average", "about \(g.typedSeconds) s", "\(g.saidSeconds) s")
                }
                sayArea
            }.padding(.top, 24)
        }
    }

    /// Behind details: stops the guide's downloads; Start or Resume picks them up from the files already there.
    private var cancelButton: some View {
        Button("Cancel Download") { controller.cancelGuideDownloads() }.buttonStyle(.plain).font(WindowType.body(13)).foregroundStyle(SetupPalette.muted).underline()
    }

    private var wpmField: some View {
        HStack(spacing: 6) {
            Text("I type")
            TextField("", value: Binding(get: { s.progress.wpm ?? Insights.typingWPM.rounded() }, set: { v in
                // Only a changed value is the user's own speed; committing the shown average again stores nothing.
                if s.progress.wpm == nil && v == Insights.typingWPM.rounded() { return }
                s.progress.wpm = v > 0 ? min(max(v, 10), 200) : nil
            }), format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder).frame(width: 60).accessibilityLabel("Words you type a minute")
            Text("words a minute.")
        }.font(WindowType.body(13)).foregroundStyle(SetupPalette.muted)
    }

    @ViewBuilder private var sayArea: some View {
        let sampleButton = Button("Use a Sample Sentence") { takeSample() }.buttonStyle(InkButtonStyle(kind: .outline, guide: true))
        if let notice = s.notice, !micDenied { alert(notice) }
        if micDenied {
            alert(GuideText.micDenied)
            HStack(spacing: 14) { Button("Open Settings") { controller.openPermissionSettings(.microphone) }.buttonStyle(InkButtonStyle(guide: true)); sampleButton }.padding(.top, 12)
        } else if speech.failed {
            alert(GuideText.modelFailed)
            HStack(spacing: 14) { Button("Retry Download") { controller.startGuideDownloads() }.buttonStyle(InkButtonStyle(guide: true)); sampleButton }.padding(.top, 12)
        } else if speech == .idle || speech == .cancelled {
            alert(speech == .cancelled ? GuideText.speechCancelled : GuideText.speechNotStarted)
            HStack(spacing: 14) { Button(speech == .cancelled ? "Resume Download" : "Start Download") { controller.startGuideDownloads() }.buttonStyle(InkButtonStyle(guide: true)); sampleButton }.padding(.top, 12)
        } else if speech != .ready {
            alert(GuideText.modelWaiting(speech.percent))
            HStack(spacing: 14) { Button("Start Dictating") {}.buttonStyle(InkButtonStyle(guide: true)).disabled(true); sampleButton }.padding(.top, 12)
        } else {
            HStack(spacing: 14) {
                Button(s.listening ? "Stop and Transcribe" : s.heard ? "Try Again" : "Start Dictating") { dictate() }
                    .buttonStyle(InkButtonStyle(kind: s.heard && !coach ? .outline : .filled, guide: true)).disabled(controller.isBusy && !s.listening)
                if s.listening { listeningBars }
                if controller.isBusy && !s.listening { Button("Cancel") { awaiting = false; controller.cancelRecording() }.buttonStyle(InkButtonStyle(kind: .outline, guide: true)) }
            }.padding(.top, 16)
        }
    }
    private func alert(_ text: String) -> some View { Text(text).font(WindowType.body(13, weight: .medium)).padding(.top, 14).fixedSize(horizontal: false, vertical: true) }

    private func dictate() {
        if s.listening { controller.toggleSetupDictation(); return }
        s.heard = false; s.sample = false; s.cheer = false; s.typed = nil; s.notice = nil; s.coaching = false; grown = false; awaiting = true
        if permission() == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { controller.refreshPermissions(); if ok { controller.toggleSetupDictation() } } }
        } else { controller.toggleSetupDictation() }
    }
    private func takeSample() {
        awaiting = false; s.takeSample(use)
    }
    /// The words arrive one at a time, then the page celebrates.
    private func land(_ result: AppController.SetupResult) {
        guard s.page == .firstWords else { return }
        awaiting = false
        guard WelcomeGuide.isUsable(text: result.text, seconds: result.seconds), let seconds = result.seconds else { s.notice = GuideText.nothingHeard; announce(GuideText.nothingHeard); return }
        s.notice = nil; s.text = result.text; s.seconds = seconds; s.listening = false; s.heard = true; s.sample = false; s.cheer = false
        // The new sentence's previews are loaded on page 3; the last sentence's, sample or not, no longer apply.
        s.clearPreviews()
        let words = result.text.split(separator: " ").count
        let done = {
            s.typed = nil; s.cheer = true; grown = false
            let short = !pace.hasEnoughWords
            s.tries = WelcomeGuide.triesAfter(pace, tries: s.tries)
            s.coaching = WelcomeGuide.coaches(pace, tries: s.tries)
            announce(short ? GuideText.tooShortTitle : coach ? GuideText.coachTitle : win ? GuideText.winTitle(pace.times, own: own) : GuideText.slowTitle(pace.wordCount))
            if !coach && !short { celebrate(18) }
            animate { grown = true }
        }
        if calm { done(); return }
        s.typed = 0
        Task { @MainActor in
            for n in 1...max(words, 1) { try? await Task.sleep(nanoseconds: 60_000_000); s.typed = n }
            done()
        }
    }

    private var voicePage: some View {
        let sample = s.sample, swapped = s.previewsSame && !s.sample
        return VStack(alignment: .leading, spacing: 0) {
            head(GuideText.voiceTitle, GuideText.voiceShort(sample: sample || swapped, styles: styles.count), GuideText.voiceMore + (cleanup == nil ? "" : " " + GuideText.lfmNote), extraView: cleanup?.isWorking == true ? AnyView(cancelButton) : nil)
            if swapped { alert(GuideText.alreadyClean) }
            VStack(spacing: 0) {
                ForEach(styles, id: \.self) { style in
                    Button { s.style = style } label: {
                        HStack(alignment: .top, spacing: 16) {
                            Circle().strokeBorder(s.style == style ? Palette.accent : SetupPalette.muted, lineWidth: 1.5).frame(width: 18, height: 18)
                                .overlay { if s.style == style { Circle().fill(Palette.accent).frame(width: 10, height: 10) } }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(style.label).font(WindowType.body(15, weight: s.style == style ? .semibold : .medium))
                                if more, let tone = GuideText.tone[safe: CleanupStyle.allCases.firstIndex(of: style) ?? 0] { Text(tone).font(WindowType.body(12)).foregroundStyle(SetupPalette.muted) }
                            }.frame(width: 120, alignment: .leading)
                            Text(preview(style)).font(WindowType.body(14)).lineSpacing(2).foregroundStyle(s.style == style ? SetupPalette.ink : SetupPalette.muted)
                                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 12).padding(.horizontal, 2).frame(minHeight: 58).contentShape(Rectangle())
                        .overlay(alignment: .bottom) { Rectangle().fill(SetupPalette.ink.opacity(0.16)).frame(height: 1) }
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(s.style == style ? .isSelected : [])
                }
            }
            .overlay(alignment: .top) { Rectangle().fill(SetupPalette.ink.opacity(0.16)).frame(height: 1) }
            .padding(.top, 24).accessibilityElement(children: .contain).accessibilityLabel("Cleanup style")
            cleanupState
        }
        .task(id: styles.count) { await loadPreviews() }
    }
    /// Below the list: only what needs action. A download in progress shows on the left meter, not here.
    @ViewBuilder private var cleanupState: some View {
        let failed = cleanup?.failed == true
        if failed || cleanup == .idle || cleanup == .cancelled {
            alert(failed ? GuideText.cleanupFailed : cleanup == .cancelled ? GuideText.cleanupCancelled : GuideText.cleanupNotStarted)
            Button(failed ? "Retry Download" : cleanup == .cancelled ? "Resume Download" : "Start Download") { controller.startGuideDownloads() }.buttonStyle(InkButtonStyle(guide: true)).padding(.top, 12)
        } else if s.previewFailed {
            alert(GuideText.previewFailed)
            Button("Retry") { s.previewFailed = false; Task { await loadPreviews() } }.buttonStyle(InkButtonStyle(guide: true)).padding(.top, 12)
        }
    }
    private func preview(_ style: CleanupStyle) -> String {
        if s.sample || s.previewsSame { return s.samplePreviews[style] ?? storedSample(style) }
        return s.previews[style] ?? "…"
    }
    /// The stored sample as `style` writes it, standing in for any the route cannot preview.
    private func storedSample(_ style: CleanupStyle) -> String { use.samples[(CleanupStyle.allCases.firstIndex(of: style) ?? 0) + 1] }
    private func loadPreviews() async {
        guard !fixed, !s.sample, !s.heard || !s.text.isEmpty, let raw = controller.setupResult?.raw ?? (s.text.isEmpty ? nil : s.text) else { return }
        let gen = s.previewGen, sample = use.samples[0]
        let stored = Dictionary(uniqueKeysWithValues: styles.map { ($0, storedSample($0)) })
        // The sentence and sample are snapshotted here; a pass whose generation moved on (new dictation, picks change, wipe) is dropped.
        guard let out = await WelcomeGuide.previewPass(
            raw: raw, styles: styles, sample: sample, stored: stored,
            preview: { await controller.guidePreview($0, style: $1) },
            isCurrent: { s.previewGen == gen }
        ) else { return }
        let swapped = out.same && !s.previewsSame
        s.previews = out.previews; s.samplePreviews = out.samplePreviews; s.previewsSame = out.same; s.previewFailed = out.failed
        if swapped { announce(GuideText.alreadyClean) }
    }

    private var everywherePage: some View {
        let g = pace, style = s.style ?? controller.cleanupStyle, target = named ? s.app! : "your app"
        if s.real == .done {
            let final = s.text
            return AnyView(VStack(alignment: .leading, spacing: 0) {
                (win ? head(GuideText.backTitle(g.minutesBack), GuideText.backShort, GuideText.backMore(wpm: g.wpmShown, daily: GuidePace.dailyWords), sources: true)
                     : head(GuideText.youTitle, GuideText.youShort(app: target, style: style.label)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(named ? s.app! : "Your first dictation").font(WindowType.body(14, weight: .medium)).padding(.bottom, 8)
                    Text(controller.lastDictationText ?? s.previews[style] ?? final).font(WindowType.body(16)).lineSpacing(3).padding(.horizontal, 14).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading).inputBox(SetupPalette.ink.opacity(0.16))
                    if win { race("A day of writing takes about \(g.daySaid) minutes to say and \(g.dayTyped) to type.", g.daySaidShare, "Typed, on average", "\(g.dayTyped) min", "\(g.daySaid) min") }
                }.padding(.top, 24)
            })
        }
        if perm(.accessibility) == .ok && perm(.inputMonitoring) == .ok {
            return AnyView(VStack(alignment: .leading, spacing: 0) {
                head(GuideText.sayInTitle(target), "", GuideText.sayInMore, shortView: AnyView(sayInLine(target)))
                HStack(spacing: 14) {
                    if s.real == .wait { listeningBars; Text("Waiting for you in \(target)…").font(WindowType.body(13)).foregroundStyle(SetupPalette.muted) }
                    else { Button(GuideText.openLabel(app: s.app, opens: s.opens ?? (appURL(s.app) != nil), another: !named)) { waitForApp() }.buttonStyle(InkButtonStyle(guide: true)) }
                }.padding(.top, 24)
            })
        }
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            head(GuideText.nowTitle(s.app), GuideText.nowShort, GuideText.nowMore)
            HStack(spacing: 8) { ForEach(apps, id: \.self) { a in chip(a, on: s.app == a) { s.app = a; s.progress.app = a } } }.padding(.top, 24)
                .accessibilityElement(children: .contain).accessibilityLabel("First app")
            VStack(spacing: 0) {
                permRow(.accessibility, GuideText.axTitle, GuideText.axName, GuideText.axWhy())
                permRow(.inputMonitoring, GuideText.imTitle, GuideText.imName, GuideText.imWhy)
            }.overlay(alignment: .top) { Rectangle().fill(SetupPalette.ink.opacity(0.16)).frame(height: 1) }.padding(.top, 20)
        })
    }

    /// "In Notion, click where you type, hold [Right Option] and talk." with the key drawn as a chip.
    private func sayInLine(_ target: String) -> some View {
        let line = GuideText.sayInShort(app: target)
        return HStack(spacing: 6) {
            Text(line.before)
            Text(controller.shortcutName).font(WindowType.body(12, weight: .semibold)).padding(.horizontal, 8).padding(.vertical, 2)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(SetupPalette.ink.opacity(0.4), lineWidth: 1)).foregroundStyle(SetupPalette.ink)
            Text(line.after)
        }.font(WindowType.body(13)).foregroundStyle(SetupPalette.muted).lineLimit(1).truncationMode(.middle)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(line.before) \(controller.shortcutName) \(line.after)")
    }

    private func waitForApp() {
        baseline = controller.lastDictationText; s.real = .wait
        // Launches the app, or brings it forward if it runs; no permission is involved.
        if let url = appURL(s.app) { NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) }
    }
    /// Where a named app is installed, by its detected bundle ID; nil for Another app and for websites.
    private func appURL(_ app: String?) -> URL? {
        guard let app, app != GuideText.anyApp, let id = GuideText.bundleID(app) else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }
    /// A real dictation landed in another app while the guide waited.
    private func dictatedInApp() {
        guard s.real == .wait, let text = controller.lastDictationText, text != baseline, controller.setupResult?.text != text else { return }
        s.real = .done; s.fresh = true; grown = false
        NSApp.activate(ignoringOtherApps: true)
        celebrate(34); animate { grown = true }
    }

    // MARK: Footer

    private var footer: some View {
        let page = s.page
        let (label, enabled, quiet): (String, Bool, Bool) = {
            let enabled = WelcomeGuide.canContinue(page: page, usesChosen: !s.progress.uses.isEmpty, heard: s.heard, tooShort: tooShort, styleChosen: s.style != nil, realDone: s.real == .done)
            switch page {
            case .uses: return ("Continue →", enabled, false)
            case .firstWords: return ("Continue →", enabled, coach)
            case .voice: return (s.style.map { "Use \($0.label) →" } ?? "Continue →", enabled, false)
            case .everywhere: return ("Finish", enabled, false)
            }
        }()
        return HStack(spacing: 8) {
            if page != .uses { Button("← Back") { go(WelcomeGuide.Page(rawValue: page.rawValue - 1)!) }.buttonStyle(InkButtonStyle(kind: .outline, guide: true)) }
            if s.real != .done { Button("Finish Later") { if let style = s.style { s.progress.style = style.label; WelcomeGuide.save(s.progress) }; close() }.buttonStyle(InkButtonStyle(kind: .plain, guide: true)).help("Closes the guide. It reopens where you stopped.") }
            Spacer()
            Button(label) { next() }.buttonStyle(InkButtonStyle(kind: quiet ? .outline : .filled, guide: true)).disabled(!enabled).keyboardShortcut(.defaultAction)
        }.padding(.top, 24)
    }
    private func next() {
        switch s.page {
        case .uses: WelcomeGuide.acceptTerms(); controller.startGuideDownloads(); go(.firstWords)
        case .firstWords: go(.voice)
        case .voice: if let style = s.style { s.progress.style = style.label; controller.applyGuideStyle(style) }; go(.everywhere)
        case .everywhere: guard WelcomeGuide.termsAccepted() else { go(.uses); return }; WelcomeGuide.complete(); close()
        }
    }
}

extension GuideModel {
    var percent: Int? { switch self { case .downloading(let p), .failed(let p): p; case .ready: 100; case .idle, .cancelled: 0 } }
    var failed: Bool { if case .failed = self { true } else { false } }
    var isWorking: Bool { if case .downloading = self { true } else { false } }
}

/// A chip's face. The system focus ring is square-cornered and clips against the capsule, so the face is clipped to its capsule and the keyboard focus is drawn inside it as a thick ring.
private struct ChipFace: View {
    let label: String, on: Bool
    @Environment(\.isFocused) private var focused
    var body: some View {
        HStack(spacing: 6) {
            if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(SetupPalette.blue) }
            Text(label).font(WindowType.body(13, weight: on ? .semibold : .medium))
        }
        .padding(.horizontal, 14).frame(minHeight: 30)
        .overlay(Capsule().strokeBorder(on ? Palette.accent : SetupPalette.muted, lineWidth: on ? 2 : 1))
        .overlay(Capsule().strokeBorder(SetupPalette.blue, lineWidth: 3).opacity(focused ? 1 : 0))
        .clipShape(Capsule()).contentShape(Capsule())
    }
}

/// The mark's five bars, which wave when the page celebrates.
private struct Mark: View {
    let cheering: Bool, calm: Bool
    @State private var wave = false
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                ForEach(Array(Logo.bars.enumerated()), id: \.offset) { i, r in
                    let k = g.size.width / 96
                    Rectangle().frame(width: r.width * k, height: r.height * k).offset(x: r.minX * k, y: r.minY * k)
                        .scaleEffect(y: wave ? 0.4 : 1)
                        .animation(cheering && !calm ? .easeInOut(duration: 0.32).repeatCount(4, autoreverses: true).delay(Double(i) * 0.08) : nil, value: wave)
                }
            }
        }
        .foregroundStyle(SetupPalette.ink)
        .onChange(of: cheering) { wave = cheering; if cheering { DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { wave = false } } }
    }
}

/// The mark's own bars thrown from the drawing, in its two colours; `t` runs 0 to 1.
private struct Burst: View, Animatable {
    let count: Int, seed: Int
    var t: Double
    var animatableData: Double { get { t } set { t = newValue } }
    var body: some View {
        let eased = 1 - pow(1 - t, 3) // thrown out fast, then slowing
        var state = UInt32(truncatingIfNeeded: seed)
        func r() -> Double { state = state &* 1664525 &+ 1013904223; return Double(state) / 4294967296 }
        return ZStack {
            ForEach(0..<count, id: \.self) { i in
                let a = r() * .pi * 2, d = 70 + r() * (count > 20 ? 200 : 130), spin = r() * 360
                Capsule().fill(i % 3 == 0 ? SetupPalette.ink : SetupPalette.blue).frame(width: 4, height: 16)
                    .rotationEffect(.degrees(spin + 120 * t)).offset(x: cos(a) * d * eased, y: (sin(a) * d - 30) * eased)
                    .opacity(t < 0.12 ? t / 0.12 : t < 0.65 ? 1 : max(0, (1 - t) / 0.35)).scaleEffect(0.3 + 0.7 * t)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension SettingsView {
    var setup: some View { WelcomeGuideView(controller: controller, close: { screen = .home }, changeLanguage: { screen = .settings }, fixture: guideFixture) }
    func replayGuide() { WelcomeGuide.replay(); screen = .setup }
}

private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }

/// Terms of Use, the model licences and the sources behind the figures: plain text in a sheet.
struct GuideSheetView: View {
    @State var kind: GuideSheet
    let controller: AppController
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(WindowType.body(24, weight: .medium))
                    switch kind {
                    case .terms: ForEach(Array(GuideText.termsBody.enumerated()), id: \.offset) { _, p in
                        Text(paragraph(p.0, p.1)).font(WindowType.body(13)).fixedSize(horizontal: false, vertical: true) }
                    case .licences:
                        ForEach(GuideText.licencesList, id: \.self) { Text($0).font(WindowType.body(13)) }
                        Text(GuideText.lfmNote).font(WindowType.body(13))
                        // The same attribution the download sheet shows, for the models the guide downloads.
                        Text(SpeakerFacts.credits).font(WindowType.body(12)).foregroundStyle(SetupPalette.muted).textSelection(.enabled)
                        ForEach([controller.requiredSpeechSlot, controller.localSlot], id: \.facts.displayName) { slot in
                            if let license = slot.license { Text(slot.facts.displayName + "\n" + ModelFacts.licenseText(license)).font(WindowType.body(12)).foregroundStyle(SetupPalette.muted).textSelection(.enabled) }
                        }
                    case .sources: ForEach(GuideText.sources(daily: GuidePace.dailyWords), id: \.self) { Text($0).font(WindowType.body(13)).fixedSize(horizontal: false, vertical: true) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(InkButtonStyle(guide: true)).keyboardShortcut(.defaultAction) }
        }
        .padding(24).frame(width: 600, height: kind == .sources ? 230 : 600).foregroundStyle(SetupPalette.ink).background(SetupPalette.ground)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SetupPalette.ink.opacity(0.3), lineWidth: 1))
        .environment(\.openURL, OpenURLAction { url in kind = GuideSheet(rawValue: url.host ?? "") ?? kind; return .handled })
    }
    /// The bold lead-in and text; "list of model licences" opens the licence list in this same sheet.
    private func paragraph(_ lead: String, _ body: String) -> AttributedString {
        var lead = AttributedString(lead.isEmpty ? "" : lead + " "); lead.inlinePresentationIntent = .stronglyEmphasized
        var text = AttributedString(body)
        if let range = text.range(of: GuideText.licencesListLink) { text[range].link = URL(string: "guide://licences"); text[range].underlineStyle = .single }
        return lead + text
    }
    private var title: String { kind == .terms ? GuideText.termsTitle : kind == .licences ? GuideText.licencesTitle : GuideText.sourcesTitle }
}
