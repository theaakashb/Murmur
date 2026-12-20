# Murmur for iPhone: handoff (2026-12-06)

Work is paused. This file is what a new agent needs to pick it up. The App Review notes are in `APP_REVIEW.md`.

## State

- Branch `ios`, pushed. It exists only on GitHub: the local worktree and local branch were removed on 2026-12-06 at the owner's request. Create a new worktree from `origin/ios` to continue.
- CI was green on `d7e94bb` (the commit before this file). 33 commits ahead of `main` and 13 behind; merge `origin/main` first and re-run the tests, because the iPhone target compiles shared files from `../app/`.
- Not merged to `main`, no pull request open.
- TestFlight: App Store Connect record "Murmur: Private Dictation", bundle `cc.clouddev.murmur.ios`. Build 1044 was uploaded on 2026-12-04 and Apple answered "Upload succeeded". The owner has seen the build in TestFlight. Nobody has reported installing or testing it.
- The owner's iPhone 16 Pro (iOS 27.3) has a Debug build from commit `c381f8e`: everything except the app icon and the TestFlight settings.

## Build and test

- Xcode 27.2. The project is generated: edit `project.yml`, then run `xcodegen generate` in `ios/`.
- `ios/build-llama.sh` builds the ignored `Packages/LlamaBinary/llama.xcframework` (skips when present). A new worktree has to run it once; it clones and builds llama.cpp.
- Tests: `xcodebuild -project Murmur.xcodeproj -scheme Murmur -destination 'platform=iOS Simulator,name=iPhone 17e' test`. About three minutes; the UI tests take most of it.
- Device builds need the ignored `ios/Local.xcconfig` with one line, `DEVELOPMENT_TEAM = <team id>`. The owner's copy and the three ignored `Resources/BenchClips/*.wav` files are kept outside git in `private-handoff/ios-local-files/` of the main checkout. Without the clips the app builds and only Diagnostics fails at runtime, but `xcodebuild test` fails to build ("clip12s.wav couldn't be opened"): copy the clips in from `private-handoff/ios-local-files/BenchClips/` before running the tests in a fresh worktree.
- `ios/testflight.sh` archives a Release build; `ios/testflight.sh upload` sends it to App Store Connect. The build number is the commit count.
- From a Mac with the phone attached, a Debug build launched with `-loadbench` writes `Documents/bench-loads.json`; `Documents/audio-log.txt` records audio-session events. Both are read with `xcrun devicectl device copy from`.

## Decisions the owner made

- Keyboard ships in v1, simplified on 2026-12-20: no typing keys (no number row, punctuation, delete, space, return or ABC key), no style picker and no Undo. It always shows the recording layout: Cancel top left, Finish top right, a waveform (flat idle, live recording) and one large centred record button; the globe key appears when the host needs an input-mode switch. The keyboard may open Murmur when Murmur isn't ready in the background (the top App Review risk, see `APP_REVIEW.md`).
- "Stay ready for" (was "Keep listening for"): Off, 5, 15 (default), "Until I turn it off".
- Wording: the idle state is "Ready in the background", never "Listening". The microphone is open (iOS shows the orange dot), audio is discarded except a 0.5 s pre-roll kept in memory, and nothing is recorded until a tap, so no copy may claim the microphone is off. "Recording" is said only during a dictation. Settings carries a short note on this and the battery cost.
- Music keeps playing during a dictation.
- The Live Activity ends when a dictation finishes; listening continues without it.
- Home shows "Ready in the background" and Stop, and Turn on when off; no countdown (a ticking timer read as recording). The keyboard's top bar shows a Ready chip and the Live Activity says "Murmur is ready" with Stop, neither with a countdown; tapping it offers Stop, which stops at once when idle and after the delivery when a dictation is in flight. A changed "Stay ready for" applies to a running session at once: the window restarts from the change.
- The keyboard says "Starting…" until the app confirms it is recording for that tap. After one second without confirmation it re-reads the session file, then cancels and opens Murmur; a Finish tapped meanwhile waits for the confirmation. While processing it re-reads the app's state every second and gives up when the app stops working on the request; 90 s is only the last resort.
- After the keyboard opens Murmur, a full screen says how to swipe back and offers "Start recording now". The keyboard adopts that recording and inserts its text.
- After the keyboard loses track of its own dictation (the phone was locked mid-dictation, so the extension was torn down or the field came back under a new identifier, or the user moved to another field), the next time it opens it takes that request over: still recording, it shows it (no "Murmur is already recording."); still processing, it waits; saved but never inserted and under 300 s old, it offers it at once with the "Insert this dictation?" preview. It marks the request like the go-back screen's (no field, `goBack`) so the usual adopt, late-answer and expiry paths handle it, asks before inserting, and inserts once. It reads only `request.json`, `session.json` and `pending.json`, never History. A failure note is not offered in another field.
- App Store name "Murmur: Private Dictation". No "keyboard" in the name.
- Four cleanup styles and no cleanup switches on iPhone (Settings, guide and keyboard): Tidy, then the Mac's Natural, Polish and Professional with the Mac's labels and help text. Tidy is the local rules alone with every rule on and never loads the cleanup model; it is what works when the cleanup model is unavailable. The style is picked in Settings and the guide; the keyboard no longer has a style picker and uses the stored style. Migration: a stored Faithful, or the old every-switch-off (Word for word) state, becomes Tidy; other stored styles stand; old switch values are ignored. Mac and Windows are unchanged.
- Cleanup model gate: `ProcessInfo.physicalMemory` of at least 5 GiB (`CleanupModelSupport`). iOS reports less than the installed memory (6 GB phones read about 5.5–5.6 GiB, 4 GB phones about 3.6–3.75 GiB), so 5 GiB passes every 6 GB and larger iPhone and no 4 GB one. Below it, Settings and the guide offer Tidy alone and say why, no cleanup GGUF is downloaded or loaded (Diagnostics included), a file an earlier build downloaded is deleted at launch, and a stored Natural, Polish or Professional becomes Tidy. In the guide's style step, all four styles show the sample sentence at once from the prewritten samples (Tidy from the local rules), with no cleanup model needed; live model output replaces the prewritten model styles only when the model is ready. A style the user taps is saved even while the cleanup model downloads; Continue without a tap saves Tidy unless the cleanup model is ready (then the stored style stands). A phone below the memory gate shows Tidy alone and saves Tidy.
- Guide copy (2026-12-19): the sample sentences use no personal names; the guide shows the Tidy output for the sample sentence before any download, and each page has one primary action, plain titles, and control names that match the app (Start recording, Finish, Open Settings, the keyboard's record button and checkmark, the back control at the top left).
- One speech model (`SpeechModel`) is shared by the guide and the live pipeline, with readiness shown as downloading, preparing, ready, or unloaded (freed under memory pressure; it reloads when listening starts or a dictation begins). The cleanup style lives only in the shared session. Cleanup stays on CPU and falls back to the local rules when the model is missing or cannot load.

## Platform facts, measured or checked

- A keyboard cannot record audio, cannot learn which app hosts it, and the app cannot send the user back. The swipe is the only return.
- A background app may not interrupt other audio: `setCategory(.record)` plus `setActive(true)` failed with 560557684 on the phone. Pausing music for a dictation is not available from the keyboard flow.
- The microphone indicator stays while listening is on. Holding the microphone is what keeps the app alive for the keyboard.
- First speech-model load after each install took 23 s on the iPhone 16 Pro, then 0.2 to 0.5 s. Cleanup model load: 3 s cold, 0.1 to 1.7 s after. The app now loads the speech model after its download and both models when listening starts.
- In the background on that phone: 26 s of audio transcribed in 0.23 s; a 45-word cleanup took 1.45 s on CPU (2 threads, 39 tokens/s); peak memory about 800 MB; Metal cleanup fails with `decodeFailed`, so cleanup is CPU only.
- Idle listening keeps a 0.5 s raw pre-roll ring and does no conversion or metering; the ring is converted and kept when a dictation starts. Waveform levels go to `waveform.json` with their own `levelChanged` note at 10 Hz, apart from `session.json` and `stateChanged`.
- Interruption began suspends capture without ending the session, and Home and the Live Activity say Paused until it ends; interruption ended with `shouldResume` reactivates and restarts capture, and without it listening stops with the old message. Route changes coalesce into one capture restart, and only a device change or route-configuration change restarts capture (our own `setCategory` and output-only changes do not, so the pre-roll survives a cold start). Memory warnings unload the cleanup model first, then the speech model under critical pressure, deferred until no dictation is transcribing or waiting on the speech load.
- `allowBluetoothA2DP` is set: the iOS 27.3 SDK header says it keeps a paired A2DP device as the output route while recording through the built-in microphone, so music stays on Bluetooth headphones. Bluetooth headset input (HFP) is off to keep music on its route. Bluetooth routes remain untested on a phone.

## Not verified on a phone

- The guide's "Say it out loud." page with a real download: the progress bar, the "Preparing" spinner, Start unlocking when the speech model is ready, and the first dictation of the sample sentence shown in Tidy. The style page's real cleanup-model previews (Natural, Polish, Professional) and its Tidy-only state when the model is missing or cannot load. The first-message walkthrough against the real keyboard and go-back screen.

- "Start recording now" on the go-back screen, and the keyboard adopting that recording.
- Locking the phone mid-dictation from the keyboard: whether iOS tears the extension down, whether the field returns under a new identifier, and whether the sleep interrupts the audio session. The tests cover each of these; the phone has not been checked.
- The keyboard opening Murmur one second after a tap when the app was killed.
- The Live Activity ending after a dictation.
- The keyboard's Ready chip and Stop, Home's Turn on and Stop, and the "Starting…" confirmation with a real app and keyboard process pair.
- "Until I turn it off" over hours: calls, other recording apps and memory pressure can still end the session.
- Transcription quality with music playing from the phone's speaker, and any Bluetooth headphone route.
- Any phone other than the iPhone 16 Pro, in particular ones with less memory.
- The Release build: every number above is from Debug builds.
- Battery cost of staying ready. Simulator numbers (Debug, iPhone 17e, models not downloaded): off 0.0% CPU and 39 MB footprint; ready in the background 1.5% CPU and 46 MB footprint, foreground or background, plus the loaded models on a phone. Phone steps for the owner: start from 100%, leave the phone idle with the screen off and not charging for an hour with Stay ready for set to Off, then read Settings > Battery > Murmur (usage and background time); repeat the hour with Until I turn it off, and compare the two.

## Open work, roughly in order

1. Set up: new worktree from `origin/ios`, copy `Local.xcconfig` and `BenchClips/` back from `private-handoff/ios-local-files/` in the main checkout, run `ios/build-llama.sh`. The owner keeps `private-handoff/`: never delete it, it is not in git.
2. Merge `origin/main`, run the tests on the small and large simulators in light and dark.
3. Install build 1044 from TestFlight on the owner's phone, or upload a newer build first.
4. Run the phone checks listed above.
5. Onboarding wording and flow polish. The owner said it needs it and has not yet named the screens.
6. Unit tests for the paths added without them: model warm-up, the keyboard adopting an app-started recording, the Live Activity ending, the go-back screen.
7. Diagnostics: `sessionAliveSec` records the same number whether the session survived the run or died at that moment. Record which.
8. `APP_REVIEW.md`: add that listening continues in the background with no Live Activity after the first dictation, and that audio mixes with other apps.
9. Not built: Dictionary correction learning (the Mac version needs Accessibility; a narrower version could learn from edits made while the Murmur keyboard is showing), "typing saved" on Home (iPhone History keeps no recording durations), the user's own provider.
10. Before an App Store release: EU trader status in App Store Connect (the owner's declaration), external TestFlight review, screenshots.

## Cold-start prototype (Control Center / Action button)

- Behind Settings › "Control Center recording" (App Group key `coldStartControlEnabled`, off by default). The widget bundle always includes the "Murmur Recording" control, so it is always listed in the Control Center and Action Button galleries; it renders disabled there until the switch is on.
- With the switch off, everything else behaves as before: the Live Activity keeps Stop and its original titles, `FinishDictationIntent` is inert (and hidden from Shortcuts), and the keyboard adopts a fieldless recording only while it is dictating ("Start recording now").
- The control runs `ColdStartRecordingIntent` (`AudioRecordingIntent` + `LiveActivityIntent`, `openAppWhenRun = false`), so the app is launched in the background when killed. It checks: flag on, microphone permission already granted, speech model downloaded, Live Activities enabled, not already recording. Failures throw a message the system can show, write a short failure notice into the Live Activity (12 s) through the session's controller so it stays up, and leave the message on Home.
- Capture starts with a fieldless keyboard request and the Live Activity shows "Murmur is recording" with Finish (`FinishDictationIntent`); it shows "Writing it down…" through processing and ends when the result is delivered. Every cold-start recording starts a new Live Activity when none is active: a second Control tap within the keep-listening window after a delivered dictation gets its own activity, because `AudioRecordingIntent` stops audio without one.
- The keyboard adopts the recording while it is talking, while it is processing, and after it finished while the keyboard was closed; in every case it sets the current field and asks "Insert this dictation?" first. The result expires like other unclaimed keyboard text after 300 s.
- Build 1105 on the owner's phone: after Finish in the Live Activity the keyboard showed "Tidying up" and then "Murmur stopped before answering. Check History." That message is the keyboard giving up because the app's session heartbeat was more than 5 s old, or the session ended or dropped the request, without an answer. It was not reproduced off the phone: the same flow with real clocks and 6.5 s of processing delivers in the simulator. Since then the keyboard still offers an answer that lands after it gave up (in the same field, asking before it inserts, and only within the 300 s lifetime), and processing holds background time from Finish until the answer is delivered.
- Event trace for the next phone test: Settings › Diagnostics › "Share event log" (works on TestFlight) shares the app's `audio-log.txt` and the keyboard's `keyboard-log.txt` (App Group). What to look for between `finish tapped in the Live Activity` and the keyboard's `gave up on <id>` line:
  - `heartbeat=` in the keyboard line is the heartbeat's age; `listening=` and `request=` say whether the session ended or moved on.
  - `heartbeat gap N s while processing` in the app trace: the app was suspended or its main thread blocked (stale heartbeat, app still alive).
  - A new `launch: process N` line with no `processing <id>: delivered` before it: the app was killed (memory or a crash) mid-processing; check the phone's crash and Jetsam reports.
  - `processing: text ready after N s` and `processing <id>: delivered after N s`: how long the models and History took; `processing: background time ran out` means iOS ended even the background-time hold.
  - `stop: session off (was processing, request <id> unanswered)`: something stopped the session (Stop, an interruption, a failed route restart).
- Build 1113: the owner reported the Control Center button "doesn't work correctly"; the exact symptom is still open. Nothing merged between 1105 and 1113 changes the Control start gates or the session's start and finish, and every Control flow passes end to end off the phone (`ColdStartMatrixTests`: killed or running app, keyboard open before or after the tap, Finish in the Live Activity or the keyboard, the keyboard view reappearing, Stay ready Off or 15 minutes). The trace now also says which of these happened, in order:
  - App: `cold start: control tapped` (the intent reached the app), then `cold start: refused: <why>` (a gate; "Murmur is already recording." is the silent one, with no notice) or `cold start: recording for request <id>`.
  - App: `live activity: started (recording)`, `live activity: request failed: <error>`, `live activity: not started, Live Activities are off`, and `live activity: ended`. A Control recording lasts only while a Live Activity is up: a refused request, or `ended` before `finish`, explains a recording that stops on its own.
  - Keyboard: `adopted <id> while recording|processing`, `adopted <id> after it finished`, `answer for <id> not shown: keyboard closed|field changed`, `failure for <id> shown: <why>`, `inserted <id>`. No `adopted` line means the keyboard never took the recording. Until this change a keyboard still showing an earlier failure panel (for example "Nothing heard") never took the next Control recording, whether it stayed on screen or reappeared; it now does.
- Not verified on a phone: whether iOS launches the app in the background from Control Center / Action button with the app killed, whether `AudioRecordingIntent` permits microphone capture there, whether the thrown error message is shown as an alert, whether the control appears in the Control Center and Action Button galleries (disabled until the switch is on), and whether a cold start works with the phone locked.
