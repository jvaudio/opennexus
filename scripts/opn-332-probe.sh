#!/bin/bash
# OPN-332 diagnostics (temporary): what an incremental build of this repository leaves in
# NexusCanvas's resource bundle when one scratch path builds next/0.5, then next/0.6 (where
# Starters/ moved into NexusCore's type packages), then next/0.5 again, as the quick
# workflow's `.build` does. Its own worktree and scratch path: the runner's `.build` is left alone.
set -uo pipefail

tmp=$(mktemp -d)
git fetch -q --no-tags --depth=1 origin '+refs/heads/next/0.5:refs/remotes/origin/next/0.5' \
    '+refs/heads/next/0.6:refs/remotes/origin/next/0.6'
git worktree add -q --detach "$tmp/wt" refs/remotes/origin/next/0.5
S=$tmp/scratch
show() {
    local p=$S/out/Products/Debug
    for t in NexusCanvas NexusCore; do
        local r=$p/opennexus_$t.bundle/Contents/Resources
        if [ -d "$r" ]; then
            echo "  $t bundle: $(ls "$r" | tr '\n' ' ')"
            [ -d "$r/Starters" ] && echo "    Starters/: $(ls "$r/Starters" | grep -c json) json files"
        else
            echo "  $t bundle: none"
        fi
    done
}
step() {
    echo
    echo "== $1: $(git -C "$tmp/wt" log -1 --format='%h %s' | cut -c1-80)"
    local t0=$SECONDS
    (cd "$tmp/wt" && swift build --target NexusCanvas --scratch-path "$S" -q 2>&1 | grep -E "error:" | head -5)
    echo "  built in $((SECONDS - t0)) s"
    show
}
step "1 next/0.5"
git -C "$tmp/wt" checkout -q --force --detach refs/remotes/origin/next/0.6
step "2 next/0.6"
git -C "$tmp/wt" checkout -q --force --detach refs/remotes/origin/next/0.5
step "3 next/0.5 again"
rm -rf "$S"/out/Products/*/*.bundle
step "4 next/0.5, the built resource bundles removed first"
git -C "$tmp/wt" checkout -q --force --detach refs/remotes/origin/next/0.6
rm -rf "$S"/out/Products/*/*.bundle
step "5 next/0.6, the built resource bundles removed first"
git worktree remove --force "$tmp/wt"
rm -rf "$tmp"
exit 0
