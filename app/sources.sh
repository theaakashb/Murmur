# Source lists for build.sh, check_ui.sh and check.sh. Source this file; it sets project_root, swift_target and app_sources.
project_root="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
# The app needs the macOS 27.3 SDK from Xcode 27.3 or later: the Command Line Tools ship no SwiftUI macro plugin.
# The deployment target for build.sh and check_ui.sh (Info.plist's LSMinimumSystemVersion states it too).
swift_target="arm64-apple-macos14.0"
# The app is every Swift file in app/ except entry points: main.swift and the standalone check_*.swift.
app_sources=()
for f in "$project_root"/app/*.swift; do
  case "${f##*/}" in main.swift|check_*) ;; *) app_sources+=("$f") ;; esac
done
# The helper protocol is shared with the ModelBench runner, which compiles the same file.
app_sources+=("$project_root/module-one/models/Runner/Sources/ModelBench/HelperWire.swift")
app_sources+=("$project_root/module-one/models/Runner/Sources/ModelBench/SpokenNames.swift")
