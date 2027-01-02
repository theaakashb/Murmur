# Murmur

Murmur is a free, offline dictation app for Mac. Press a shortcut, speak, and the text appears in the field you are typing in. Speech is transcribed on your Mac, nothing leaves it unless you set up your own provider, and there is no account. Murmur is open source under the MIT License.

**Download Murmur and read the setup guide at [murmurdictation.com](https://murmurdictation.com).** It needs a Mac with Apple silicon and macOS 14 or later. The download is also attached to the [latest release](https://github.com/theaakashb/Murmur/releases/latest), and the app checks GitHub releases for updates.

With Homebrew:

```sh
brew install --cask theaakashb/tap/murmur-dictation
```

The optional local cleanup model, Murmur Cleanup 1.2B, runs on your Mac. On a 290-row selection set (Apple M3, 4-bit), its output was preferred over the cloud model gpt-oss-120b in 67% of blind pairwise comparisons; on a fresh held-out set of 290 rows it had 3.4% hard failures before Murmur's on-device guard. Through Murmur's own runner on an Apple M3 it is about 1.6 times faster than the previous Murmur Cleanup 2B (median 0.42 s against 0.67 s). The [model card](https://huggingface.co/clouddevaakash/murmur-cleanup-1.2b) has the method and the full results.

## Build from source

The rest of this page is for building Murmur yourself.

### Requirements

- Apple Silicon Mac (M1 or later). Intel is not supported.
- macOS 14 or later on Apple silicon. Apple Intelligence (writing modes and voice edit on local routes, and meeting notes) needs macOS 26; call-audio meeting capture needs macOS 14.2 (macOS 14.0 and 14.1 record the microphone only). The Liquid Glass bubble is used on macOS 26; older systems draw a standard material.
- Swift toolchain to build (the development host uses Swift 6.3.3).
- Permissions: Microphone, Accessibility, and Input Monitoring for dictation; System Audio Recording for meeting audio from other apps.

Development and performance testing has focused on an M3 MacBook Air with 16 GB of memory.

### Build

Install Xcode 27.3 or later before building (the app still runs on macOS 14). The Command Line Tools alone cannot build it.

```sh
git clone https://github.com/theaakashb/Murmur.git
cd Murmur
app/build.sh
open runtime/Murmur.app
```

The first build needs internet access to fetch pinned FluidAudio and WhisperKit sources and FluidAudio’s checksummed binary dependency. It does not download speech model weights.

For contributors, the [development guide](CONTRIBUTING.md) covers checks and fixtures. [Provider integration](app/PROVIDERS.md) explains the optional Custom Provider; [app development](app/README.md) covers settings, recovery, and test tools.

### First run

Open Settings, download the speech model (review its license first), and grant the permissions shown by the app. Local dictation needs no account or API key. A Custom Provider is optional and uses your own endpoint and key. Start with a disposable text field and synthetic speech; the default shortcut is Right Option: hold for at least 250 ms and release to finish, or double-press to keep recording until the next press. A lone short tap is canceled. Enable **Press once to start, again to stop** in Settings → General for single-press toggling. Review the shortcut and insertion options in Settings → General.

For an isolated interface preview with synthetic data and no capture or insertion, run:

```sh
app/check_ui.sh
```

See [SECURITY.md](SECURITY.md) for reporting and secret-scanning instructions.

## Privacy

Murmur keeps dictation local by default. Review these data flows before enabling optional features:

- Transcription and cleanup run on this Mac by default. Only three things use the network: model downloads (when you ask for one, or when the welcome guide starts them after you accept its Terms and model licences; the size is shown and you can cancel), update checks, and a Custom Provider you set up with your own key.
- Writing modes run on the AI engine that matches your cleanup choice: Apple Intelligence on this Mac (macOS 26) for local routes, or your Custom Provider. With the Local model, the Email, Notes and Prompt presets run on the Local model. A mode dictation is sent only to that engine.
- Voice edit (your dictation key when text is selected, a separate shortcut you record, or Off in Settings → Recording) sends the text you selected and your spoken instruction to the AI engine that matches your cleanup route, only when you press it: Apple Intelligence on this Mac for local routes, or your Custom Provider at its address. If that engine fails, the text is never sent to another one. When an edit is applied, History saves the original selection, your instruction and the result on this Mac, with the same retention and Delete All Data as dictations; with History Off nothing is kept after Murmur quits.
- A Custom Provider is opt-in. Settings displays the destination and data disclosure inline. Cloud transcription does not silently switch providers; failed or rejected AI cleanup can use local rules. It uses your own credentials where required; loopback servers can work without a key.
- API keys are stored in the macOS Keychain. The provider client redacts key representations and uses content-free errors; do not include keys in issue reports.
- Transcript history stays on the Mac with no cloud sync. Retention is 30 days by default, with six-month and forever options. History Off keeps new transcripts only until Murmur quits, but does not erase existing history or disable retry audio and dictionary learning. Each entry also keeps diagnostic detail (segment scores, cleanup output, timing) in the same file. Settings can optionally keep each dictation's recording for 7 days (off by default); Delete All Data removes it.
- Audio is not kept as a permanent history unless you turn on Settings → Meetings → Keep meeting audio, which is off by default. With it on, each meeting you start keeps one audio file on this Mac, with both sides of the call, for as long as the meeting itself (or its damaged file, if the meeting can no longer be read), and you can play it from any transcript line or note; delete it from the meeting, or with Delete All Data. It is not sent anywhere because of this setting, does not count towards the History size limit, and Murmur's own backups do not include it. Failed dictation audio, unfinished meeting chunks and call audio waiting for speaker separation can remain locally for up to 24 hours. Expiry is enforced while Murmur runs; quitting the app does not run a background deletion service.
- Voice cues (Settings → Writing → Cues) are saved in an owner-only file on the Mac and are never sent to a cleanup provider; the text of a cue reaches the destination exactly as saved. Bug-report diagnostics never include them.
- Correction learning is on by default. It observes edits to the inserted span for up to a minute; in unreadable fields it can use an in-memory key observer. Disable learning or require readable fields in Settings → Dictionary. Learned spellings are saved separately from transcript history. When the misheard word is an ordinary one, the word beside it is saved with it ("Claude Code" for "cloud code").
- Optional screen context is off by default. When enabled for AI cleanup, selected text, clipboard text and focused-window text can accompany the transcript to the chosen cleanup route.
- Meetings start only after your action. Review the capture source and notify participants before recording; meeting transcription and generated notes have separate route choices in Settings → Meetings. Cloud transcription sends meeting audio; cloud notes send transcript content and your notes.
- No transcript or audio telemetry.
- Help → Report an Issue shows a text block of versions, permission states, routes and model names, with no dictated text, audio, keys, dictionary entries, cues or endpoint addresses. You can edit it before choosing Email Report, which opens your mail app with the text addressed to bugs-murmur@clouddev.cc, or Open GitHub Issue, which opens your browser on a public, prefilled GitHub issue. Murmur itself sends nothing.
- Configured builds use Sparkle for GitHub-hosted updates. Automatic installation is off by default and can be enabled in Settings. Updates wait while dictation or meeting work is active; update checks do not send transcripts, audio, dictionary entries or provider keys.

## Removing your data

Settings → History & Privacy → Delete All Data removes local dictation and meeting history, generated and personal meeting notes, retry audio, kept meeting audio, dictionary, cues and learning data, held transcripts, and Murmur's API keys. Settings and downloaded models remain. It does not delete copies held by cloud providers, backups, or other applications.

For manual removal after quitting Murmur, including downloaded models:

```sh
# History, settings data, dictionary, cues, learned entries, retry audio and kept meeting audio
rm -rf ~/Library/Application\ Support/Dictation
# Downloaded models
rm -rf ~/Library/Caches/Dictation
# API keys: Keychain items with service "Murmur" (repeat until it reports none found)
security delete-generic-password -s Murmur
```

The folders still use the app's old name, Dictation. Optional dictionary-support weights are stored separately in `~/Library/Application Support/FluidAudio/Models/parakeet-ctc-110m-coreml`; other FluidAudio apps may share this folder, so remove them from Settings → Dictionary, which shows that warning. App preferences are stored under the bundle ID `cc.clouddev.dictation.development`; `defaults delete cc.clouddev.dictation.development` removes them. To revoke permissions, remove Murmur under System Settings → Privacy & Security → Microphone, Accessibility and Input Monitoring, plus System Audio Recording if you enabled meeting capture.

## Dictation languages

Choose languages in **Settings → Transcription**. Local English dictation uses Parakeet Unified. Murmur uses Parakeet TDT v3 when it covers every selected language, and Whisper large-v3-turbo for broader selections such as Hindi or Arabic. Download the recommended model once to dictate offline. With a multilingual selection, Murmur preserves the transcript and applies explicit spellings you added to Dictionary.

Language choices apply to dictation.

## Windows

The code for Murmur for Windows is on the `windows` branch. It needs Windows 11 22H2 or later on x64. Updates use Velopack and come from GitHub releases tagged `windows-v*`, which are never marked latest, so the Mac update feed ignores them. See [windows/](windows/) on that branch for the plan and build steps.

Everything runs on this PC unless you choose a cloud provider. Apart from the bundled Silero voice detector, each model below is downloaded only when needed and checked against a pinned hash.

| Job | Model | Licence |
| --- | --- | --- |
| English dictation | Parakeet Unified | NVIDIA Open Model License |
| Other languages | Parakeet TDT v3 | CC BY 4.0 |
| Other languages | Whisper large-v3-turbo | MIT |
| Cleanup | Murmur Cleanup 1.2B (GGUF) | LFM Open License v1.0 |
| Meeting notes | Gemma 3 4B | Gemma Terms of Use |
| Speaker separation | pyannote segmentation | MIT |
| Speaker separation | WeSpeaker embeddings | Apache-2.0 |
| Splitting long Whisper recordings | Silero VAD (bundled) | MIT |

Dictation speech, including Parakeet TDT and Whisper, runs on the CPU. Live words, local cleanup and local meeting notes use the GPU when **Use GPU when available** is on and a compatible GPU is found, and the CPU otherwise. Without a compatible GPU, local meeting notes show: "No compatible GPU found. Local meeting notes may take 10 minutes or more for a 30-minute meeting. A Custom Provider, or a PC with a compatible GPU, is much faster."

## License

Murmur is released under the [MIT License](LICENSE). Third-party licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Model weights are downloaded separately and are not bundled. The upstream Parakeet and Core ML conversion cards declare different licenses; the pinned manifest does not resolve the discrepancy. Review both declarations before downloading or redistributing weights.
