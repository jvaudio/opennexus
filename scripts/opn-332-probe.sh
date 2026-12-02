#!/bin/bash
# OPN-332 diagnostics (temporary): what SwiftPM leaves in a target's resource bundle after an
# incremental build when a copied resource folder goes away and comes back, as it does when
# the quick workflow's `.build` goes from a next/0.5 checkout to a next/0.6 one and back.
set -uo pipefail

repo=$PWD
echo "== the runner's .build as the last run left it"
for b in .build/out/Products/Debug/opennexus_NexusCanvas.bundle .build/*/debug/opennexus_NexusCanvas.bundle; do
    [ -e "$b" ] || continue
    echo "$b: $(ls "$b" | tr '\n' ' ')"
    [ -d "$b/Starters" ] && echo "  Starters: $(ls "$b/Starters" | wc -l | tr -d ' ') files" || echo "  no Starters folder"
    ls -ld "$b" "$b"/* 2>/dev/null
done

work=$(mktemp -d)
cd "$work" || exit 1
mkdir -p Sources/Lib Sources/show
cat > Sources/Lib/Lib.swift <<'SWIFT'
import Foundation

public enum Lib {
    /// What Bundle.module has in Starters/, as StarterLibrary reads it.
    public static var starters: String {
        guard let folder = Bundle.module.url(forResource: "Starters", withExtension: nil) else { return "(no Starters)" }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.isEmpty ? "(empty)" : files.sorted().joined(separator: " ")
    }
}
SWIFT
echo 'import Lib; print("Bundle.module Starters: \(Lib.starters)")' > Sources/show/main.swift
manifest() {
    cat > Package.swift <<SWIFT
// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "probe", targets: [
    .target(name: "Lib", resources: [$1]),
    .executableTarget(name: "show", dependencies: ["Lib"]),
])
SWIFT
}
starters() { mkdir -p Sources/Lib/Starters; for f in "$@"; do echo "{\"id\": \"$f\"}" > "Sources/Lib/Starters/$f.json"; done; }
step() {
    echo
    echo "== $1"
    local t0=$SECONDS
    swift build -q 2>&1 | grep -v "^$" | tail -5
    echo "(built in $((SECONDS - t0)) s)"
    local bin
    bin=$(swift build --show-bin-path)
    for b in "$bin"/*.bundle; do echo "$b:"; (cd "$b" && find . | sort | sed 's/^/  /'); done
    "$bin/show"
}

mkdir -p Sources/Lib/Viewer && echo "viewer" > Sources/Lib/Viewer/v.js
starters a b
manifest '.copy("Starters"), .copy("Viewer")'
step "A (0.5): Starters a, b and Viewer"
rm -rf Sources/Lib/Starters
manifest '.copy("Viewer")'
step "B (0.6): Starters folder deleted, not in the manifest"
starters a b
manifest '.copy("Starters"), .copy("Viewer")'
step "C (0.5 again): Starters a, b back"
rm Sources/Lib/Starters/b.json
step "D (same line): b.json deleted"
starters c
step "E (same line): c.json added"
rm -rf "$(swift build --show-bin-path)"/*.bundle
step "F: after C-E, the built bundles removed before building"
rm -rf Sources/Lib/Starters
manifest '.copy("Viewer")'
step "G (0.6): Starters gone again"
rm -rf "$(swift build --show-bin-path)"/*.bundle
starters a b
manifest '.copy("Starters"), .copy("Viewer")'
step "H (0.5): Starters a, b back, the built bundles removed before building"
rm -rf "$work"
exit 0
