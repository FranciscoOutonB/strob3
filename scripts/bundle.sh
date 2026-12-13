#!/bin/zsh
# Builds Foton.app (release) so macOS can grant it Local Network access for Art-Net/sACN.
# `./scripts/bundle.sh dev` builds "Foton Dev.app" instead: its own bundle id, so it keeps separate
# settings, recent shows and autosave, and can run next to your real Foton for testing.
# `./scripts/bundle.sh decks` builds "Foton Decks.app": virtual players that send Pro DJ Link, for testing
# without hardware (`cdj` still works as an alias).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
# foton-design: MCP server / CLI to design layouts from Claude Code (see .mcp.json).
# Copy then rename: overwriting the binary in place (while the MCP server runs it) leaves macOS killing it.
mkdir -p build && cp .build/release/foton-design build/foton-design.tmp && mv -f build/foton-design.tmp build/foton-design
EXEC="Foton"
USAGE="Foton envía DMX por Art-Net y sACN a los nodos de tu red."
if [[ "${1:-}" == "dev" ]]; then
  NAME="Foton Dev"; ID="com.fran.foton.dev"
elif [[ "${1:-}" == "decks" || "${1:-}" == "cdj" ]]; then
  NAME="Foton Decks"; ID="com.fran.foton.decks"; EXEC="FotonDecks"
  USAGE="Foton Decks envía Pro DJ Link (estado, beats y metadata) a los equipos de tu red."
else
  NAME="Foton"; ID="com.fran.foton"
fi
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp ".build/release/$EXEC" "$APP/Contents/MacOS/$EXEC"
# App icon: the Icon Composer file (Liquid Glass, light/dark) compiled to Assets.car + a .icns fallback.
ICON_SRC="branding/strob3/STROB3.icon"
ICON_KEYS=""
if [[ "$EXEC" == "Foton" && -d "$ICON_SRC" ]]; then
  mkdir -p "$APP/Contents/Resources"
  xcrun actool "$ICON_SRC" --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 14.0 --app-icon STROB3 \
    --output-partial-info-plist "build/icon-partial.plist" >/dev/null
  ICON_KEYS="<key>CFBundleIconFile</key><string>STROB3</string><key>CFBundleIconName</key><string>STROB3</string>"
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
  <key>NSHumanReadableCopyright</key><string>© 2026 Francisco Outón. Compatible con Pro DJ Link; no afiliado ni respaldado por AlphaTheta/Pioneer DJ.</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>$USAGE</string>
  <key>NSMicrophoneUsageDescription</key><string>Analiza la música de una entrada de audio para que las luces reaccionen a ella.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Listo: $APP"
if [[ "$EXEC" == "Foton" && -f Vendor/AbletonLink/libabl_link.a && -z "${FOTON_NO_LINK:-}" ]]; then
  echo "Aviso: incluye Ableton Link (GPL). Solo para uso local; para distribuir: FOTON_NO_LINK=1 ./scripts/bundle.sh (ver LEGAL.md)."
fi
