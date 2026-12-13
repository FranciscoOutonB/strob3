#!/bin/zsh
# Turns Ableton Link on for LOCAL builds of Foton.
#
#   ./scripts/ableton_link.sh            # copy the prebuilt abl_link from R3NE
#   ./scripts/ableton_link.sh /path/dir  # or from a folder with libabl_link.a + abl_link.h
#   ./scripts/ableton_link.sh --off      # back to builds without Link
#
# Link is GPLv2+ and Foton is closed source: until Ableton's proprietary license is in place
# (link-devs@ableton.com), the SDK stays out of git and builds with Link are for local use only.
# Package.swift compiles Link in only when Vendor/AbletonLink/libabl_link.a exists.
set -euo pipefail
cd "$(dirname "$0")/.."
VENDOR="Vendor/AbletonLink"
if [[ "${1:-}" == "--off" ]]; then
  rm -f "$VENDOR/libabl_link.a" "$VENDOR/abl_link.h" "$VENDOR/LICENSE.md" "$VENDOR/SDK_COMMIT"
  echo "Ableton Link apagado. Recompila (./scripts/bundle.sh)."
  exit 0
fi
SRC="${1:-$HOME/R3NE DEV/swift-app/R3Ne/Vendor/AbletonLink}"
for f in libabl_link.a abl_link.h LICENSE.md; do cp "$SRC/$f" "$VENDOR/$f"; done
[[ -f "$SRC/SDK_COMMIT" ]] && cp "$SRC/SDK_COMMIT" "$VENDOR/SDK_COMMIT"
echo "Ableton Link encendido para builds locales. Recompila (./scripts/bundle.sh)."
