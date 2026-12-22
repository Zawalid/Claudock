#!/usr/bin/env bash
# Cuts a release on this Mac: tests, version, changelog heading, commit and tag. It never pushes.
#
#   scripts/release.sh 0.2.0 --dry-run    show the notes, change nothing
#   scripts/release.sh 0.2.0              then: git push origin main --follow-tags
#
# Write the changes under "## [Unreleased]" in CHANGELOG.md first.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [--dry-run]}"
DRY="${2:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "the version must look like 1.2.3" >&2; exit 1; }
[ "$(git branch --show-current)" = main ] || { echo "release from main" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "commit or set aside your changes first" >&2; exit 1; }
git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null && { echo "v$VERSION is already tagged" >&2; exit 1; }

NOTES="$(awk '/^## \[Unreleased\]/ {f=1; next} /^## \[/ {f=0} f' CHANGELOG.md)"
[ -n "$(printf '%s' "$NOTES" | tr -d '[:space:]')" ] || { echo "nothing under ## [Unreleased] in CHANGELOG.md" >&2; exit 1; }
if [ "$DRY" = "--dry-run" ]; then printf '%s\n' "$NOTES"; exit 0; fi

swift test --no-parallel

printf '%s\n' "$VERSION" > VERSION
awk -v v="$VERSION" -v d="$(date +%F)" '/^## \[Unreleased\]/ {print; print ""; print "## [" v "] - " d; next} {print}' \
  CHANGELOG.md > CHANGELOG.md.new
mv CHANGELOG.md.new CHANGELOG.md
git add VERSION CHANGELOG.md
git diff --cached --quiet || git commit -m "chore: release v$VERSION"
git tag -a "v$VERSION" -m "Claudock $VERSION"
echo "tagged v$VERSION; now: git push origin main --follow-tags"
