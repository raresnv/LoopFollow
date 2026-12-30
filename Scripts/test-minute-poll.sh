#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/follow-minute.XXXXXX")
trap 'rm -rf "$work"' EXIT
source=LoopFollow/Controllers/Nightscout/BGData.swift
{
echo 'import Foundation'
sed -n '/^enum MinutePolling {/,/^}/p' "$source"
cat <<'SWIFT'
let minute: [Double] = [360,300,240,180,120,60]
var failed = 0
func check(_ name: String, _ expected: Double, _ age: Double, _ dates: [Double] = minute, _ source: String = "Nightscout", _ delay: Double = 10) {
    let actual = MinutePolling.delay(source: source, timestamps: dates, age: age, offset: delay) ?? (300 - age + delay)
    print(actual == expected ? "PASS" : "FAIL", name, actual)
    if actual != expected { failed += 1 }
}
check("new reading", 61, 9)
check("early fetch", 10, 60)
check("missed update", 30, 78)
check("old data", 60, 250)
check("one gap", 55, 15, [360,240,180,120,60])
check("Dexcom", 301, 9, minute, "Dexcom")
check("five minute source", 301, 9, [1500,1200,900,600,300,0])
check("too few samples", 301, 9, [360,300,240])
check("switched source", 301, 9, [600,300,240,180,120,60])
check("duplicate timestamps", 301, 9, [360,360,360,300,240,180])
check("future timestamp", 311, -1)
check("offset respected", 75, 15, minute, "Nightscout", 30)
check("bounded minimum", 10, 59, minute, "Nightscout", 1)
let gap = MinutePolling.delay(source: "Nightscout", timestamps: [600, 300], age: 9, offset: 10, linxDirect: true)
if gap != 61 { exit(1) }
print("PASS known LinX after interruption")
exit(failed == 0 ? 0 : 1)
SWIFT
} >"$work/main.swift"
xcrun swiftc -module-cache-path "$work/cache" "$work/main.swift" -o "$work/check"
"$work/check"
