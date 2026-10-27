#!/bin/zsh
# Builds Foton.app (release) so macOS can grant it Local Network access for Art-Net/sACN.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Foton.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Foton "$APP/Contents/MacOS/Foton"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Foton</string>
  <key>CFBundleIdentifier</key><string>com.fran.foton</string>
  <key>CFBundleExecutable</key><string>Foton</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Foton envía DMX por Art-Net y sACN a los nodos de tu red.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Listo: $APP"
