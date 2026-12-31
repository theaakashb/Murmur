# Contributing to Murmur

This guide is for working on Murmur's source. To install the app, download it from [murmurdictation.com](https://murmurdictation.com). The root [README](README.md) covers privacy and building from source.

## Requirements

- An Apple Silicon Mac with Xcode 27.3 or later, which has the macOS 27.3 SDK the app needs and itself needs macOS 26.6 or later. The Command Line Tools alone cannot build the app: they lack a SwiftUI macro plugin. The app still runs on macOS 14 and compiles in Swift 5 language mode.
- Python 3 for the corpus and model scripts.

## Build

Run commands from the repository root. The first build needs internet access to fetch the pinned FluidAudio package and Sparkle archive. It does not download speech model weights.

```sh
app/build.sh
open runtime/Murmur.app
```

`build.sh` builds the pinned `ModelBench` helper and the managed local cleanup helper (`app/tools/build_cleanup_runner.sh`: a pinned mlx-swift-lm build whose Cmlx target is the checksum-verified official prebuilt framework, because the Command Line Tools have no Metal compiler; the first run downloads it), both incrementally every run, compiles the app with `-swift-version 5`, and signs both executables with Hardened Runtime. Development builds use `clouddev Development` if present, otherwise ad hoc; release builds use the audio-input entitlement, while development builds also disable library validation so the local signing identity can load Sparkle. Set `MURMUR_SIGN_IDENTITY` to use another identity; a stable identity keeps macOS permissions across rebuilds.

For distribution, first configure the update feed and public key described in [update packaging](app/UPDATES.md). `MURMUR_RELEASE=1` also requires a valid Developer ID Application identity and an existing notarytool Keychain profile. It signs with secure timestamps, submits for notarization, staples and validates the ticket, and runs Gatekeeper assessment; any failed step stops the build.

```sh
MURMUR_RELEASE=1 \
  MURMUR_SIGN_IDENTITY='Developer ID Application: YOUR NAME (TEAM_ID)' \
  MURMUR_NOTARY_PROFILE='your-existing-notary-profile' app/build.sh
```

`runtime/` and `spike/.build/` are ignored by Git. Do not commit audio, transcripts, model files or API keys.

## Documentation

Keep tracked documentation useful to users or contributors: setup, privacy, security reporting, licensing, maintained tool instructions and reproducible measurements with limitations. Keep conversation logs, agent handoffs, local installation evidence and private audits outside the repository. Moving a tracked file or adding it to `.gitignore` does not make it private; deleted files remain in Git history.

## Retiring a model

Every downloadable model is a `ModelFacts` (`app/ModelText.swift`) plus its pins in `module-one/models/artifact-pins.json`. The installed app version decides which pinned model it uses, so changing a model is a release change:

1. Update the model's pins (repository, revision, file sizes and checksums) and its notices (`THIRD_PARTY_NOTICES.md`, `app/Licenses`).
2. If the install folder changes, add the old folder to the model's `retired` list in its `ModelFacts`, for example `retired: [{ $0.appendingPathComponent("Library/Application Support/Dictation/Models/old-model") }]`. Keep earlier entries until no supported release still uses them.
3. Run `app/check.sh`.

What users see after updating:

- Sparkle's update dialog shows the release notes. `app/tools/package_update.sh` compares the app's pins with the last `v*` release tag and adds a "Model update" line naming each downloadable model whose revision changed, so the notes need no manual line. It stops if no earlier tag is fetched.
- At launch, a retired folder that still exists is deleted if the current model is installed. Otherwise the model's Settings row says the update uses a newer model and offers Download, and the first launch of that build posts a "Model update available" notification (for the local cleanup model, only while it is the chosen cleanup) (asking for notification permission if needed). Clicking it opens the Settings pane with the model.
- Downloading shows the size and license first, verifies every file, swaps the new folder in, then deletes the retired folders. A failed or cancelled download keeps the old folder.
- Every installed model has a Reinstall button that downloads the version pinned by the running app and replaces the files only after they verify. Murmur never downloads a model without the user confirming, with one exception: the welcome guide downloads the speech model and the local cleanup model once the user accepts the Terms and model licences by continuing on page 1 (the total size is shown and the download can be cancelled and resumed). Settings and every other path keep the consent sheet.
- If a release reuses a folder name with new contents, the file sizes no longer match the pins and the row shows the damaged-model message with Retry. Prefer a new folder name for each model version.

## Publication checks

Run the redacted secret scans in [SECURITY.md](SECURITY.md) before sharing a branch or making a release. Review all fetched branches and PR refs, and hosted content separately before changing repository visibility. Keep private audit evidence outside this tree.

## Checks

The checks are offline or loopback and synthetic; they do not record audio, insert text or inject keys. Run the ones that cover your change, and all of them before a release, from the repository root:

```sh
app/check.sh                      # all checks
app/check.sh cleanup providers    # only these
app/check.sh --list               # names
```

`app/check.sh` holds each check's source list in one table, which is that module's whole dependency set: add a source file there only when a check really needs it, and keep Foundation-only checks free of UI and controller files. Checks whose list includes `app` or files that use AppKit, SwiftUI, CryptoKit or `os` need macOS. `app_updater` needs the Sparkle archive from the app build and prints SKIP without it. The app itself is every `app/*.swift` except `main.swift` and `check_*.swift` (`app/sources.sh`), so a new source file needs no build-script edit. The scripts use the selected Xcode's SDK. If `xcode-select -p` prints the Command Line Tools, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

Visual fixture (macOS, temporary storage, no capture or insertion). `app/check_ui.sh --help` lists every flag. Always pass `--snapshot PATH` for unattended runs, or the window stays open. Before a release, inspect at least:

```sh
app/check_ui.sh --snapshot /tmp/murmur-home.png
app/check_ui.sh --light --compact --opaque --snapshot /tmp/murmur-home-light.png
app/check_ui.sh --settings-search --light --compact --snapshot /tmp/murmur-search-light.png
app/check_ui.sh --meetings --compact --light --snapshot /tmp/murmur-meetings.png
app/check_ui.sh --paste-failed --bubble-only --snapshot /tmp/murmur-paste.png
app/check_ui.sh --guide 1b --snapshot /tmp/murmur-guide-1b.png   # welcome guide; also 1t, 1l, 4s (sheets, with --compact), 2a-2r, 3a-3f, 4a-4j; add --light
```

Standalone probes are in the [insertion spike](spike/README.md) and [model tooling](module-one/models/README.md) guides. A synthetic fixture is not live capture, insertion, or provider evidence.

## Conventions

These are the patterns in the existing code and docs.

- Native Swift with Apple frameworks (Foundation, AppKit, SwiftUI, AVFoundation, Security). FluidAudio is the pinned Swift package; Sparkle is a separately pinned framework archive. Keep new logic Foundation-only where possible, so its check needs no UI files.
- Small concrete types per concern (one file per module, such as `Cleanup.swift` or `OpenAICompatible.swift`), not a plugin framework.
- Checks are standalone executables named `check_<module>.swift`, compiled by `app/check.sh` with the files they test. They exit non-zero on failure and need no external network, real keys or microphone; `check_http.py` uses a loopback server with synthetic data.
- Code must compile under `-swift-version 5`, which `build.sh` uses.
- Treat dictated text as untrusted data. Never log transcript text, API keys or response bodies; error reasons are content-free enums.
- Store API keys only in the Keychain. Never send transcripts, audio, dictionary entries or keys in update checks.
- Keep transcription routes fixed on failure. Preserve the guarded local fallback described in [provider integration](app/PROVIDERS.md); do not add model or provider substitutions without an explicit product decision.
- Document claims with evidence. In Markdown docs, distinguish measured results from assumptions and keep prose plain and short. Report device results only for the configuration actually measured.

## Commits

- Make small logical commits after each working checkpoint.
- Use Conventional Commit subjects: `type(scope): summary`, imperative and lowercase, such as `feat(cleanup): add …`, `fix(ui): …`, `docs(providers): …`, `test: …`, `refactor(app): …`. The scope is optional.
- Merge commits describe what is merged in plain words, such as "Merge cloud providers, Keychain credentials and GitHub update checker".
- Write commit messages as a human and do not add Codex co-author trailers.

## Windows

The Windows app is a C# port that lives on the `windows` branch. Read `windows/CONTRIBUTING.md` there first. It needs the .NET 10 SDK; the C# tests (`dotnet test windows/Murmur.Windows.slnx`) run on Windows, macOS and Linux, and the app itself builds on Windows only.

The Mac code is the source of truth. A Mac change to a ported file, or to shared data, needs a matching Windows change:

- `windows/porting.json` records the hash of every Swift file that has been ported.
- `python3 windows/tools/check_parity.py` fails when a ported Swift file changed after its port. `--update` records the new hashes once the C# is updated.
- Golden test files are exported from the Swift code by `windows/golden/generate.sh` on a Mac. Run it after changing ported logic or shared data, and commit what changes.

On a Mac, `app/check.sh windows_parity` does both: it regenerates the golden and shared files and checks `windows/porting.json`.

If you can't do the Windows part, say "Windows follow-up needed" in the PR.

## Licensing

Murmur's source is MIT licensed ([LICENSE](LICENSE)); contributions are accepted under the same license. Add any new dependency or model to [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) after checking its license at the pinned version.

Sparkle builds and release asset preparation are documented in [app/UPDATES.md](app/UPDATES.md). Public updates need an accessible GitHub feed and the existing production signing key; Developer ID signing and notarization are separate release steps.
