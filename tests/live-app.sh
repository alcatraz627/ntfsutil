#!/usr/bin/env bash
#
# Starts the real app and checks that it notices a real disk event from macOS.
#
# The other tests feed the app its events from a script. This one uses the
# actual path: it attaches an NTFS disk image, which macOS announces exactly as
# it would a USB drive, and reads the app's activity log to see that the app
# heard about it and left it read-only, then noticed it going away.
#
# With the helper installed it then gives that disk the rule "mount for writing",
# plugs it in again, writes to it, and reads the file back through macOS.
#
# It shows the menu bar icon while it runs and needs no password. The app's
# saved rules are put back afterwards.
#
# Usage: tests/live-app.sh   (after app/build.sh)

set -uo pipefail

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$REPO/app/build/NTFSUtil.app"
STATE_DIR="$HOME/Library/Application Support/ntfsutil"
STATE="$STATE_DIR/state.json"
LOG="$STATE_DIR/activity.json"
WIDGET="$STATE_DIR/widget/state.json"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ntfsutil-live.XXXXXX")"
DEV=""
HELPER=/Library/PrivilegedHelperTools/ntfsutil/ntfsutil-root
SERIAL=""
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
[ -f "$WIDGET" ] && cp "$WIDGET" "$WORK/widget.bak"

cleanup() {
  pkill -x NTFSUtil >/dev/null 2>&1
  [ -n "$DEV" ] && [ -n "$SERIAL" ] && sudo -n "$HELPER" unmount "${DEV#/dev/}" "$SERIAL" >/dev/null 2>&1
  [ -n "$DEV" ] && hdiutil detach "$DEV" -force >/dev/null 2>&1
  if [ -f "$WORK/state.bak" ]; then cp "$WORK/state.bak" "$STATE"; else rm -f "$STATE"; fi
  if [ -f "$WORK/activity.bak" ]; then cp "$WORK/activity.bak" "$LOG"; else rm -f "$LOG"; fi
  [ -f "$WORK/widget.bak" ] && cp "$WORK/widget.bak" "$WIDGET"
  rm -rf "$WORK"
}
trap cleanup EXIT

# Disk images are ignored unless this switch is on. It exists for this test. The saved rules are
# set aside, so a real drive that is plugged in stays read-only.
printf '{"allowImages":true}\n' > "$STATE"

hdiutil create -size 64m -layout NONE -ov -o "$WORK/live" >/dev/null 2>&1
DEV="$(hdiutil attach -nomount "$WORK/live.dmg" 2>/dev/null | awk '{print $1; exit}')"
"$REPO/vendor/bin/mkntfs" -F -Q -L LIVECHECK "$DEV" >/dev/null 2>&1
SERIAL="$(xxd -s 72 -l 8 -p "$DEV")"
hdiutil detach "$DEV" >/dev/null 2>&1
DEV=""

# A clean environment, as launchd would give it.
start() { env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin open -g "$APP"; sleep 3; }
start
if pgrep -x NTFSUtil >/dev/null; then pass "the app starts and stays running"; else fail "the app starts and stays running"; exit 1; fi

seen() { [ -f "$LOG" ] && jq -e --arg t "$1" 'map(select(.drive == "LIVECHECK" and (.text | contains($t)))) | length > 0' "$LOG" >/dev/null 2>&1; }
wait_for() { local i=0; while [ "$i" -lt 30 ]; do seen "$1" && return 0; sleep 0.5; i=$((i + 1)); done; return 1; }

# A large drive takes macOS seconds to mount, and nobody else can read it until then. Here it is
# held back by hand.
DEV="$(hdiutil attach -nomount "$WORK/live.dmg" 2>/dev/null | awk '{print $1; exit}')"
sleep 5
if seen "Left read-only"; then fail "a drive macOS is still mounting is left alone" "$(jq -c '.[0:3]' "$LOG")"; else pass "a drive macOS is still mounting is left alone"; fi
diskutil mount "$DEV" >/dev/null 2>&1
if wait_for "has no rule yet"; then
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

# ── plugged in with the rule "mount for writing" ──────────────────────────
WROTE=no
if [ "$(sudo -n "$HELPER" version 2>/dev/null | jq -r .proven)" = true ]; then
  WROTE=yes
  jq -n --arg s "$SERIAL" '{allowImages: true, rules: {($s): "readWrite"}}' > "$STATE"
  start
  DEV="$(hdiutil attach -nomount "$WORK/live.dmg" 2>/dev/null | awk '{print $1; exit}')"
  sleep 5
  if seen "Not mounted for writing"; then fail "with a rule, it waits for macOS too" "$(jq -c '.[0:3]' "$LOG")"; else pass "with a rule, it waits for macOS too"; fi
  diskutil mount "$DEV" >/dev/null 2>&1
  if wait_for "Mounted for writing at"; then pass "then it is mounted for writing, with no click"; else fail "then it is mounted for writing, with no click" "$(jq -c '.[0:3]' "$LOG")"; fi
  MP="$(jq -r 'map(select(.text | startswith("Mounted for writing at"))) | .[0].text | sub("Mounted for writing at "; "") | sub("\\.$"; "")' "$LOG")"
  dd if=/dev/urandom of="$WORK/payload" bs=1m count=8 2>/dev/null
  if mount | grep -q " on $MP (" && cp "$WORK/payload" "$MP/payload"; then pass "8 MB can be written to it"; else fail "8 MB can be written to it" "at: $MP"; fi
  pkill -x NTFSUtil; sleep 1
  sudo -n "$HELPER" unmount "${DEV#/dev/}" "$SERIAL" >/dev/null 2>&1
  diskutil mount "$DEV" >/dev/null 2>&1
  if cmp -s "$WORK/payload" /Volumes/LIVECHECK/payload; then pass "macOS reads the same bytes back"; else fail "macOS reads the same bytes back" "$(mount | grep LIVECHECK)"; fi
  hdiutil detach "$DEV" -force >/dev/null 2>&1
  DEV=""
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$WROTE" = yes ] || printf 'NOT RUN: a write mount, because the helper is not installed and tested. Run install-helper, then this again.\n'
printf 'Not covered here: sleep and wake, and what the menu looks like on screen.\n'
[ "$FAIL" -eq 0 ]
