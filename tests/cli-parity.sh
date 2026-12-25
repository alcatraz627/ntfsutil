#!/usr/bin/env bash
#
# Checks that the command-line tool still behaves the way README.md says it
# does. It exists so that adding the menu bar app cannot quietly break the
# commands people already type.
#
# Everything runs against a throwaway copy of the repo and two small disk
# images it attaches itself, so the real state folder and real drives are never
# touched. No password is needed, which also means the one thing it cannot
# cover is a real read-write mount of a block device: that is selftest --full.
#
# Usage: tests/cli-parity.sh

set -uo pipefail

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ntfsutil-parity.XXXXXX")"
COPY="$WORK/repo"
NTFS_DEV=""
FAT_DEV=""

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     got: %s\n' "$2"; }
# expect <name> <needle> <haystack>
expect() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "$(printf '%s' "$3" | head -3)" ;; esac; }

cleanup() {
  [ -n "$NTFS_DEV" ] && hdiutil detach "$NTFS_DEV" -force >/dev/null 2>&1
  [ -n "$FAT_DEV" ] && hdiutil detach "$FAT_DEV" -force >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$COPY"
rsync -a --exclude .git --exclude .claude --exclude build "$REPO/" "$COPY/"
N="$COPY/ntfsutil.sh"

# An NTFS image, attached without mounting. diskutil only probes an image at
# attach, so it has to be detached and attached again after formatting.
hdiutil create -size 64m -layout NONE -ov -o "$WORK/ntfs" >/dev/null 2>&1
NTFS_DEV="$(hdiutil attach -nomount "$WORK/ntfs.dmg" 2>/dev/null | awk '{print $1; exit}')"
"$COPY/vendor/bin/mkntfs" -F -Q -L PARITY "$NTFS_DEV" >/dev/null 2>&1
hdiutil detach "$NTFS_DEV" >/dev/null 2>&1
NTFS_DEV="$(hdiutil attach -nomount "$WORK/ntfs.dmg" 2>/dev/null | awk '{print $1; exit}')"
NID="${NTFS_DEV#/dev/}"

hdiutil create -size 16m -fs MS-DOS -volname PARITYFAT -ov -o "$WORK/fat" >/dev/null 2>&1
FAT_DEV="$(hdiutil attach -nomount "$WORK/fat.dmg" 2>/dev/null | awk '/DOS|FAT/ {print $1; exit}')"
[ -n "$FAT_DEV" ] || FAT_DEV="$(hdiutil attach -nomount "$WORK/fat.dmg" 2>/dev/null | awk '{print $1; exit}')"
FID="${FAT_DEV#/dev/}"

if [ -z "$NID" ]; then
  echo "FAIL could not attach the NTFS test image, nothing else can run"
  exit 1
fi

# ── reading ──────────────────────────────────────────────────────────────
out="$("$N" scan 2>&1)";             expect "scan lists the test volume" "PARITY" "$out"
out="$("$N" scan --json 2>&1)"
for key in identifier volume_name size_bytes filesystem_name filesystem_type is_ntfs internal \
           removable_media ejectable writable_media mount_point mounted device_node whole_disk bus_protocol; do
  if printf '%s' "$out" | jq -e --arg id "$NID" --arg k "$key" '.[] | select(.identifier == $id) | has($k)' >/dev/null 2>&1; then
    pass "scan --json carries $key"
  else
    fail "scan --json carries $key" "$out"
  fi
done
out="$("$N" status "$NID" 2>&1)";    expect "status names the volume" "PARITY" "$out"
expect "status says it is not mounted" "not mounted" "$out"
out="$("$N" status "$NID" --json 2>&1)"
for key in driver active_mount_point active_mode; do
  if printf '%s' "$out" | jq -e --arg k "$key" 'has($k)' >/dev/null 2>&1; then
    pass "status --json carries $key"
  else
    fail "status --json carries $key" "$out"
  fi
done
out="$("$N" status disk999 2>&1)";   expect "status on a missing disk says so" "No such disk identifier" "$out"
out="$("$N" -h 2>&1)";               expect "help lists the everyday commands" "ntfsutil rw" "$out"
out="$("$N" bogus 2>&1)";            expect "an unknown command is named" "Unknown command" "$out"

# ── refusals that have no override ───────────────────────────────────────
INTERNAL="$(diskutil info -plist / | plutil -extract ParentWholeDisk raw - 2>/dev/null)"
out="$("$N" mount "$INTERNAL" --rw -f 2>&1)"; expect "an internal disk is refused, even with -f" "internal disk" "$out"
out="$("$N" unmount "$INTERNAL" -f 2>&1)";    expect "unmounting an internal disk is refused" "internal disk" "$out"
out="$("$N" unmount / -f 2>&1)";              expect "unmounting / is refused" "REFUSED" "$out"
if [ -n "$FID" ]; then
  out="$("$N" mount "$FID" --rw -f 2>&1)";    expect "a non-NTFS volume is refused, even with -f" "not NTFS" "$out"
else
  fail "a non-NTFS volume is refused, even with -f" "could not attach the FAT image"
fi

# ── the dry run and the receipt gate ─────────────────────────────────────
MP="$WORK/mp"
out="$("$N" mount "$NID" "$MP" --rw -n 2>&1)"
expect "dry run says nothing is changed" "DRY RUN" "$out"
expect "dry run shows the command it would run" "would run:" "$out"
if mount | grep -qiF " on $MP "; then fail "dry run mounted nothing" "a mount appeared"; else pass "dry run mounted nothing"; fi
[ -e "$MP" ] && fail "dry run created no mount folder" "$MP exists" || pass "dry run created no mount folder"

mv "$COPY/state/driver-proof.json" "$WORK/proof.bak" 2>/dev/null
# The receipt gate exempts disk images, because that is where proving happens.
# This switch turns the exemption off so the gate itself can be seen refusing.
out="$(NTFSUTIL_NO_IMAGE_EXEMPTION=1 "$N" mount "$NID" "$MP" --rw -f 2>&1)"
expect "a write mount with no receipt is refused, even with -f" "unproven driver" "$out"
out="$(NTFSUTIL_NO_IMAGE_EXEMPTION=1 "$N" mount "$NID" "$MP" --rw -n 2>&1)"
expect "the dry run reports the missing receipt" "not proven here yet" "$out"
mv "$WORK/proof.bak" "$COPY/state/driver-proof.json" 2>/dev/null

# ── first run from a clean copy ──────────────────────────────────────────
out="$(bash "$COPY/selftest.sh" 2>&1)"
expect "selftest passes with no password" "8 checks passed, 0 failed" "$out"
if jq -e '.driver_sha256 | length == 64' "$COPY/state/driver-proof.json" >/dev/null 2>&1; then
  pass "selftest wrote a receipt"
else
  fail "selftest wrote a receipt"
fi
out="$("$N" 2>&1)"; expect "bare ntfsutil points at the next command" "read-write with: ntfsutil " "$out"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
printf 'Not covered here: a real read-write mount and unmount of a block device (needs a password: selftest.sh --full),\n'
printf 'and the y/N prompt with no tty, which needs a live mount to trigger.\n'
[ "$FAIL" -eq 0 ]
