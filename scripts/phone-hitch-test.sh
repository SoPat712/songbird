#!/bin/sh
# Measures stutter on a connected iPhone with iOS's own hitch metric (XCTHitchMetric), one PhoneHitchTests test or a set.
#
#   scripts/phone-hitch-test.sh tours            the five tours: no touches, the app drives itself (about 6 min)
#   scripts/phone-hitch-test.sh scrolls          the list scrolls: REAL TOUCHES (about 5 min)
#   scripts/phone-hitch-test.sh testSkips        one test
#
# Tours take over the screen like any launch: only while nobody is using the phone. Scrolls swipe on the screen:
# only when no call, FaceTime or floating video is on it (a synthesized touch lands there too). The app is launched
# muted and closed afterwards. The run installs the working tree's app, optimized,
# and leaves SongbirdUITests-Runner on the phone; remove it afterwards:
#   xcrun devicectl device uninstall app --device "$SONGBIRD_DEVICE_ID" me.joshpatra.songbird.uitests.xctrunner
#
# Prints one line per test and metric with its three values, and appends them to inspect/hitch-history.tsv
# (date, commit, test, metric, median, values) so a later run can be set beside an earlier one.
# Apple's bar for "Hitch Time Ratio": under 5 ms/s good, 5 to 10 noticed, over 10 bad. Noise here has been ±50%.
set -eu
cd "$(dirname "$0")/.."
# Machine-specific settings (device, signing team, test server) live outside the repo; see CONTRIBUTING.md.
LOCAL_ENV="${SONGBIRD_LOCAL_ENV:-$HOME/.config/songbird/local.env}"
[ -f "$LOCAL_ENV" ] && . "$LOCAL_ENV"
DEV=${SONGBIRD_DEVICE_ID:?set SONGBIRD_DEVICE_ID to the iPhone's UDID (xcrun devicectl list devices)}
WHAT=${1:?tours, scrolls or a test name}
INSPECT=$HOME/.local/share/songbird/inspect
OUT=${2:-$INSPECT/$(date +%Y%m%d-%H%M%S)-hitch-$WHAT}
DERIVED="${SONGBIRD_DERIVED_DATA:-$HOME/.local/share/songbird/DerivedData}"
case "$WHAT" in
  tours) TESTS="testLyricsPlaying testOpenAndClosePlayer testModeSwitches testUpNextPresses testSkips" ;;
  scrolls) TESTS="testScrollSongs testScrollAlbums testScrollArtists testScrollHome testScrollPlaylist testScrollArtistPage testScrollSearchResults" ;;
  *) TESTS=$WHAT ;;
esac
ONLY=""
for test in $TESTS; do ONLY="$ONLY -only-testing:SongbirdUITests/PhoneHitchTests/$test"; done
mkdir -p "$OUT"
mise exec -- tuist generate --no-open >/dev/null
rm -rf "$OUT/result.xcresult"
status=0
# shellcheck disable=SC2086
xcodebuild \
  -workspace Songbird.xcworkspace \
  -scheme PhoneTouchTests \
  -configuration Debug \
  -destination "platform=iOS,id=$DEV" \
  -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates \
  -jobs "${SONGBIRD_JOBS:-3}" \
  -resultBundlePath "$OUT/result.xcresult" \
  $ONLY \
  COMPILER_INDEX_STORE_ENABLE=NO SWIFT_OPTIMIZATION_LEVEL=-O \
  test > "$OUT/xcodebuild.log" 2>&1 || status=$?
grep -a "HITCHTEST" "$OUT/xcodebuild.log" | sed 's/^.*HITCHTEST /  /' || true
python3 -I scripts/hitch-report.py "$OUT/xcodebuild.log" "$INSPECT/hitch-history.tsv" "$(git rev-parse --short HEAD)" || true
echo "exit $status  $OUT"
exit $status
