#!/bin/sh
# Checks what ios/testflight.sh leaves behind, with a stand-in for xcodebuild. Builds and uploads nothing.
set -eu
cd "$(dirname "$0")/.."
T=$(mktemp -d)
SYS=$(getconf DARWIN_USER_TEMP_DIR)
OLD=$(mktemp -d "$SYS/XcodeDistPipeline.test-old-XXXXXX") # an earlier Murmur upload
mkdir -p "$OLD/Root/Payload/Murmur.app"
trap 'rm -rf "$T" "$OLD" $(cat "$T/made" 2>/dev/null)' EXIT
export TMPDIR="$T" SYS
OUT="$T/murmur-testflight"
mkdir "$T/bin"
cat > "$T/bin/xcodebuild" <<'X'
#!/bin/sh
while [ $# -gt 0 ]; do
  case "$1" in -derivedDataPath) dd=$2 ;; -archivePath) archive=$2 ;; -exportArchive) export=1 ;; esac
  shift
done
if [ "${export:-}" ]; then
  for app in Murmur Other; do
    d=$(mktemp -d "$SYS/XcodeDistPipeline.test-$app-XXXXXX"); mkdir -p "$d/Root/Payload/$app.app"; echo "$d" >> "$TMPDIR/made"
  done
  [ "$CODE" != 70 ] || exit 70
  exit 0
fi
mkdir -p "${dd:-$TMPDIR/shared}/Build"
[ "$CODE" != 65 ] || exit 65
mkdir -p "$archive"
X
chmod +x "$T/bin/xcodebuild"
PATH="$T/bin:$PATH"

fail() { echo "FAIL: $1" >&2; exit 1; }
run() { # run <exit code: 0, 65 when the archive fails, 70 when the upload fails> [upload]
  export CODE="$1"; shift; got=0
  rm -f "$T/made"
  ./testflight.sh "$@" > /dev/null || got=$?
  [ "$got" = "$CODE" ] || fail "exit code $got, not $CODE"
  [ ! -e "$OUT/DerivedData" ] && [ ! -e "$T/shared" ] || fail "build files left behind"
  [ -d "$OLD" ] || fail "an earlier run's folder was deleted"
}
made() { grep "test-$1-" "$T/made"; }

run 65
run 0
[ -d "$OUT/Murmur.xcarchive" ] || fail "no archive"
run 0 upload
[ -d "$OUT/Murmur.xcarchive" ] || fail "no archive after an upload"
[ ! -e "$(made Murmur)" ] || fail "Xcode's copy of Murmur left behind"
[ -d "$(made Other)" ] || fail "another project's folder was deleted"
rm -rf "$(made Other)"
run 70 upload
[ -d "$(made Murmur)" ] || fail "a failed upload's folder was deleted"
echo "testflight.sh: ok"
