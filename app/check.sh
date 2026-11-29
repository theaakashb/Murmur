#!/bin/bash
# Runs the standalone checks: app/check.sh [name ...]; no names runs all, `--list` prints the names.
# Each line below is a check's whole dependency set, so a Foundation-only module stays provably
# Foundation-only (those checks also build on Linux; the ones with Digests use CryptoKit and need macOS). "app" means every app source (macOS only).
set -u
. "$(dirname "$0")/sources.sh"
wire="../module-one/models/Runner/Sources/ModelBench/HelperWire"
text="CleanupTypes CleanupText CleanupLexicon CleanupGuard RuleCleaner PrivateFiles Dictionary Learning HistoryCap DataLocations"
providers="AudioFormat CleanupTypes CleanupText ProviderTypes ProviderHTTP OpenAICompatible Credentials"
cloud="AudioFormat $text Cleanup Settings CleanupPrompt ProviderTypes ProviderHTTP OpenAICompatible Credentials VoiceCues Processing WritingModes"
meetings="AudioFormat HistoryCap CleanupText CallApps MeetingSource Meetings MeetingStore MeetingCap MeetingAudio MeetingExport MeetingNotes MeetingSpeakers $wire"
models="Digests ModelManifest ModelDownload"
deps() {
  case "$1" in
    launch) echo "LaunchOptions" ;;
    history) echo "CleanupTypes CleanupText PrivateFiles HistoryCap History ModelFiles ModelText DictationLanguages $wire $models" ;;
    controller) echo "app" ;;
    meeting_start) echo "app" ;;
    recording) echo "PrivateFiles AudioFormat HistoryCap Log Shortcut Capture Session" ;;
    speaker_flow) echo "Log PrivateFiles Capture CleanupTypes History ModelFiles ModelText DictationLanguages ModelFlow $models $meetings MeetingCapture MeetingRecorder SpeakerModelSettings DesignSystem" ;;
    delivery) echo "Delivery" ;;
    diagnostics) echo "Diagnostics" ;;
    dictionary) echo "$text" ;;
    voice_cues) echo "CleanupTypes CleanupText CleanupLexicon CleanupGuard RuleCleaner PrivateFiles Dictionary Learning VoiceCues" ;;
    processing) echo "$cloud Observation" ;;
    modes) echo "$cloud" ;;
    apple_cleanup) echo "$cloud Routes DictationLanguages CloudAudio AppleCleanup LocalCleanup" ;;
    routes) echo "$cloud Routes DictationLanguages CloudAudio KeyCheck AppleCleanup LocalCleanup AIEngine" ;;
    local_cleanup) echo "$cloud Routes DictationLanguages CloudAudio AppleCleanup LocalCleanup ../module-one/cleanup/Runner/Sources/LocalCleanupRunner/PromptHeader" ;;
    providers) echo "$providers" ;;
    voice_edit) echo "$providers CleanupLexicon CleanupGuard RuleCleaner EditPrompt" ;;
    voice_edit_trigger) echo "Log Shortcut EditTrigger EditShortcut" ;;
    shortcut) echo "Shortcut Log" ;;
    observation) echo "Observation" ;;
    insights) echo "Insights" ;;
    professional_hint) echo "CleanupText CleanupLexicon ProfessionalHint" ;;
    tips) echo "Insights SettingsPanes Tips" ;;
    meetings|speakers) echo "$meetings" ;;
    call_detection) echo "CallApps MeetingSource CallDetection" ;;
    model_ready) echo "ModelReady" ;;
    model_download) echo "$models ModelText DictationLanguages $wire" ;;
    app_services) echo "HistoryCap DataLocations $models ModelText DictationLanguages $wire HistoryRouter WelcomeGuide SettingsPanes AppUpdater" ;;
    boost_filter) echo "../module-one/models/Runner/Sources/ModelBench/BoostFilter" ;;
    worddiff) echo "WordDiff" ;;
    cleanup) echo "Cleanup CleanupTypes CleanupText CleanupLexicon CleanupGuard CleanupPrompt RuleCleaner" ;;
    *) return 1 ;;
  esac
}
swift_checks="launch history controller meeting_start recording speaker_flow delivery diagnostics dictionary voice_cues processing modes apple_cleanup routes local_cleanup providers voice_edit voice_edit_trigger shortcut observation insights professional_hint tips meetings speakers call_detection model_ready model_download app_services boost_filter cleanup worddiff"
script_checks="http update_config model_update_note"
if [ "${1:-}" = "--list" ]; then echo $swift_checks $script_checks; exit 0; fi
out="${TMPDIR:-/tmp}/murmur-checks"; mkdir -p "$out"; cd "$project_root" || exit 1
failed=""
run() {
  name="$1"
  case "$name" in
    http) python3 app/check_http.py; return ;;
    update_config) python3 app/tools/check_update_config.py; return ;;
    model_update_note) python3 -I app/tools/model_update_note.py --check; return ;;
  esac
  list="$(deps "$name")" || { echo "unknown check: $name (try --list)" >&2; return 1; }
  files=()
  for d in $list; do
    if [ "$d" = app ]; then files+=("${app_sources[@]}"); else files+=("app/$d.swift"); fi
  done
  swiftc -swift-version 5 "${files[@]}" "app/check_$name.swift" -o "$out/$name" || return 1
  if [ "$name" = cleanup ]; then python3 app/tools/build_cleanup_corpus.py && "$out/$name" app/cleanup-corpus.json; else "$out/$name"; fi
}
for name in ${@:-$swift_checks $script_checks}; do
  if run "$name" > "$out/$name.log" 2>&1; then echo "PASS $name"; else echo "FAIL $name (see $out/$name.log)"; failed="$failed $name"; fi
done
[ -z "$failed" ]
