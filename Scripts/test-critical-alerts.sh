#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -f "$repo_root/Loop/Managers/Alerts/UrgentLowGlucosePolicy.swift" ]]; then
    source_root="$repo_root/Loop/Managers/Alerts"
else
    source_root="$repo_root/LoopFollow/Alarm"
fi
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/urgent-low-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
for configuration in standard critical; do
    flags=()
    if [[ "$configuration" == critical ]]; then flags+=(-DCRITICAL_ALERTS_ENABLED); fi
    xcrun swiftc -module-cache-path "$test_dir/cache" ${flags[@]+"${flags[@]}"} \
        "$source_root/UrgentLowGlucosePolicy.swift" \
        "$source_root/UrgentLowGlucoseNotifier.swift" \
        "$repo_root/Scripts/critical-alert-tests/main.swift" \
        -o "$test_dir/tests"
    "$test_dir/tests"
done

# Exercise the real playback-recovery controller, not only a fake sound service.
bash "$repo_root/Scripts/test-urgent-low-playback.sh"
