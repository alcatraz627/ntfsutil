#!/usr/bin/env bash
#
# Starts the real app and checks that it notices a real disk event from macOS.
#
# The other tests feed the app its events from a script. This one uses the
# actual path: it attaches an NTFS disk image, which macOS announces exactly as
# it would a USB drive, and reads the app's activity log to see that the app
# heard about it and left it read-only, then noticed it going away.
#
# It shows the menu bar icon while it runs and needs no password. The helper
# does not have to be installed: nothing is mounted for writing. The app's
# saved rules are put back afterwards.
#
# Usage: tests/live-app.sh   (after app/build.sh)

set -uo pipefail

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$REPO/app/build/NTFSUtil.app"
STATE_DIR="$HOME/Library/Application Support/ntfsutil"
STATE="$STATE_DIR/state.json"
LOG="$STATE_DIR/activity.json"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ntfsutil-live.XXXXXX")"
DEV=""
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n     %s\n' "$1" "${2:-}"; }

[ -d "$APP" ] || { echo "FAIL build the app first: app/build.sh"; exit 1; }
if pgrep -x NTFSUtil >/dev/null; then
  echo "FAIL NTFSUtil is already running. Quit it first, so this test does not disturb real drives."
  exit 1
fi

mkdir -p "$STATE_DIR"
[ -f "$STATE" ] && cp "$STATE" "$WORK/state.bak"
[ -f "$LOG" ] && cp "$LOG" "$WORK/activity.bak"

cleanup() {
  pkill -x NTFSUtil >/dev/null 2>&1
  [ -n "$DEV" ] && hdiutil detach "$DEV" -force >/dev/null 2>&1
  if [ -f "$WORK/state.bak" ]; then cp "$WORK/state.bak" "$STATE"; else rm -f "$STATE"; fi
  if [ -f "$WORK/activity.bak" ]; then cp "$WORK/activity.bak" "$LOG"; else rm -f "$LOG"; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# Disk images are ignored unless this switch is on. It exists for this test.
if [ -f "$STATE" ]; then
  jq '.allowImages = true' "$STATE" > "$WORK/state.new" && cp "$WORK/state.new" "$STATE"
else
  printf '{"allowImages":true}\n' > "$STATE"
fi

hdiutil create -size 64m -layout NONE -ov -o "$WORK/live" >/dev/null 2>&1
DEV="$(hdiutil attach -nomount "$WORK/live.dmg" 2>/dev/null | awk '{print $1; exit}')"
"$REPO/vendor/bin/mkntfs" -F -Q -L LIVECHECK "$DEV" >/dev/null 2>&1
hdiutil detach "$DEV" >/dev/null 2>&1
DEV=""

# A clean environment, as launchd would give it.
env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin open "$APP"
sleep 3
if pgrep -x NTFSUtil >/dev/null; then pass "the app starts and stays running"; else fail "the app starts and stays running"; exit 1; fi

seen() { [ -f "$LOG" ] && jq -e --arg t "$1" 'map(select(.drive == "LIVECHECK" and (.text | contains($t)))) | length > 0' "$LOG" >/dev/null 2>&1; }
wait_for() { local i=0; while [ "$i" -lt 30 ]; do seen "$1" && return 0; sleep 0.5; i=$((i + 1)); done; return 1; }

DEV="$(hdiutil attach "$WORK/live.dmg" 2>/dev/null | awk '{print $1; exit}')"
if wait_for "has not been used with this Mac before"; then
  pass "a plugged-in NTFS volume is noticed and left read-only as a new drive"
else
  fail "a plugged-in NTFS volume is noticed and left read-only as a new drive" "activity: $(jq -c '.[0:3]' "$LOG" 2>/dev/null)"
fi
if mount | grep -q "/Volumes/LIVECHECK.*read-only"; then pass "macOS's own read-only mount was left alone"; else fail "macOS's own read-only mount was left alone" "$(mount | grep LIVECHECK)"; fi
if pgrep -f "ntfs-3g $DEV" >/dev/null; then fail "no driver was started for a drive awaiting an answer"; else pass "no driver was started for a drive awaiting an answer"; fi

hdiutil detach "$DEV" -force >/dev/null 2>&1
DEV=""
if wait_for "Unplugged"; then pass "its removal is noticed"; else fail "its removal is noticed" "activity: $(jq -c '.[0:3]' "$LOG" 2>/dev/null)"; fi

pkill -x NTFSUtil
sleep 1
if pgrep -x NTFSUtil >/dev/null; then fail "the app quits when asked"; else pass "the app quits when asked"; fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
printf 'Not covered here: a write mount (needs the helper), sleep and wake, and what the menu looks like on screen.\n'
[ "$FAIL" -eq 0 ]
