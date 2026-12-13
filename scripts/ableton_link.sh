#!/bin/zsh
# Turns Ableton Link on for LOCAL builds of Foton.
#
#   ./scripts/ableton_link.sh /path/dir  # folder with libabl_link.a + abl_link.h + LICENSE.md
#   ABLETON_LINK_DIR=/path/dir ./scripts/ableton_link.sh
#   ./scripts/ableton_link.sh --off      # back to builds without Link
#
# Build libabl_link.a from https://github.com/Ableton/link (extensions/abl_link, CMake). Link is GPLv2+: the SDK
# stays out of git, and what you may distribute with it is in LEGAL.md. Package.swift compiles Link in only when
# Vendor/AbletonLink/libabl_link.a exists.
set -euo pipefail
cd "$(dirname "$0")/.."
VENDOR="Vendor/AbletonLink"
if [[ "${1:-}" == "--off" ]]; then
  rm -f "$VENDOR/libabl_link.a" "$VENDOR/abl_link.h" "$VENDOR/LICENSE.md" "$VENDOR/SDK_COMMIT"
  echo "Ableton Link apagado. Recompila (./scripts/bundle.sh)."
  exit 0
fi
SRC="${1:-${ABLETON_LINK_DIR:-}}"
if [[ -z "$SRC" || ! -f "$SRC/libabl_link.a" ]]; then
  echo "Falta la carpeta con libabl_link.a, abl_link.h y LICENSE.md (compílala desde github.com/Ableton/link)." >&2
  echo "Uso: ./scripts/ableton_link.sh /ruta/a/la/carpeta   o   ABLETON_LINK_DIR=/ruta ./scripts/ableton_link.sh" >&2
  exit 1
fi
for f in libabl_link.a abl_link.h LICENSE.md; do cp "$SRC/$f" "$VENDOR/$f"; done
[[ -f "$SRC/SDK_COMMIT" ]] && cp "$SRC/SDK_COMMIT" "$VENDOR/SDK_COMMIT"
echo "Ableton Link encendido para builds locales. Recompila (./scripts/bundle.sh)."
