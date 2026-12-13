#!/bin/zsh
# Installs LinkKit (Ableton Link SDK for iOS) for the iPad app: the App Store build uses it.
#
#   ./scripts/linkkit.sh                 # downloads LinkKit 4.1.3 from github.com/Ableton/LinkKit
#   ./scripts/linkkit.sh /path/LinkKit.zip
#   ./scripts/linkkit.sh --off           # back to iPad builds without Link
#
# LinkKit is under the Ableton Link SDK License (not the GPL): free and royalty-free for App Store apps, but the
# SDK itself may not be redistributed, so it stays out of git in Vendor/LinkKit. See LEGAL.md and docs/APP_STORE.md.
set -euo pipefail
cd "$(dirname "$0")/.."
VENDOR="Vendor/LinkKit"
VERSION="4.1.3"
if [[ "${1:-}" == "--off" ]]; then
  rm -rf "$VENDOR"
  echo "LinkKit quitado. La app de iPad compila sin Ableton Link."
  exit 0
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ZIP="${1:-}"
if [[ -z "$ZIP" ]]; then
  ZIP="$TMP/LinkKit.zip"
  echo "Bajando LinkKit $VERSION…"
  curl -sSfL -o "$ZIP" "https://github.com/Ableton/LinkKit/releases/download/LinkKit-$VERSION/LinkKit.zip"
fi
mkdir -p "$TMP/x"
unzip -q "$ZIP" -d "$TMP/x"
[[ -d "$TMP/x/LinkKit.xcframework" ]] || { echo "El zip no trae LinkKit.xcframework." >&2; exit 1; }
rm -rf "$VENDOR"
mkdir -p "$VENDOR"
cp -R "$TMP/x/LinkKit.xcframework" "$TMP/x/LinkKitResources.bundle" "$TMP/x/LICENSE.md" "$VENDOR/"
echo "$VERSION" > "$VENDOR/VERSION"

# Clang module so Swift can `import LinkKit` (the headers are the same in every slice).
cat > "$VENDOR/module.modulemap" <<'MAP'
module LinkKit {
  header "LinkKit.xcframework/ios-arm64/Headers/ABLLink.h"
  header "LinkKit.xcframework/ios-arm64/Headers/ABLLinkSettingsViewController.h"
  header "LinkKit.xcframework/ios-arm64/Headers/ABLLinkUtils.h"
  link "LinkKit"
  link "c++"
  export *
}
MAP

# Included by FotonRemote/Base.xcconfig only when this file exists.
cat > "$VENDOR/LinkKit.xcconfig" <<'CFG'
SWIFT_INCLUDE_PATHS = $(inherited) $(PROJECT_DIR)/../Vendor/LinkKit
LIBRARY_SEARCH_PATHS[sdk=iphoneos*] = $(inherited) $(PROJECT_DIR)/../Vendor/LinkKit/LinkKit.xcframework/ios-arm64
LIBRARY_SEARCH_PATHS[sdk=iphonesimulator*] = $(inherited) $(PROJECT_DIR)/../Vendor/LinkKit/LinkKit.xcframework/ios-arm64_x86_64-simulator
STROB3_LINKKIT_BUNDLE = $(PROJECT_DIR)/../Vendor/LinkKit/LinkKitResources.bundle
CFG
echo "LinkKit $VERSION instalado en $VENDOR. Recompila la app de iPad."
