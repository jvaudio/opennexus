#!/bin/bash
# Checks that every product the Xcode projects build carries the SwiftPM resource bundles its
# code reads through `Bundle.module`, which traps when a bundle is missing (OPN-134). Run by
# CI after the app builds (.github/workflows/ci.yml) and after the iOS build (ios-build.yml).
#
#   scripts/check-resource-bundles.sh <products folder>            where each bundle must be
#   scripts/check-resource-bundles.sh --run <OpenNexus.app>         run the embedded nexus tool
#
# The first form looks at every .app in the folder and every .app, .appex and .xpc inside
# them, plus the command-line tools in Contents/Helpers, and checks each one whose code links
# a module with resources:
#   NexusCore    OpenNexus_NexusCore.bundle    Types/<id>/type.json for every package in
#                                              Sources/NexusCore/Types (the diagram type kit)
#   NexusFormat  OpenNexus_NexusFormat.bundle  nexus.schema.json
# A product counts as linking a module when the module's name is in its executable (or its
# Xcode debug dylib): Swift symbols and type metadata carry it even when stripped. The bundle
# must be where `Bundle.module` looks: the product's resources folder or the product itself
# (for a tool, the folder it sits in). Nothing is hard-coded, so a new extension is checked
# as soon as the app embeds it.
#
# The second form copies the app somewhere else, hides the build products folder (so no path
# baked in at build time can find the bundles), and runs Contents/Helpers/nexus, directly and through a
# symlink as Install… sets it up (D118): `validate` reads NexusFormat's bundle, `starters`
# reads NexusCore's kit (the data flow and hierarchy packages, their starters) and
# NexusCanvas's starters, `new --starter dfd` builds from the kit.
set -euo pipefail

fail() {
    echo "check-resource-bundles: $*" >&2
    exit 1
}

# The executables of a product: its main executable, and Xcode's debug dylib beside it.
executables() {
    local p=$1 exe
    if [[ -f $p && -x $p ]]; then
        echo "$p"
        return
    fi
    local plist=$p/Contents/Info.plist dir=$p/Contents/MacOS
    if [[ ! -f $plist ]]; then
        plist=$p/Info.plist
        dir=$p
    fi
    [[ -f $plist ]] || return 0
    exe=$("${PLISTBUDDY:-/usr/libexec/PlistBuddy}" -c "Print :CFBundleExecutable" "$plist" 2>/dev/null) || return 0
    [[ -f $dir/$exe ]] && echo "$dir/$exe"
    for d in "$dir/$exe".debug.dylib "$dir"/*.debug.dylib; do
        [[ -f $d ]] && echo "$d"
    done
    return 0
}

links() {
    local p=$1 module=$2 f
    while IFS= read -r f; do
        [[ -n $f ]] && grep -aq "$module" "$f" && return 0
    done < <(executables "$p")
    return 1
}

# Where Bundle.module looks for a product's bundles: its resources folder and its own folder.
places() {
    local p=$1
    if [[ -f $p && -x $p && $p == *.app/Contents/Helpers/* ]]; then
        # A tool in an app's Contents/Helpers reads the app's bundles: CI run 46790494240
        # printed (NEXUS_DEBUG_BUNDLES=1) the main bundle as Contents/Helpers, or the
        # symlink's folder, and both bundles found in the app's Contents/Resources.
        echo "${p%/Contents/Helpers/*}/Contents/Resources"
    elif [[ -f $p && -x $p ]]; then
        dirname "$p"
    elif [[ -d $p/Contents ]]; then
        echo "$p/Contents/Resources"
        echo "$p"
    else
        echo "$p"
    fi
}

# `files`: one path, or several separated by commas, all of which the bundle must hold.
has_bundle() {
    local p=$1 bundle=$2 files=$3 place root file ok
    while IFS= read -r place; do
        for root in "$place/$bundle/Contents/Resources" "$place/$bundle"; do
            ok=1
            for file in ${files//,/ }; do
                [[ -f $root/$file ]] || ok=0
            done
            [[ $ok -eq 1 ]] && return 0
        done
    done < <(places "$p")
    return 1
}

check_products() {
    local folder=$1 checked=0 missing=0 p apps=()
    [[ -d $folder ]] || fail "$folder isn't a folder"
    while IFS= read -r p; do apps+=("$p"); done < <(find "$folder" -maxdepth 1 -name '*.app' -type d)
    [[ ${#apps[@]} -gt 0 ]] || fail "no .app in $folder"
    # Every diagram type package in the source tree: a release build leaves out one that
    # fails to load, so each must be in every NexusCore bundle, not just one of them.
    local repo kit=() f
    repo=$(cd "$(dirname "$0")/.." && pwd)
    for f in "$repo"/Sources/NexusCore/Types/*/type.json; do
        [[ -f $f ]] && kit+=("${f#"$repo"/Sources/NexusCore/}")
    done
    [[ ${#kit[@]} -gt 0 ]] || fail "no Types/*/type.json under $repo/Sources/NexusCore"
    local types
    types=$(IFS=,; echo "${kit[*]}")
    echo "check-resource-bundles: NexusCore bundles must hold ${#kit[@]} type packages"
    local products=()
    for app in "${apps[@]}"; do
        products+=("$app")
        while IFS= read -r p; do products+=("$p"); done < <(
            find "$app" -mindepth 1 \( -name '*.appex' -o -name '*.xpc' -o -name '*.app' \) -type d -prune)
        if [[ -d $app/Contents/Helpers ]]; then
            while IFS= read -r p; do products+=("$p"); done < <(
                find "$app/Contents/Helpers" -maxdepth 1 -type f -perm -u+x)
        fi
    done
    local core_seen=0
    for p in "${products[@]}"; do
        for pair in "NexusCore OpenNexus_NexusCore.bundle $types" \
            "NexusFormat OpenNexus_NexusFormat.bundle nexus.schema.json"; do
            set -- $pair
            links "$p" "$1" || continue
            checked=$((checked + 1))
            [[ $1 == NexusCore ]] && core_seen=$((core_seen + 1))
            if has_bundle "$p" "$2" "$3"; then
                echo "  ok  ${p#$folder/}: $2"
            else
                echo "  MISSING  ${p#$folder/} links $1 but has no $2 with $3 in $(places "$p" | tr '\n' ' ')" >&2
                missing=$((missing + 1))
            fi
        done
    done
    # Finding nothing that links NexusCore means the detection broke, not that all is well.
    [[ $core_seen -gt 0 ]] || fail "nothing in $folder seems to link NexusCore; the check can't tell what to look at"
    [[ $missing -eq 0 ]] || fail "$missing product(s) would trap in Bundle.module (see above)"
    echo "check-resource-bundles: $checked bundle(s) in place"
}

HIDDEN=""
TMP=""
restore() {
    if [[ -n $HIDDEN ]]; then mv "$HIDDEN" "${HIDDEN%.hidden}"; fi
    if [[ -n $TMP ]]; then rm -rf "$TMP"; fi
}

run_helper() {
    local app=$1
    [[ -x $app/Contents/Helpers/nexus ]] || fail "$app has no Contents/Helpers/nexus"
    local repo products
    repo=$(cd "$(dirname "$0")/.." && pwd)
    products=$(cd "$(dirname "$app")" && pwd)
    TMP=$(mktemp -d)
    trap restore EXIT
    ditto "$app" "$TMP/OpenNexus.app"
    # Hide the build folder the app came from, so only what's inside the copy can serve the
    # bundles; it comes back however this ends.
    if [[ $products == */Build/Products/* ]]; then
        HIDDEN="${products%%/Build/Products/*}/Build/Products.hidden"
        mv "${HIDDEN%.hidden}" "$HIDDEN"
    fi
    mkdir -p "$TMP/bin" "$TMP/work"
    ln -s "$TMP/OpenNexus.app/Contents/Helpers/nexus" "$TMP/bin/nexus"
    local nexus list found real
    real=$(cd -P "$TMP" && pwd -P)
    for nexus in "$TMP/OpenNexus.app/Contents/Helpers/nexus" "$TMP/bin/nexus"; do
        echo "  running $nexus"
        # Where this run finds its bundles: inside the copied app, or it's no proof.
        if ! found=$(NEXUS_DEBUG_BUNDLES=1 "$nexus" --version 2>&1 >/dev/null); then
            echo "$found" | sed 's/^/    /'
            fail "NEXUS_DEBUG_BUNDLES=1 $nexus --version failed (above)"
        fi
        echo "$found" | sed 's/^/    /'
        for module in NexusCore NexusFormat; do
            local at
            at=$(sed -n "s/^bundles: $module //p" <<<"$found")
            [[ $at == "$TMP/OpenNexus.app/"* || $at == "$real/OpenNexus.app/"* ]] ||
                fail "$nexus found $module's bundle at “$at”, not inside the copied app"
        done
        "$nexus" validate "$repo/Tests/NexusFormatTests/Fixtures/LaunchPlan.nexus" >/dev/null ||
            fail "nexus validate failed (exit $?): NexusFormat's bundle isn't reachable from $nexus"
        list=$("$nexus" starters) || fail "nexus starters failed (exit $?): a bundle isn't reachable from $nexus"
        grep -Eq '^blank\.dfd +dfd +Data Flow$' <<<"$list" || fail "nexus starters has no blank Data Flow starter"
        grep -Eq '^dfd +dfd ' <<<"$list" || fail "nexus starters has no dfd starter from the kit"
        grep -Eq '^blank\.mindmap +mindmap +Mind Map$' <<<"$list" || fail "nexus starters has no blank Mind Map starter"
        grep -Eq '^brainstorm +whiteboard ' <<<"$list" || fail "nexus starters has no hierarchy starter from the kit"
        rm -rf "$TMP/work/kit.nexus"
        "$nexus" new "Kit check" --starter dfd --out "$TMP/work/kit.nexus" >/dev/null ||
            fail "nexus new --starter dfd failed (exit $?)"
        "$nexus" validate "$TMP/work/kit.nexus" >/dev/null || fail "the kit's DFD starter doesn't validate"
    done
    echo "check-resource-bundles: the embedded nexus reads the kit, the starters and the schema"
}

case "${1:-}" in
--run) run_helper "${2:?usage: $0 --run <OpenNexus.app>}" ;;
"" | -h | --help) sed -n '2,24p' "$0" ;;
*) check_products "$1" ;;
esac
