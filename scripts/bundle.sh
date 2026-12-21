#!/bin/zsh
# Builds STROB3.app (release) so macOS can grant it Local Network access for Art-Net/sACN.
# Bundle ids stay com.fran.foton*: settings, recent shows, autosave and permissions carry over from Foton.
# `./scripts/bundle.sh dev` builds "STROB3 Dev.app" instead: its own bundle id, so it keeps separate
# settings, recent shows and autosave, and can run next to your real STROB3 for testing.
# `./scripts/bundle.sh decks` builds "STROB3 Decks.app": virtual players that send Pro DJ Link, for testing
# without hardware (`cdj` still works as an alias).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
# foton-design: MCP server / CLI to design layouts from Claude Code (see .mcp.json).
# Copy then rename: overwriting the binary in place (while the MCP server runs it) leaves macOS killing it.
mkdir -p build && cp .build/release/foton-design build/foton-design.tmp && mv -f build/foton-design.tmp build/foton-design
EXEC="Foton"
USAGE="STROB3 envía DMX por Art-Net y sACN a los nodos de tu red."
if [[ "${1:-}" == "dev" ]]; then
  NAME="STROB3 Dev"; ID="com.fran.foton.dev"
elif [[ "${1:-}" == "decks" || "${1:-}" == "cdj" ]]; then
  NAME="STROB3 Decks"; ID="com.fran.foton.decks"; EXEC="FotonDecks"
  USAGE="STROB3 Decks envía Pro DJ Link (estado, beats y metadata) a los equipos de tu red."
else
  NAME="STROB3"; ID="com.fran.foton"
fi
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp ".build/release/$EXEC" "$APP/Contents/MacOS/$EXEC"
# Branding: the Icon Composer file (Liquid Glass, light/dark) and the amber accent color, compiled to
# Assets.car + a .icns fallback.
ICON_SRC="branding/strob3/STROB3.icon"
ASSETS_SRC="branding/strob3/App.xcassets"
ICON_KEYS=""
if [[ "$EXEC" == "Foton" && -d "$ICON_SRC" ]]; then
  mkdir -p "$APP/Contents/Resources"
  xcrun actool "$ICON_SRC" "$ASSETS_SRC" --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 14.0 --app-icon STROB3 --accent-color AccentColor \
    --output-partial-info-plist "build/icon-partial.plist" >/dev/null
  ICON_KEYS="<key>CFBundleIconFile</key><string>STROB3</string><key>CFBundleIconName</key><string>STROB3</string><key>NSAccentColorName</key><string>AccentColor</string>"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>$EXEC</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  $ICON_KEYS
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 Francisco Outón. Software libre (GPLv3+). Compatible con Pro DJ Link; no afiliado ni respaldado por AlphaTheta/Pioneer DJ.</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>$USAGE</string>
  <key>NSMicrophoneUsageDescription</key><string>Analiza la música de una entrada de audio para que las luces reaccionen a ella.</string>
</dict></plist>
PLIST
# Licenses travel with the app (before signing: adding files afterwards would break the signature).
mkdir -p "$APP/Contents/Resources"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE "$APP/Contents/Resources/NOTICE.txt"
WITH_LINK=""
if [[ "$EXEC" == "Foton" && -f Vendor/AbletonLink/libabl_link.a && -z "${FOTON_NO_LINK:-}" ]]; then
  # Link is GPLv2+: a build that includes it carries its license.
  cp Vendor/AbletonLink/LICENSE.md "$APP/Contents/Resources/AbletonLink-LICENSE.md"
  WITH_LINK=1
fi
# STROB3_SIGN="Developer ID Application: …" signs for distribution (hardened runtime + timestamp, needed to
# notarize with scripts/notarize.sh). Without it the app is signed ad hoc, for this Mac only.
if [[ -n "${STROB3_SIGN:-}" ]]; then
  codesign --force --options runtime --timestamp --entitlements scripts/STROB3.entitlements \
    --sign "$STROB3_SIGN" "$APP"
  codesign --verify --strict --deep "$APP"
else
  codesign --force --sign - "$APP"
fi
echo "Listo: $APP"
if [[ -n "$WITH_LINK" ]]; then
  echo "Incluye Ableton Link (GPLv2+). Se puede distribuir bajo la GPL con el código fuente de esta versión (ver LEGAL.md)."
fi
