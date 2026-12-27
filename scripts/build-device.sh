#!/bin/sh
# Builds Songbird for a real iPhone (Debug, automatic signing with the team in SONGBIRD_DEVELOPMENT_TEAM).
# The .app lands in the DerivedData path below.
# Extra arguments go to xcodebuild, e.g. CODE_SIGNING_ALLOWED=NO for a compile-only check.
#
# Signing uses Xcode's signed-in account. Only when no account is signed in does it fall back
# to the App Store Connect API key in ~/.appstoreconnect/api-key.env (ASC_KEY_ID,
# ASC_ISSUER_ID, ASC_KEY_PATH); the key can't register App IDs with capabilities, and with
# its flags present xcodebuild ignores the account. The key itself stays outside the repo.
set -eu
cd "$(dirname "$0")/.."
# Machine-specific settings (device, signing team, test server) live outside the repo; see CONTRIBUTING.md.
LOCAL_ENV="${SONGBIRD_LOCAL_ENV:-$HOME/.config/songbird/local.env}"
[ -f "$LOCAL_ENV" ] && . "$LOCAL_ENV"
TEAM=${SONGBIRD_DEVELOPMENT_TEAM:?set SONGBIRD_DEVELOPMENT_TEAM to your Apple developer team ID}
DERIVED="${SONGBIRD_DERIVED_DATA:-$HOME/.local/share/songbird/DerivedData}"
mise exec -- tuist generate --no-open >/dev/null

xcode_accounts() {
  python3 -c '
import os, plistlib
try:
    prefs = plistlib.load(open(os.path.expanduser("~/Library/Preferences/com.apple.dt.Xcode.plist"), "rb"))
    lists = prefs.get("DVTDeveloperAccountManagerAppleIDLists", {})
    print(sum(len(v) for v in lists.values() if isinstance(v, (list, dict))))
except Exception:
    print(0)'
}
ACCOUNTS_BEFORE=$(xcode_accounts)
echo "Xcode accounts before build: $ACCOUNTS_BEFORE" >&2
ASC_ENV="$HOME/.appstoreconnect/api-key.env"
if [ "$ACCOUNTS_BEFORE" = "0" ] && [ -f "$ASC_ENV" ]; then
  echo "No Xcode account signed in; signing with the App Store Connect API key." >&2
  . "$ASC_ENV"
  set -- \
    -authenticationKeyPath "$ASC_KEY_PATH" \
    -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
    "$@"
fi

status=0
xcodebuild \
  -workspace Songbird.xcworkspace \
  -scheme "${SONGBIRD_SCHEME:-Songbird}" \
  -configuration Debug \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates \
  -jobs "${SONGBIRD_JOBS:-1}" \
  COMPILER_INDEX_STORE_ENABLE=NO \
  DEVELOPMENT_TEAM="$TEAM" \
  "$@" \
  "${SONGBIRD_ACTION:-build}" || status=$?
echo "Xcode accounts after build: $(xcode_accounts)" >&2
exit $status
