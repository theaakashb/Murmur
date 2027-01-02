#!/bin/bash
# Runs the standalone checks: app/check.sh [name ...]; no names runs all, `--list` prints the names.
# Each table row is a check's whole dependency set, so a Foundation-only module stays provably
# Foundation-only. "app" means every app source (macOS only). The table is also the list of names.
set -u
. "$(dirname "$0")/sources.sh"
wire="../module-one/models/Runner/Sources/ModelBench/HelperWire"
names="../module-one/models/Runner/Sources/ModelBench/SpokenNames"
text="CleanupTypes CleanupText $names CleanupLexicon CleanupGuard RuleCleaner PrivateFiles Dictionary Learning HistoryCap DataLocations"
providers="AudioFormat Log CleanupTypes CleanupText $names ProviderTypes ProviderHTTP OpenAICompatible Credentials"
pipeline="AudioFormat Log $text Cleanup Settings CleanupPrompt ProviderTypes ProviderHTTP OpenAICompatible Credentials VoiceCues Processing WritingModes EditPrompt"
meetings="AudioFormat HistoryCap CleanupText $names CallApps MeetingSource Meetings MeetingStore MeetingCap MeetingAudio KeptAudio MeetingExport MeetingNotes MeetingSpeakers $wire"
models="Digests ModelManifest ModelDownload"
table="launch|LaunchOptions
history|CleanupTypes CleanupText $names PrivateFiles HistoryCap History ModelFiles ModelText DictationLanguages $wire $models
controller|app
meeting_start|app
recording|PrivateFiles AudioFormat HistoryCap Log Shortcut Capture Session
speaker_flow|Log PrivateFiles Capture CleanupTypes History ModelFiles ModelText DictationLanguages ModelFlow $models $meetings MeetingCapture LiveMeter MeetingPlayer MeetingRecorder SpeakerModelSettings DesignSystem
meeting_reload|Log PrivateFiles Capture CleanupTypes History ModelFiles ModelText DictationLanguages ModelFlow $models $meetings MeetingCapture LiveMeter MeetingPlayer MeetingRecorder SpeakerModelSettings DesignSystem
delivery|Delivery
diagnostics|Diagnostics
dictionary|$text EnglishLexicon
lexicon|EnglishLexicon
voice_cues|CleanupTypes CleanupText $names CleanupLexicon CleanupGuard RuleCleaner PrivateFiles Dictionary Learning VoiceCues
processing|$pipeline Observation EnglishLexicon
modes|$pipeline
apple_cleanup|$pipeline Routes DictationLanguages UploadAudio AppleCleanup LocalCleanup
routes|$pipeline Routes DictationLanguages UploadAudio KeyCheck AppleCleanup LocalCleanup AIEngine
local_cleanup|$pipeline Routes DictationLanguages UploadAudio AppleCleanup LocalCleanup ../module-one/cleanup/Runner/Sources/LocalCleanupRunner/PromptHeader
providers|$providers
voice_edit|$providers CleanupLexicon EditPrompt
voice_edit_trigger|Log Shortcut EditTrigger EditShortcut
shortcut|Shortcut Log
observation|Observation
insights|Insights
professional_hint|CleanupText $names CleanupLexicon ProfessionalHint
tips|Insights SettingsPanes Tips
meetings|$meetings
speakers|$meetings
call_detection|CallApps MeetingSource CallDetection
model_ready|ModelReady
model_download|$models ModelText DictationLanguages $wire
app_services|HistoryCap DataLocations $models ModelText DictationLanguages $wire HistoryRouter WelcomeGuide WelcomeGuideText Insights SettingsPanes AppUpdater
boost_filter|../module-one/models/Runner/Sources/ModelBench/BoostFilter $names
worddiff|WordDiff
cleanup|Cleanup CleanupTypes CleanupText $names CleanupLexicon CleanupGuard CleanupPrompt RuleCleaner
http|$providers
app_updater|AppUpdater"
deps() { echo "$table" | awk -F'|' -v n="$1" '$1 == n { print $2; found = 1 } END { exit !found }'; }
script_checks="update_config model_update_note ui_flags"
all="$(echo "$table" | cut -d'|' -f1 | tr '\n' ' ') $script_checks"
if [ "${1:-}" = "--list" ]; then echo $all; exit 0; fi
out="${TMPDIR:-/tmp}/murmur-checks"; mkdir -p "$out"; cd "$project_root" || exit 1
failed=""
run() {
  name="$1"
  case "$name" in
    update_config) python3 app/tools/check_update_config.py; return ;;
    model_update_note) python3 -I app/tools/model_update_note.py --check; return ;;
    ui_flags)
      # Every "--flag" literal the fixture parses must be a row of its fixtureFlags help table, and the reverse.
      n="$(grep -n '^let fixtureFlags' app/check_ui.swift | cut -d: -f1)"
      parsed="$(head -n $((n - 1)) app/check_ui.swift | grep -o '"--[a-z-]*"' | tr -d '"' | sort -u)"
      table="$(tail -n +"$n" app/check_ui.swift | grep -o '^    ("--[a-z-]*' | tr -d '( "' | sort -u)"
      [ -n "$parsed" ] && [ "$parsed" = "$table" ] || { diff <(echo "$parsed") <(echo "$table"); return 1; }
      return ;;
  esac
  list="$(deps "$name")" || { echo "unknown check: $name (try --list)" >&2; return 1; }
  files=()
  for d in $list; do
    if [ "$d" = app ]; then files+=("${app_sources[@]}"); else files+=("app/$d.swift"); fi
  done
  flags=()
  if [ "$name" = app_updater ]; then
    # Sparkle is not fetched by this script; the app build puts it in runtime/.
    sparkle="$(ls -d runtime/Sparkle-* 2>/dev/null | head -1)"
    [ -n "$sparkle" ] || { echo "no runtime/Sparkle-* (run app/build.sh first)"; return 77; }
    flags=(-parse-as-library -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/$sparkle")
  fi
  swiftc -swift-version 5 ${flags[@]+"${flags[@]}"} "${files[@]}" "app/check_$name.swift" -o "$out/$name" || return 1
  case "$name" in
    cleanup) python3 app/tools/build_cleanup_corpus.py && "$out/$name" app/cleanup-corpus.json ;;
    http) python3 app/check_http.py "$out/$name" ;;
    *) "$out/$name" ;;
  esac
}
for name in ${@:-$all}; do
  run "$name" > "$out/$name.log" 2>&1; status=$?
  if [ $status -eq 0 ]; then echo "PASS $name"
  elif [ $status -eq 77 ]; then echo "SKIP $name ($(cat "$out/$name.log"))"
  else echo "FAIL $name (see $out/$name.log)"; failed="$failed $name"; fi
done
[ -z "$failed" ]
