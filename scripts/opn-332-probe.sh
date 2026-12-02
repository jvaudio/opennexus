#!/bin/bash
# OPN-332 diagnostics (temporary): what the quick workflow's build and test steps see when one
# scratch path builds next/0.5 with its tests, then next/0.6, then next/0.5 again: the resource
# bundles in the products and inside the test bundles, and TemplateTests run against them.
# Then the same with the fix's removal before each build. Its own worktree and scratch path.
set -uo pipefail

tmp=$(mktemp -d)
git fetch -q --no-tags --depth=1 origin '+refs/heads/next/0.5:refs/remotes/origin/next/0.5' \
    '+refs/heads/next/0.6:refs/remotes/origin/next/0.6'
git worktree add -q --detach "$tmp/wt" refs/remotes/origin/next/0.6
S=$tmp/scratch
show() {
    local p=$S/out/Products/Debug
    while IFS= read -r b; do
        local r=$b/Contents/Resources
        echo "  ${b#"$p"/}: $(ls "$r" 2>/dev/null | tr '\n' ' ')$([ -d "$r/Starters" ] && echo "($(ls "$r/Starters" | grep -c json) starters)")"
    done < <(find "$p" -maxdepth 5 -iname '*_Nexus*.bundle' -prune | sort)
}
step() {
    echo
    echo "== $1: $(git -C "$tmp/wt" log -1 --format='%h %s' | cut -c1-70)"
    local t0=$SECONDS
    (cd "$tmp/wt" && swift build --build-tests --scratch-path "$S" -q 2>&1 | grep -E "error:" | head -5)
    echo "  built in $((SECONDS - t0)) s"
    show
    (cd "$tmp/wt" && swift test --skip-build --scratch-path "$S" --filter 'TemplateTests|HomeModelTests' 2>&1 |
        grep -E "templates.count →|Test everyTemplate.*(passed|failed)|Test recents.*(passed|failed)|Fatal" | head -5)
}
fresh() {
    (cd "$S" && find out/Products ./*-apple-macosx -maxdepth 5 -name '*.bundle' -prune -exec rm -rf {} + 2>/dev/null || true)
}
co() { git -C "$tmp/wt" checkout -q --force --detach "refs/remotes/origin/next/$1"; }
# As run 46895919535 found it: CI on a next/0.6 merge (clean checkout: build, tests, nexus),
# then a next/0.5 quick run's incremental build and tests in the same `.build`.
co 0.6
echo; echo "== 0 next/0.6 as ci.yml builds it (clean)"
(cd "$tmp/wt" && swift build --scratch-path "$S" -q 2>&1 | grep "error:" | head -3
    swift build --build-tests --scratch-path "$S" -q 2>&1 | grep "error:" | head -3
    swift build --product nexus --scratch-path "$S" -q 2>&1 | grep "error:" | head -3)
show
co 0.5; step "1 next/0.5 straight after"
co 0.6; fresh; step "2 next/0.6, fresh bundles"
co 0.5; fresh; step "3 next/0.5, fresh bundles"
git worktree remove --force "$tmp/wt"
rm -rf "$tmp"
exit 0
