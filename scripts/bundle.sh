#!/bin/zsh
# Builds Foton.app (release) so macOS can grant it Local Network access for Art-Net/sACN.
# `./scripts/bundle.sh dev` builds "Foton Dev.app" instead: its own bundle id, so it keeps separate
# settings, recent shows and autosave, and can run next to your real Foton for testing.
# `./scripts/bundle.sh cdj` builds "Virtual CDJ.app": virtual CDJ-3000s that send Pro DJ Link.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
EXEC="Foton"
USAGE="Foton envía DMX por Art-Net y sACN a los nodos de tu red."
if [[ "${1:-}" == "dev" ]]; then
  NAME="Foton Dev"; ID="com.fran.foton.dev"
elif [[ "${1:-}" == "cdj" ]]; then
  NAME="Virtual CDJ"; ID="com.fran.foton.virtualcdj"; EXEC="VirtualCDJ"
  USAGE="Virtual CDJ envía Pro DJ Link (estado, beats y metadata) a los equipos de tu red."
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
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>$USAGE</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Listo: $APP"
