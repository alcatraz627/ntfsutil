#!/usr/bin/env bash
#
# Plays whole situations through the app's decision and action code: a drive
# plugged in, written to, pulled, the Mac sleeping, the power going, the app
# restarting. Each scenario is a short script of events and the state the app
# has to be in afterwards.
#
# The mounts are real ntfs-3g mounts of image files, made through the helper's
# development mode, so no password is needed and no real drive is touched. The
# script stands in for the USB port, the power button and the owner's clicks.
#
# Usage: tests/scenarios.sh [path to the NTFSUtil binary] [scenario name]
#        (the binary defaults to app/build/NTFSUtil.app/Contents/MacOS/NTFSUtil)

set -uo pipefail

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${1:-$REPO/app/build/NTFSUtil.app/Contents/MacOS/NTFSUtil}"
ONLY="${2:-}"
H="$REPO/root/ntfsutil-root"
V="$REPO/vendor/bin"
[ -x "$BIN" ] || { echo "FAIL no app binary at $BIN (run app/build.sh first)"; exit 1; }

TOTAL_FAIL=0
RAN=0
D=""

cleanup() {
  [ -n "$D" ] || return 0
  local m
  for m in "$D"/mnt/*; do [ -d "$m" ] && umount -f "$m" >/dev/null 2>&1; done
  pkill -9 -f "ntfs-3g $D/" >/dev/null 2>&1
  rm -rf "$D"
  D=""
}
trap cleanup EXIT

# mkdisk <id> <label> [facts lines...]
mkdisk() {
  local id="$1" label="$2"; shift 2
  dd if=/dev/zero of="$D/disks/$id.img" bs=1m count=64 status=none
  "$V/mkntfs" -F -Q -L "$label" "$D/disks/$id.img" >/dev/null 2>&1
  { printf 'label=%s\n' "$label"; for l in "$@"; do printf '%s\n' "$l"; done; } > "$D/disks/$id.facts"
}

# scenario <name> <setup function> ; the script comes on stdin
scenario() {
  local name="$1" prep="$2" out rc
  if [ -n "$ONLY" ] && [ "$ONLY" != "$name" ]; then cat >/dev/null; return; fi
  D="$(cd -P "$(mktemp -d /tmp/ntfsutil-scn.XXXXXX)" && pwd)"
  mkdir -p "$D/disks" "$D/mnt"
  local proved
  proved="$(NTFSUTIL_DEVMODE_DIR="$D" "$H" prove 2>&1)"
  # Every scenario needs a proven driver. If the proof itself fails, say so
  # here, or the scenario fails later for a reason that looks unrelated.
  case "$proved" in *'"code":0'*) ;; *) printf '\n── %s\nFAIL setup: the driver self-test did not pass: %s\n' "$name" "$proved" ;; esac
  "$prep"
  cat > "$D/script"
  printf '\n── %s\n' "$name"
  out="$("$BIN" --sim "$D" "$D/script" --helper "$H" 2>&1)"; rc=$?
  printf '%s\n' "$out"
  RAN=$((RAN + 1))
  [ "$rc" -eq 0 ] || TOTAL_FAIL=$((TOTAL_FAIL + 1))
  cleanup
}

one_disk() { mkdisk disk90s1 Backup; }
# mkntfs derives the serial from the clock, so two images made in the same
# second are clones as far as identity goes. The pause makes them distinct.
two_disks() { mkdisk disk90s1 Backup; sleep 1.2; mkdisk disk91s1 Media; }
cloned_disks() { mkdisk disk90s1 Backup; cp "$D/disks/disk90s1.img" "$D/disks/disk91s1.img"; printf 'label=Backup\n' > "$D/disks/disk91s1.facts"; }
hibernated_disk() {
  mkdisk disk90s1 Backup
  local s; s="$(dd if="$D/disks/disk90s1.img" bs=512 count=1 2>/dev/null | xxd -p -s 72 -l 8)"
  NTFSUTIL_DEVMODE_DIR="$D" "$H" mount disk90s1 "$s" rw >/dev/null 2>&1
  python3 -c "import sys;open(sys.argv[1],'wb').write(b'hibr'+b'\x01'*8192)" "$D/mnt/ntfs-Backup/hiberfil.sys"
  NTFSUTIL_DEVMODE_DIR="$D" "$H" unmount disk90s1 "$s" >/dev/null 2>&1
}
dirty_disk() { mkdisk disk90s1 Backup; "$V/ntfsfix" "$D/disks/disk90s1.img" >/dev/null 2>&1; }
broken_disk() { mkdisk disk90s1 Backup; dd if=/dev/urandom of="$D/disks/disk90s1.img" bs=1m seek=1 count=40 conv=notrunc status=none; }
locked_disk() { mkdisk disk90s1 Backup writable=false; }
image_disk() { mkdisk disk90s1 Backup "bus=Disk Image"; }
unproven() { mkdisk disk90s1 Backup; rm -f "$D/driver-proof"; }
stray_files() { mkdisk disk90s1 Backup; mkdir -p "$D/mnt/ntfs-Backup"; echo x > "$D/mnt/ntfs-Backup/stray.txt"; }

scenario "a new drive is asked about, then remembered" one_disk <<'EOF'
plug disk90s1
expect disk90s1 phase=readonly blocker=awaitingAnswer native=yes driver=no
answer disk90s1 rw
expect disk90s1 phase=writable session=closed native=no driver=yes rule=readWrite
write disk90s1 first.txt
eject disk90s1
expect disk90s1 phase=safe driver=no
expect-file state/sessions yes
unplug disk90s1
expect disk90s1 phase=absent
plug disk90s1
expect disk90s1 phase=writable
expect-log Mounted for writing
EOF

scenario "rule read-only never starts a driver" one_disk <<'EOF'
rule disk90s1 ro
plug disk90s1
expect disk90s1 phase=readonly blocker=none native=yes driver=no
EOF

scenario "rule ignore keeps the drive out of sight" one_disk <<'EOF'
rule disk90s1 ignore
plug disk90s1
expect disk90s1 phase=absent
EOF

scenario "paused: nothing mounts by itself, a click still works" one_disk <<'EOF'
rule disk90s1 rw
pause on
plug disk90s1
expect disk90s1 phase=readonly blocker=paused driver=no
mount disk90s1
expect disk90s1 phase=writable
EOF

scenario "resuming mounts the drives the pause was holding back" one_disk <<'EOF'
rule disk90s1 rw
pause on
plug disk90s1
expect disk90s1 phase=readonly blocker=paused driver=no
pause off
tick
expect disk90s1 phase=writable driver=yes
EOF

scenario "changing the rule on an attached drive acts on it now" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=writable rule=readWrite
answer disk90s1 ro
expect disk90s1 phase=readonly driver=no rule=readOnly session=closed
answer disk90s1 rw
expect disk90s1 phase=writable driver=yes
answer disk90s1 ignore
expect disk90s1 phase=absent
expect-file state/sessions/placeholder no
EOF

scenario "a rule chosen in Settings acts on a drive that is in" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
choose disk90s1 ro
expect disk90s1 phase=readonly driver=no rule=readOnly native=yes
choose disk90s1 ask
expect disk90s1 phase=readonly blocker=awaitingAnswer driver=no rule=ask
choose disk90s1 rw
expect disk90s1 phase=writable rule=readWrite
eject disk90s1
unplug disk90s1
choose disk90s1 ro
plug disk90s1
expect disk90s1 phase=readonly blocker=none driver=no
EOF

scenario "after the driver dies, no empty folder is left behind" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
kill-driver disk90s1
tick
expect disk90s1 phase=readonly blocker=driverStopped
expect-file mnt/ntfs-Backup no
EOF

scenario "Windows hibernated: read-only, no driver, says why" hibernated_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=readonly blocker=hibernated native=yes driver=no session=closed
mount disk90s1 risk
expect disk90s1 phase=readonly blocker=hibernated driver=no
EOF

scenario "volume flagged dirty: read-only, never repaired" dirty_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=readonly blocker=dirty native=yes driver=no
check disk90s1
expect-log flagged this drive as needing a check
mount disk90s1
expect disk90s1 phase=readonly blocker=dirty native=yes driver=no
EOF

scenario "volume flagged dirty: written to only after the owner accepts, once" dirty_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=readonly blocker=dirty driver=no
mount disk90s1 risk
expect disk90s1 phase=writable driver=yes
write disk90s1 after.txt
eject disk90s1
unplug disk90s1
plug disk90s1
expect disk90s1 phase=writable driver=yes
EOF

scenario "volume that cannot be read: treated as unsafe" broken_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=readonly blocker=unreadable driver=no
EOF

scenario "write-protected media" locked_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=readonly blocker=writeProtected driver=no
EOF

scenario "a disk image is not handled" image_disk <<'EOF'
plug disk90s1
expect disk90s1 phase=absent
EOF

scenario "driver not proven: read-only until the self-test passes" unproven <<'EOF'
restart
rule disk90s1 rw
expect-setup driverUnproven
plug disk90s1
expect disk90s1 phase=readonly blocker=driverUnproven driver=no
selftest
expect-setup ready
expect disk90s1 phase=writable
EOF

scenario "macOS still using the drive: left as it was, retry works" one_disk <<'EOF'
rule disk90s1 rw
native-busy disk90s1
plug disk90s1
expect disk90s1 phase=readonly blocker=nativeBusy native=yes driver=no session=closed
native-busy disk90s1 off
mount disk90s1
expect disk90s1 phase=writable native=no
EOF

scenario "a folder with stray files is not mounted over" stray_files <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=writable
expect-file mnt/ntfs-Backup/stray.txt yes
expect-file mnt/ntfs-Backup-disk90s1 yes
EOF

scenario "unmount by hand is respected until replug, across a restart" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=writable
unmount disk90s1
expect disk90s1 phase=readonly blocker=heldByOwner native=yes driver=no held=yes session=closed
restart
expect disk90s1 phase=readonly blocker=heldByOwner driver=no
wake
expect disk90s1 phase=readonly blocker=heldByOwner driver=no
unplug disk90s1
plug disk90s1
expect disk90s1 phase=writable held=no
EOF

scenario "unmount with a file open is refused and nothing is lost" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
hold disk90s1
unmount disk90s1
expect disk90s1 phase=writable failure=yes driver=yes
eject disk90s1
expect disk90s1 phase=writable failure=yes driver=yes
drop disk90s1
eject disk90s1
expect disk90s1 phase=safe driver=no
EOF

scenario "pulled while writable: read-only next time until the owner decides" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
write disk90s1 before-pull.txt
pull disk90s1
expect disk90s1 phase=absent
expect-log Unplugged while it was open for writing
replug disk90s1
expect disk90s1 phase=readonly blocker=unclosedSession native=yes driver=no session=open
mount disk90s1
expect disk90s1 phase=readonly blocker=unclosedSession driver=no
check disk90s1
expect-log not flagged
expect disk90s1 phase=readonly blocker=unclosedSession
mount disk90s1 risk
expect disk90s1 phase=writable session=closed
eject disk90s1
unplug disk90s1
plug disk90s1
expect disk90s1 phase=writable
EOF

scenario "power cut while writable: the next start refuses to write" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=writable
powercut
expect disk90s1 phase=readonly blocker=unclosedSession driver=no session=open
restart
expect disk90s1 phase=readonly blocker=unclosedSession driver=no
EOF

scenario "the driver dies while the drive stays plugged in" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
kill-driver disk90s1
tick
expect disk90s1 phase=readonly blocker=driverStopped session=open driver=no native=yes
restart
expect disk90s1 phase=readonly blocker=unclosedSession driver=no
EOF

scenario "the app crashes and restarts: the mount is adopted, not redone" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
write disk90s1 a.txt
restart
expect disk90s1 phase=writable driver=yes
expect-log Found already mounted
write disk90s1 b.txt
eject disk90s1
expect disk90s1 phase=safe driver=no
EOF

scenario "sleep unmounts, wake mounts again" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
sleep
expect disk90s1 phase=readonly driver=no session=closed held=no
wake
expect disk90s1 phase=writable driver=yes
EOF

scenario "sleep with a file open: stays mounted, flagged, still healthy on wake" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
hold disk90s1
sleep
expect disk90s1 phase=writable driver=yes
expect-log Stayed mounted through sleep
wake
expect disk90s1 phase=writable driver=yes
drop disk90s1
EOF

scenario "pulled during sleep after a clean unmount: nothing is wrong" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
sleep
unplug disk90s1
wake
expect disk90s1 phase=absent
plug disk90s1
expect disk90s1 phase=writable session=closed
EOF

scenario "pulled during sleep while it stayed mounted: treated as a pull" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
hold disk90s1
sleep
drop disk90s1
pull disk90s1
wake
replug disk90s1
expect disk90s1 phase=readonly blocker=unclosedSession session=open
EOF

scenario "quitting or shutting down unmounts cleanly" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
exit
expect disk90s1 phase=readonly driver=no session=closed
restart
expect disk90s1 phase=writable
EOF

scenario "mounted from a terminal: adopted, and a terminal unmount is not undone" one_disk <<'EOF'
rule disk90s1 rw
pause on
plug disk90s1
expect disk90s1 phase=readonly blocker=paused
cli-mount disk90s1
tick
expect disk90s1 phase=writable driver=yes
pause off
cli-off disk90s1
tick
expect disk90s1 phase=readonly blocker=heldByOwner driver=no held=yes
tick
expect disk90s1 phase=readonly blocker=heldByOwner driver=no
EOF

scenario "mounted read-only from a terminal: no reason is made up" one_disk <<'EOF'
rule disk90s1 ro
plug disk90s1
cli-mount disk90s1 ro
tick
expect disk90s1 phase=driver-ro blocker=none driver=yes
EOF

scenario "made read-only, but macOS cannot mount it again: that is said" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
native-fails disk90s1
unmount disk90s1
expect disk90s1 phase=readonly native=no driver=no failure=yes
EOF

scenario "two drives are handled separately" two_disks <<'EOF'
rule disk90s1 rw
rule disk91s1 ro
plug disk90s1
plug disk91s1
expect disk90s1 phase=writable
expect disk91s1 phase=readonly blocker=none driver=no
pull disk90s1
expect disk91s1 phase=readonly blocker=none
answer disk91s1 rw
expect disk91s1 phase=writable
replug disk90s1
expect disk90s1 phase=readonly blocker=unclosedSession
expect disk91s1 phase=writable
EOF

scenario "a drive and its clone: only one is open for writing at a time" cloned_disks <<'EOF'
rule disk90s1 rw
plug disk90s1
expect disk90s1 phase=writable
plug disk91s1
expect disk91s1 phase=readonly blocker=twinMounted driver=no
expect disk90s1 phase=writable session=closed driver=yes
eject disk90s1
unplug disk90s1
mount disk91s1
expect disk91s1 phase=writable
EOF

scenario "plugged and pulled before anything could happen" one_disk <<'EOF'
rule disk90s1 rw
plug disk90s1
pull disk90s1
replug disk90s1
expect disk90s1 phase=readonly blocker=unclosedSession
EOF

printf '\n%d scenarios run, %d with failures\n' "$RAN" "$TOTAL_FAIL"
printf 'Not covered here: real disk events from macOS, real sleep and its time limit, running as root,\n'
printf 'a real block device, and anything about how the menu and window look.\n'
[ "$TOTAL_FAIL" -eq 0 ]
