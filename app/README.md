# App development

This guide is for working on Murmur's source. To install the app, go to [murmurdictation.com](https://murmurdictation.com).

See the [main README](../README.md) for requirements, setup, privacy and data removal, and [CONTRIBUTING.md](../CONTRIBUTING.md) for build, signing and check commands. Run commands from the repository root.

## Source map

One file per concern; the app is every `app/*.swift` except `main.swift` and `check_*.swift`.

- **Dictation flow:** `Controller.swift` holds app state and the record → transcribe → deliver flow; `Controller+*.swift` hold one feature each (models, learning, meetings, keys, history, dictionary, cues, recovery, report). `Shortcut.swift`, `Capture.swift`, `AudioFormat.swift` (shared sample rate and silence level), `Session.swift`, `Insertion.swift`, `Observation.swift` and `ScreenReading.swift` are the shortcut, microphone, capture session, paste, correction watch and screen-context layers. `ModelHelper.swift` runs the ModelBench transcription helper process.
- **Text:** `Processing.swift` (settings and coordinator), `Settings.swift` (each persisted setting's key and default, once), `WritingModes.swift`, `Cleanup.swift` (pipeline), `CleanupTypes.swift`, `CleanupText.swift`, `CleanupGuard.swift`, `CleanupPrompt.swift`, `RuleCleaner.swift`, `Dictionary.swift`, `VoiceCues.swift` (voice cues: matcher, joiner and store), `Learning.swift` and `PrivateFiles.swift`. [Vocabulary routing](VOCABULARY.md) describes the transcription safeguards.
- **Cloud:** `ProviderTypes.swift`, `ProviderHTTP.swift`, `OpenAICompatible.swift`, `AppleCleanup.swift`, `LocalCleanup.swift` (managed local cleanup model and its helper client), `LocalCleanupFacts.swift`, `Credentials.swift`, `Routes.swift`, `CloudAudio.swift` and `KeyCheck.swift`. See [provider integration](PROVIDERS.md).
- **Storage:** `History.swift`, `HistoryRouter.swift`, `Retention.swift` (retention, caps, data removal), `Delivery.swift` and `Insights.swift`. `Diagnostics.swift` (Foundation only) holds the content-free facts and the prefilled email and GitHub links of Help → Report an Issue; `ReportIssueView.swift` is its window (a description box, with the diagnostics in an editable details section).
- **Models and updates:** `ModelManifest.swift`, `Digests.swift`, `ModelDownload.swift`, `ModelFiles.swift` (verification, and where the bundled pins and helper live), `ModelText.swift` (one `ModelFacts` descriptor per downloadable model, plus its row state) and `ModelFlow.swift` (the shared download, cancel and remove flow) verify, install and describe pinned model artifacts. `AppUpdater.swift` integrates Sparkle updates; [update packaging](UPDATES.md) covers release configuration and signing.
- **Meetings:** `Meetings.swift`, `MeetingStore.swift`, `MeetingExport.swift`, `MeetingRecorder.swift`, `MeetingCapture.swift`, `MeetingNotes.swift`, `MeetingSpeakers.swift`, `SpeakerModelSettings.swift`, `CallApps.swift` and `CallDetection.swift`.
- **Interface:** `DesignSystem.swift`, `SettingsView.swift`, `SettingsPaneViews.swift`, `SettingsPanes.swift`, `VoiceCuesPaneView.swift`, `HomeView.swift`, `HistoryView.swift`, `WelcomeGuide.swift`, `WelcomeGuideView.swift`, `Bubble.swift`, `MeetingsUI.swift` and `CallOfferUI.swift`.

Save recoverable text before attempting insertion. Never automatically retry an uncertain paste or send Return. Keep API keys and transcript contents out of logs. Test secure fields, permission loss, clipboard ownership and storage failures when changing these paths; synthetic checks do not establish live cross-app reliability.

## Settings and recovery

Toggles and route choices apply automatically. Provider URL and model fields apply on Return or focus loss; API keys require Save. Route choices, model IDs, endpoint URLs and custom-key destination bindings use UserDefaults; keys stay in the Keychain. Changing a custom endpoint requires saving its key for the new destination.

Settings → Modes includes Prompt Mode (say “prompt mode”), Email (“email mode”), and Notes (“notes mode”). These presets match at the start of a dictation and rewrite on AI cleanup routes. Edit a preset to see and change its baseline custom instructions; changes apply immediately. Delete removes any mode, including a preset, without restoring it on restart. Existing edited instructions and custom names are preserved when updating. The Mode determines the output type, while the editable instructions control the rewrite; ordinary cleanup safeguards remain separate. Rewrites can still omit or invent details, so review the result.

Settings → Cleanup offers four styles and no separate switches: Tidy and Natural run on this Mac, Polish and Professional on AI routes. Every style applies every edit (filler removal, spoken corrections, spoken lists, punctuation and capitalization, spoken commands and numbers); a writing mode chooses a style the same way, or follows Cleanup.

- **Tidy** runs only the local rules, with every rule on, and never the cleanup model or a provider, whatever the route; it is what the welcome guide offers when no model-based cleanup is available. Settings saved by older versions with every switch off (the former Faithful) open as Tidy; any other saved switches keep their style and are ignored from then on, including a writing mode's own. Tidy applies to plain dictation: a writing mode with a rewrite still rewrites through the model or provider. Cleanup runs on the Local model or a Custom Provider; a stored Local rules route opens as Tidy on the Local model.
- **Natural** (Strict in code) removes fillers and applies clear spoken corrections, otherwise keeping the wording. Local rules handle clear replacements such as “Monday, no wait, Thursday” and a short repair fragment such as “Monday. Actually, Thursday.” Full sentences beginning with “Actually” and ambiguous replacements stay unchanged by this rule.
- **Polish** opts into removing false starts and small grammar fixes while keeping the speaker's voice.
- **Professional** opts into broader grammar and phrasing changes, including restated corrections without punctuation. On the Local model and a Custom Provider, Polish and Professional output is trusted: the guard holds only malfunctions (an empty reply, an answer instead of the dictation, a truncated or overlong reply). On Apple Intelligence, and for Natural on the Local model, the full guard also checks names, numbers, negations and unexplained deletions, and may reject a useful rewrite when its intent cannot be established.

Polish and Professional also resolve a single-word “instead” fragment in one weekday, month, time or color slot: “Meet on Monday. Thursday instead.” becomes “Meet on Thursday.” This requires a period and the alternative immediately after the previous sentence's final word. Quotes, negated clauses or clauses joined with “and” or “or”, multiple targets, and generic noun alternatives such as “Let's make pasta. Pizza instead.” stay unchanged by local rules. The latter may express a correction, but text alone does not reliably establish its scope; use an explicit restatement when needed. Tidy and Natural do not apply this rule. Synthetic checks cover these boundaries; live speech recognition may punctuate them differently. [Certain]

If an AI rewrite fails its guard, processing first resolves independently guarded local spoken corrections, then tries guarded punctuation transfer onto those words. If transfer fails, it tries local rules, then the dictionary-applied transcript. Cleanup rejection or a provider error alone does not hold the dictation. The raw transcript stays in History when history is enabled; existing entries are not rewritten.

Settings → Cues (Writing group) saves a spoken cue and the text to insert, such as a link, an email address or a sign-off; the text may span lines. Two ways trigger one. Say the cue alone, ignoring case, surrounding whitespace and punctuation, and the text is inserted by itself, with no cleanup request. Or say `insert <cue>` or `paste <cue>`, optionally followed by `here`, anywhere in a dictation, and those words are replaced by the text: “Reach me at insert my LinkedIn here if you have questions.” A bare cue inside a longer dictation does not fire. Recognition punctuation, case and apostrophes do not matter, and the longest cue wins. Matching runs on the raw transcript, before dictionary spellings, so write a cue the way speech recognition writes it. The dictation is cut at each command; each stretch of spoken words goes through the ordinary dictionary and cleanup path on its own, like a cleanup section, and the stretches and texts are joined with single spaces. Cue text itself is never sent to a cleanup provider, judged by the guard, toned, respelled or capitalized. Words after a cue in mid-sentence keep the case they were spoken in, and words before one gain no period. With a writing mode, each stretch of words is rewritten separately, so a preset's whole-text rewrite (email layout, for example) applies to the stretches and not to the cue. History keeps the raw words and the text in the final version, plus a count of cues used; such an entry is not watched or edited for learning, and does not count toward Insights' words changed. Cues are stored as `cues.json` beside the dictionary, owner-only, at most 4,000 characters of text and 60 of cue; Delete All Data removes the file. A file that cannot be read turns cues off and is left as it is.

Each History entry also records diagnostics (October 22, 2026), all in the entry file with History's permissions and retention and never in the unified log: Whisper segments with scores, loud windows and whether each was dropped; the clip's p50/p90 peak and silence pre-check; the cleanup model's exact output, guard verdict, prompt hash and dictionary terms; screen context as the app and character counts only; the pasted span as last observed when the correction watch closed (only while "Learn from my corrections" is on, since the watch does not run otherwise); and seconds per stage. "Keep recordings for diagnostics (7 days)" in Settings → History & Privacy, off by default, also keeps each successful dictation's WAV in `history/recordings` for 7 days while History is saved. Read it all with `python3 -I app/tools/dictation_digest.py [-n 20] [--since 2h] [--json]`, which prints dictation text, so run it only on your own Mac.

If the dictionary or learning ledger cannot be read, dictation can still produce a transcript, but it is held in History for review until the data is repaired. Failed or interrupted insertion also leaves recoverable text; check the destination before explicitly pasting again to avoid duplication. Dismissing an error does not delete recovery data.

Settings → Transcription downloads the pinned model after showing its size, license declarations and links. The folder chooser also accepts an existing pinned model. Optional local dictionary-support weights are managed in Settings → Dictionary; their FluidAudio model folder may be shared with other apps. Removing user data leaves settings and model downloads in place; see the [data-removal guide](../README.md#removing-your-data).

## Interface fixtures

For isolated empty-history visual inspection, run the executable directly:

```sh
runtime/Murmur.app/Contents/MacOS/Murmur --preview
```

Preview disables shortcut capture and uses temporary history/retry storage. Permission buttons and settings controls are real controls; inspecting preview does not require using them. Prefer `app/check_ui.sh` for a synthetic fixture with an in-memory credential store; `--preview` is not a general sandbox for every setting or Keychain control.

`check_ui.sh` builds and runs the synthetic visual fixture with temporary storage, synthetic transcripts, and an error bubble. It performs no capture or insertion; dismissal asserts that recovery history remains. The fixture has a working Quit menu and closes its temporary storage on normal exit.

```sh
app/check_ui.sh
app/check_ui.sh --light
app/check_ui.sh --light --compact --opaque
app/check_ui.sh --bubble-only
app/check_ui.sh --credential-warning --recovery --bubble-only
app/check_ui.sh --listening --bubble-only
app/check_ui.sh --processing --bubble-only
app/check_ui.sh --saved --bubble-only
app/check_ui.sh --saved --learned --keep-notice --bubble-only
app/check_ui.sh --custom-transcription
app/check_ui.sh --cleanup-style 1 --section 2
app/check_ui.sh --light --dictionary
app/check_ui.sh --cues --snapshot /tmp/murmur-cues.png
app/check_ui.sh --cues --light --snapshot /tmp/murmur-cues-light.png
app/check_ui.sh --paste-failed --bubble-only
app/check_ui.sh --undo --bubble-only
app/check_ui.sh --not-pasted --bubble-only
app/check_ui.sh --listening --live-words --bubble-only
app/check_ui.sh --light --insights
app/check_ui.sh --insights --tall
app/check_ui.sh --history-off
app/check_ui.sh --empty --insights
app/check_ui.sh --light --guide 1
app/check_ui.sh --guide 4
app/check_ui.sh --settings --system-appearance
app/check_ui.sh --meetings --light
app/check_ui.sh --meetings --compact --light
app/check_ui.sh --meeting-live
app/check_ui.sh --call-offer --saved --bubble-only
app/check_ui.sh --meeting-settings --never --light
app/check_ui.sh --meeting-live --collapsed --fake-notch
app/check_ui.sh --consent
app/check_ui.sh --meetings --meeting-notes --light
app/check_ui.sh --meetings --meeting-notes --outdated --tall
app/check_ui.sh --meetings --transcript --compact --light
app/check_ui.sh --meetings --notes-choice
app/check_ui.sh --meeting-settings --tall
app/check_ui.sh --report-issue --light
```

`--meetings` seeds two synthetic meetings (one with hidden echo, one with leftover parts) and opens Meetings. `--meeting-live` also shows the live panel with a synthetic recording; with `--snapshot` it renders the panel, whose glass draws transparent offscreen. `--call-offer` shows Zoom's detection offer and `--call-offer-browser` Arc's; `--never` seeds the Never list shown with `--meeting-settings`. `--consent` opens the one-time consent sheet; quit it from the menu, since `--snapshot` does not close a sheet. `--meeting-notes` gives the first meeting synthetic notes and opens its Notes tab; `--outdated` marks them out of date. `--unsaved` marks the second meeting as not saved to disk, which shows the warning at the top of Meetings. `--transcript` opens the Transcript tab instead. `--notes-choice` opens the first-Stop notes route question; like `--consent`, quit it from the menu. The live panel fixture never uses the real display's notch; `--fake-notch` (with `--meeting-live --collapsed`) fakes a 14-inch one so the pill docks right of it. `--meeting-settings` opens Settings → Meetings with the meeting transcription and notes routes.

`--report-issue` opens the Report an Issue window with synthetic values; quit it from the menu, since `--snapshot` renders only that window. `--report-details` opens it with the details section expanded. The sheet opens with the empty description box focused, showing a prompt to dictate or type, and the diagnostics collapsed below it; Murmur never pastes into itself, except that a dictation made while an editable text view in its own window has focus (this box) is inserted into it directly.

`--section 3 --mode-editor` seeds the three presets and opens the Prompt Mode instruction editor.

The window opens on Home. `--insights` seeds timed dictations into four apps over 24 days and opens Insights; with `--empty` it shows the empty state, and `--history-off` shows the History-off state. `--guide STEP` opens the welcome guide at step 0–4; without it the fixture marks the guide finished. `--settings` opens Settings, `--tall` makes the window 1100 points tall where the screen allows, and `--system-appearance` stores System (or, with `--light` or `--dark`, that choice) without forcing the app's appearance, so the bubble follows macOS. `--snapshot PATH` renders the window offscreen to a PNG and quits, which works while the screen is locked.

`--live-words` with `--listening` shows the live-words bubble with a synthetic preview. `--paste-failed` shows the paste-failure card with a synthetic three-line text, and `--not-pasted` the same card for a dictation saved with Insert at the cursor off; `--undo` shows the Undo card without its 5-second timer. Settings → General shows the shortcut recorder, the sounds toggle and the Automatic microphone option without a flag.

`--dictionary` seeds three sample entries (one turned off); open Settings → Dictionary to see them. The fixture forces only its own appearance. `--compact` uses the minimum production window size, while `--opaque` forces the same opaque rendering branch used by Reduce Transparency for the settings/History view. The separately hosted floating bubble continues to use actual system accessibility settings.

`--cues` seeds two synthetic cues and opens Settings → Cues.

`--matrix` seeds the History delivery and held-result states in temporary storage, including one session-only row; `--empty` seeds no entries. `--light` sets both the fixture window and Settings appearance.

The developer audio probe requires both flags and must target a disposable field:

```sh
runtime/Murmur.app/Contents/MacOS/Murmur --test-audio /absolute/synthetic.wav --expected-app com.apple.TextEdit
```

This explicitly performs transcription and one insertion attempt. It preserves the supplied audio and uses temporary isolated history, retry audio, and dictionary storage, removed on exit. It does not modify the user's history or dictionary or use saved API keys. It cannot be combined with preview or timed quit; malformed flags exit before storage/UI initialization.
