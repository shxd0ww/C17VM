#!/usr/bin/env bash
# Build the c17vm-setup command-line tool. It links the same SetupCore the app
# uses, so download/resume/hash/extract behaviour can be tested on CI without a
# GUI session.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$ROOT/dist/c17vm-setup}"

mkdir -p "$(dirname "$OUT")"

swiftc -O -parse-as-library -o "$OUT" \
    "$ROOT"/app/C17VM/Paths.swift \
    "$ROOT"/app/C17VM/DiskImage.swift \
    "$ROOT"/app/C17VM/ArtifactIdentity.swift \
    "$ROOT"/app/C17VM/ArchiveInspector.swift \
    "$ROOT"/app/C17VM/ImageSet.swift \
    "$ROOT"/app/C17VM/PhoneProfile.swift \
    "$ROOT"/app/C17VM/SuperImageBuilder.swift \
    "$ROOT"/app/C17VM/GSIBoot.swift \
    "$ROOT"/app/C17VM/ADBClient.swift \
    "$ROOT"/app/C17VM/ProcessIO.swift \
    "$ROOT"/app/C17VM/Diagnostics.swift \
    "$ROOT"/app/C17VM/DownloadsWatcher.swift \
    "$ROOT"/app/C17VM/SHA256.swift \
    "$ROOT"/app/C17VM/ZipInfo.swift \
    "$ROOT"/app/C17VM/Downloader.swift \
    "$ROOT"/app/C17VM/SetupCatalog.swift \
    "$ROOT"/app/C17VM/SetupCore.swift \
    "$ROOT"/app/C17VM/EmulatorLauncher.swift \
    "$ROOT"/app/C17VM/GSIInstaller.swift \
    "$ROOT"/app/C17VM/DiskManager.swift \
    "$ROOT"/tools/c17vm-setup/CLI.swift

echo "Built $OUT"
