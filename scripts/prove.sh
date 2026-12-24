#!/bin/bash
# Throwaway (OPN-361): each case, with the exit status it should have.
set -uo pipefail
cd "$(dirname "$0")/.."
VISION=$(sed -n '/VISION: >-/{n;s/^ *//;p;}' .github/workflows/ci.yml)
calls=$(mktemp -d)/calls
bad=0
results=""
prove() { # name, expected status, command…
    local name=$1 want=$2 got=0
    shift 2
    rm -f "$calls"
    echo "=== PROVE $name (want $want)"
    local begun=$SECONDS
    env "$@" || got=$?
    [ "$got" = "$want" ] || bad=1
    results+="=== RESULT $name: exit $got, want $want, $((SECONDS - begun)) s"$'\n'
}
new="scripts/test-vision.py"
prove "A old script, down partway" 1 NEXUS_VISION_FAIL_FROM=24 NEXUS_VISION_CALLS="$calls" scripts/old-test-vision.sh "$VISION" --skip-build
prove "B down from the start" 0 NEXUS_VISION_FAIL_FROM=1 NEXUS_VISION_CALLS="$calls" $new "$VISION" --skip-build
prove "C down partway" 0 NEXUS_VISION_FAIL_FROM=24 NEXUS_VISION_CALLS="$calls" $new "$VISION" --skip-build
prove "D stops in one process only" 0 NEXUS_VISION_FAIL_FROM=24 $new "$VISION" --skip-build
prove "E fails in every process that answers the probe" 1 NEXUS_VISION_FAIL_FROM=2 $new '\.ImageVisionTests/' --skip-build
prove "F a wrong reading, recogniser working" 1 NEXUS_PROVE_RED=1 $new "$VISION" --skip-build
prove "G nothing made to fail" 0 $new "$VISION" --skip-build

xcodebuild -project App/OpenNexusiOS.xcodeproj -scheme "OpenNexus iOS" \
    -destination "platform=iOS Simulator,name=${OPENNEXUS_IPAD_DEVICE:-iPad Pro 13-inch (M5)}" \
    -derivedDataPath .build/ipad-dd build-for-testing >ios-build.txt 2>&1 || { grep -E "error:|FAILED" ios-build.txt | head -40; bad=1; }
tail -3 ios-build.txt
# Only the three suites with a Vision test, to be quick.
for s in old-test-ios test-ios; do
    sed -e 's/^NOT_HERE = .*/NOT_HERE = {"LiveTests", "CompactTests", "IntegrationTests", "KeyAndHostTests", "MathParityTests", "NetworkTests", "TextParityTests", "TimingTests", "WindowsTests"}/' \
        -e 's/run(device, results, skipped, number, end)$/run(device, results, skipped + [f"HostedTests\/{s}" for s in NOT_HERE], number, end)/' \
        "scripts/$s.py" >"scripts/three_$s.py"
done
prove "H old iPad script, down partway" 1 TEST_RUNNER_NEXUS_VISION_FAIL_FROM=4 TEST_RUNNER_NEXUS_VISION_CALLS="$calls" python3 scripts/three_old-test-ios.py
prove "I iPad, down from the start" 0 TEST_RUNNER_NEXUS_VISION_FAIL_FROM=1 TEST_RUNNER_NEXUS_VISION_CALLS="$calls" python3 scripts/three_test-ios.py
prove "J iPad, down partway" 0 TEST_RUNNER_NEXUS_VISION_FAIL_FROM=4 TEST_RUNNER_NEXUS_VISION_CALLS="$calls" python3 scripts/three_test-ios.py
prove "K iPad, stops in one launch only" 0 TEST_RUNNER_NEXUS_VISION_FAIL_FROM=4 python3 scripts/three_test-ios.py
rm -f ios-build.txt scripts/three_*
printf '%s' "$results"
exit $bad
