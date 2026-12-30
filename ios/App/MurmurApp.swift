import SwiftUI

enum AppEnv {
    /// Test seam: UI tests launch with -uitest to get fixtures instead of the real microphone, models and session.
    static let uitest = ProcessInfo.processInfo.arguments.contains("-uitest")
    /// UI tests keep recordings in a folder of their own, so they never show or delete real ones.
    static let recordings = uitest ? URL.temporaryDirectory.appendingPathComponent("UITestRecordings", isDirectory: true) : RecordingArchive.appDirectory
}

@main struct MurmurApp: App {
    @AppStorage("onboarded") private var onboarded = false
    @Environment(\.scenePhase) private var scenePhase
    init() {
        Fonts.register()
        KeepListening.stored().store()   // a removed choice (60 minutes) becomes the default
        CleanupSettings.migrate(session: SharedStore())   // Faithful and every-switch-off become Tidy; the session becomes the style's single source
        AppLifecycleLog.install()   // launch, background, memory and termination lines in audio-log.txt
        ModelStore.shared.removeUnsupportedModels()   // a phone below the memory gate keeps no cleanup model on disk
        MemoryPressureRelief.shared.install()   // unload the cleanup model first, then speech under critical pressure
        if AppEnv.uitest { UserDefaults.standard.set(ProcessInfo.processInfo.arguments.contains("-onboarded"), forKey: "onboarded"); UserDefaults.standard.removeObject(forKey: "iosGuidePage"); UserDefaults.standard.removeObject(forKey: "iosGuidePicks"); UserDefaults.standard.removeObject(forKey: "iosGuideDetails") }
        #if DEBUG
        KeyboardSeed.applyFromLaunchArguments()
        #endif
    }
    var body: some Scene {
        WindowGroup {
            Group {
                if onboarded { RootView() } else { OnboardingView { onboarded = true } }
            }
            .background(Palette.ground.ignoresSafeArea())
            .tint(Palette.blue)
            #if DEBUG
            .task { if ProcessInfo.processInfo.arguments.contains("-loadbench") { await BenchRunner().runLoads() } }
            #endif
            .onOpenURL { url in if onboarded && !AppEnv.uitest { Task { await ListeningSession.shared.handle(url: url) } } }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, !AppEnv.uitest else { return }
                VoicePreference.shared.refresh()   // the keyboard writes the style to the shared session
                ListeningSession.shared.acknowledgeDeliveries()
                ListeningSession.shared.expirePending()
            }
        }
    }
}
