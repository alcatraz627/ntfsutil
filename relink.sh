#!/usr/bin/env bash
#
# Makes the vendored ntfs-3g build findable again after the repo has moved.
#
# The build records where its own library lives as an absolute path, so moving
# or renaming the repo folder leaves every binary pointing at a place that no
# longer exists, and each one dies at launch before printing anything. This
# rewrites that reference to be relative to the binary itself, so the folder
# can move freely from then on, and re-signs each file because macOS refuses to
# run an edited binary whose signature no longer matches.
#
# Safe to run any number of times. It changes the driver's hash, so the
# self-test receipt lapses and `ntfsutil selftest` has to be run again.
#
# Usage: relink.sh [vendor-dir]     (default: the vendor/ beside this script)

set -euo pipefail

SELF_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR="${1:-$SELF_DIR/vendor}"
LIB_NAME="libntfs-3g.90.dylib"
WANT="@loader_path/../lib/$LIB_NAME"

[ -d "$VENDOR/bin" ] || { echo "relink: no $VENDOR/bin. Build ntfs-3g first: $SELF_DIR/docs/building-ntfs-3g.md" >&2; exit 1; }
[ -f "$VENDOR/lib/$LIB_NAME" ] || { echo "relink: $VENDOR/lib/$LIB_NAME is missing." >&2; exit 1; }

changed=0
for bin in "$VENDOR"/bin/*; do
  [ -f "$bin" ] || continue
  # The reference as recorded, whatever folder it names.
  have="$(otool -L "$bin" | awk -v n="$LIB_NAME" 'index($1, n) { print $1; exit }')"
  [ -n "$have" ] || continue
  [ "$have" = "$WANT" ] && continue
  install_name_tool -change "$have" "$WANT" "$bin" 2>/dev/null
  codesign -f -s - "$bin" 2>/dev/null
  changed=$((changed + 1))
  echo "relinked $(basename "$bin")"
done

lib_id="$(otool -D "$VENDOR/lib/$LIB_NAME" | tail -1)"
if [ "$lib_id" != "$WANT" ]; then
  install_name_tool -id "$WANT" "$VENDOR/lib/$LIB_NAME" 2>/dev/null
  codesign -f -s - "$VENDOR/lib/$LIB_NAME" 2>/dev/null
  changed=$((changed + 1))
  echo "relinked $LIB_NAME"
fi

if "$VENDOR/bin/ntfs-3g" --version >/dev/null 2>&1; then
  if [ "$changed" -eq 0 ]; then
    echo "driver loads. Nothing needed relinking."
  else
    echo "driver loads. $changed file(s) relinked, so run: ntfsutil selftest"
  fi
else
  echo "relink: the driver still does not start. Run it by hand to see why: $VENDOR/bin/ntfs-3g --version" >&2
  exit 1
fi
