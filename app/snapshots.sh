#!/usr/bin/env bash
#
# Draws every state of the menu panel and the manager window to PNG files, in
# dark and light, so the UI can be checked by looking at it. Nothing is shown
# on screen and no real drive is involved: the pictures use made-up data.
#
# Usage: app/snapshots.sh [output folder]   (default: app/build/snapshots)

set -euo pipefail
ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$ROOT/build/NTFSUtil.app/Contents/MacOS/NTFSUtil"
OUT="${1:-$ROOT/build/snapshots}"
[ -x "$BIN" ] || { echo "Build first: app/build.sh" >&2; exit 1; }
mkdir -p "$OUT"
count=0
for fixture in $("$BIN" --list-fixtures); do
  for view in menu drives; do
    "$BIN" --snapshot "$OUT/$fixture-$view-dark.png" --fixture "$fixture" --view "$view" >/dev/null
    "$BIN" --snapshot "$OUT/$fixture-$view-light.png" --fixture "$fixture" --view "$view" --light >/dev/null
    count=$((count + 2))
  done
done
for fixture in healthy empty setup-missing driver-unproven self-test-failed checking-helper helper-late self-testing; do
  for view in setup activity; do
    "$BIN" --snapshot "$OUT/$fixture-$view-dark.png" --fixture "$fixture" --view "$view" >/dev/null
    "$BIN" --snapshot "$OUT/$fixture-$view-light.png" --fixture "$fixture" --view "$view" --light >/dev/null
    count=$((count + 2))
  done
done
for page in mounting known general look about; do
  for size in xs sm lg xl; do
    "$BIN" --snapshot "$OUT/settings-$page-$size-dark.png" --fixture two-drives --view "settings-$page" --size "$size" >/dev/null
    "$BIN" --snapshot "$OUT/settings-$page-$size-light.png" --fixture two-drives --view "settings-$page" --size "$size" --light >/dev/null
    count=$((count + 2))
  done
done
# The smallest and the largest text, where words run out of room first.
for fixture in two-drives two-troubled not-responding paused-writable new-drive empty; do
  for size in xs xl; do
    for view in menu drives hover; do
      "$BIN" --snapshot "$OUT/$fixture-$view-$size-dark.png" --fixture "$fixture" --view "$view" --size "$size" >/dev/null
      "$BIN" --snapshot "$OUT/$fixture-$view-$size-light.png" --fixture "$fixture" --view "$view" --size "$size" --light >/dev/null
      count=$((count + 2))
    done
  done
done
"$BIN" --snapshot "$OUT/paused-writable-mounting-dark.png" --fixture paused-writable --view settings-mounting >/dev/null
"$BIN" --snapshot "$OUT/paused-writable-mounting-light.png" --fixture paused-writable --view settings-mounting --light >/dev/null
count=$((count + 2))
"$BIN" --snapshot "$OUT/quit-notice-dark.png" --fixture healthy --view quit >/dev/null
"$BIN" --snapshot "$OUT/quit-notice-light.png" --fixture healthy --view quit --light >/dev/null
count=$((count + 2))
echo "wrote $count pictures to $OUT"
