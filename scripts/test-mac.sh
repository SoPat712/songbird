#!/bin/sh
# Runs every unit test natively on macOS (no simulator).
set -eu
cd "$(dirname "$0")/.."
DERIVED="${SONGBIRD_DERIVED_DATA:-$HOME/.local/share/songbird/DerivedData-mac}"
# A test's usual limit is one minute, which a busy Mac or a tool that pauses the tests can use up. Ten minutes
# here; Tests/*/TestPatience.swift reads it (xcodebuild strips the prefix).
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
