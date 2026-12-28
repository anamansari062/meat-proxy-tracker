#!/bin/bash
# Builds a universal Meatcheck.app and packages it as dist/Meatcheck-<version>.dmg.
# Usage: ./scripts/release.sh 0.9.0 [build-number]
# Without MEATCHECK_SIGNING_IDENTITY the app is ad-hoc signed (not notarized), so people
# approve it once in System Settings → Privacy & Security → Open Anyway.
set -euo pipefail
TASK_PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$TASK_PROJECT_ROOT"
TASK_VERSION="${1:?usage: release.sh <version> [build-number]}"
TASK_BUILD="${2:-$(git rev-list --count HEAD)}"

MEATCHECK_UNIVERSAL=1 MEATCHECK_VERSION="$TASK_VERSION" MEATCHECK_BUILD="$TASK_BUILD" ./scripts/build-app.sh
codesign --verify --deep --strict dist/Meatcheck.app
lipo -info dist/Meatcheck.app/Contents/MacOS/Meatcheck

TASK_STAGE="$(mktemp -d)"
trap 'rm -rf "$TASK_STAGE"' EXIT
ditto dist/Meatcheck.app "$TASK_STAGE/Meatcheck.app"
ln -s /Applications "$TASK_STAGE/Applications"
TASK_DMG="dist/Meatcheck-$TASK_VERSION.dmg"
rm -f "$TASK_DMG"
hdiutil create -volname "Meatcheck $TASK_VERSION" -srcfolder "$TASK_STAGE" -fs HFS+ -format UDZO -ov "$TASK_DMG" >/dev/null
shasum -a 256 "$TASK_DMG" | tee "$TASK_DMG.sha256"
printf 'Built %s\n' "$TASK_DMG"
