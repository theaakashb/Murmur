import AppKit
import SwiftUI

@main struct MeetingStartChecks {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let presenter = MeetingConsentPresenter()
        var answers: [Bool] = []
        presenter.show(source: .microphoneOnly, body: "Test.") { answers.append($0) }
        func consent() -> (NSWindow, MeetingConsentSheet) {
            let window = app.windows.first { $0.isVisible && $0.title == "Start Meeting Notes" }!
            return (window, (window.contentView as! NSHostingView<MeetingConsentSheet>).rootView)
        }
        let (first, cancel) = consent()
        precondition(cancel.source == .microphoneOnly)
        precondition(app.windows.filter(\.isVisible).count == 1, "Consent needs no Settings window")
        cancel.done(false)
        precondition(answers == [false] && !first.isVisible)
        presenter.show(source: .microphoneOnly, body: "Test.") { answers.append($0) }
        presenter.show(source: .everything, body: "Test.") { answers.append($0) }
        let (second, accept) = consent()
        precondition(accept.source == .everything, "The latest selected source is used")
        precondition(app.windows.filter(\.isVisible).count == 1)
        accept.done(true)
        precondition(answers == [false, true] && !second.isVisible)
        // The minimized indicator: the pill beside the notch, or the menu bar item; never a floating pill.
        let notched = BubbleGeometry(screenFrame: NSRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: NSRect(x: 0, y: 0, width: 1512, height: 950),
                                     left: NSRect(x: 0, y: 950, width: 656, height: 32), right: NSRect(x: 856, y: 950, width: 656, height: 32), notchHeight: 32)
        let flat = BubbleGeometry(screenFrame: NSRect(x: 0, y: 0, width: 1920, height: 1080), visibleFrame: NSRect(x: 0, y: 0, width: 1920, height: 1055), left: nil, right: nil, notchHeight: 25)
        precondition(MeetingIndicator.notch.resolved(hasNotch: true) == .notch && MeetingIndicator.notch.resolved(hasNotch: false) == .menuBar
                     && MeetingIndicator.menuBar.resolved(hasNotch: true) == .menuBar, "the notch needs a notch; everything else is the menu bar")
        let recorder = MeetingRecorder()
        var geometry = notched, placements = 0
        let panel = MeetingPanelPresenter(recorder: recorder) { geometry }
        panel.onPlacement = { placements += 1 }
        UserDefaults.standard[Prefs.meetingPanelCollapsed] = true; UserDefaults.standard[Prefs.meetingIndicator] = MeetingIndicator.notch
        recorder.showFixture([], live: Meeting(id: UUID().uuidString, recordedAt: Date(), source: .microphoneOnly))
        panel.update()
        func shown() -> Bool { panel.view?.window?.isVisible == true }
        precondition(!panel.inMenuBar && shown() && panel.view?.window?.frame == notched.rightDockFrame(width: liveDockWidth), "minimized on a notched display: the pill beside the notch")
        UserDefaults.standard[Prefs.meetingIndicator] = MeetingIndicator.menuBar; panel.indicatorChanged()
        precondition(panel.inMenuBar && !shown(), "menu bar chosen: the panel hides and the menu bar item is the indicator")
        UserDefaults.standard[Prefs.meetingIndicator] = MeetingIndicator.notch; geometry = flat; panel.indicatorChanged()
        precondition(panel.inMenuBar && !shown(), "no notch: the menu bar is used, never a floating pill")
        let before = placements
        panel.indicatorChanged(); panel.update()
        precondition(placements == before && !shown(), "an unchanged setting and a recorder update leave the hidden panel alone")
        panel.expand()
        precondition(!panel.inMenuBar && shown() && panel.view?.window?.frame.size == NSSize(width: 340, height: 520) && !UserDefaults.standard[Prefs.meetingPanelCollapsed], "Show Meeting Panel brings the full panel back")
        UserDefaults.standard[Prefs.meetingPanelCollapsed] = true; UserDefaults.standard[Prefs.meetingIndicator] = MeetingIndicator.menuBar; panel.indicatorChanged()
        let whileRecording = placements
        recorder.showFixture([], live: nil); panel.update()
        precondition(!panel.inMenuBar && panel.view == nil && placements == whileRecording + 1, "the menu bar timer goes the moment the meeting ends")
        panel.update()
        precondition(placements == whileRecording + 1, "with no meeting, updates change nothing")
        noteSourcesWrap()
        print("Meeting start checks passed (standalone consent, cancel, accept, source replacement, minimized indicator in the notch or the menu bar; a note's cited times wrap).")
    }

    /// 12 cited times with play buttons, in the narrowest space a note gets: the 680 pt page beside the list, without paddings and checkbox.
    @MainActor static func noteSourcesWrap() {
        let width: CGFloat = 400, recorder = MeetingRecorder()
        var meeting = Meeting(id: UUID().uuidString, recordedAt: Date(), source: .microphoneOnly)
        for i in 0..<12 { meeting.insert(stream: .me, start: 36_000 + Double(i) * 60, end: 36_010 + Double(i) * 60, text: "Synthetic line \(i).") }
        recorder.kept = [meeting.id: 1]
        func size(_ item: NoteItem) -> CGSize {
            NSHostingController(rootView: NoteSources(recorder: recorder, meeting: meeting, item: item) { _ in }).sizeThatFits(in: CGSize(width: width, height: 10_000))
        }
        let ids = meeting.lines.map(\.id), one = size(NoteItem(text: "", lines: [ids[0]])), all = size(NoteItem(text: "", lines: ids))
        let perRow = Int((width + 8) / (one.width + 8)), rows = CGFloat((12 + perRow - 1) / perRow)
        precondition(perRow > 1 && rows > 1, "the case needs several rows of several times")
        precondition(all.width <= width && abs(all.height - (rows * one.height + (rows - 1) * 6)) < 1, "12 cited times fill \(rows) rows of \(perRow), none cut off: \(all), one is \(one)")
        let owner = size(NoteItem(text: "", lines: ids, owner: String(repeating: "Synthetic owner ", count: 8), due: "Thursday"))
        precondition(owner.width <= width && owner.height > all.height, "a long owner wraps inside the row: \(owner)")
    }
}

extension MeetingRecorder {
    fileprivate func showFixture(_ finished: [Meeting], live: Meeting?, leftovers: [String: Int] = [:], separating: Set<String> = [], unsaved: Set<String> = []) {
        meetings = finished; self.unsaved = unsaved; self.live = live; self.leftovers = leftovers; self.separating = separating
        meter.meLevel = 0.55; meter.themLevel = 0.35; meter.elapsed = live?.seconds ?? 0
        clock?.invalidate(); clock = nil
        onLiveChange?()
    }
}
