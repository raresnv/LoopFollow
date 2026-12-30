#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/follow-activity.XXXXXX")
trap 'rm -rf "$work"' EXIT
{
echo 'import Foundation'
sed -n '/^struct LiveUpdateDelivery {/,/^}/p' LoopFollow/LiveActivity/LiveActivityManager.swift
cat <<'SWIFT'
let now = Date()
var state = LiveUpdateDelivery()
func check(_ name: String, _ ok: Bool) {
    if !ok { print("FAIL",name); exit(1) }
    print("PASS",name)
}
check("no foreground push", !state.canPush(background: false, now: now))
check("first background push", state.canPush(background: true, now: now))
state.didAttempt(accepted: false, now: now)
check("failed update pending", state.retryDue(now: now.addingTimeInterval(60)))
check("cooldown", !state.canPush(background: true, now: now.addingTimeInterval(5)))
check("retry only when due", !state.retryDue(now: now.addingTimeInterval(5)))
check("next minute", state.canPush(background: true, now: now.addingTimeInterval(60)))
state.didAttempt(accepted: true, now: now.addingTimeInterval(60))
check("success settles retry", !state.retryDue(now: now.addingTimeInterval(120)))
check("avoid burst", !state.canPush(background: true, now: now.addingTimeInterval(63)))
check("new reading", state.canPush(background: true, now: now.addingTimeInterval(120)))
SWIFT
} >"$work/main.swift"
xcrun swiftc -module-cache-path "$work/cache" "$work/main.swift" -o "$work/check"
"$work/check"
