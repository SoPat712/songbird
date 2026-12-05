#!/bin/sh
# Runs one PhoneTouchTests test on a connected iPhone with real touches, and saves its screenshots.
# Only while nobody is using the phone (unlocked, on the cable) and no call, FaceTime or floating video is on its
# screen: a tap meant for Songbird lands on those. The app is launched muted
# and closed afterwards. The run installs the working tree's app and leaves SongbirdUITests-Runner on the phone;
# remove the runner afterwards:
#   xcrun devicectl device uninstall app --device "$SONGBIRD_DEVICE_ID" me.joshpatra.songbird.uitests.xctrunner
# Usage: scripts/phone-touch-test.sh <testName> [output folder]
set -eu
cd "$(dirname "$0")/.."
# Machine-specific settings (device, signing team, test server) live outside the repo; see CONTRIBUTING.md.
LOCAL_ENV="${SONGBIRD_LOCAL_ENV:-$HOME/.config/songbird/local.env}"
[ -f "$LOCAL_ENV" ] && . "$LOCAL_ENV"
DEV=${SONGBIRD_DEVICE_ID:?set SONGBIRD_DEVICE_ID to the iPhone's UDID (xcrun devicectl list devices)}
TEST=$1
OUT=${2:-$HOME/.local/share/songbird/inspect/$(date +%Y%m%d-%H%M%S)-touch-$TEST}
DERIVED="${SONGBIRD_DERIVED_DATA:-$HOME/.local/share/songbird/DerivedData}"
mkdir -p "$OUT"
mise exec -- tuist generate --no-open >/dev/null
rm -rf "$OUT/result.xcresult"
status=0
xcodebuild \
  -workspace Songbird.xcworkspace \
  -scheme PhoneTouchTests \
  -configuration Debug \
  -destination "platform=iOS,id=$DEV" \
  -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates \
  -jobs "${SONGBIRD_JOBS:-3}" \
  -resultBundlePath "$OUT/result.xcresult" \
  -only-testing:"SongbirdUITests/PhoneTouchTests/$TEST" \
  COMPILER_INDEX_STORE_ENABLE=NO SWIFT_OPTIMIZATION_LEVEL=-O \
  test > "$OUT/xcodebuild.log" 2>&1 || status=$?
grep -a "TOUCHTEST" "$OUT/xcodebuild.log" | sed 's/^.*TOUCHTEST /  /' || true
xcrun xcresulttool export attachments --path "$OUT/result.xcresult" --output-path "$OUT/pictures" >/dev/null 2>&1 || true
echo "exit $status  $OUT"
exit $status
