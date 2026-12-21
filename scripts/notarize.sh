#!/bin/zsh
# Notarizes and staples an app signed with Developer ID (see STROB3_SIGN in bundle.sh), then packs the
# stapled app in a zip ready to distribute.
#
#   STROB3_SIGN="Developer ID Application: Nombre (TEAMID)" ./scripts/bundle.sh
#   ./scripts/notarize.sh                      # build/STROB3.app, keychain profile STROB3-NOTARY
#
# The keychain profile is created once (notarytool asks for the app-specific password itself):
#   xcrun notarytool store-credentials STROB3-NOTARY --apple-id <apple-id> --team-id <TEAMID>
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/STROB3.app}"
PROFILE="${STROB3_NOTARY_PROFILE:-STROB3-NOTARY}"
NAME="$(basename "$APP" .app)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
UPLOAD="build/$NAME-notarize.zip"
OUT="build/$NAME-$VERSION.zip"

codesign --verify --strict --deep "$APP"
ditto -c -k --keepParent "$APP" "$UPLOAD"
xcrun notarytool submit "$UPLOAD" --keychain-profile "$PROFILE" --wait
rm -f "$UPLOAD"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"
rm -f "$OUT"
ditto -c -k --keepParent "$APP" "$OUT"
echo "Notarizada: $APP"
echo "Para distribuir: $OUT"
