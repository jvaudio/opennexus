#!/bin/zsh
# Builds NexusCore against FoundationEssentials alone (OPN-151), the Foundation the web's
# WebAssembly core can carry: full Foundation and its ICU data made that module 56 MB (D386).
#
#   scripts/build-essentials.sh
#
# The package in scripts/essentials links to Sources/NexusCore and builds swift-foundation's
# FoundationEssentials from source for the Mac, so no Swift SDK is needed; its scratch path
# is .build/essentials, apart from the Mac build. The first run fetches and builds
# swift-foundation and swift-syntax (for its macros), a few minutes; later runs are
# incremental. It fails:
#
# - if a NexusCore file imports anything but FoundationEssentials outside the Apple branch
#   of `#if canImport(FoundationEssentials) … #else … #endif`;
# - if NexusCore doesn't compile against FoundationEssentials;
# - if the compiler loaded Foundation itself, which on a Mac it could find in the SDK;
# - if EssentialsCheck, run from the same debug build, finds a stand-in or a bundle-less
#   path wrong (or an assertion stops it).
set -euo pipefail

ROOT=${0:A:h:h}
cd "$ROOT"
failed=0

# Imports: FoundationEssentials in the portable branch, anything in the Apple one.
for f in Sources/NexusCore/*.swift; do
    awk -v file="$f" '
        /^#if canImport\(FoundationEssentials\)/ { state = "essentials"; next }
        /^#else/ && state == "essentials" { state = "apple"; next }
        /^#endif/ { state = ""; next }
        /^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]/ {
            module = $NF
            if (state != "apple" && module != "FoundationEssentials") {
                printf "%s:%d: imports %s outside the Apple branch\n", file, NR, module
                bad = 1
            }
        }
        END { exit bad }
    ' "$f" || failed=1
done
if (( failed )); then
    print -u2 "build-essentials: NexusCore imports more than FoundationEssentials (above); put Apple-only imports under #else"
    exit 1
fi

scratch=.build/essentials
if ! swift build --package-path scripts/essentials --scratch-path "$scratch" -q; then
    # A quiet build that fails says only "error: Build failed": build again with output.
    print -u2 "build-essentials: NexusCore doesn't build against FoundationEssentials; building again with output"
    swift build --package-path scripts/essentials --scratch-path "$scratch" || true
    exit 1
fi

# The modules the compiler loaded for NexusCore, from its explicit-module dependency lists.
lists=(${scratch}/**/NexusCore-dependencies-*.json(N))
if (( ${#lists} == 0 )); then
    print -u2 "build-essentials: no NexusCore-dependencies-*.json under $scratch; can't tell which modules NexusCore loaded"
    exit 1
fi
if grep -h -E '"moduleName" *: *"(Foundation|CoreFoundation)"' $lists; then
    print -u2 "build-essentials: NexusCore loaded full Foundation (above)"
    exit 1
fi
# What only this build compiles, run: the stand-ins and the paths without a resource bundle.
if ! swift run --package-path scripts/essentials --scratch-path "$scratch" -q EssentialsCheck; then
    print -u2 "build-essentials: EssentialsCheck failed (above)"
    exit 1
fi
print "build-essentials: NexusCore builds against FoundationEssentials alone"
