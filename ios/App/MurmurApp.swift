import SwiftUI

enum AppEnv {
    /// Test seam: UI tests launch with -uitest to get fixtures instead of the real microphone, models and session.
    static let uitest = ProcessInfo.processInfo.arguments.contains("-uitest")
}

@main struct MurmurApp: App {
    @AppStorage("onboarded") private var onboarded = false
    init() {
        Fonts.register()
        if AppEnv.uitest { UserDefaults.standard.set(ProcessInfo.processInfo.arguments.contains("-onboarded"), forKey: "onboarded") }
    }
    var body: some Scene {
        WindowGroup {
            Group {
                if onboarded { RootView() } else { OnboardingView { onboarded = true } }
            }
            .background(Palette.ground.ignoresSafeArea())
            .tint(Palette.blue)
        }
    }
}
