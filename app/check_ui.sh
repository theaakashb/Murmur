#!/bin/zsh
# Builds and runs only the isolated synthetic UI fixture.
set -eu
. "$(dirname "$0")/sources.sh"
fixture_path="$project_root/runtime/UIQA.app"
# Each run gets its own defaults domain so settings left by another run cannot change a render.
bundle_id="cc.clouddev.murmur.uiqa.$$"
cleanup() { defaults delete "$bundle_id" 2>/dev/null || true; rm -f "$HOME/Library/Preferences/$bundle_id.plist"; }
trap cleanup EXIT
trap 'exit 143' TERM INT HUP
mkdir -p "$fixture_path/Contents/MacOS"
swiftc -swift-version 5 -target "$swift_target" \
  "${app_sources[@]}" "$project_root/app/check_ui.swift" \
  -o "$fixture_path/Contents/MacOS/UIQA"
mkdir -p "$fixture_path/Contents/Resources"
cp -R "$project_root/app/Fonts" "$fixture_path/Contents/Resources/"
cp -R "$project_root/app/Images" "$fixture_path/Contents/Resources/"
cp "$project_root/windows/shared/lexicon/english-scowl-60.txt.gz" "$project_root/windows/shared/lexicon/english-names-60.txt.gz" "$fixture_path/Contents/Resources/"
cp "$project_root/module-one/models/artifact-pins.json" "$fixture_path/Contents/Resources/artifact-pins.json"
cp "$project_root/app/Info.plist" "$fixture_path/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable UIQA' "$fixture_path/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier '"$bundle_id" "$fixture_path/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName Murmur UI Check' "$fixture_path/Contents/Info.plist"
codesign --force --sign - "$fixture_path"
"$fixture_path/Contents/MacOS/UIQA" "$@"
