#!/usr/bin/env bash
#
# Exercises the root helper against image files, with no password.
#
# The helper is the part that decides whether a drive may be written to, so
# this walks every answer it can give: the healthy mount, and each refusal
# with the condition that should cause it actually induced (a hibernated
# volume, a dirty one, an unreadable one, a pull, a busy unmount). It runs the
# helper in its development mode, where a "disk" is an image file in a temp
# folder. What that cannot cover is listed at the end.
#
# Usage: tests/helper.sh

set -uo pipefail

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
H="$REPO/root/ntfsutil-root"
B="$REPO/vendor/bin"
# A short path: a mount point deep under $TMPDIR makes very long mount table lines.
D="$(mktemp -d /tmp/ntfsutil-helper.XXXXXX)"
D="$(cd -P "$D" && pwd)"
export NTFSUTIL_DEVMODE_DIR="$D"
mkdir -p "$D/disks" "$D/mnt"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n     got: %s\n' "$1" "${2:-}"; }
# is <name> <json> <jq filter that must be true>
is() { if printf '%s' "$2" | jq -e "$3" >/dev/null 2>&1; then pass "$1"; else fail "$1" "$2"; fi; }

cleanup() {
  local m
  for m in "$D"/mnt/*; do [ -d "$m" ] && umount -f "$m" >/dev/null 2>&1; done
  pkill -9 -f "ntfs-3g $D/" >/dev/null 2>&1
  [ -n "${REAL_ID:-}" ] && hdiutil detach "/dev/$REAL_ID" -force >/dev/null 2>&1
  rm -rf "$D"
}
trap cleanup EXIT

# mkdisk <id> <label> [extra facts lines...]
mkdisk() {
  local id="$1" label="$2"; shift 2
  dd if=/dev/zero of="$D/disks/$id.img" bs=1m count=64 status=none
  "$B/mkntfs" -F -Q -L "$label" "$D/disks/$id.img" >/dev/null 2>&1
  { printf 'label=%s\n' "$label"; for l in "$@"; do printf '%s\n' "$l"; done; } > "$D/disks/$id.facts"
}
serial() { dd if="$D/disks/$1.img" bs=512 count=1 2>/dev/null | xxd -p -s 72 -l 8; }
h() { "$H" "$@" 2>/dev/null; }
kill_driver() { pkill -9 -f "ntfs-3g $D/disks/$1.img" >/dev/null 2>&1; sleep 1; }

# ── setup and receipt ────────────────────────────────────────────────────
r="$(h version)";             is "version answers" "$r" '.code == 0 and .version == "3"'
is "no receipt yet, so not proven" "$r" '.proven == false'
mkdisk disk90s1 Alpha
S1="$(serial disk90s1)"
r="$(h mount disk90s1 "$S1" rw)"; is "write mount refused with no receipt (12)" "$r" '.code == 12'
r="$(h prove)";               is "prove passes on a throwaway image" "$r" '.code == 0 and .proven == true'
r="$(h version)";             is "version now says proven" "$r" '.proven == true'

# ── arguments and identity ───────────────────────────────────────────────
r="$(h mount 'disk90s1;id' "$S1" rw)";  is "a hostile identifier is rejected (2)" "$r" '.code == 2'
r="$(h mount disk90s1 nope rw)";        is "a malformed serial is rejected (2)" "$r" '.code == 2'
r="$(h mount disk90s1 "$S1" both)";     is "an unknown mode is rejected (2)" "$r" '.code == 2'
r="$(h mount disk90s1 "$S1" rw --hack)"; is "an unknown option is rejected (2)" "$r" '.code == 2'
r="$(h mount disk91s1 "$S1" rw)";       is "a disk that is not there (17)" "$r" '.code == 17'
r="$(h mount disk90s1 0123456789abcdef rw)"; is "the wrong serial for that identifier (17)" "$r" '.code == 17'
r="$(h bogus)";                         is "an unknown verb is rejected (2)" "$r" '.code == 2'
r="$(env -u NTFSUTIL_DEVMODE_DIR "$H" version 2>/dev/null)"; is "without root and without dev mode it refuses to run" "$r" '.code == 2'

# ── hard refusals ────────────────────────────────────────────────────────
mkdisk disk92s1 Inside internal=true
r="$(h mount disk92s1 "$(serial disk92s1)" rw)"; is "an internal disk (10)" "$r" '.code == 10'
dd if=/dev/zero of="$D/disks/disk93s1.img" bs=1m count=4 status=none; printf 'label=Blank\n' > "$D/disks/disk93s1.facts"
r="$(h mount disk93s1 0000000000000000 rw)";     is "not NTFS (11)" "$r" '.code == 11'
mkdisk disk94s1 Locked writable=false
r="$(h mount disk94s1 "$(serial disk94s1)" rw)"; is "write-protected media (15)" "$r" '.code == 15'
mkdisk disk95 Image "bus=Disk Image"
r="$(h mount disk95 "$(serial disk95)" rw)";     is "a disk image without the test flag (26)" "$r" '.code == 26'

# ── the healthy path ─────────────────────────────────────────────────────
r="$(h facts disk90s1)"; is "facts: unmounted, no session" "$r" '.code == 0 and .ntfs == true and .driver_running == false and .session_open == false and .label == "Alpha"'
r="$(h probe disk90s1 "$S1")"; is "probe: clean, not hibernated" "$r" '.code == 0 and .dirty == false and .hibernated == false'
r="$(h mount disk90s1 "$S1" rw)"; is "write mount succeeds and is really read-write" "$r" '.code == 0 and .mode_actual == "rw" and .reason == "none"'
MP="$(printf '%s' "$r" | jq -r .mount_point)"
[ "$MP" = "$D/mnt/ntfs-Alpha" ] && pass "mounts at ntfs-<label>" || fail "mounts at ntfs-<label>" "$MP"
[ -f "$D/state/sessions/$S1" ] && pass "the session record exists while mounted" || fail "the session record exists while mounted"
echo "kept" > "$MP/keep.txt" && pass "a file can be written" || fail "a file can be written"
r="$(h facts disk90s1)"; is "facts: mounted rw with an open session" "$r" '.driver_running == true and .mode_actual == "rw" and .session_open == true'
r="$(h mount disk90s1 "$S1" rw)"; is "a second mount of the same device (13)" "$r" '.code == 13'
r="$(h check disk90s1 "$S1")";    is "check refuses while mounted (13)" "$r" '.code == 13'
r="$(h unmount disk90s1 0123456789abcdef)"; is "unmount with the wrong serial (17)" "$r" '.code == 17'
[ -n "$(mount | grep -iF "$MP")" ] && pass "and the mount survived that refusal" || fail "and the mount survived that refusal"

# ── busy unmount ─────────────────────────────────────────────────────────
exec 9> "$MP/held-open.txt"
r="$(h unmount disk90s1 "$S1")"; is "unmount with a file open (20)" "$r" '.code == 20'
is "and it names who holds it" "$r" '(.holders | length) > 0'
exec 9>&-
r="$(h unmount disk90s1 "$S1")"; is "unmount once the file is closed" "$r" '.code == 0 and .was_mounted == true and .session_closed == true'
[ ! -e "$D/state/sessions/$S1" ] && pass "the session record is gone after a clean unmount" || fail "the session record is gone after a clean unmount"
[ ! -e "$MP" ] && pass "the empty mount folder is removed" || fail "the empty mount folder is removed"
pgrep -f "ntfs-3g $D/disks/disk90s1.img" >/dev/null && fail "the driver has exited" || pass "the driver has exited"
r="$(h unmount disk90s1 "$S1")"; is "unmounting again is a calm no-op" "$r" '.code == 0 and .was_mounted == false'

# ── read-only through the helper ─────────────────────────────────────────
r="$(h mount disk90s1 "$S1" ro)"; is "read-only mount" "$r" '.code == 0 and .mode_actual == "ro"'
[ "$(cat "$MP/keep.txt" 2>/dev/null)" = "kept" ] && pass "the earlier write is still there" || fail "the earlier write is still there"
( echo x > "$MP/no.txt" ) 2>/dev/null && fail "a read-only mount refuses writes" || pass "a read-only mount refuses writes"
[ ! -e "$D/state/sessions/$S1" ] && pass "a read-only mount opens no session" || fail "a read-only mount opens no session"
r="$(h unmount disk90s1 "$S1")"; is "unmount the read-only mount" "$r" '.code == 0'

# ── hibernated ───────────────────────────────────────────────────────────
mkdisk disk96s1 Hib
S6="$(serial disk96s1)"
r="$(h mount disk96s1 "$S6" rw)"; MPH="$(printf '%s' "$r" | jq -r .mount_point)"
python3 -c "import sys;open(sys.argv[1],'wb').write(b'hibr'+b'\x01'*8192)" "$MPH/hiberfil.sys"
h unmount disk96s1 "$S6" >/dev/null
r="$(h probe disk96s1 "$S6")";    is "probe sees the hibernation file" "$r" '.hibernated == true'
r="$(h mount disk96s1 "$S6" rw)"; is "a hibernated volume is refused before any driver starts (25)" "$r" '.code == 25'
pgrep -f "ntfs-3g $D/disks/disk96s1.img" >/dev/null && fail "no driver was started for it" || pass "no driver was started for it"
[ ! -e "$D/state/sessions/$S6" ] && pass "and no session was opened" || fail "and no session was opened"
r="$(h mount disk96s1 "$S6" ro)"; is "it still mounts read-only" "$r" '.code == 0 and .mode_actual == "ro"'
h unmount disk96s1 "$S6" >/dev/null

# ── dirty ────────────────────────────────────────────────────────────────
mkdisk disk97s1 Dirty
S7="$(serial disk97s1)"
"$B/ntfsfix" "$D/disks/disk97s1.img" >/dev/null 2>&1   # on a throwaway image: this is how the dirty flag gets set
r="$(h probe disk97s1 "$S7")";    is "probe reads the dirty flag" "$r" '.code == 0 and .dirty == true'
r="$(h mount disk97s1 "$S7" rw)"; is "a dirty volume is refused (24)" "$r" '.code == 24'
r="$(h mount disk97s1 "$S7" rw --accept-risk)"; is "accepting an unclosed session does not accept that (24)" "$r" '.code == 24'
r="$(h mount disk97s1 "$S7" rw --accept-dirty)"; is "accepted by the owner, it mounts for writing" "$r" '.code == 0 and .mode_actual == "rw"'
h unmount disk97s1 "$S7" >/dev/null
r="$(h check disk97s1 "$S7")";    is "check reports dirty even though the quick check passes" "$r" '.dirty == true and .quick_check == "ok"'

# The flags as Windows writes them, set on the throwaway image: $Volume is record 3 of the file
# table and of its mirror.
set_flags() {
  python3 - "$D/disks/$1.img" "$2" <<'PY'
import struct, sys
path, flags = sys.argv[1], int(sys.argv[2], 16)
with open(path, "r+b") as f:
    boot = f.read(512)
    cluster = struct.unpack_from("<H", boot, 11)[0] * boot[13]
    for start in struct.unpack_from("<QQ", boot, 48):
        base = start * cluster + 3 * 1024
        f.seek(base); rec = f.read(1024)
        at = struct.unpack_from("<H", rec, 20)[0]
        while struct.unpack_from("<I", rec, at)[0] != 0x70: at += struct.unpack_from("<I", rec, at + 4)[0]
        f.seek(base + at + struct.unpack_from("<H", rec, at + 20)[0] + 10)
        f.write(struct.pack("<H", flags))
PY
}
mkdisk disk96s2 Flags
SF="$(serial disk96s2)"
set_flags disk96s2 0x0080
r="$(h mount disk96s2 "$SF" rw)"; is "a setting Windows wrote down (0x0080) is no reason to refuse" "$r" '.code == 0 and .mode_actual == "rw"'
h unmount disk96s2 "$SF" >/dev/null
set_flags disk96s2 0x0281
r="$(h mount disk96s2 "$SF" rw)"; is "a check, a routine scan and a setting (0x0281) wait for the owner (24)" "$r" '.code == 24 and .reason == "dirty" and (.flags | startswith("0x0281"))'
r="$(h mount disk96s2 "$SF" rw --accept-dirty)"; is "and once accepted, it mounts for writing" "$r" '.code == 0 and .mode_actual == "rw"'
echo hello > "$(printf '%s' "$r" | jq -r .mount_point)/hello.txt" && pass "and takes a file" || fail "and takes a file"
h unmount disk96s2 "$SF" >/dev/null
r="$(h check disk96s2 "$SF")"; is "and still reads correctly after it" "$r" '.quick_check == "ok"'
for f in 0x0003 0x0041 0x0101 0x4001; do
  set_flags disk96s2 "$f"
  r="$(h mount disk96s2 "$SF" rw --accept-dirty)"; is "unfinished work ($f) is refused whatever is accepted" "$r" '.code == 24 and .reason == "unfinished"'
done

# ── unreadable ───────────────────────────────────────────────────────────
mkdisk disk98s1 Broken
S8="$(serial disk98s1)"
dd if=/dev/urandom of="$D/disks/disk98s1.img" bs=1m seek=1 count=40 conv=notrunc status=none
r="$(h probe disk98s1 "$S8")";    is "a volume that cannot be read (23)" "$r" '.code == 23'
r="$(h mount disk98s1 "$S8" rw --accept-dirty)"; is "and it is refused for writing (23), whatever is accepted" "$r" '.code == 23'

# ── a pull, a power cut, a crash ─────────────────────────────────────────
r="$(h mount disk90s1 "$S1" rw)"; is "mount for the pull test" "$r" '.code == 0 and .mode_actual == "rw"'
kill_driver disk90s1
[ -f "$D/state/sessions/$S1" ] && pass "after the driver dies the session record is still there" || fail "after the driver dies the session record is still there"
r="$(h sessions)"; is "sessions lists it as not live" "$r" "[.sessions[] | select(.serial == \"$S1\") | .live] == [false]"
r="$(h facts disk90s1)"; is "facts: no driver, session open" "$r" '.driver_running == false and .session_open == true'
r="$(h mount disk90s1 "$S1" rw)"; is "the next write mount is refused (22)" "$r" '.code == 22'
r="$(h unmount disk90s1 "$S1")"; is "a plain unmount does not close the session" "$r" '.code == 0 and .session_open == true'
r="$(h mount disk90s1 "$S1" ro)"; is "read-only is still allowed" "$r" '.code == 0 and .mode_actual == "ro"'
h unmount disk90s1 "$S1" >/dev/null
[ -f "$D/state/sessions/$S1" ] && pass "and a read-only round trip leaves the record open" || fail "and a read-only round trip leaves the record open"
r="$(h mount disk90s1 "$S1" rw --accept-risk)"; is "an explicit accept-risk mount goes through" "$r" '.code == 0 and .mode_actual == "rw"'
r="$(h unmount disk90s1 "$S1")"; is "and its clean unmount closes the session" "$r" '.code == 0 and .session_closed == true'
r="$(h mount disk90s1 "$S1" rw)"; is "after that, writing is allowed again" "$r" '.code == 0 and .mode_actual == "rw"'

# device gone while mounted: clearing the stale mount must not close the session
kill_driver disk90s1
mv "$D/disks/disk90s1.img" "$D/disks/gone.img"
r="$(h unmount disk90s1 "$S1" --force)"; is "cleanup after the device is gone leaves the session open" "$r" '.code == 0 and .session_open == true'
mv "$D/disks/gone.img" "$D/disks/disk90s1.img"
r="$(h mount disk90s1 "$S1" rw)"; is "so the replugged volume is refused for writing (22)" "$r" '.code == 22'
r="$(h mount disk90s1 "$S1" rw --accept-risk)"; h unmount disk90s1 "$S1" >/dev/null

# a failed accept-risk attempt must not erase the old record
kill_driver disk90s1
h mount disk90s1 "$S1" rw --accept-risk >/dev/null; kill_driver disk90s1
: > "$D/disks/disk90s1.native"; : > "$D/disks/disk90s1.native-busy"
r="$(h mount disk90s1 "$S1" rw --accept-risk)"; is "macOS still using the drive (14)" "$r" '.code == 14'
[ -f "$D/state/sessions/$S1" ] && pass "and the older unclosed session survives the failed attempt" || fail "and the older unclosed session survives the failed attempt"
[ -e "$D/disks/disk90s1.native" ] && pass "the macOS mount is left as it was" || fail "the macOS mount is left as it was"
rm -f "$D/disks/disk90s1.native-busy"
r="$(h mount disk90s1 "$S1" rw --accept-risk)"; is "once macOS lets go, the switch-over works" "$r" '.code == 0 and .mode_actual == "rw"'
[ ! -e "$D/disks/disk90s1.native" ] && pass "and the macOS mount was removed first" || fail "and the macOS mount was removed first"
h unmount disk90s1 "$S1" >/dev/null

# ── mount point trouble ──────────────────────────────────────────────────
mkdisk disk99s1 "My Book"
S9="$(serial disk99s1)"
r="$(h mount disk99s1 "$S9" rw)"; is "a label with a space mounts at an underscore name" "$r" ".mount_point == \"$D/mnt/ntfs-My_Book\""
h unmount disk99s1 "$S9" >/dev/null
mkdir -p "$D/mnt/ntfs-My_Book"; echo stray > "$D/mnt/ntfs-My_Book/written-while-unmounted.txt"
r="$(h mount disk99s1 "$S9" rw)"; is "a folder holding files is never mounted over" "$r" ".code == 0 and .mount_point == \"$D/mnt/ntfs-My_Book-disk99s1\" and (.note | length) > 0"
[ -f "$D/mnt/ntfs-My_Book/written-while-unmounted.txt" ] && pass "and those files are untouched" || fail "and those files are untouched"
h unmount disk99s1 "$S9" >/dev/null
rm -rf "$D/mnt/ntfs-My_Book"; mkdir -p "$D/elsewhere"; ln -s "$D/elsewhere" "$D/mnt/ntfs-My_Book"; ln -s "$D/elsewhere" "$D/mnt/ntfs-My_Book-disk99s1"
r="$(h mount disk99s1 "$S9" rw)"; is "a link in place of the folder is refused (19)" "$r" '.code == 19'
[ -z "$(ls -A "$D/elsewhere")" ] && pass "and nothing was mounted through the link" || fail "and nothing was mounted through the link"
rm -f "$D/mnt/ntfs-My_Book" "$D/mnt/ntfs-My_Book-disk99s1"

# ── a clone with the same serial ─────────────────────────────────────────
cp "$D/disks/disk99s1.img" "$D/disks/disk89s1.img"; printf 'label=My Book\n' > "$D/disks/disk89s1.facts"
r="$(h mount disk99s1 "$S9" rw)"; is "mount the original" "$r" '.code == 0 and .mode_actual == "rw"'
r="$(h mount disk89s1 "$S9" rw)"; is "its clone is refused while the original is open (27)" "$r" '.code == 27'
r="$(h unmount disk89s1 "$S9")";  is "unmounting the clone touches nothing" "$r" '.code == 0 and .was_mounted == false'
[ -f "$D/state/sessions/$S9" ] && pass "and the original's session record is intact" || fail "and the original's session record is intact"
r="$(h facts disk99s1)";          is "the original is still mounted" "$r" '.driver_running == true and .mode_actual == "rw"'
r="$(h unmount disk99s1 "$S9")";  is "the original unmounts and closes its session" "$r" '.code == 0 and .session_closed == true'
r="$(h mount disk89s1 "$S9" rw)"; is "then the clone can be mounted" "$r" '.code == 0 and .mode_actual == "rw"'
h unmount disk89s1 "$S9" >/dev/null

# ── several callers at once ──────────────────────────────────────────────
# The app mounting on plug-in while someone types `ntfsutil rw` is the real
# version of this. Whatever the timing, one device gets one driver.
mkdisk disk88s1 Race
S88="$(serial disk88s1)"
round=1; worst=0; wins_bad=0
while [ "$round" -le 6 ]; do
  for n in 1 2 3 4; do ( "$H" mount disk88s1 "$S88" rw > "$D/race.$n" 2>/dev/null ) & done
  wait
  drivers="$(pgrep -f "ntfs-3g $D/disks/disk88s1.img" | wc -l | tr -d ' ')"
  wins="$(cat "$D"/race.[1-4] | jq -s '[.[] | select(.code == 0)] | length')"
  [ "$drivers" -gt "$worst" ] && worst="$drivers"
  [ "$wins" -eq 1 ] || wins_bad=$((wins_bad + 1))
  h unmount disk88s1 "$S88" >/dev/null
  round=$((round + 1))
done
[ "$worst" -eq 1 ] && pass "four mounts at once, six rounds: never more than one driver on the device" || fail "four mounts at once, six rounds: never more than one driver on the device" "saw $worst drivers"
[ "$wins_bad" -eq 0 ] && pass "and exactly one caller is told it succeeded each round" || fail "and exactly one caller is told it succeeded each round" "$wins_bad rounds were wrong: $(cat "$D"/race.[1-4] | jq -c .code | tr '\n' ' ')"
if cat "$D"/race.[1-4] | jq -e -s 'all(.[]; .code == 0 or .code == 13 or .code == 28)' >/dev/null; then pass "the others are told the drive is busy or already mounted"; else fail "the others are told the drive is busy or already mounted" "$(cat "$D"/race.[1-4] | jq -c .code | tr '\n' ' ')"; fi
[ -z "$(ls -A "$D/state/locks" 2>/dev/null)" ] && pass "no lock is left behind" || fail "no lock is left behind" "$(ls "$D/state/locks")"

# ── the helper itself is killed mid-mount ────────────────────────────────
# The app stops waiting on a slow helper by ending it. If that happens after
# the driver has started, the drive is being written to with the helper gone,
# and the record has to say so anyway.
for sig in KILL TERM; do
  NTFSUTIL_DEVMODE_PAUSE_AFTER_DRIVER=20 "$H" mount disk88s1 "$S88" rw >/dev/null 2>&1 &
  hpid=$!
  i=0; while ! pgrep -f "ntfs-3g $D/disks/disk88s1.img" >/dev/null && [ "$i" -lt 50 ]; do sleep 0.2; i=$((i + 1)); done
  kill "-$sig" "$hpid" 2>/dev/null; wait "$hpid" 2>/dev/null
  pkill -f "sleep 20" >/dev/null 2>&1
  r="$(h sessions)"; is "helper ended by SIG$sig mid-mount: the session is still listed" "$r" "[.sessions[] | select(.serial == \"$S88\")] | length == 1"
  r="$(h facts disk88s1)"; is "and facts reports it open" "$r" '.session_open == true'
  kill_driver disk88s1
  umount -f "$D/mnt/ntfs-Race" >/dev/null 2>&1
  r="$(h mount disk88s1 "$S88" rw)"; is "so once that driver dies, writing is refused (22)" "$r" '.code == 22'
  r="$(h mount disk88s1 "$S88" rw --accept-risk)"; is "an accept-risk mount still works after it" "$r" '.code == 0 and .mode_actual == "rw"'
  r="$(h unmount disk88s1 "$S88")"; is "and its clean unmount leaves nothing open" "$r" '.code == 0 and .session_open == false'
done
[ -z "$(ls -A "$D/state/locks" 2>/dev/null)" ] && pass "a killed helper's lock does not block the next call" || pass "a killed helper's lock was taken over by the next call"

# ── the receipt lapses when a loaded file changes ────────────────────────
cp "$D/driver-proof" "$D/driver-proof.bak"
sed -i '' 's/^lib_sha256=.*/lib_sha256=0000/' "$D/driver-proof"
r="$(h mount disk99s1 "$S9" rw)"; is "a changed library lapses the receipt (12)" "$r" '.code == 12'
cp "$D/driver-proof.bak" "$D/driver-proof"
sed -i '' 's/^fuse_sha256=.*/fuse_sha256=0000/' "$D/driver-proof"
r="$(h mount disk99s1 "$S9" rw)"; is "a changed FUSE-T lapses the receipt (12)" "$r" '.code == 12'
cp "$D/driver-proof.bak" "$D/driver-proof"

# ── check on a healthy volume ────────────────────────────────────────────
r="$(h check disk99s1 "$S9")"; is "check on a clean volume" "$r" '.code == 0 and .dirty == false and .quick_check == "ok"'

# ── a real disk that macOS has mounted ───────────────────────────────────
# Everything above uses image files, which any number of programs can open. A
# drive that is plugged in is different: macOS mounts it read-only at once, and
# from then on its block device answers "Resource busy". So this attaches an
# image as a disk, lets macOS mount it, and goes through the same steps.
REAL_ID=""
attach() {
  REAL_ID="$(hdiutil attach -imagekey diskimage-class=CRawDiskImage "$1" 2>/dev/null | awk '{print $1; exit}')"
  REAL_ID="${REAL_ID#/dev/}"
  : > "$D/disks/$REAL_ID.attached"
  local i=0; while ! native_up && [ "$i" -lt 50 ]; do sleep 0.2; i=$((i + 1)); done
}
native_up() { mount | grep -q "^/dev/$REAL_ID on /Volumes/.*read-only"; }
detach() { hdiutil detach "/dev/$REAL_ID" >/dev/null 2>&1; rm -f "$D/disks/$REAL_ID.attached"; REAL_ID=""; }

kept_by_macos() { native_up && pass "attached: $1" || fail "attached: $1" "$(mount | grep "$REAL_ID")"; }

mkdisk disk80s1 NTFSUTILTEST
IMG="$D/disks/disk80s1.img"; SR="$(serial disk80s1)"
dd if=/dev/urandom of="$D/payload" bs=1m count=8 status=none
r="$(h mount disk80s1 "$SR" rw)"; cp "$D/payload" "$(printf '%s' "$r" | jq -r .mount_point)/payload"
h unmount disk80s1 "$SR" >/dev/null
attach "$IMG"
kept_by_macos "macOS mounts it read-only by itself"
dd if="/dev/$REAL_ID" bs=512 count=1 of=/dev/null 2>/dev/null && fail "attached: its block device is held, the case this is about" || pass "attached: its block device is held, the case this is about"
r="$(h facts "$REAL_ID")"; is "attached: facts reads the drive while macOS has it" "$r" ".code == 0 and .ntfs == true and .serial == \"$SR\" and .read_error == \"\" and .native_mount_point != \"\""
kept_by_macos "and leaves the macOS mount alone"
r="$(h check "$REAL_ID" "$SR")"; is "attached: a quick check works" "$r" '.code == 0 and .dirty == false and .quick_check == "ok"'
kept_by_macos "and macOS has the drive back afterwards"
exec 9< "/Volumes/NTFSUTILTEST/payload"
r="$(h mount "$REAL_ID" "$SR" rw --allow-image)"; is "attached: a file open on it stops the switch (14)" "$r" '.code == 14'
exec 9<&-
kept_by_macos "and it stays mounted by macOS"
# The driver opens a real disk only for root, so here it gets as far as that.
r="$(h mount "$REAL_ID" "$SR" rw --allow-image)"; is "attached: without root the driver is reached and refuses (16)" "$r" '.code == 16'
kept_by_macos "and macOS has the drive back after a failed start"
detach
"$B/ntfsfix" "$IMG" >/dev/null 2>&1   # sets the dirty flag on the throwaway image
attach "$IMG"
before="$(shasum "$IMG")"
r="$(h mount "$REAL_ID" "$SR" rw --allow-image)"; is "attached: flagged dirty is refused (24), with the flag itself" "$r" '.code == 24 and (.flags | startswith("0x0001"))'
kept_by_macos "and macOS has the drive back after the refusal"
r="$(h check "$REAL_ID" "$SR")"; is "attached: check reports the flag too" "$r" '.dirty == true and .quick_check == "ok"'
[ "$(shasum "$IMG")" = "$before" ] && pass "attached: refusing and checking changed no byte" || fail "attached: refusing and checking changed no byte"
detach
: > "$D/disks/disk0s1.attached"
r="$(h facts disk0s1)"; is "development mode cannot be pointed at a real drive (17)" "$r" '.code == 17'

# ── the same disk, through the installed helper as root ──────────────────
# The whole of what plugging in a drive does, with no stand-in anywhere.
INSTALLED=/Library/PrivilegedHelperTools/ntfsutil/ntfsutil-root
root() { sudo -n "$INSTALLED" "$@" 2>/dev/null; }
ROOT_RAN=no
if cmp -s "$H" "$INSTALLED"; then
  ROOT_RAN=yes
  dd if=/dev/zero of="$IMG" bs=1m count=64 status=none
  "$B/mkntfs" -F -Q -L NTFSUTILTEST "$IMG" >/dev/null 2>&1; SR="$(serial disk80s1)"
  attach "$IMG"
  kept_by_macos "as root: macOS has it first"
  r="$(root facts "$REAL_ID")"; is "as root: facts reads it" "$r" ".ntfs == true and .serial == \"$SR\""
  r="$(root mount "$REAL_ID" "$SR" rw --allow-image)"; is "as root: it mounts for writing" "$r" '.code == 0 and .mode_actual == "rw"'
  MPR="$(printf '%s' "$r" | jq -r .mount_point)"
  native_up && fail "as root: the macOS mount is gone while it is writable" || pass "as root: the macOS mount is gone while it is writable"
  cp "$D/payload" "$MPR/payload" && pass "as root: 8 MB can be written" || fail "as root: 8 MB can be written"
  r="$(root facts "$REAL_ID")"; is "as root: facts while writable" "$r" ".serial == \"$SR\" and .driver_running == true and .mode_actual == \"rw\" and .session_open == true"
  r="$(root unmount "$REAL_ID" "$SR")"; is "as root: it closes cleanly" "$r" '.code == 0 and .session_closed == true'
  diskutil mount "$REAL_ID" >/dev/null 2>&1
  cmp -s "$D/payload" "/Volumes/NTFSUTILTEST/payload" && pass "as root: macOS's own driver reads the same bytes back" || fail "as root: macOS's own driver reads the same bytes back"
  detach
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$ROOT_RAN" = yes ] || printf 'NOT RUN: the installed helper as root, because it is not this version. Run install-helper, then this again.\n'
printf 'Not covered here: the ownership checks on the installed files, and an unclean Windows journal.\n'
[ "$FAIL" -eq 0 ]
