# App development

This guide is for working on Murmur's source. To install the app, go to [murmurdictation.com](https://murmurdictation.com).

See the [main README](../README.md) for requirements, setup, privacy and data removal, and [CONTRIBUTING.md](../CONTRIBUTING.md) for build, signing and check commands. Run commands from the repository root.

## Source map

`ls app/` is the list: the app is every `app/*.swift` except `main.swift` and `check_*.swift` (`sources.sh`), one file per concern, so a new source needs no build edit. Open these first, then follow the naming.

- **Dictation flow:** `Controller.swift` holds app state and the record, transcribe, deliver flow; `Controller+*.swift` each add one feature (models, history, dictionary, meetings and so on). `Shortcut.swift`, `Capture.swift`, `Session.swift`, `Insertion.swift` and `Observation.swift` are the shortcut, microphone, session, paste and correction-watch layers. `LiveMeter.swift` holds the per-tick values (voice level, live words, meeting meters and clock) that only the bubble and the live meeting views observe. `Log.swift` is the shared timing logger; `ModelHelper.swift` runs the ModelBench transcription helper process.
- **Text:** `Processing.swift` is the settings and coordinator, `Settings.swift` holds each persisted setting's key and default once, and `Cleanup.swift` is the pipeline with its parts in `Cleanup*.swift`. [Vocabulary routing](VOCABULARY.md) describes the transcription safeguards.
- **Providers and routes:** `Routes.swift` and `ProviderTypes.swift` first; `OpenAICompatible.swift`, `AppleCleanup.swift` and `LocalCleanup.swift` are the cleanup engines. See [provider integration](PROVIDERS.md).
- **Storage:** `History*.swift`, `DataLocations.swift` (locations, removal, backup) and `PrivateFiles.swift` (owner-only files). `Diagnostics.swift` is Foundation only: the content-free facts and prefilled links of Help, Report an Issue.
- **Models and updates:** `ModelText.swift` has one `ModelFacts` descriptor per downloadable model, `ModelFlow.swift` the shared download, cancel and remove flow, `ModelManifest.swift`, `ModelDownload.swift` and `ModelFiles.swift` verify and install the pinned artifacts. `module-one/models/Runner/Sources/ModelBench/HelperWire.swift` (the line protocol with the helper) is compiled into both. `AppUpdater.swift` integrates Sparkle; [update packaging](UPDATES.md) covers release configuration and signing.
- **Meetings:** `Meetings.swift` (model) and `MeetingStore.swift`; the other `Meeting*.swift`, `Speaker*.swift` and `Call*.swift` files are recording, notes, speakers and call detection.
- **Interface:** `DesignSystem.swift` first (see [visual rules](DESIGN.md)); `ModelRowView.swift` is the model download row; views are the `*View.swift`, `*UI.swift` and `Settings*.swift` files; `CleanupStyle.swift` holds the cleanup-style and permission types the views and controller share.
- **Checks:** `check.sh` is the table of checks and their file lists, `check_<name>.swift` one check each, `check_ui.swift` the visual fixture.

Save recoverable text before attempting insertion. Never automatically retry an uncertain paste or send Return. Keep API keys and transcript contents out of logs. Test secure fields, permission loss, clipboard ownership and storage failures when changing these paths; synthetic checks do not establish live cross-app reliability.

## Settings and recovery

Toggles and route choices apply automatically. Provider URL and model fields apply on Return or focus loss; API keys require Save. Route choices, model IDs, endpoint URLs and custom-key destination bindings use UserDefaults; keys stay in the Keychain. Changing a custom endpoint requires saving its key for the new destination.

Settings → Modes includes Prompt Mode (say “prompt mode”), Email (“email mode”), and Notes (“notes mode”). These presets match at the start of a dictation and rewrite on AI cleanup routes. Edit a preset to see and change its baseline custom instructions; changes apply immediately. Delete removes any mode, including a preset, without restoring it on restart. Existing edited instructions and custom names are preserved when updating. The Mode determines the output type, while the editable instructions control the rewrite; ordinary cleanup safeguards remain separate. Rewrites can still omit or invent details, so review the result.

Settings → Cleanup offers four styles and no separate switches: Tidy and Natural run on this Mac, Polish and Professional on AI routes. Every style applies every edit (filler removal, spoken corrections, spoken lists, punctuation and capitalization, spoken commands and numbers); a writing mode chooses a style the same way, or follows Cleanup.

- **Tidy** runs only the local rules, with every rule on, and never the cleanup model or a provider, whatever the route; it is what the welcome guide offers when no model-based cleanup is available. Settings saved by older versions with every switch off (the former Faithful) open as Tidy; any other saved switches keep their style and are ignored from then on, including a writing mode's own. Tidy applies to plain dictation: a writing mode's rewrite (Email, Notes, Prompt Mode, custom) still runs on the model or provider when one is available, also when the mode follows a global Tidy. The former Local rules cleanup route is gone, since Tidy covers it: a stored Local rules route (the old default) opens as Tidy on the Local model, so Natural, Polish or Professional chosen later use the model.
- **Natural** removes fillers and applies clear spoken corrections, otherwise keeping the wording: local rules on a Custom Provider, the Local model's one guarded cleanup on the Local model. Local rules handle clear replacements such as “Monday, no wait, Thursday” and a short repair fragment such as “Monday. Actually, Thursday.” Full sentences beginning with “Actually” and ambiguous replacements stay unchanged by this rule.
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

`check_ui.sh` builds and runs the synthetic visual fixture with temporary storage and synthetic data. It performs no capture or insertion; dismissal asserts that recovery history remains. The fixture has a working Quit menu and closes its temporary storage on normal exit. `app/check_ui.sh --help` lists every flag with its meaning (the table is `fixtureFlags` in `check_ui.swift`). Flags combine.

Run unattended with `--snapshot PATH`, which renders the window to a PNG and quits; without it the window stays open. Sheets and the consent and notes-choice windows are not captured, so quit those from the menu. `MURMUR_TIP_PNG=PATH` also writes the tip card and `MURMUR_PILL_PNG=PATH` the bubble pill for the flags that show them. The live-panel flags ignore the real display's notch.

```sh
app/check_ui.sh --snapshot /tmp/murmur-home.png
app/check_ui.sh --light --compact --opaque --snapshot /tmp/murmur-home-light.png
app/check_ui.sh --meetings --compact --light --snapshot /tmp/murmur-meetings.png
app/check_ui.sh --meeting-live --snapshot /tmp/murmur-live.png
app/check_ui.sh --paste-failed --bubble-only --snapshot /tmp/murmur-paste.png
```

The developer audio probe requires both flags and must target a disposable field:

```sh
runtime/Murmur.app/Contents/MacOS/Murmur --test-audio /absolute/synthetic.wav --expected-app com.apple.TextEdit
```

This explicitly performs transcription and one insertion attempt. It preserves the supplied audio and uses temporary isolated history, retry audio, and dictionary storage, removed on exit. It does not modify the user's history or dictionary or use saved API keys. It cannot be combined with preview or timed quit; malformed flags exit before storage/UI initialization.
