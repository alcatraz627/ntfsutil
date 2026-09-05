#!/usr/bin/env bash
# ~/.claude/scripts/ntfsutil/selftest.sh
#
# Proves this exact ntfs-3g build does not corrupt what it writes, using a
# throwaway image, and leaves the receipt `ntfsutil rw` requires before it will
# write to real media.
#
# Phase A needs no password. ntfs-3g only demands root for a real block device
# (src/ntfs-3g.c: `if (getuid() && ctx->blkdev)`), and a plain file is not one,
# so the whole write-and-verify cycle runs as you. That is the phase the
# receipt depends on, because a driver that mangles writes is the failure worth
# fearing; the block-device path fails loudly and harmlessly by comparison.
#
# Phase B (--full) repeats it through ntfsutil against a real block device, so
# the sudo path, diskutil, and the state file are covered too. It asks for your
# password. Skipped by default.
#
# Usage: ntfsutil selftest [--full]

set -uo pipefail

SELF_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NTFSUTIL="$SELF_DIR/ntfsutil.sh"
NTFS3G="$SELF_DIR/vendor/bin/ntfs-3g"
MKNTFS="$SELF_DIR/vendor/bin/mkntfs"
NTFSFIX="$SELF_DIR/vendor/bin/ntfsfix"
PROOF="$SELF_DIR/state/driver-proof.json"

FULL=false
[ "${1:-}" = "--full" ] && FULL=true

RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; DIM=$'\033[2m'; RST=$'\033[0m'
[ -t 1 ] || { RED=""; GRN=""; YEL=""; DIM=""; RST=""; }

PASS=0
FAIL=0
# The receipt attests what phase A measures: that this driver does not mangle
# what it writes. Phase B covers the sudo and block-device plumbing, whose
# failures are loud and harmless, so they are reported without withdrawing a
# proof they were never the evidence for. Cancelling the password prompt on
# --full must not cost you the receipt phase A earned.
FAIL_A=0
PHASE=A
pass() { PASS=$((PASS + 1)); printf '%s✓%s %s\n' "$GRN" "$RST" "$1"; }
fail() {
  FAIL=$((FAIL + 1))
  [ "$PHASE" = "A" ] && FAIL_A=$((FAIL_A + 1))
  printf '%s✗%s %s\n' "$RED" "$RST" "$1"
}
step() { printf '\n%s%s%s\n' "$YEL" "$1" "$RST"; }
info() { printf '%s  %s%s\n' "$DIM" "$1" "$RST"; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ntfsutil-selftest.XXXXXX")"
IMG="$WORK/raw.img"
MP="$WORK/mnt"
DEV=""
BDEV_MP="$WORK/bmnt"

# Runs on every exit path, including a failed assertion partway through, so a
# botched run never leaves a mount live or an image attached.
cleanup() {
  umount "$MP" >/dev/null 2>&1 || true
  umount "$BDEV_MP" >/dev/null 2>&1 || true
  if [ -n "$DEV" ]; then
    "$NTFSUTIL" unmount "$BDEV_MP" -f >/dev/null 2>&1 || true
    hdiutil detach "$DEV" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

is_mounted() { df "$1" 2>/dev/null | tail -n +2 | grep -q fuse-t; }

# ntfs-3g daemonises and returns 0 before the mount is visible, so checking
# straight after it races and reports a working mount as broken. ntfsutil polls
# for the same reason. Measured at roughly 0.1s on this machine.
wait_mounted() {
  local i=0
  while [ "$i" -lt 100 ]; do
    is_mounted "$1" && return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

wait_unmounted() {
  local i=0
  while [ "$i" -lt 100 ]; do
    is_mounted "$1" || return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

printf '%sntfsutil selftest%s  throwaway image only, your drives are not touched\n' "$YEL" "$RST"
info "work dir: $WORK"

# ---------------------------------------------------------------- phase A ---

step "A1. build a 64 MB NTFS image (no password needed)"
dd if=/dev/zero of="$IMG" bs=1m count=64 status=none
if "$MKNTFS" -F -Q -L NTFSSELFTEST "$IMG" >/dev/null 2>&1; then
  pass "formatted NTFS with the vendored mkntfs"
else
  fail "mkntfs could not format the image"
  exit 1
fi

step "A2. mount it read-write"
mkdir -p "$MP"
if "$NTFS3G" "$IMG" "$MP" -o local >/dev/null 2>&1 && wait_mounted "$MP"; then
  pass "mounted read-write at $MP"
else
  fail "the driver could not mount its own freshly formatted image"
  exit 1
fi

step "A3. write, and read back while mounted"
dd if=/dev/urandom of="$WORK/payload" bs=1m count=8 status=none
SUM_IN="$(shasum -a 256 "$WORK/payload" | cut -d' ' -f1)"
cp "$WORK/payload" "$MP/payload.bin"
mkdir -p "$MP/a nested dir"
printf 'hello from the ntfsutil selftest\n' > "$MP/a nested dir/note.txt"
SUM_LIVE="$(shasum -a 256 "$MP/payload.bin" | cut -d' ' -f1)"
if [ "$SUM_IN" = "$SUM_LIVE" ]; then
  pass "8 MB file reads back identical while mounted"
else
  fail "checksum changed while mounted: $SUM_IN became $SUM_LIVE"
fi

step "A4. unmount"
umount "$MP" >/dev/null 2>&1
if wait_unmounted "$MP"; then
  pass "unmounted cleanly"
else
  fail "still mounted after umount"
fi

step "A5. the volume is consistent after the write"
if "$NTFSFIX" -n "$IMG" >/dev/null 2>&1; then
  pass "ntfsfix finds no problems on the volume the driver just wrote"
else
  fail "ntfsfix reports problems, so the driver damaged the filesystem"
fi

step "A6. the data survived the unmount"
"$NTFS3G" "$IMG" "$MP" -o local,ro >/dev/null 2>&1
if ! wait_mounted "$MP"; then
  fail "could not remount read-only"
else
  SUM_AFTER="$(shasum -a 256 "$MP/payload.bin" | cut -d' ' -f1)"
  if [ "$SUM_IN" = "$SUM_AFTER" ]; then
    pass "identical sha256 after remount, so the write reached the disk"
  else
    fail "checksum changed across the unmount: $SUM_IN became $SUM_AFTER"
  fi
  if [ "$(cat "$MP/a nested dir/note.txt" 2>/dev/null)" = "hello from the ntfsutil selftest" ]; then
    pass "nested directory and its file survived"
  else
    fail "the nested file did not survive"
  fi
  # The redirect is what fails here, and bash reports that itself, so the
  # subshell is what keeps "Read-only file system" out of a passing check.
  if ( printf 'x' > "$MP/should-not-write.txt" ) 2>/dev/null; then
    fail "a read-only mount accepted a write"
  else
    pass "the read-only mount refused a write"
  fi
  umount "$MP" >/dev/null 2>&1 || true
fi

# ---------------------------------------------------------------- phase B ---

if [ "$FULL" = true ]; then
  PHASE=B
  step "B1. same again on a real block device, through ntfsutil (needs sudo)"
  hdiutil create -size 64m -layout NONE -ov -o "$WORK/bdev" >/dev/null
  DEV="$(hdiutil attach -nomount "$WORK/bdev.dmg" | tr -d '[:space:]')"
  "$MKNTFS" -F -Q -L NTFSSELFTESTB "$DEV" >/dev/null 2>&1
  # diskutil probes an image once, at attach, so it keeps reporting the blank
  # pre-format state until the device is re-attached.
  hdiutil detach "$DEV" >/dev/null
  DEV="$(hdiutil attach -nomount "$WORK/bdev.dmg" | tr -d '[:space:]')"
  BID="${DEV#/dev/}"

  # A test that mutates the wrong disk is the only way this script could hurt
  # anything, so nothing proceeds unless the target really is our image.
  BINFO="$(python3 "$SELF_DIR/disklib.py" info "$BID")"
  BINTERNAL="$(echo "$BINFO" | jq -r '.internal')"
  BSIZE="$(echo "$BINFO" | jq -r '.size_bytes')"
  BBUS="$(echo "$BINFO" | jq -r '.bus_protocol')"
  if [ "$BINTERNAL" != "false" ] || [ "$BSIZE" -gt 200000000 ] || [ "$BBUS" != "Disk Image" ]; then
    fail "refusing to touch $BID: internal=$BINTERNAL size=$BSIZE bus=$BBUS"
    exit 1
  fi
  pass "attached a block-device image at $DEV"

  mkdir -p "$BDEV_MP"
  "$NTFSUTIL" mount "$BID" "$BDEV_MP" --rw -n >/dev/null
  if is_mounted "$BDEV_MP"; then
    fail "the dry run mounted something"
  else
    pass "dry run changed nothing"
  fi

  if "$NTFSUTIL" mount "$BID" "$BDEV_MP" --rw && wait_mounted "$BDEV_MP"; then
    pass "ntfsutil mounted a real block device read-write"
    cp "$WORK/payload" "$BDEV_MP/payload.bin"
    SUM_B="$(shasum -a 256 "$BDEV_MP/payload.bin" | cut -d' ' -f1)"
    [ "$SUM_IN" = "$SUM_B" ] && pass "8 MB written and read back identical" || fail "checksum differs on the block device"
    if "$NTFSUTIL" unmount "$BDEV_MP" -f >/dev/null; then
      pass "ntfsutil unmounted it"
    else
      fail "ntfsutil could not unmount it"
    fi
    if jq -e --arg id "$BID" 'has($id) | not' "$SELF_DIR/state/mounts.json" >/dev/null; then
      pass "state file no longer claims $BID is mounted"
    else
      fail "state file still claims $BID is mounted"
    fi
  else
    fail "ntfsutil could not mount the block device read-write"
  fi
fi

# ----------------------------------------------------------------- result ---

printf '\n'
if [ "$FAIL_A" -eq 0 ]; then
  # The receipt ntfsutil reads before it will write to real media. Keyed to the
  # driver binary's hash, so a rebuilt driver lapses it and earns its write
  # mount again.
  mkdir -p "$(dirname "$PROOF")"
  # True only when phase B ran AND passed. Recording the request rather than
  # the result would let a receipt claim coverage the run never achieved.
  BPHASE=false
  [ "$FULL" = true ] && [ "$FAIL" -eq 0 ] && BPHASE=true
  jq -n \
    --arg sha "$(shasum -a 256 "$NTFS3G" | cut -d' ' -f1)" \
    --arg ver "$("$NTFS3G" --version 2>&1 | head -1)" \
    --arg at "$(date '+%Y-%m-%d %H:%M')" \
    --argjson checks "$PASS" \
    --argjson full "$BPHASE" \
    '{driver_sha256:$sha, driver_version:$ver, at:$at, checks_passed:$checks, block_device_phase:$full}' > "$PROOF"
  printf '%s%d checks passed, %d failed.%s\n' "$GRN" "$PASS" "$FAIL" "$RST"
  printf 'This build wrote 8 MB, unmounted, passed a consistency check, remounted,\n'
  printf 'and returned the same sha256. Receipt: %s\n' "$PROOF"
  if [ "$FAIL" -gt 0 ]; then
    printf '\n%sThe driver itself passed, so the receipt stands. What failed was the\n' "$YEL"
    printf 'block-device phase above: sudo, diskutil, or the state file.%s\n' "$RST"
  elif [ "$FULL" != true ]; then
    printf '\n%sNot covered:%s the sudo path on a real block device. Add --full for that.\n' "$DIM" "$RST"
  fi
  printf '\nNext: %sntfsutil rw%s\n' "$GRN" "$RST"
  printf 'What no test here can prove: anything specific to your own drive.\n'
  [ "$FAIL" -eq 0 ] || exit 1
else
  # A receipt left from an earlier pass would let a now-failing driver write to
  # real media, so a failed run withdraws the proof.
  rm -f "$PROOF"
  printf '%s%d passed, %d FAILED, %d of them in the driver itself.%s\n' "$RED" "$PASS" "$FAIL" "$FAIL_A" "$RST"
  printf 'ntfsutil will refuse a write mount on real media. Do not use --rw.\n'
  exit 1
fi
