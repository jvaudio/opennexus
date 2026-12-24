#!/bin/bash
# Runs the tests that read a picture with Vision's accurate recogniser, one at a time, and
# says on the run when they were skipped because it isn't working on this Mac (D752).
#
#   scripts/test-vision.sh '<swift test filter>' [more `swift test` arguments]
#
# Each test process asks Vision once first (Tests/VisionProbe). When that fails, its tests are
# skipped and this prints a GitHub warning with how many and why; the run isn't red for them.
# When it passes, a failing test fails this script as any test does.
set -uo pipefail

cd "$(dirname "$0")/.."
filter=$1
shift
log=$(mktemp)
trap 'rm -f "$log"' EXIT

swift test --no-parallel --filter "$filter" "$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}

why=$(sed -n 's/.*VISION-PROBE failed: //p' "$log" | sort -u | paste -sd ';' -)
if [ -n "$why" ]; then
    skipped=$(grep -c -E 'Test [A-Za-z0-9_]+\(.*\) skipped' "$log" || true)
    echo "::warning title=Vision tests skipped::$skipped real-Vision tests were skipped: Vision's accurate recogniser isn't working on this Mac ($why)."
fi
exit "$status"
