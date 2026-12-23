#!/usr/bin/env bash
#
# Checks that a widget that cannot be built leaves the app as it was: no half
# of a widget inside, and a signature that still covers everything.
#
# It uses a made-up app in a temporary folder and a compiler that always fails.
#
# Usage: tests/widget-build.sh

set -uo pipefail

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ntfsutil-widget.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Made up.app"
PASS=0; FAIL=0
check() { if "${@:2}" >/dev/null 2>&1; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; fi; }

mkdir -p "$APP/Contents/MacOS" "$WORK/bin"
cp /usr/bin/true "$APP/Contents/MacOS/app"
plutil -create xml1 "$APP/Contents/Info.plist"
plutil -insert CFBundleExecutable -string app "$APP/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string ntfsutil.made-up "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/swiftc"
chmod +x "$WORK/bin/swiftc"

check "the made-up app is signed to begin with" codesign --verify "$APP"
check "a widget that does not compile is reported" bash -c '! PATH="$1:$PATH" "$2" "$3"' _ "$WORK/bin" "$REPO/app/Widget/build-widget.sh" "$APP"
check "nothing of it is left in the app" test ! -e "$APP/Contents/PlugIns"
check "the app's signature still holds" codesign --verify "$APP"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
