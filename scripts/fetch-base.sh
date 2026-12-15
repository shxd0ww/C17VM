#!/usr/bin/env bash
# Download the Android 17 ARM64 base into ~/Library/Application Support/C17VM.
# Thin wrapper around the same SetupCore the app uses.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT/scripts/build-cli.sh" >/dev/null
exec "$ROOT/dist/c17vm-setup" prepare base
