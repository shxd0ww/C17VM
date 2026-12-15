#!/usr/bin/env bash
# Package dist/C17VM.app into dist/C17VM.dmg.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/dist/C17VM.app"
DMG="$ROOT/dist/C17VM.dmg"
STAGE="$ROOT/dist/dmg-stage"

[[ -d "$APP" ]] || { echo "error: $APP not found; run scripts/build-app.sh" >&2; exit 1; }
command -v hdiutil >/dev/null || { echo "error: hdiutil not found (macOS only)" >&2; exit 1; }

rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "C17VM" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"

echo "Done: $DMG"
shasum -a 256 "$DMG"
