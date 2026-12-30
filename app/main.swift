import AppKit
import SwiftUI
import Combine

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let options: LaunchOptions
    let controller: AppController
    init(options: LaunchOptions) {
        self.options = options
        controller = AppController(environment: options.preview || options.testAudio != nil ? .fixture() : .live())
        super.init()
    }
    var window: NSWindow?
    var statusItem: NSStatusItem?
    let reportIssue = ReportIssuePresenter()
    lazy var meetingPanel = MeetingPanelPresenter(recorder: controller.meetingRecorder)
    private var meetingClock: AnyCancellable?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(controller.showInDock ? .regular : .accessory)
        NSApp.mainMenu = buildMainMenu()
        controller.openSettings = { [weak self] in self?.showWindow() }
        controller.readyNotifier.onOpen = { [weak self] pane in // Onboarding stays on its current step; otherwise the main window or the named pane.
            if let pane { self?.controller.screenRequest = .settingsPane(pane) }
            self?.showWindow()
        }
        controller.readyNotifier.guideShowing = { [weak self] in
            guard let self, let window = self.window else { return false }
            return self.controller.guideShowing && window.isVisible && !window.isMiniaturized
        }
        controller.readyNotifier.attach()
        controller.updateMenu = { [weak self] in self?.meetingPanel.indicatorChanged(); self?.refreshMenu() }
        // The meeting indicator shows whether or not the menu bar icon is otherwise visible.
        controller.meetingPanelChanged = { [weak self] in self?.meetingPanel.update() }
        meetingPanel.onPlacement = { [weak self] in self?.refreshMenu() }
        meetingClock = controller.meetingRecorder.meter.$elapsed.sink { [weak self] seconds in self?.showMeetingClock(seconds) }
        // A login-item launch starts quietly; any launch the user makes opens Settings.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        controller.start(); refreshMenu()
        if controller.environment.sendsNotifications { controller.announceModelUpdates() }
        if let audio = options.testAudio, let expectedApp = options.expectedApp {
            controller.checkSavedAudio(URL(fileURLWithPath: audio), expectedApp: expectedApp) { NSApp.terminate(nil) }
        } else if options.preview || !launchedAtLogin { showWindow() }
        if let seconds = options.quitAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { NSApp.terminate(nil) }
        }
    }
    private func buildMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "", target: AnyObject? = nil, modifiers: NSEvent.ModifierFlags = .command) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = target; item.keyEquivalentModifierMask = modifiers
        }
        func attach(_ menu: NSMenu) { let item = NSMenuItem(); item.submenu = menu; mainMenu.addItem(item) }
        let app = NSMenu()
        add(app, "About Murmur", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
        app.addItem(.separator())
        add(app, "Settings…", #selector(openSettings), ",", target: self)
        add(app, "Check for Updates…", #selector(checkForUpdates), target: self)
        app.addItem(.separator())
        add(app, "Hide Murmur", #selector(NSApplication.hide(_:)), "h", target: NSApp)
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", target: NSApp, modifiers: [.command, .option])
        add(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)), target: NSApp)
        app.addItem(.separator())
        add(app, "Quit Murmur", #selector(quit), "q", target: self)
        attach(app)
        mainMenu.addItem(standardEditMenuItem())
        let view = NSMenu(title: "View")
        for (index, (title, screen)) in [("Home", ScreenRequest.home), ("Insights", .insights), ("Meetings", .meetings), ("History", .history)].enumerated() {
            add(view, title, #selector(showScreen(_:)), "\(index + 1)", target: self)
            view.items.last?.representedObject = screen
        }
        let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: ""); viewItem.submenu = view; mainMenu.addItem(viewItem)
        let window = NSMenu(title: "Window")
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        add(window, "Close", #selector(NSWindow.performClose(_:)), "w")
        window.addItem(.separator())
        add(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: ""); windowItem.submenu = window; mainMenu.addItem(windowItem)
        NSApp.windowsMenu = window
        let help = NSMenu(title: "Help")
        add(help, "Welcome Guide…", #selector(openGuide), target: self)
        add(help, "Report an Issue…", #selector(openReportIssue), target: self)
        let helpItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: ""); helpItem.submenu = help; mainMenu.addItem(helpItem)
        NSApp.helpMenu = help
        return mainMenu
    }
    @objc func showScreen(_ sender: NSMenuItem) {
        controller.screenRequest = sender.representedObject as? ScreenRequest
        showWindow()
    }
    func showWindow() {
        if window == nil {
            let next = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            next.title = "Murmur"; next.titleVisibility = .hidden; next.titlebarAppearsTransparent = true; next.backgroundColor = Palette.paperNS
            next.contentView = NSHostingView(rootView: SettingsView(controller: controller))
            next.contentMinSize = NSSize(width: 880, height: 680); next.center(); next.isReleasedWhenClosed = false
            next.delegate = self
            window = next
        }
        NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil); controller.refreshPermissions(); controller.refreshHistory()
    }
    func refreshMenu() {
        // Show in Dock applies at once. Leaving the Dock can drop the window behind others.
        let policy: NSApplication.ActivationPolicy = controller.showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if window?.isVisible == true { NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil) }
        }
        let recording = controller.meetingRecorder.live != nil
        // While the menu bar is the meeting indicator the item shows even if the icon is otherwise hidden: a recording is never invisible.
        if !controller.showMenuBar && !meetingPanel.inMenuBar { if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }; statusItem = nil; return }
        if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        statusItem?.length = meetingPanel.inMenuBar ? NSStatusItem.variableLength : NSStatusItem.squareLength
        statusItem?.button?.imagePosition = meetingPanel.inMenuBar ? .imageLeading : .imageOnly
        statusItem?.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        showMeetingClock(controller.meetingRecorder.meter.elapsed)
        statusItem?.button?.image = recording ? NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Murmur: recording meeting notes")
            : controller.cleanupWarning ? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Murmur: AI cleanup unavailable") : Logo.menuBarImage
        let menu = NSMenu()
        let state = NSMenuItem(title: controller.phase.rawValue, action: nil, keyEquivalent: ""); state.isEnabled = false; menu.addItem(state)
        if controller.cleanupWarning {
            let warning = NSMenuItem(title: "⚠ AI cleanup unavailable", action: nil, keyEquivalent: ""); warning.isEnabled = false; menu.addItem(warning)
            let detail = NSMenuItem(title: "Dictation uses basic cleanup until AI returns.", action: nil, keyEquivalent: ""); detail.isEnabled = false; menu.addItem(detail)
            menu.addItem(withTitle: "Open Cleanup Settings…", action: #selector(openCleanupSettings), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "History…", action: #selector(openHistory), keyEquivalent: "").target = self
        if recording {
            if meetingPanel.inMenuBar { menu.addItem(withTitle: "Show Meeting Panel", action: #selector(showMeetingPanel), keyEquivalent: "").target = self }
            menu.addItem(withTitle: "Stop Meeting Notes", action: #selector(stopMeeting), keyEquivalent: "").target = self
        } else {
            let start = NSMenuItem(title: "Start Meeting Notes", action: nil, keyEquivalent: "")
            let sources = NSMenu()
            if SystemAudioTap.isSupported {
                for app in MeetingRecorder.runningCallApps() {
                    addMeetingSource(MeetingSource(name: app.name, bundleID: app.bundleID), title: app.name, to: sources)
                }
                sources.addItem(.separator())
                addMeetingSource(.everything, title: MeetingSource.everythingMenuTitle, to: sources)
            }
            addMeetingSource(.microphoneOnly, title: MeetingSource.microphoneOnlyMenuTitle, to: sources)
            start.submenu = sources; menu.addItem(start)
        }
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Report an Issue…", action: #selector(openReportIssue), keyEquivalent: "").target = self
        if controller.phase == .listening {
            menu.addItem(withTitle: "Finish Dictation", action: #selector(finish), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Cancel Recording", action: #selector(cancel), keyEquivalent: "").target = self
        } else if controller.canCancelRequest {
            // A cloud request in flight; canceling it inserts nothing.
            menu.addItem(withTitle: "Cancel Request", action: #selector(cancel), keyEquivalent: "").target = self
        }
        menu.addItem(.separator()); menu.addItem(withTitle: "Quit Murmur", action: #selector(quit), keyEquivalent: "q").target = self
        statusItem?.menu = menu
    }
    @objc func openCleanupSettings() { controller.screenRequest = .settingsPane(.cleanup); showWindow() }
    @objc func openSettings() {
        controller.screenRequest = .settings
        showWindow()
    }
    @objc func openHistory() { controller.screenRequest = .history; showWindow() }
    @objc func openReportIssue() { reportIssue.show(controller.diagnostics(), shortcut: controller.shortcutName) }
    @objc func openGuide() { controller.screenRequest = .guide; showWindow() }
    /// Keep configuration/recording errors visible even when Sparkle cannot open its dialog.
    @objc func checkForUpdates() { showWindow(); controller.checkForUpdates() }
    @objc func finish() { controller.stopRecording() }
    private func addMeetingSource(_ source: MeetingSource, title: String, to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: #selector(startMeeting(_:)), keyEquivalent: "")
        item.target = self; item.representedObject = source
    }
    @objc func startMeeting(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? MeetingSource else { return }
        controller.startMeeting(source)
    }
    @objc func stopMeeting() { controller.meetingRecorder.stop() }
    @objc func showMeetingPanel() { meetingPanel.expand() }
    /// The running timer beside the icon while the menu bar is the meeting indicator; only the text changes each second.
    private func showMeetingClock(_ seconds: TimeInterval) {
        guard let button = statusItem?.button else { return }
        let clock = MeetingExport.clock(seconds)
        button.title = meetingPanel.inMenuBar ? MeetingIndicator.menuBarTitle(elapsed: clock) : ""
        if meetingPanel.inMenuBar { button.setAccessibilityLabel("Murmur: recording meeting notes, \(clock)") }
    }
    @objc func cancel() { controller.cancelRecording() }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }
    /// Quit asks first when it would lose an unsaved meeting or stop one that is recording. Cancel is the default button.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Timed and probe launches quit unattended.
        guard options.quitAfter == nil, options.testAudio == nil, let warning = controller.meetingRecorder.quitWarning() else { return .terminateNow }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning; alert.messageText = warning.title; alert.informativeText = warning.detail
        alert.addButton(withTitle: "Cancel"); alert.addButton(withTitle: warning.confirm).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { controller.shutdown() }
}

extension AppDelegate: NSWindowDelegate {
    /// Closing or minimizing the main window takes the guide off screen; a notice it held back posts now.
    func windowWillClose(_ notification: Notification) {
        if controller.guideShowing { controller.readyNotifier.guideClosed() }
        controller.meetingRecorder.player.stop()
    }
    func windowDidMiniaturize(_ notification: Notification) { if controller.guideShowing { controller.readyNotifier.guideClosed() } }
}
MainActor.assumeIsolated {
    // Before anything reads a setting. Old permission rows would otherwise sit beside the new ones
    // in System Settings under the same name; tccutil needs no privileges for the user's own grants.
    if BundleIDMigration.run(into: .standard, current: Bundle.main.bundleIdentifier,
                             old: UserDefaults.standard.persistentDomain(forName: BundleIDMigration.oldIdentifier)) {
        let reset = Process(); reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "All", BundleIDMigration.oldIdentifier]
        reset.standardOutput = FileHandle.nullDevice; reset.standardError = FileHandle.nullDevice
        try? reset.run()
        WelcomeGuide.reopenForPermissions()
    }
    let options: LaunchOptions
    do { options = try LaunchOptions(arguments: Array(CommandLine.arguments.dropFirst())) }
    catch { fputs("Invalid launch options. Use --preview [--quit-after SECONDS], or --test-audio FILE --expected-app BUNDLE_ID.\n", stderr); exit(2) }
    let application = NSApplication.shared
    let delegate = AppDelegate(options: options)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
