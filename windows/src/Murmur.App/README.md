# Murmur.App

The WinUI 3 tray app (unpackaged, self-contained) of Murmur, free, offline, private dictation (https://murmurdictation.com). It builds on Windows only (the XAML compiler is Windows-only).

```
dotnet build windows/Murmur.App.slnx
windows\src\Murmur.App\bin\x64\Debug\net10.0-windows10.0.22621.0\win-x64\Murmur.exe
```

It starts in the tray with no window. Opening it again while it runs brings its window forward (Welcome if that is open, otherwise Home). Default dictation key: hold Right Ctrl. Paste the last dictation: Ctrl+Win+Shift+V. Undo a cleanup while the "N changes" chip is up: its Undo button or Ctrl+Win+Z (taken only while the chip is showing). `--settings` and `--history` open that window at launch (development aid).

## Test hooks (see `windows/spec/test-hooks.md`)

| Variable | Effect |
| --- | --- |
| `MURMUR_DATA_DIR` | Data root instead of `%LOCALAPPDATA%\Murmur`. Credentials stay in memory, so Credential Manager is untouched. The single-instance lock is per data folder. |
| `MURMUR_SYNTHETIC_AUDIO` | Folder with `next.txt` naming a PCM16 or Float32 WAV; it is streamed in real time instead of the microphone. Also makes the keyboard hook accept injected keys (SendInput), which it ignores otherwise. |
| `MURMUR_TEST_EVENTS=1` | Content-free events in `<data dir>\diagnostics\events.jsonl`. |

Example (PowerShell, in the interactive session):

```powershell
$env:MURMUR_DATA_DIR = "C:\tmp\murmur-test"; $env:MURMUR_SYNTHETIC_AUDIO = "C:\tmp\synth"; $env:MURMUR_TEST_EVENTS = "1"
.\Murmur.exe
```

Put a `settings.json` in the data dir first to choose a route (for example `transcriptionRoute: "cloud"` with `customTranscriptionAPIBaseURL` and `customTranscriptionModel`).

## Privacy: learning from corrections

Settings → Writing → Learning. On by default; the first switch turns off everything below.

- **Readable fields (preferred).** After a paste, Murmur reads the one text box you pasted into through Windows UI Automation, for up to 60 seconds, to see whether you fixed a word of the dictated text. Only that dictated span is compared; the rest of the field is not kept. Password fields are never read.
- **Fallback for unreadable fields.** If an app does not expose its text (some code editors and web canvases), Murmur can follow the keys you type into that same field, for that one dictation only. This uses the keyboard hook that hold-to-talk already needs. The keys are interpreted in memory as edits to the dictated words and are never stored, logged or sent. It stops on a mouse click, a focus change, a password field, an input method (IME) or dead key, a shortcut such as undo, the next dictation, or after 60 seconds. "Learn only from readable fields" turns this fallback off.
- A correction is kept only after it settles and passes the same filter as on the Mac; learned spellings live in the dictionary, separate from History. Nothing is sent anywhere.
- Diagnostics (test events) record only fixed event names and counts.
- Because this combines a global keyboard hook with clipboard paste, some antivirus tools may flag unsigned builds; see `windows/PLAN.md`.

## Dictation languages

Choose languages in the Welcome Guide or **Settings → Dictation → Transcription**. Local English dictation uses Parakeet Unified. Murmur uses Parakeet TDT v3 when it covers every selected language, and Whisper large-v3-turbo for broader selections such as Hindi or Arabic. Download the recommended model once to dictate offline. With a multilingual selection, Murmur preserves the transcript and applies explicit spellings you added to Dictionary.

Language choices apply to dictation.

## UI

The tray opens Settings and History. In Settings, the speech model is under **Dictation → Transcription**, and the cleanup model is under **Writing**. Manage API keys under **Providers**.

The app follows the Windows theme. For visual tests, set `MURMUR_THEME=light` or `MURMUR_THEME=dark` together with a throwaway `MURMUR_DATA_DIR`. The indicator reports recording and processing without taking focus. Only the copy card accepts clicks.

## Layout

- `App.xaml.cs` tray icon, menu, single instance, window opening.
- `AppServices.cs` data root, settings, credentials, History, dictionary, launch purges.
- `Controller.cs` the dictation controller; `ShortcutSpec.cs` the dictation key setting.
- `IDictationProcessor.cs`, `RulesOnlyProcessor.cs` the cleanup seam and its stand-in.
- `Recorders.cs` microphone and synthetic capture sources.
- `Bubble.cs` the no-activate status window; `SettingsWindow.cs`, `HistoryWindow.cs`.
- `CredentialAdapter.cs`, `TestEvents.cs`, `Native.cs`, `AppInfo.cs`.
