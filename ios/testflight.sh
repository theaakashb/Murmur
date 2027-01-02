#!/bin/sh
# Archives a Release build for TestFlight. The build number is the commit count, so every upload is higher than the last.
# Usage: ios/testflight.sh [upload]   (without "upload" it only archives)
set -eu
cd "$(dirname "$0")"
BUILD=$(git rev-list --count HEAD)
OUT=${TMPDIR:-/tmp}/murmur-testflight
rm -rf "$OUT"
mkdir -p "$OUT"
trap 'rm -rf "$OUT/DerivedData"' EXIT
xcodebuild -project Murmur.xcodeproj -scheme Murmur -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$OUT/DerivedData" -archivePath "$OUT/Murmur.xcarchive" -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD" archive
echo "archived build $BUILD at $OUT/Murmur.xcarchive"
[ "${1:-}" = upload ] || exit 0
cat > "$OUT/export.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>method</key><string>app-store-connect</string><key>destination</key><string>upload</string></dict></plist>
P
xcodebuild -exportArchive -archivePath "$OUT/Murmur.xcarchive" -exportOptionsPlist "$OUT/export.plist" -exportPath "$OUT/export" -allowProvisioningUpdates
# Xcode leaves about 110 MB in the system's temp folder after an upload, and ignores TMPDIR. Only folders made since this upload began
# that hold Murmur are removed: another project may be uploading too. After a failed upload they stay, to look into.
find "$(getconf DARWIN_USER_TEMP_DIR)" -maxdepth 1 -name 'XcodeDistPipeline.*' -newerBm "$OUT/export.plist" \
  -exec test -d '{}/Root/Payload/Murmur.app' \; -exec rm -rf {} + || echo "uploaded, but Xcode's temp folders could not be cleaned up" >&2
