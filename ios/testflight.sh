#!/bin/sh
# Archives a Release build for TestFlight. The build number is the commit count, so every upload is higher than the last.
# Usage: ios/testflight.sh [upload]   (without "upload" it only archives)
set -eu
cd "$(dirname "$0")"
BUILD=$(git rev-list --count HEAD)
OUT=${TMPDIR:-/tmp}/murmur-testflight
rm -rf "$OUT"
xcodebuild -project Murmur.xcodeproj -scheme Murmur -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$OUT/Murmur.xcarchive" -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD" archive
echo "archived build $BUILD at $OUT/Murmur.xcarchive"
[ "${1:-}" = upload ] || exit 0
cat > "$OUT/export.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>method</key><string>app-store-connect</string><key>destination</key><string>upload</string></dict></plist>
P
xcodebuild -exportArchive -archivePath "$OUT/Murmur.xcarchive" -exportOptionsPlist "$OUT/export.plist" -exportPath "$OUT/export" -allowProvisioningUpdates
