#!/bin/bash
# Writes Tests/kit-inventory.json from the built-in diagram type packages (OPN-330): the
# types, template starters, guides, Convert "more" tiles, Home cards and colour modes the
# tests compare the kit with. Run it after adding a type or a starter, and commit the file.
#
#   scripts/update-kit-inventory.sh            adds what's new; fails, writing nothing, if
#                                              anything the file lists is gone or has moved
#   scripts/update-kit-inventory.sh --remove   writes what the packages hold, removals too
#
# It runs KitInventoryTests.writeKitInventory, so it builds the test targets first.
set -euo pipefail

mode=add
case ${1:-} in
"") ;;
--remove) mode=replace ;;
*)
    echo "usage: scripts/update-kit-inventory.sh [--remove]" >&2
    exit 64
    ;;
esac
cd "$(dirname "$0")/.."
NEXUS_WRITE_KIT_INVENTORY=$mode swift test --filter 'KitInventoryTests/writeKitInventory'
git diff --stat -- Tests/kit-inventory.json
