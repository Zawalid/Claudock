#!/usr/bin/env bash
# Packs build/Claudock.app into build/Claudock.dmg, the app on the left and Applications on the right. The layout is
# scripts/dmg/settings.py (dmgbuild, no Finder scripting, so it also runs on CI). With SIGN_IDENTITY set, the image is
# signed with it too.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -d build/Claudock.app ] || { echo "run scripts/bundle.sh first" >&2; exit 1; }

VENV=build/dmg-venv
if [ ! -x "$VENV/bin/dmgbuild" ]; then
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install --quiet "dmgbuild==1.6.7"
fi

# A mounted "Claudock" volume makes the new image mount as "Claudock 1" and lose its layout.
if [ -d /Volumes/Claudock ]; then
  hdiutil detach /Volumes/Claudock -quiet || { echo "eject /Volumes/Claudock first" >&2; exit 1; }
fi

rm -f build/Claudock.dmg
CLAUDOCK_ROOT="$PWD" "$VENV/bin/dmgbuild" -s scripts/dmg/settings.py "Claudock" build/Claudock.dmg >/dev/null
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$SIGN_IDENTITY" --timestamp build/Claudock.dmg
fi
echo "built build/Claudock.dmg"
