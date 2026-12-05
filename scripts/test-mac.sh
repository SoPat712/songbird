#!/bin/sh
# Runs every unit test natively on macOS (no simulator, so only the compiler slot).
set -eu
cd "$(dirname "$0")/.."
DERIVED="${SONGBIRD_DERIVED_DATA:-$HOME/.local/share/songbird/DerivedData-mac}"
# The CPU guard stops the test process while the Mac is busy, so a test's one-minute limit is measured against
# time it spent stopped. Ten minutes here; Tests/*/TestPatience.swift reads it (xcodebuild strips the prefix).
export TEST_RUNNER_SONGBIRD_TEST_MINUTES="${TEST_RUNNER_SONGBIRD_TEST_MINUTES:-10}"
mise exec -- tuist generate --no-open >/dev/null
exec xcodebuild \
  -workspace Songbird.xcworkspace \
  -scheme UnitTests \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED" \
  -jobs "${SONGBIRD_JOBS:-1}" \
  COMPILER_INDEX_STORE_ENABLE=NO \
  "$@" \
  test
