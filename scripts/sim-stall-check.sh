#!/bin/sh
# Stutter, end to end, in the simulator: runs the app's own debug tours on the real screens (test listener, live
# server, muted) and prints how long the main thread was busy in one go at each kind of step, beside the last run's
# numbers. No phone needed.
#
#   scripts/sim-stall-check.sh               all three tours (about five minutes)
#   scripts/sim-stall-check.sh skips         one of: open, modes, skips
#
# What it can say: which step got slower or faster on the main thread between two builds, on the same Mac under
# similar load. What it can't: frame rates, the render server's hitches, or the phone's absolute numbers; for
# those, scripts/phone-hitch-test.sh on the phone. Numbers move with the Mac's load, so run both builds the same
# hour and read medians. History: ~/.local/share/songbird/inspect/stall-history.tsv.
#
# Don't run it under anything that pauses the simulator (a CPU limiter, for example): the tour signs in through a
# relay that has to keep answering.
set -u
cd "$(dirname "$0")/.."
# Machine-specific settings (device, signing team, test server) live outside the repo; see CONTRIBUTING.md.
LOCAL_ENV="${SONGBIRD_LOCAL_ENV:-$HOME/.config/songbird/local.env}"
[ -f "$LOCAL_ENV" ] && . "$LOCAL_ENV"
SIM=${SONGBIRD_SIMULATOR:-booted}
INSPECT=$HOME/.local/share/songbird/inspect
WHAT=${1:-all}
COMMIT=$(git rev-parse --short HEAD)$(git diff --quiet || echo "+")
OUT=$INSPECT/$(date +%Y%m%d-%H%M%S)-stalls
mkdir -p "$OUT"

tour() {
  label=$1; hold=$2; flags=$3
  python3 -I scripts/sim-tour.py --routes "${ROUTE:-now-playing-lyrics}" --passes dark \
    --server "${SERVER:-${SONGBIRD_TEST_SERVER:?set SONGBIRD_TEST_SERVER to the test server}}" --hold "$hold" --app-log-dir "$OUT/$label" \
    "--launch-args=-SongbirdDebugTour $flags -SongbirdDebugHitches" > "$OUT/$label.log" 2>&1
  status=$?
  xcrun simctl terminate $SIM me.joshpatra.songbird >/dev/null 2>&1
  [ $status -eq 0 ] || { echo "  $label: the tour failed"; tail -2 "$OUT/$label.log"; }
  /bin/cat "$OUT/$label"/* 2>/dev/null > "$OUT/$label.app.log"
  python3 -I scripts/stall-report.py "$OUT/$label.app.log" "$INSPECT/stall-history.tsv" "$COMMIT" "$label"
}

case "$WHAT" in
  open) tour open 30 "-SongbirdDebugOpenClose" ;;
  modes) tour modes 48 "-SongbirdDebugModeCycle" ;;
  skips) tour skips 36 "-SongbirdDebugSkips" ;;
  all)
    tour open 30 "-SongbirdDebugOpenClose"
    tour modes 48 "-SongbirdDebugModeCycle"
    tour skips 36 "-SongbirdDebugSkips"
    ;;
  *) echo "usage: $0 [open|modes|skips]"; exit 2 ;;
esac
echo "$OUT"
