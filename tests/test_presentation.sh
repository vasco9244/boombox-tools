#!/bin/bash
# Replay outcomes through product formatters only. No capture, media or Music.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/presentation.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
cat > main.swift <<'SWIFT'
import Foundation
for count in [2,3] {
    var lines = [String]()
    TrackResults.stoppedRecording(targets:Array(1...count),width:3,saved:[1],verified:[],
        skipped:0,stopped:2,cancelled:false,uncertain:false,samples:false,
        details:"details",session:"session.json",report:{ lines.append($0) })
    // Count per scenario: a duplicate must never mask a missing hint elsewhere.
    let hint = "INFO Check the cause. Preview with --dry-run --resume before resuming full recording with --resume. Session: session.json"
    guard lines.filter({ $0.contains("--resume") }) == [hint] else {
        fputs("Expected one retry hint for \(count) tracks\n", stderr)
        exit(1)
    }
    lines.forEach { print($0) }
}
for uncertain in [true,false] {
    TrackResults.stoppedRecording(targets:[1,2,3,4],width:3,saved:[2],verified:[1],
        skipped:1,stopped:3,cancelled:true,uncertain:uncertain,samples:false,
        details:nil,session:nil,report:{ print($0) })
}
let sample = TrackResults(saved:1,failed:1,sample:true)
print(sample.summary)
print(sample.retry(session:"sample.json") ?? "")
print(TrackResults(saved:1,verified:2,excluded:3).summary)
SWIFT
swiftc "$root/src/common/messages.swift" main.swift -o render
render() {
    . "$root/packaging/display.sh"
    ./render
    bb_summary 199 1 0 0 0
    bb_summary 0 200 0 0 0
    bb_summary 1 0 2 1 3
    bb_summary 1 0 0 0 2 1
}
for mode in normal verbose quiet; do
    for columns in 28 120; do
        export COLUMNS=$columns BOOMBOX_DETAIL=$mode
        render > "$mode-$columns"
        cmp normal-28 "$mode-$columns"
    done
done
file=normal-28
for pending in 0 1; do
    grep -Fx "SUMMARY SAVED 1 / VERIFIED 0 / EXCLUDED 0 / FAILED 1 / PENDING $pending" "$file"
done
grep -Fx 'INFO SAVED [001] / PENDING [003]' "$file"
grep -F 'WARN Save status uncertain' "$file"
for state in INTERRUPTED UNCONFIRMED; do
    grep -Fx "SUMMARY SAVED 1 / VERIFIED 1 / EXCLUDED 1 / FAILED 0 / PENDING 1 / $state 1" "$file"
done
grep -Fx 'SUMMARY SAMPLE 1 / VERIFIED 0 / EXCLUDED 0 / FAILED 1 / PENDING 0' "$file"
grep -F 'Samples are not completed tracks' "$file"
grep -Fx 'SUMMARY SAVED 1 / VERIFIED 2 / EXCLUDED 3 / FAILED 0 / PENDING 0' "$file"
grep -Fx 'SUMMARY SAVED 199 / EXISTING 1 / EXCLUDED 0 / FAILED 0 / PENDING 0' "$file"
grep -Fx 'SUMMARY SAVED 0 / EXISTING 200 / EXCLUDED 0 / FAILED 0 / PENDING 0' "$file"
grep -Fx 'SUMMARY SAVED 1 / EXISTING 0 / EXCLUDED 2 / FAILED 1 / PENDING 3' "$file"
grep -Fx 'SUMMARY SAVED 1 / EXISTING 0 / EXCLUDED 0 / FAILED 0 / PENDING 2 / INTERRUPTED 1' "$file"
echo 'PASS replay recording and conversion presentation without running either operation'
