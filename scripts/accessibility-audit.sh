#!/bin/zsh
# Runs Apple's accessibility audit on Songbird's pages in the simulator and prints what it finds, one line each.
#
#   scripts/accessibility-audit.sh [route,route…]
#
# Without routes it audits the fixture pages, which need no server. Other routes use the account the app is signed in to
# in that simulator. The simulator's UDID comes from SONGBIRD_SIMULATOR (environment or ~/.config/songbird/local.env).
# SONGBIRD_AUDIT_REUSE_BUILD=1 skips the build when only the routes changed.
set -euo pipefail
cd "${0:A:h}/.."

[[ -f ~/.config/songbird/local.env ]] && source ~/.config/songbird/local.env
: "${SONGBIRD_SIMULATOR:?Set SONGBIRD_SIMULATOR to a simulator UDID}"
DERIVED="${SONGBIRD_SIM_DERIVED_DATA:-$HOME/.local/share/songbird/DerivedData-sim}"
ACTION=test
[[ "${SONGBIRD_AUDIT_REUSE_BUILD:-0}" == 1 ]] && ACTION=test-without-building
LOG="$(mktemp -t songbird-audit)"

# `TEST_RUNNER_` is how xcodebuild hands an environment variable to the test.
TEST_RUNNER_SONGBIRD_AUDIT_ROUTES="${1:-}" xcodebuild \
  -workspace Songbird.xcworkspace \
  -scheme PhoneTouchTests \
  -destination "platform=iOS Simulator,id=$SONGBIRD_SIMULATOR" \
  -derivedDataPath "$DERIVED" \
  -jobs "${SONGBIRD_JOBS:-1}" \
  -only-testing:SongbirdUITests/AccessibilityAuditTests \
  COMPILER_INDEX_STORE_ENABLE=NO \
  "$ACTION" > "$LOG" 2>&1 || true

grep -a "^AUDIT" "$LOG" || { echo "The audit didn't run. Log: $LOG"; tail -20 "$LOG"; exit 1; }
