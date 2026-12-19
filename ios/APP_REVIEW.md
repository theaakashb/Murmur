# App Review working notes

Review date: 2026-12-04. This is a source review of the iOS prototype, not an App Store approval or a completed device audit. The [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and [privacy details guidance](https://developer.apple.com/app-store/app-privacy-details/) govern the final submission.

## Top risk: keyboard opens the containing app

`Keyboard/KeyboardModel.swift` walks the responder chain to reach `UIApplication` and open `murmur://listen` after a mic tap. Guideline 4.4.1 says keyboards must not launch other apps besides Settings. The containing app may be considered another app, and `UIApplication` use from an extension also needs an extension-safe API review. Treat this as a release blocker until Apple confirms the flow or the hop is removed. The fallback is the existing no-hop panel: tell the user Murmur isn't ready in the background and ask them to open Murmur themselves. Test this on a physical iPhone; the simulator UI tests do not prove keyboard-host behavior.

## Guideline assessment

- **2.5.1:** No private selector is intentionally used in the inspected app and keyboard code. The keyboard responder-chain access is the important exception requiring extension API and intended-use review. Enable extension-only API enforcement and resolve any errors before submission.
- **2.5.2:** The app downloads pinned model weights into its container, rather than intentionally downloading executable code. Review the exact shipped model formats and third-party dependencies against this rule; model download and execution have not been validated on device.
- **2.5.4:** The app declares the audio background mode and starts a real `AVAudioEngine` input session. It keeps the microphone session active while ready in the background (the "Stay ready for" window), including between dictations. Audio is discarded except a 0.5 s pre-roll kept in memory; nothing is recorded until the user taps the mic. The app says "Ready in the background", never that the microphone is off, and Settings explains the orange microphone dot and the battery cost. Whether this background behavior is acceptable to Apple and survives interruptions needs device testing and App Review guidance. Do not add silent audio to keep the process alive.
- **2.5.14:** The app requests microphone permission and has a "Murmur is ready" Live Activity and system microphone indicator. Verify permission, indication, stopping, interruptions, and all background states on a device. The Live Activity can be disabled, so the system indicator and in-app state must remain sufficient.
- **4.4 and 4.4.1:** The keyboard supplies characters and an input-mode switch, and has a Full Access off state in source. Verify typing, switch-key behavior, microphone availability and no-access state in several host apps. The app-launch hop is the top risk above.
- **4.5.3:** The inspected Live Activity describes the current background-ready session and provides a stop control; no promotional notification flow was identified. Confirm the final experience and metadata do not use Apple services for unsolicited messaging.
- **5.1.1:** Microphone purpose text exists in `Plists/Murmur.plist`. A privacy policy URL and complete disclosure of recording retention, incomplete recordings, History Off, dictionary learning, keyboard Full Access, and model downloads must be supplied and verified before submission. Disk-write failure can leave audio only in memory until recovered; closing the app can lose the unsaved portion.
- **5.1.2:** The intended transcription and cleanup paths are on device. Model downloads contact Hugging Face and the speech model provider's endpoints; networking metadata is necessarily visible to those services. Verify all SDK traffic, diagnostics exports, crash reporting, clipboard and user-initiated sharing before making a privacy claim. Do not claim a completed network audit.

## Privacy manifests and label

- App: `App/PrivacyInfo.xcprivacy` declares User Defaults reason `CA92.1`, no tracking, and an empty collected-data list. The app and shared Mac sources use User Defaults and private file metadata. Review the precise required-reason API list, including underlying file metadata calls, against the [Apple documentation](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) and add accurate declarations where needed.
- Keyboard: `Keyboard/PrivacyInfo.xcprivacy` currently declares no accessed API categories and no collected data. Verify transitive framework and shared-store calls, especially App Group file operations.
- Widget: `Widgets/PrivacyInfo.xcprivacy` currently declares no accessed API categories and no collected data. Verify transitive framework and shared-store calls.
- FluidAudio: the checked-out pinned source has no `PrivacyInfo.xcprivacy` found by filename scan. Its downloader uses file metadata APIs. Assess the complete SDK and its dependencies against Apple's required-reason list and arrange a correct SDK manifest when required; a source search is not a binary audit.
- llama.cpp: the locally built binary XCFramework has no privacy manifest found by filename scan. Audit the pinned source and both built slices for required-reason APIs and provide the appropriate framework manifest if required. Do not assume the app manifest covers a separate SDK.
- **Data Not Collected** is a proposed label, not a verified conclusion. Confirm the behavior of the final app and all third-party code and service providers, including network traffic and any future telemetry, against Apple's definition before entering the label in App Store Connect.

## Draft reviewer notes

Murmur is an on-device dictation app. Complete onboarding, grant microphone access, and download the speech and cleanup models. Start a dictation from Home, speak, and finish; the result is copied to the clipboard and appears in History when History is on. The keyboard can type without Full Access. With Full Access and Murmur ready in the background, its microphone control requests dictation from the containing app. The Live Activity shows that Murmur is ready in the background and has a stop control. Settings includes History retention and diagnostics.

The keyboard-to-app hop described above is under review and must be resolved before these notes are used for submission. Models and recording behavior require testing on a physical device. No reviewer credentials are required by the prototype.

## Keyboard hop and extension API check (2026-12-04)
`APPLICATION_EXTENSION_API_ONLY = YES` is set for the keyboard and widget targets. The hop reaches `UIApplication.open` by walking the responder chain from the keyboard view controller (no `UIApplication.shared`, no selectors, no private API). It compiles with the flag on (Xcode 27.2, simulator build). Whether Apple accepts it (4.4.1) is untested; the fallback is the "Murmur isn't ready in the background. Open Murmur to start." panel alone.
