#!/bin/zsh
# Builds NexusScene's scene builder without CoreText (OPN-152): fonts and text measurement
# come from a `TextEngine`, and the browser's (`CanvasTextEngine`) is all it needs.
#
#   scripts/build-scene-portable.sh
#
# The package in scripts/scene-portable links to Sources/NexusCore, NexusLayout, NexusTheme
# and NexusScene, leaving out NexusScene's layers, its maths (MathJax through JavaScriptCore)
# and its CoreText engine; its scratch path is .build/scene-portable, apart from the Mac
# build. Seconds once built. It fails:
#
# - if a file the portable NexusScene compiles imports anything but CoreGraphics, Foundation,
#   NexusCore, NexusLayout or NexusTheme;
# - if that NexusScene doesn't compile;
# - if the compiler loaded CoreText (or QuartzCore, ImageIO, CoreImage, JavaScriptCore,
#   AppKit or UIKit) for it, which on a Mac it could find through another import;
# - if ScenePortableCheck, run from the same debug build, can't lay a map out with
#   `CanvasTextEngine` over a stand-in canvas.
#
# A new file under Sources/NexusScene is compiled here unless it's under Layers or Math or
# named in scripts/scene-portable/Package.swift's exclude list: builder code stays portable.
set -euo pipefail

ROOT=${0:A:h:h}
cd "$ROOT"
pkg=scripts/scene-portable
scratch=.build/scene-portable
forbidden='CoreText|QuartzCore|ImageIO|CoreImage|JavaScriptCore|AppKit|UIKit'

if ! swift build --package-path $pkg --scratch-path "$scratch" -q; then
    # A quiet build that fails says only "error: Build failed": build again with output.
    print -u2 "build-scene-portable: the scene builder doesn't build without CoreText; building again with output"
    swift build --package-path $pkg --scratch-path "$scratch" || true
    exit 1
fi

# The files the portable NexusScene compiled, and what each imports.
lists=(${scratch}/**/NexusScene.SwiftFileList(N))
if (( ${#lists} == 0 )); then
    print -u2 "build-scene-portable: no NexusScene.SwiftFileList under $scratch; can't tell which files it compiled"
    exit 1
fi
failed=0
# Its own sources only, not the build's generated resource accessor. One path per line, split
# on newlines only (a checkout's path may have spaces), with any single quotes around it removed.
sources=(${(f)"$(cat $lists | grep -v '/\.build/' | sort -u)"})
for f in $sources; do
    [[ $f == \'*\' ]] && f=${f[2,-2]}
    awk -v file="${f#$ROOT/}" '
        /^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]/ {
            module = $NF
            if (module !~ /^(CoreGraphics|Foundation|NexusCore|NexusLayout|NexusTheme)$/) {
                printf "%s:%d: imports %s\n", file, FNR, module
                bad = 1
            }
        }
        END { exit bad }
    ' "$f" || failed=1
done
if (( failed )); then
    print -u2 "build-scene-portable: the scene builder imports more than it may (above); Apple-only code goes in a file the package excludes"
    exit 1
fi

# The modules the compiler loaded for NexusScene, from its explicit-module dependency lists.
deps=(${scratch}/**/NexusScene-dependencies-*.json(N))
if (( ${#deps} == 0 )); then
    print -u2 "build-scene-portable: no NexusScene-dependencies-*.json under $scratch; can't tell which modules it loaded"
    exit 1
fi
if grep -h -E "\"moduleName\" *: *\"($forbidden)\"" $deps; then
    print -u2 "build-scene-portable: the scene builder loaded an Apple text or drawing framework (above)"
    exit 1
fi

if ! swift run --package-path $pkg --scratch-path "$scratch" -q ScenePortableCheck; then
    print -u2 "build-scene-portable: ScenePortableCheck failed (above)"
    exit 1
fi
print "build-scene-portable: the scene builder builds without CoreText"
