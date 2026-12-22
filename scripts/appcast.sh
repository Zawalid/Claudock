#!/usr/bin/env bash
# Builds the update feed for a release: a signed zip of the app and the appcast Sparkle reads.
#
#   scripts/appcast.sh 0.1.0                  build/Claudock.app and build/notes.md, key from the login keychain
#   SPARKLE_ED_PRIVATE_KEY=... scripts/appcast.sh 0.1.0       key given as text (CI)
#
# Writes build/appcast/Claudock-<version>.zip and build/appcast/appcast.xml. Both are attached to the GitHub release;
# the app reads releases/latest/download/appcast.xml. Whoever holds the private key can ship an update to every
# install, and losing it strands every install: it lives in a GitHub secret and an offline backup, never in here.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/appcast.sh <version>}"
APP="${APP:-build/Claudock.app}"
NOTES="${NOTES:-build/notes.md}"
OUT="build/appcast"
BIN=".build/artifacts/sparkle/Sparkle/bin"

[ -d "$APP" ] || { echo "no app at $APP; run scripts/bundle.sh first" >&2; exit 1; }
[ -x "$BIN/generate_appcast" ] || { echo "no Sparkle tools at $BIN; run swift build first" >&2; exit 1; }

mkdir -p "$OUT"
find "$OUT" -mindepth 1 -delete
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/Claudock-$VERSION.zip"
# Sparkle shows these notes in the update window.
if [ -s "$NOTES" ]; then cp "$NOTES" "$OUT/Claudock-$VERSION.md"; fi

KEY_ARGS=(--account claudock)
if [ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]; then
  KEY_FILE="$(mktemp)"
  trap 'rm -f "$KEY_FILE"' EXIT
  printf '%s' "$SPARKLE_ED_PRIVATE_KEY" > "$KEY_FILE"
  KEY_ARGS=(--ed-key-file "$KEY_FILE")
fi

"$BIN/generate_appcast" "${KEY_ARGS[@]}" \
  --download-url-prefix "https://github.com/Zawalid/Claudock/releases/download/v$VERSION/" \
  --link "https://github.com/Zawalid/Claudock" \
  --maximum-versions 1 \
  --embed-release-notes \
  "$OUT"

[ -s "$OUT/appcast.xml" ] || { echo "no appcast was written" >&2; exit 1; }
grep -q "sparkle:edSignature" "$OUT/appcast.xml" || { echo "the appcast has no signature" >&2; exit 1; }
echo "wrote $OUT/appcast.xml and $OUT/Claudock-$VERSION.zip"
