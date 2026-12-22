#!/usr/bin/env bash
# Prints the Homebrew cask for a published release, with its checksum filled in.
#
#   scripts/cask.sh 0.1.0 > ../homebrew-claudock/Casks/claudock.rb
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/cask.sh <version>}"
SHA="$(curl -fsSL "https://github.com/Zawalid/Claudock/releases/download/v$VERSION/Claudock-$VERSION.dmg.sha256" | cut -d' ' -f1)"
[ -n "$SHA" ] || { echo "no checksum found for v$VERSION" >&2; exit 1; }
sed -e "s/@VERSION@/$VERSION/" -e "s/@SHA256@/$SHA/" packaging/homebrew/claudock.rb
