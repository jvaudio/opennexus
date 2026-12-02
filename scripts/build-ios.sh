#!/bin/zsh
# Builds the modules the iPad and iPhone app shares with the Mac for the iOS Simulator
# (M47a), so a Mac-only import or API in them fails here rather than in the app; and the
# iPad's own (M47b): NexusTouch, the network service it runs in process, and the widgets'
# views. The iPad app itself builds with `scripts/test-ipad.sh`.
#
#   scripts/build-ios.sh
#
# SwiftPM cross-compiles with the simulator SDK from the installed Xcode, into its own
# scratch path so the Mac build isn't touched.
set -euo pipefail

ROOT=${0:A:h:h}
cd "$ROOT"

sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
arch=$(uname -m)
targets=(
    NexusCore NexusLayout NexusFormat NexusTheme NexusKeys NexusScene NexusAI
    NexusInterchange NexusSync NexusReplica NexusCanvas NexusTouch NexusNet NexusWidgetsUI
)

for m in $targets; do
    print "build-ios: $m"
    if ! swift build --target "$m" --triple "$arch-apple-ios27.0-simulator" --sdk "$sdk" \
        --scratch-path .build/ios -q; then
        # Quiet builds hide the compiler's diagnostics: say them before failing.
        print "build-ios: $m failed; building it again with full output"
        swift build --target "$m" --triple "$arch-apple-ios27.0-simulator" --sdk "$sdk" \
            --scratch-path .build/ios 2>&1 | grep -E "error|warning: unre|\.swift:[0-9]+" | head -80
        exit 1
    fi
done
print "build-ios: all ${#targets} modules build for the iOS Simulator"
