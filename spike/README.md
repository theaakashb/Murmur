# Standalone macOS feasibility spike

This standalone harness probes shortcuts, insertion and correction observation on a live Mac; it is not the dictation application. It uses native Swift, AppKit, ApplicationServices, and CoreGraphics without third-party Build from the repository root on macOS with Xcode 27.3 or later. It compiles every app source (the same glob `app/check.sh` uses) with the probe's own files:

```sh
. app/sources.sh
mkdir -p spike/.build
swiftc -swift-version 5 -target "$swift_target" -module-name DictationSpike "${app_sources[@]}" spike/*.swift -o spike/.build/dictation-spike
```

The deterministic checks for shortcuts, insertion and observation run in `app/check.sh` (`shortcut`, `controller`, `observation`); this harness only runs the live probes below, which never access another app or observe keyboard events unless asked.

board events.

Read-only field inspection, with time to focus a disposable field:

```sh
spike/.build/dictation-spike --inspect --delay 3
```

Global shortcut probe:

```sh
spike/.build/dictation-spike --listen --binding right-option
spike/.build/dictation-spike --listen --binding fn
spike/.build/dictation-spike --listen --binding ctrl-option-space
spike/.build/dictation-spike --listen --listen-seconds 2
```

Use Ctrl-C to exit. The listener observes rather than consumes shortcuts (except the Space of Control-Option-Space and Escape while recording, which need Accessibility for the active tap), simulates processing, and does not capture microphone audio. Conflict detection, first-word capture, and physical Fn/Right Option behavior require further real-device evidence. Permission preflight does not request grants.

Explicit synthetic insertion and optional bounded correction observation:

```sh
spike/.build/dictation-spike --insert-test --expected-app com.apple.TextEdit --observe --delay 3
```

Focus a disposable synthetic document before the delay expires. The expected bundle ID must match the actual foreground app; internal background-window focus is insufficient. This mode inserts `Acme dictation probe` once and never sends Return or submits a message. Try replacing `Acme` with `Akme`, reverting it, appending text, and leaving the field. Diagnostics show only whether an edit was seen, field metadata, and stop reasons; they do not print field text. Observation starts only after verified insertion with a span anchored at the original selection, since an AX write need not move the caret.

Browser fixtures are available locally:

```sh
python3 -m http.server 8765 --bind 127.0.0.1 --directory spike
```

Open `http://127.0.0.1:8765/fields.html` in the target browser. The page has a textarea, contenteditable rich-text field, and an empty password safety probe. It has no forms or scripts. Testing it does not establish Google Docs, Notion, or chat-app support. Stop the server with Ctrl-C after testing.

The observer polls at 100 ms for up to 60 seconds, follows the span when only the text around it changes, stops when one change covers both, and does not apply dictionary mappings. Its ledger checks demonstrate two distinct-session evidence and conflict/undo handling with a supplied eligibility rule; generic semantic eligibility remains unresolved. Transient edits between polls can be missed.

Clipboard fallback snapshots all readable pasteboard types and stages a unique ownership token with its text. It verifies focus, token, and change count before posting Command-V and restores only while token and count remain its own. NSPasteboard has no atomic compare-and-post or compare-and-restore; those remaining races need live clipboard-manager testing. The fixed 500 ms paste wait can return unverified in slower apps and never triggers an automatic retry.

The readable-field path accepts AXTextField/AXTextArea roles; AXWebArea and document roots do not provide a supported readable destination. Insertion can still attempt one clipboard paste into an unreadable external app after permission, secure-input, and focus checks. This standalone observer excludes browser text fields of unknown type; the app has a separate read-back-based path for them. A posted paste does not prove delivery or safe correction attribution.

No persistent recovery store exists in this spike. Do not use real or sensitive dictated content. Production insertion must save output first.
