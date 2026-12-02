#!/bin/bash
# Draws every starter (so every diagram type) and the technical samples on two commits and
# compares the results file by file (OPN-135: the data flow diagram on the kit draws as it
# did; OPN-136: every type draws and exports as it did once its traits are lookups).
#
#   scripts/render-compare.sh <base-sha> <head-sha>
#
# Each commit is checked out in its own worktree under a cache folder that persists between
# runs (OPENNEXUS_RENDER_CACHE, default ~/Library/Caches/opennexus-render-compare), so its
# .build is reused and only what changed rebuilds. scripts/render-compare/KitRenderDump.swift
# (from this checkout) is copied into both worktrees' NexusCanvasTests and run with
# OPENNEXUS_KIT_RENDER_DUMP set: exported images (raw RGBA), SVGs and Mermaid, PlantUML and
# CSV text for every starter and technical sample, and the live canvas drawn offscreen for
# every technical document and every type's blank. scripts/render-compare/compare.py prints a per-file table and
# fails on any difference. Nothing is normalised: the dumps hold no dates or random ids.
# Run by quick.yml for a `Quick-Render-Compare: <base-sha>` line in the last commit.
set -euo pipefail

base=${1:?usage: render-compare.sh <base-sha> <head-sha>}
head=${2:?usage: render-compare.sh <base-sha> <head-sha>}
for sha in "$base" "$head"; do
    [[ $sha =~ ^[0-9a-f]{7,40}$ ]] || { echo "render-compare: “$sha” isn't a commit sha" >&2; exit 2; }
done

repo=$(cd "$(dirname "$0")/.." && pwd)
cache=${OPENNEXUS_RENDER_CACHE:-$HOME/Library/Caches/opennexus-render-compare}
out=$(mktemp -d)
mkdir -p "$cache"

for side in base head; do
    sha=${!side}
    git -C "$repo" cat-file -e "$sha^{commit}" 2>/dev/null || git -C "$repo" fetch --quiet --depth=1 origin "$sha"
    wt=$cache/$side
    # Reuse the slot (and its .build) when it's still a worktree of this checkout; else make it.
    if ! { [[ -e $wt/.git ]] && git -C "$wt" checkout --quiet --force --detach "$sha" 2>/dev/null; }; then
        rm -rf "$wt"
        git -C "$repo" worktree prune
        git -C "$repo" worktree add --force --detach "$wt" "$sha"
    fi
    git -C "$wt" clean -fdxq -e .build
    cp "$repo/scripts/render-compare/KitRenderDump.swift" "$wt/Tests/NexusCanvasTests/KitRenderDump.swift"
    echo "render-compare: drawing $side ($sha)"
    (cd "$wt" && OPENNEXUS_KIT_RENDER_DUMP="$out/$side" swift test --filter 'KitRenderDump')
    [[ -n $(ls -A "$out/$side" 2>/dev/null) ]] || { echo "render-compare: $side wrote nothing" >&2; exit 1; }
done

python3 "$repo/scripts/render-compare/compare.py" "$out/base" "$out/head"
