import AppKit
import SwiftUI

// The live panel that stays on screen for the whole recording.

/// The panel shown for the whole recording. It cannot be closed, only minimized: to the pill beside the
/// notch (drawn here) or to the menu bar item (the panel is hidden then; see `MeetingPanelPresenter`).
struct MeetingLiveView: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var meter: LiveMeter
    @Binding var collapsed: Bool
    /// The menu-bar band's height when the pill sits beside the notch.
    /// The docked pill's frame size: wider than `liveDockWidth` by the part hidden under the notch.
    var dock: CGSize? = nil
    @State private var notes = ""
    @State private var confirmCancel = false

    var body: some View {
        Group { if !collapsed { full } else if let dock { dockedPill(dock) } }
            .foregroundStyle(Palette.ink)
            .onChange(of: notes) { if let id = recorder.live?.id { recorder.setNotes(notes, for: id) } }
            .onAppear { notes = recorder.live?.myNotes ?? "" }
    }

    private var dot: some View { Circle().fill(Color.red).frame(width: 10, height: 10).accessibilityHidden(true) }

    private func dockedPill(_ size: CGSize) -> some View {
        Button { collapsed = false } label: {
            HStack(spacing: 8) { dot; monoLabel(MeetingExport.clock(meter.elapsed), size: 12, color: .white) }
                .frame(width: liveDockWidth, height: size.height).padding(.leading, size.width - liveDockWidth).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.black, in: UnevenRoundedRectangle(bottomTrailingRadius: 12))
        .help("Click to show the meeting panel")
        .accessibilityLabel("Recording meeting notes, \(MeetingExport.clock(meter.elapsed)). Show the panel")
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                dot
                monoLabel("Recording \(MeetingExport.clock(meter.elapsed))", size: 12)
                Spacer()
                if let live = recorder.live { monoLabel((live.source.micOnly ? "Mic only" : live.source.name) + (live.transcribedBy.map { " · " + $0 } ?? ""), size: 11, color: Palette.ink70).lineLimit(1) }
                Button { collapsed = true } label: { Label("Minimize", systemImage: "arrow.down.right.and.arrow.up.left").labelStyle(.iconOnly).font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Minimize to the recording timer beside the notch or in the menu bar (Settings → Meetings)").accessibilityLabel("Minimize to the recording timer")
            }
            HStack(spacing: 8) {
                Text(MeetingConsent.reminder).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                Button("Copy Notice") { copyToPasteboard(recorder.consentNotice) }.buttonStyle(.link).font(.system(size: 13))
            }
            if !recorder.persists { Text("History is off: this meeting is kept only until Murmur quits.").font(.system(size: 12)).foregroundStyle(Palette.accentInk) }
            if recorder.liveKeepsAudio { Text("The audio of this meeting is kept on this Mac.").font(.system(size: 12)).foregroundStyle(Palette.accentInk) }
            if let problem = recorder.systemAudioProblem {
                VStack(alignment: .leading, spacing: 6) {
                    Text(problem).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Record Only My Microphone", action: recorder.continueWithMicrophoneOnly).font(.system(size: 12))
                        Button("Stop", action: recorder.stop).font(.system(size: 12))
                    }
                }
                .padding(8).background(Palette.accent16)
            }
            if let warning = recorder.warning { Text(warning).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk).fixedSize(horizontal: false, vertical: true) }
            if recorder.behind { Text("The transcript is behind; nothing is lost.").font(.system(size: 12)).foregroundStyle(Palette.ink70) }
            if recorder.askEnded {
                HStack { Text("Call ended?").font(.system(size: 13, weight: .semibold)); Spacer(); Button("Stop", action: recorder.stop) }
            }
            meter(MeetingStream.me.label, meter.meLevel)
            if recorder.live?.source.micOnly == false {
                meter(MeetingStream.them.label, meter.themLevel)
                if recorder.live?.source.bundleID.flatMap(CallApp.app)?.sharesWebKit == true { Text("Safari plays audio through a shared WebKit process, so Mail and other WebKit apps are recorded too.").font(.system(size: 11)).foregroundStyle(Palette.ink64).fixedSize(horizontal: false, vertical: true) }
                if recorder.live?.source.allApps == true { Text("All apps: music and notification sounds are recorded too.").font(.system(size: 11)).foregroundStyle(Palette.ink64) }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        let lines = (recorder.live?.lines ?? []).filter { !$0.isHidden }.suffix(40)
                        if lines.isEmpty { Text("Lines appear about 15 seconds after they are spoken.").font(.system(size: 12)).foregroundStyle(Palette.ink64) }
                        ForEach(Array(lines)) { line in MeetingLineRow(line: line).id(line.id) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
                .onChange(of: recorder.live?.lines.count) { if let last = recorder.live?.lines.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
            }
            monoLabel("My notes", size: 11, color: Palette.accentInk)
            TextField("Type a note", text: $notes, axis: .vertical).textFieldStyle(.plain).font(.system(size: 13)).lineLimit(2...4)
                .padding(6).overlay(Rectangle().strokeBorder(Palette.ink20, lineWidth: 1))
            HStack {
                Button("Cancel…") { confirmCancel = true }.buttonStyle(InkButtonStyle(kind: .plain))
                Spacer()
                Button("Stop", action: recorder.stop).buttonStyle(InkButtonStyle(kind: .filled))
            }
        }
        .padding(14).frame(width: livePanelSize.width, height: livePanelSize.height).modifier(UtilityGlass(radius: 18))
        .alert("Discard this meeting?", isPresented: $confirmCancel) {
            Button("Discard", role: .destructive, action: recorder.cancel)
            Button("Keep Recording", role: .cancel) {}
        } message: { Text("The recording and its transcript are deleted.") }
    }

    private func meter(_ label: String, _ level: Double) -> some View {
        HStack(spacing: 8) {
            monoLabel(label, size: 11, color: Palette.ink70).frame(width: 40, alignment: .leading)
            GeometryReader { g in Rectangle().fill(Palette.accent).frame(width: g.size.width * min(1, level)) }
                .frame(height: 6).background(Palette.ink20)
        }
        .accessibilityElement().accessibilityLabel("\(label) level").accessibilityValue("\(Int(min(1, level) * 100)) percent")
    }
}

private let livePanelSize = NSSize(width: 340, height: 520)
let liveDockWidth: CGFloat = 96

/// Shows the live panel while a meeting records: top right of the main screen at first, then where
/// the user drags it. Minimized or not, and where, are remembered across meetings. It cannot be
/// closed while recording. Minimized, it becomes the recording timer: a pill right of the notch
/// (mirroring the dictation indicator on the left), or the menu bar item, by `Prefs.meetingIndicator`;
/// a display without a notch always uses the menu bar. There is no free-floating indicator.
@MainActor final class MeetingPanelPresenter {
    private var panel: FloatingPanel?
    private var host: NSHostingView<LivePanelRoot>?
    private let recorder: MeetingRecorder
    private let geometry: () -> BubbleGeometry
    private var collapsed: Bool { UserDefaults.standard[Prefs.meetingPanelCollapsed] }
    private var observers: [NSObjectProtocol] = []
    private var docked = false
    private var placedFor: MeetingIndicator?
    /// True while the minimized indicator is the menu bar item; the panel is hidden then.
    private(set) var inMenuBar = false
    /// Minimizing, expanding or a display change moved the indicator: the menu bar item follows.
    var onPlacement: (() -> Void)?

    init(recorder: MeetingRecorder, geometry: @escaping () -> BubbleGeometry = { BubbleGeometry(screen: nil) }) { self.recorder = recorder; self.geometry = geometry }
    var view: NSView? { panel?.contentView }

    func update() {
        guard recorder.live != nil else {
            observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
            let wasShown = panel != nil
            panel?.orderOut(nil); panel = nil; host = nil; docked = false; inMenuBar = false
            // The menu bar item drops its timer now, not at the next menu refresh.
            if wasShown { announce("Meeting notes stopped"); onPlacement?() }
            return
        }
        if panel == nil {
            let next = FloatingPanel(size: livePanelSize, keyable: true)
            next.isFloatingPanel = true; next.isMovableByWindowBackground = true
            host = NSHostingView(rootView: root(dock: nil))
            next.contentView = host
            panel = next
            // Remember where the user drags it (its top-right corner).
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: next, queue: .main) { [weak self, weak next] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.docked, !self.inMenuBar, let frame = next?.frame else { return }
                    UserDefaults.standard[Prefs.meetingPanelTopRight] = [frame.maxX, frame.maxY]
                }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
            place(initial: true)
            announce("Meeting notes recording")
        }
        if !inMenuBar { panel?.orderFrontRegardless() }
    }

    /// The Settings choice changed while a meeting records.
    func indicatorChanged() { if panel != nil, placedFor != UserDefaults.standard[Prefs.meetingIndicator] { place() } }

    /// The menu bar item's "Show Meeting Panel".
    func expand() { UserDefaults.standard[Prefs.meetingPanelCollapsed] = false; place() }

    private func root(dock: CGSize?) -> LivePanelRoot { LivePanelRoot(recorder: recorder, dock: dock) { [weak self] in self?.place() } }

    /// Minimized: the pill right of the notch, or hidden behind the menu bar item. Expanded: the panel with its
    /// top-right corner where it was (or where it was last left).
    private func place(initial: Bool = false) {
        guard let panel, let host else { return }
        defer { onPlacement?() }
        let geo = geometry(), dock = geo.rightDockFrame(width: liveDockWidth)
        placedFor = UserDefaults.standard[Prefs.meetingIndicator]
        if collapsed {
            if placedFor?.resolved(hasNotch: dock != nil) == .notch, let dock {
                docked = true; inMenuBar = false
                host.rootView = root(dock: dock.size)
                panel.level = .statusBar; panel.hasShadow = false; panel.isMovableByWindowBackground = false
                panel.setFrame(dock, display: true); panel.orderFrontRegardless()
            } else { inMenuBar = true; panel.orderOut(nil) }
            return
        }
        // Leaving the notch or the menu bar puts the panel back at its remembered corner.
        let initial = initial || docked || inMenuBar
        if docked { docked = false; host.rootView = root(dock: nil); panel.level = .floating; panel.hasShadow = true; panel.isMovableByWindowBackground = true }
        inMenuBar = false
        let size = livePanelSize
        let visible = geo.frame
        var corner = NSPoint(x: visible.maxX - 16, y: visible.maxY - 16)
        if !initial { corner = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY) }
        else if case let saved = UserDefaults.standard[Prefs.meetingPanelTopRight], saved.count == 2,
                NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: saved[0] - 1, y: saved[1] - 1)) }) {
            corner = NSPoint(x: saved[0], y: saved[1])
        }
        panel.setFrame(NSRect(x: corner.x - size.width, y: corner.y - size.height, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }
}

private struct LivePanelRoot: View {
    @ObservedObject var recorder: MeetingRecorder
    let dock: CGSize?
    let changed: () -> Void
    @AppStorage(Prefs.meetingPanelCollapsed.key) private var collapsed = Prefs.meetingPanelCollapsed.fallback
    var body: some View {
        MeetingLiveView(recorder: recorder, meter: recorder.meter, collapsed: $collapsed, dock: dock)
            .onChange(of: collapsed) { changed() }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}
