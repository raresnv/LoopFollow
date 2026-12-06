#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/urgent-low-playback.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
if command -v xcrun >/dev/null 2>&1; then compiler=(xcrun swiftc); else compiler=(swiftc); fi
"${compiler[@]}" -module-cache-path "$test_dir/cache" \
    "$repo_root/LoopFollow/Alarm/UrgentLowGlucosePlaybackRecovery.swift" \
    "$repo_root/LoopFollow/Alarm/UrgentLowGlucoseVolumeOverride.swift" \
    "$repo_root/Scripts/urgent-low-playback-tests/main.swift" -o "$test_dir/tests"
"$test_dir/tests"
