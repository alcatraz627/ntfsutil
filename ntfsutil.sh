#!/usr/bin/env bash
#
# ntfsutil: mount external NTFS drives read-write on macOS, whose own NTFS
# driver is read-only. Wraps a locally built ntfs-3g running on FUSE-T.
#
# The everyday path is `ntfsutil rw`, which takes no identifier and asks no
# questions when nothing is wrong. A write mount to real media requires the
# driver to have passed `ntfsutil selftest` on this machine first, so the
# safety is evidence gathered in advance on a throwaway image rather than a
# warning at the moment of use, which the user can only click past.
#
# See `ntfsutil -h` for commands and the full safety model, and docs/ for how
# the pieces fit together.

set -euo pipefail

# Resolve through the zcmd PATH symlink to this script's real location —
# BSD readlink has no -f, so walk the link chain by hand (bash 3.2 safe).
_src="${BASH_SOURCE[0]}"
while [ -h "$_src" ]; do
  _dir="$(cd -P "$(dirname "$_src")" && pwd)"
  _src="$(readlink "$_src")"
  [[ "$_src" != /* ]] && _src="$_dir/$_src"
done
SELF_DIR="$(cd -P "$(dirname "$_src")" && pwd)"
VENDOR_BIN="$SELF_DIR/vendor/bin"
DISKLIB="$SELF_DIR/disklib.py"
STATE_FILE="$SELF_DIR/state/mounts.json"

# Optional niceties from the author's shell library: a colour palette and a
# gum/fzf-backed confirm. Absent on any other machine, and everything degrades
# to plain output and a /dev/tty read, so this is a lookup that is allowed to
# find nothing. NTFSUTIL_TUI_DIR overrides where to look.
_tui_dir="${NTFSUTIL_TUI_DIR:-$HOME/.claude/scripts/tui}"
for _tui in "$_tui_dir/colors.sh" "$_tui_dir/pick.sh"; do
  # An `if` is what keeps a missing file from ending the loop on a non-zero
  # status, which under `set -e` would abort the script before it started.
  if [ -r "$_tui" ]; then
    # shellcheck source=/dev/null
    source "$_tui" 2>/dev/null || true
  fi
done
unset _tui _tui_dir
if declare -f tui_colors_init >/dev/null 2>&1; then tui_colors_init; fi

C_RED="${RED:-}"; C_YEL="${YEL:-}"; C_GRN="${GRN:-}"; C_CYA="${CYN:-}"; C_DIM="${DIM:-}"; C_RST="${RST:-}"

die()  { printf '%s✗ %s%s\n' "$C_RED" "$*" "$C_RST" >&2; exit 1; }
warn() { printf '%s  ! %s%s\n' "$C_YEL" "$*" "$C_RST" >&2; }
ok()   { printf '%s✓ %s%s\n' "$C_GRN" "$*" "$C_RST"; }
note() { printf '%s%s%s\n' "$C_DIM" "$*" "$C_RST"; }

require_deps() {
  command -v python3 >/dev/null || die "python3 is required and not on PATH."
  command -v jq >/dev/null || die "jq is required and not on PATH (brew install jq)."
}

# ── state file (tracks mounts THIS tool made, so unmount/status can find them) ──
#
# state_lock/state_unlock guard every read-modify-write with a mkdir-based
# lock (mkdir is atomic on POSIX; macOS ships no `flock` CLI). The temp file
# for the atomic replace is written IN the state dir, not $TMPDIR, so the
# final `mv` is a same-filesystem rename, not a cross-volume copy+unlink.

STATE_LOCK_DIR="$SELF_DIR/state/.lock"

state_lock() {
  local tries=0
  while ! mkdir "$STATE_LOCK_DIR" 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -gt 50 ] && die "Could not acquire the state lock after 5s — stale lock at $STATE_LOCK_DIR? Remove it by hand if no ntfsutil process is running."
    sleep 0.1
  done
  # A trap, not just the plain rmdir below — mktemp or mv failing between
  # lock and unlock aborts under set -e and would otherwise skip the
  # release, leaving a lock only a human could clear.
  trap 'rmdir "$STATE_LOCK_DIR" 2>/dev/null || true' EXIT
}
state_unlock() {
  rmdir "$STATE_LOCK_DIR" 2>/dev/null || true
  trap - EXIT
}

state_init() { [ -f "$STATE_FILE" ] || { mkdir -p "$(dirname "$STATE_FILE")"; echo '{}' > "$STATE_FILE"; }; }
state_get_mountpoint() { jq -r --arg id "$1" '.[$id].mountpoint // empty' "$STATE_FILE"; }
state_get_mode()       { jq -r --arg id "$1" '.[$id].mode // empty' "$STATE_FILE"; }
state_set() {
  local id="$1" mp="$2" mode="$3" tmp
  state_lock
  tmp="$(mktemp "$(dirname "$STATE_FILE")/.mounts.XXXXXX")"
  jq --arg id "$id" --arg mp "$mp" --arg mode "$mode" --arg ts "$(date -u +%FT%TZ)" \
    '.[$id] = {mountpoint:$mp, mode:$mode, ts:$ts}' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
  state_unlock
}
state_remove_by_mountpoint() {
  local mp="$1" tmp
  state_lock
  tmp="$(mktemp "$(dirname "$STATE_FILE")/.mounts.XXXXXX")"
  jq --arg mp "$mp" 'with_entries(select(.value.mountpoint != $mp))' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
  state_unlock
}

# ── disk facts ────────────────────────────────────────────────────────────

disk_info_json() { python3 "$DISKLIB" info "$1"; }
ntfs_list_json()  { python3 "$DISKLIB" list-ntfs; }

human_size() { numfmt --to=iec-i --suffix=B "$1" 2>/dev/null || echo "$1"; }

# Is $1 (a mount point path) currently a live mount, per `mount`?
#
# Case-insensitively, because FUSE-T lowercases the mount point when it
# registers it: a volume named Elements, mounted at ~/ntfs-Elements, appears in
# the mount table as ~/ntfs-elements. Matching exactly reported a live mount as
# missing, which fired the rollback against a mount that had actually
# succeeded. Safe on these paths, which live on a case-insensitive filesystem
# where two mount points differing only in case cannot both exist.
is_live_mount() { local p="${1%/}"; mount | grep -qiF " on $p "; }

# The ntfs-3g process serving $1, if any.
#
# This, not the state file, is the ground truth for "does something already
# hold this device". A run interrupted between mounting and recording leaves a
# real mount with no state entry, and trusting state alone let a second driver
# start on a device the first was still writing to.
driver_pid() { pgrep -f "ntfs-3g /dev/$1" 2>/dev/null | head -1; }

# Where that process mounted the device, read back from its own argv. Best
# effort: a mount point containing spaces cannot be recovered this way, which
# is why generated mount points never contain one.
driver_mountpoint() {
  local pid; pid="$(driver_pid "$1")"
  [ -n "$pid" ] || return 1
  ps -o args= -p "$pid" 2>/dev/null | awk '{print $3}'
}

driver_mode() {
  local pid; pid="$(driver_pid "$1")"
  [ -n "$pid" ] || return 1
  case "$(ps -o args= -p "$pid" 2>/dev/null)" in *,ro*) echo ro ;; *) echo rw ;; esac
}

# This machine has one NTFS drive and intends to keep it that way, so the
# identifier is derivable and nobody should have to look it up. Two or more
# still works, by asking which.
resolve_single_ntfs() {
  local list count
  list="$(ntfs_list_json)"
  count="$(echo "$list" | jq 'length')"
  if [ "$count" -eq 0 ]; then
    die "No NTFS drive is connected. Plug it in and run this again."
  fi
  if [ "$count" -eq 1 ]; then
    echo "$list" | jq -r '.[0].identifier'
    return 0
  fi
  if declare -f tui_pick_key >/dev/null 2>&1 && declare -f tui_have_tty >/dev/null 2>&1 && tui_have_tty; then
    local pick
    pick="$(echo "$list" | jq -r '.[] | "\(.identifier)\t\(.volume_name) (\(.identifier))"' | tui_pick_key --prompt 'which drive? ')"
    [ -n "$pick" ] || die "Nothing picked."
    echo "$pick"
    return 0
  fi
  echo "$list" | jq -r '.[] | "  \(.identifier)  \(.volume_name)"' >&2
  die "$count NTFS drives are connected. Name one of the identifiers above."
}

# The receipt selftest.sh writes after a full pass. It is keyed to the driver
# binary's own hash, so rebuilding ntfs-3g invalidates it and the write path
# goes back to refusing until the new build has been proven too. This is what
# lets a write mount be silent: the evidence was gathered in advance, on a
# throwaway image, instead of being replaced by a warning at the moment of use.
PROOF_FILE="$SELF_DIR/state/driver-proof.json"

driver_sha() { shasum -a 256 "$VENDOR_BIN/ntfs-3g" | cut -d' ' -f1; }

driver_proven() {
  # A fresh clone has no vendor/ at all, and hashing a missing file would spray
  # a shasum error over the very first command someone runs.
  [ -x "$VENDOR_BIN/ntfs-3g" ] || return 1
  [ -f "$PROOF_FILE" ] || return 1
  local recorded
  recorded="$(jq -r '.driver_sha256 // empty' "$PROOF_FILE" 2>/dev/null)" || return 1
  [ -n "$recorded" ] || return 1
  [ "$recorded" = "$(driver_sha)" ]
}

proof_date() { jq -r '.at // "an unknown date"' "$PROOF_FILE" 2>/dev/null; }

# Is this target a disk image, which the receipt gate lets through because an
# image is where an unproven driver is meant to be exercised?
#
# NTFSUTIL_NO_IMAGE_EXEMPTION=1 answers no for everything. It can only make the
# gate stricter, and exists so a test can watch the gate refuse without needing
# a physical drive to refuse on.
image_exempt() {
  [ "${NTFSUTIL_NO_IMAGE_EXEMPTION:-}" = "1" ] && return 1
  [ "$1" = "Disk Image" ]
}

# The optional pieces: the privileged helper, the menu bar app, the health
# check, and the two functions that route a real drive through the helper.
# shellcheck source=setup.sh
source "$SELF_DIR/setup.sh"

# ── confirm gate: warnings are printed, then answered; -f answers yes ─────

# A warning is information the human weighs, never a refusal by itself.
# Printing caveats and then exiting meant the interactive branch below could
# never run on the one path that always warns, so the only way to mount was
# to retype the whole command with -f. tui_confirm already returns no when
# there is no tty, so a headless caller still gets refused and still needs
# -f. Hard refusals live at their call sites and never reach here.
confirm_or_refuse() {
  local prompt="$1" force="$2"
  shift 2
  # Nothing turned up worth weighing, so the typed command is the answer.
  # Prompting here asks the user to confirm what they just asked for.
  [ $# -eq 0 ] && return 0
  local w
  for w in "$@"; do warn "$w"; done
  [ "$force" = "true" ] && return 0
  if declare -f tui_confirm >/dev/null 2>&1; then
    tui_confirm "$prompt" && return 0
    if declare -f tui_have_tty >/dev/null 2>&1 && ! tui_have_tty; then
      die "No tty here to ask on. Re-run with -f."
    fi
    die "Cancelled."
  fi
  # pick.sh did not load. A plain /dev/tty read still beats refusing outright.
  if [ -r /dev/tty ]; then
    local ans=''
    printf '%s [y/N] ' "$prompt" > /dev/tty
    read -r ans < /dev/tty || ans=''
    case "$ans" in [yY]*) return 0 ;; esac
    die "Cancelled."
  fi
  die "No tty here to ask on. Re-run with -f."
}

# One preflight line: run the check quietly, print a tick or a cross. Never
# exits, because a dry run reports every check, not just the first bad one.
dry_check() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    ok "$label"
  else
    printf '%s✗ %s%s\n' "$C_RED" "$label" "$C_RST"
  fi
}

# Put macOS's own read-only mount back after a failed attempt. Without this a
# failure leaves the drive with nothing mounted at all, because the native
# mount is torn down before ntfs-3g is asked to take over.
restore_native_mount() {
  local id="$1" had_native="$2"
  [ -n "$had_native" ] || return 0
  # Restoring the macOS driver while ntfs-3g still holds the device is the
  # two-drivers-on-one-device case mount refuses outright, and a mount reported
  # failed but actually live is exactly how you get there. The driver process
  # decides, not the check that already got it wrong.
  if [ -n "$(driver_pid "$id")" ]; then
    warn "ntfs-3g still holds /dev/$id, so the macOS mount was left alone. Run 'mount' to see where the drive actually is."
    return 0
  fi
  note "Putting the macOS read-only mount back."
  if diskutil mount "$id" >/dev/null 2>&1; then
    ok "macOS mount restored for $id."
  else
    warn "Could not restore the macOS mount for $id. Replug the drive, or run: diskutil mount $id"
  fi
}

# ── scan ─────────────────────────────────────────────────────────────────

cmd_scan() {
  local json=false
  [ "${1:-}" = "--json" ] && json=true
  local list; list="$(ntfs_list_json)"
  if [ "$json" = true ]; then echo "$list"; return; fi

  local count; count="$(echo "$list" | jq 'length')"
  if [ "$count" -eq 0 ]; then
    note "No NTFS partitions found. (Is the drive connected? Try 'diskutil list'.)"
    return
  fi
  printf "%-10s %-20s %8s  %-9s  %s\n" "DISK" "VOLUME" "SIZE" "MOUNTED" "MOUNT POINT"
  echo "$list" | jq -c '.[]' | while IFS= read -r row; do
    local id name size mp mounted
    id="$(echo "$row" | jq -r '.identifier')"
    name="$(echo "$row" | jq -r '.volume_name')"
    size="$(human_size "$(echo "$row" | jq -r '.size_bytes')")"
    mp="$(echo "$row" | jq -r '.mount_point')"
    mounted="no"; [ -n "$mp" ] && mounted="yes"
    printf "%-10s %-20s %8s  %-9s  %s\n" "$id" "$name" "$size" "$mounted" "${mp:--}"
  done
}

# ── status ───────────────────────────────────────────────────────────────

status_one() {
  local id="$1" json="$2"
  local info; info="$(disk_info_json "$id")"
  if [ "$info" = "null" ]; then
    # Degrade gracefully rather than die — this runs inside a multi-disk
    # loop where one vanished disk (unplugged between scan and here)
    # shouldn't kill the status of every other disk still connected.
    if [ "$json" = true ]; then
      jq -n --arg id "$id" '{identifier:$id, error:"no such disk identifier (disconnected?)"}'
    else
      echo "identifier:   $id"
      echo "error:        no such disk identifier (disconnected?)"
    fi
    return 0
  fi

  local native_mp; native_mp="$(echo "$info" | jq -r '.mount_point')"
  local state_mp; state_mp="$(state_get_mountpoint "$id")"
  local state_mode; state_mode="$(state_get_mode "$id")"

  # The macOS mount and an ntfs-3g mount can both be live, so asking about the
  # native one first hid a read-write mount behind a read-only label.
  local proc_mp="" proc_mode=""
  proc_mp="$(driver_mountpoint "$id" || true)"
  [ -z "$proc_mp" ] || proc_mode="$(driver_mode "$id")"

  local driver="not mounted" mountpoint="" mode=""
  if [ -n "$proc_mp" ]; then
    driver="ntfs-3g via FUSE-T"; mountpoint="$proc_mp"; mode="$proc_mode"
  elif [ -n "$native_mp" ]; then
    driver="macOS native (read-only)"; mountpoint="$native_mp"; mode="ro"
  elif [ -n "$state_mp" ] && is_live_mount "$state_mp"; then
    driver="ntfs-3g via FUSE-T"; mountpoint="$state_mp"; mode="$state_mode"
  elif [ -n "$state_mp" ]; then
    # state says mounted but `mount` disagrees — it was unmounted outside ntfsutil
    state_remove_by_mountpoint "$state_mp"
  fi

  if [ "$json" = true ]; then
    echo "$info" | jq --arg driver "$driver" --arg mp "$mountpoint" --arg mode "$mode" \
      '. + {driver:$driver, active_mount_point:$mp, active_mode:$mode}'
    return
  fi

  local name; name="$(echo "$info" | jq -r '.volume_name')"
  local size; size="$(human_size "$(echo "$info" | jq -r '.size_bytes')")"
  local internal; internal="$(echo "$info" | jq -r '.internal')"
  echo "identifier:   $id"
  echo "volume:       $name  ($size)"
  echo "internal:     $internal"
  echo "driver:       $driver"
  if [ -n "$mountpoint" ]; then
    echo "mount point:  $mountpoint  (${mode})"
  fi
  if [ -n "$proc_mp" ] && [ -n "$native_mp" ]; then
    warn "Also mounted read-only by macOS at $native_mp. Two drivers hold this device, so read and write through $proc_mp only."
  fi
  return 0
}

cmd_status() {
  local id="" json=false
  for a in "$@"; do
    case "$a" in
      --json) json=true ;;
      *) id="$a" ;;
    esac
  done
  if [ -n "$id" ]; then
    # An explicit, user-named id gets a loud failure on a bad identifier;
    # status_one's own null-handling is for the enumerate-then-status loop
    # below, where one vanished disk shouldn't abort the rest.
    local explicit_check; explicit_check="$(disk_info_json "$id")"
    [ "$explicit_check" != "null" ] || die "No such disk identifier: $id"
    status_one "$id" "$json"
    return
  fi
  local list; list="$(ntfs_list_json)"
  local ids; ids="$(echo "$list" | jq -r '.[].identifier')"
  if [ -z "$ids" ]; then
    if [ "$json" = true ]; then echo "[]"; else note "No NTFS partitions found."; fi
    return
  fi
  if [ "$json" = true ]; then
    echo "$ids" | while IFS= read -r id; do status_one "$id" true; done | jq -s '.'
  else
    local first=true
    echo "$ids" | while IFS= read -r id; do
      [ "$first" = true ] || echo "---"
      first=false
      status_one "$id" false
    done
  fi
}

# ── mount ────────────────────────────────────────────────────────────────

cmd_mount() {
  local id="" mountpoint="" mode="ro" force=false dry=false accept_risk=false accept_dirty=false
  local positional=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --rw) mode="rw" ;;
      --ro) mode="ro" ;;
      -f|--force) force=true ;;
      -n|--dry-run) dry=true ;;
      --accept-risk) accept_risk=true ;;
      --accept-dirty) accept_dirty=true ;;
      -h|--help) usage_mount; exit 0 ;;
      -*) die "Unknown option: $1" ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  id="${positional[0]:-}"; mountpoint="${positional[1]:-}"
  [ -n "$id" ] || { usage_mount; exit 1; }
  id="${id#/dev/}"

  local info; info="$(disk_info_json "$id")"
  [ "$info" != "null" ] || die "No such disk identifier: $id (run 'ntfsutil scan')"

  local is_ntfs internal vol_name native_mp fs_name
  is_ntfs="$(echo "$info" | jq -r '.is_ntfs')"
  internal="$(echo "$info" | jq -r '.internal')"
  vol_name="$(echo "$info" | jq -r '.volume_name')"
  native_mp="$(echo "$info" | jq -r '.mount_point')"
  fs_name="$(echo "$info" | jq -r '.filesystem_name')"

  # Hard refusals — no -f override, ever. A second live driver on the same
  # block device (this tool re-mounting a disk it already has mounted) has
  # no legitimate use case, so it sits here rather than in the warnings.
  [ "$internal" = "true" ] && die "REFUSED: $id is an internal disk. ntfsutil only touches external drives — no override exists for this check."
  [ "$is_ntfs" = "true" ] || die "REFUSED: $id is not NTFS (detected: ${fs_name:-unknown}). Wrong filesystem — no override."
  [ -x "$VENDOR_BIN/ntfs-3g" ] || die "REFUSED: no driver at $VENDOR_BIN/ntfs-3g. Build it first: $SELF_DIR/docs/building-ntfs-3g.md"
  # Ask the running driver before asking the state file. State is empty after a
  # run that mounted and then died before recording it, and that gap let this
  # refusal pass while a live ntfs-3g was still writing to the device.
  local existing_mp; existing_mp="$(driver_mountpoint "$id" || true)"
  [ -n "$existing_mp" ] || existing_mp="$(state_get_mountpoint "$id")"
  if [ -n "$existing_mp" ] && is_live_mount "$existing_mp"; then
    die "REFUSED: $id is already mounted by ntfsutil at $existing_mp. Two ntfs-3g instances on one device risks corruption. Unmount it first with 'ntfsutil off'. No override exists for this check."
  fi

  local writable_media; writable_media="$(echo "$info" | jq -r '.writable_media')"
  local bus_protocol; bus_protocol="$(echo "$info" | jq -r '.bus_protocol')"

  # Spaces become underscores rather than surviving into the path. A volume
  # named "My Book" would otherwise mount at ~/ntfs-My Book, and the driver
  # probe reads the mount point back out of the process argv, where a space is
  # indistinguishable from an argument boundary.
  local safe_name; safe_name="$(printf '%s' "${vol_name:-$id}" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^\.*//')"
  [ -n "$safe_name" ] || safe_name="$id"
  [ -n "$mountpoint" ] || mountpoint="$HOME/ntfs-${safe_name}"
  mountpoint="${mountpoint/#\~/$HOME}"

  # A mount point that exists as a non-directory can never be fixed by -f
  # (mkdir -p on a file always fails), so this is a hard refusal too.
  if [ -e "$mountpoint" ] && [ ! -d "$mountpoint" ]; then
    die "REFUSED: '$mountpoint' exists and is not a directory — choose a different mount point."
  fi

  # Notes are the facts that hold on every single run: they describe the tool,
  # not this invocation, so they inform the answer without being part of the
  # question. Every real-device mount elevates to root (ntfs-3g's own check on
  # a real block device, ro or rw alike) to run a self-built, ad-hoc-signed
  # binary, so that line would otherwise fire on every mount forever.
  [ -n "$native_mp" ] && note "macOS has this mounted read-only at $native_mp. That mount gets unmounted first."
  note "The driver is a self-built, ad-hoc-signed ntfs-3g, run as root (not Apple-reviewed)."

  # A write mount is gated on evidence rather than on a warning, because a
  # warning the user can only click past is not a safety check. A dry run
  # reports this gate instead of dying at it, since reporting is its whole job.
  if [ "$mode" = "rw" ] && [ "$dry" != true ]; then
    if [ "$writable_media" = "false" ]; then
      die "REFUSED: diskutil reports '$vol_name' as write-protected, so a write mount cannot work. Check the drive's own lock switch."
    fi
    # A disk image is the place an unproven driver is meant to be exercised,
    # and it is what selftest.sh writes to. Gating it would mean the test that
    # opens the gate could never run. Announced rather than silent, so the
    # exemption cannot be mistaken for the gate having passed.
    if image_exempt "$bus_protocol"; then
      note "Target is a disk image, so the driver-proof gate does not apply."
    elif driver_proven; then
      note "Driver proven on this machine by selftest on $(proof_date)."
    else
      if [ -f "$PROOF_FILE" ]; then
        warn "The driver binary has changed since it was last proven here."
      else
        warn "This driver has never been proven on this machine."
      fi
      die "Not mounting read-write on an unproven driver. Prove it first, on a throwaway image, about a minute:
    bash $SELF_DIR/selftest.sh"
    fi
  fi

  # Warnings are what differs run to run. Printed, then confirmed.
  local warnings=()
  if [ -e "$mountpoint" ] && [ -n "$(ls -A "$mountpoint" 2>/dev/null)" ]; then
    warnings+=("Mount point $mountpoint already exists and is not empty.")
  fi

  # Every refusal and warning above has already been evaluated for real, and
  # nothing below this line has happened yet, so this is the honest rehearsal
  # for a first run against a drive whose contents matter.
  if [ "$dry" = true ]; then
    local opts_preview="local"
    [ "$mode" = "ro" ] && opts_preview="local,ro"
    echo
    note "DRY RUN. Nothing is mounted, unmounted, or written."
    echo "  volume:       $vol_name ($id)"
    echo "  mode:         $mode"
    echo "  mount point:  $mountpoint"
    echo "  would run:    sudo $VENDOR_BIN/ntfs-3g /dev/$id $mountpoint -o $opts_preview"
    if [ ${#warnings[@]} -gt 0 ]; then
      local dw
      for dw in "${warnings[@]}"; do warn "$dw"; done
      echo
    fi
    dry_check "driver binary loads and reports a version" "$VENDOR_BIN/ntfs-3g" --version
    dry_check "FUSE-T library present at /usr/local/lib/libfuse-t.dylib" test -e /usr/local/lib/libfuse-t.dylib
    dry_check "mount point's parent directory is writable" test -w "$(dirname "$mountpoint")"
    dry_check "diskutil can read this disk" diskutil info "$id"
    if [ "$mode" = "rw" ]; then
      if image_exempt "$bus_protocol"; then
        ok "disk image, so the driver-proof gate does not apply"
      elif driver_proven; then
        ok "driver proven on this machine by selftest on $(proof_date)"
      else
        printf '%s✗ driver not proven here yet, run: bash %s/selftest.sh%s\n' "$C_RED" "$SELF_DIR" "$C_RST"
      fi
    fi
    if sudo -n true 2>/dev/null; then
      ok "sudo is ready without a password prompt"
    else
      note "  i sudo will ask for your password on the real run"
    fi
    [ -n "$native_mp" ] && note "  i the real run unmounts $native_mp first, and puts it back if the mount fails"
    exit 0
  fi

  if [ ${#warnings[@]} -gt 0 ]; then
    confirm_or_refuse "Mount '$vol_name' ($id) $mode at $mountpoint?" "$force" "${warnings[@]}"
  else
    confirm_or_refuse "Mount '$vol_name' ($id) $mode at $mountpoint?" "$force"
  fi

  # With the helper installed, a real drive goes through it: no password, and
  # the same refusals the app gets. A disk image and a mount point chosen by
  # hand stay on the direct path below, which the helper does not offer.
  if [ "$bus_protocol" != "Disk Image" ] && [ -z "${positional[1]:-}" ] && helper_usable; then
    helper_mount "$id" "$mode" "$accept_risk" "$vol_name" "$accept_dirty"
    return 0
  fi

  if [ -n "$native_mp" ]; then
    diskutil umount "$id" >/dev/null 2>&1 || true
    local recheck_mp; recheck_mp="$(disk_info_json "$id" | jq -r '.mount_point // empty')"
    if [ -n "$recheck_mp" ]; then
      die "REFUSED: could not unmount the existing macOS mount at $recheck_mp first — mounting ntfs-3g on top would run two drivers against the same block device. Unmount it manually and retry."
    fi
  fi
  mkdir -p "$mountpoint"

  local opts="local"
  [ "$mode" = "ro" ] && opts="$opts,ro"

  # ntfs-3g refuses to mount a real block device as non-root (its own check,
  # src/ntfs-3g.c: `if (getuid() && ctx->blkdev)`) — a loopback image file is
  # exempt, but every real /dev/diskN mount needs root. sudo prompts here.
  note "Mounting a real device needs root, so sudo will ask for your password."
  if ! sudo "$VENDOR_BIN/ntfs-3g" "/dev/$id" "$mountpoint" -o "$opts"; then
    restore_native_mount "$id" "$native_mp"
    die "The mount command failed. The reason is in the sudo or ntfs-3g output above."
  fi

  # Poll rather than a fixed sleep, because a cold or spun-down external drive
  # can take longer than a blind 1s to register the mount.
  local waited=0
  until is_live_mount "$mountpoint" || [ "$waited" -ge 300 ]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if ! is_live_mount "$mountpoint"; then
    restore_native_mount "$id" "$native_mp"
    die "The mount command returned, but '$mountpoint' is not live after 30s. Run 'mount' to check where it actually landed before retrying."
  fi

  state_set "$id" "$mountpoint" "$mode"
  ok "Mounted $vol_name ($id) $mode at $mountpoint"
}

# ── unmount ──────────────────────────────────────────────────────────────

cmd_unmount() {
  local target="" force=false all=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --all) all=true ;;
      -f|--force) force=true ;;
      -h|--help) usage_unmount; exit 0 ;;
      -*) die "Unknown option: $1" ;;
      *) target="$1" ;;
    esac
    shift
  done
  if [ "$all" = true ]; then
    unmount_all "$force"
    return
  fi
  [ -n "$target" ] || { usage_unmount; exit 1; }

  # With the helper installed, an ntfs-3g mount of a real drive is unmounted
  # through it, so its session record is closed and no password is asked. The
  # macOS read-only mount and disk images carry on down the direct path.
  if [[ "$target" =~ ^(/dev/)?disk[0-9]+(s[0-9]+)*$ ]] && helper_usable; then
    if helper_unmount "${target#/dev/}" "$force"; then return 0; fi
  fi

  local mp="$target"
  # Allow nested identifier shapes (diskNsMsK etc, seen on some
  # disk-image-within-container / nested-APFS setups), not just diskN/diskNsM.
  if [[ "$target" =~ ^/dev/disk[0-9]+(s[0-9]+)*$ || "$target" =~ ^disk[0-9]+(s[0-9]+)*$ ]]; then
    local id="${target#/dev/}"
    local info; info="$(disk_info_json "$id")"
    [ "$info" != "null" ] || die "No such disk identifier: $id"
    # Same hard refusal as mount — no -f override, ever.
    local internal; internal="$(echo "$info" | jq -r '.internal')"
    [ "$internal" = "true" ] && die "REFUSED: $id is an internal disk. ntfsutil only touches external drives — no override exists for this check."
    mp="$(echo "$info" | jq -r '.mount_point // empty')"
    [ -n "$mp" ] || mp="$(state_get_mountpoint "$id")"
    [ -n "$mp" ] || die "'$id' is not currently mounted — nothing to do."
  fi
  mp="${mp/#\~/$HOME}"

  # A target given as a raw mount-point path skips the identifier branch
  # above entirely, so the internal-disk check never ran for it — diskutil
  # accepts a mount point as a lookup target directly (confirmed: `diskutil
  # info /` resolves to the booted disk), so reverse-check it the same way.
  if [[ ! "$target" =~ ^/dev/disk[0-9]+(s[0-9]+)*$ && ! "$target" =~ ^disk[0-9]+(s[0-9]+)*$ ]]; then
    local path_info; path_info="$(disk_info_json "$mp")"
    if [ "$path_info" != "null" ]; then
      local path_internal; path_internal="$(echo "$path_info" | jq -r '.internal')"
      [ "$path_internal" = "true" ] && die "REFUSED: '$mp' is on an internal disk. ntfsutil only touches external drives — no override exists for this check."
    fi
  fi

  # A path diskutil doesn't recognize at all (e.g. not diskutil-managed) has
  # no disk to check — the hardcoded system-path literals are the fallback.
  case "$mp" in
    /|/System|/System/*|/Volumes) die "REFUSED: '$mp' is a system mount point — no override exists for this check." ;;
  esac

  is_live_mount "$mp" || die "'$mp' is not currently mounted — nothing to do."

  # A timed-out lsof (large/slow tree) is NOT the same as "confirmed no open
  # handles" — under pipefail, timeout's 124 survives as the pipeline's exit
  # status even though tail exits 0, so distinguish it explicitly.
  local lsof_rc=0 lsof_raw
  lsof_raw="$(timeout 5 lsof +D "$mp" 2>/dev/null)" || lsof_rc=$?
  local warnings=()
  if [ "$lsof_rc" -eq 124 ]; then
    warnings+=("Open-file check timed out after 5s (large/slow mount) — handle status is unknown, not confirmed clean.")
  else
    local busy; busy="$(echo "$lsof_raw" | tail -n +2)"
    if [ -n "$busy" ]; then
      local n; n="$(echo "$busy" | wc -l | tr -d ' ')"
      warnings+=("$n open file handle(s) under $mp — closing them without -f is safer.")
    fi
  fi
  if [ ${#warnings[@]} -gt 0 ]; then
    confirm_or_refuse "Unmount $mp?" "$force" "${warnings[@]}"
  else
    confirm_or_refuse "Unmount $mp?" "$force"
  fi

  local umount_args=("$mp")
  [ "$force" = true ] && umount_args=(force "$mp")
  # A root-owned ntfs-3g mount can refuse a non-root diskutil umount. diskutil
  # gives no structured error code for "needs root" vs any other failure, so
  # rather than sniff its message text, just retry once with sudo on any
  # failure — a harmless no-op if sudo wasn't the actual fix.
  if ! diskutil umount "${umount_args[@]}"; then
    note "Plain unmount failed — retrying with sudo (will prompt for your password)."
    sudo diskutil umount "${umount_args[@]}" \
      || die "Unmount failed even with sudo (see the sudo/diskutil output above for the reason — wrong password, or a genuine unmount problem)."
  fi
  state_remove_by_mountpoint "$mp"
  ok "Unmounted $mp"
}

# Unmount every currently-mounted NTFS partition ntfsutil knows about
# (native macOS mounts included). One failure doesn't stop the rest.
unmount_all() {
  local force="$1"
  local ids; ids="$(ntfs_list_json | jq -r '.[].identifier')"
  local any=false id
  for id in $ids; do
    # Driver first, for the same reason mount and status ask it first: an
    # unrecorded ntfs-3g mount is invisible to both other sources.
    local mp; mp="$(driver_mountpoint "$id" || true)"
    [ -n "$mp" ] || mp="$(disk_info_json "$id" | jq -r '.mount_point // empty')"
    [ -n "$mp" ] || mp="$(state_get_mountpoint "$id")"
    if [ -n "$mp" ] && is_live_mount "$mp"; then
      any=true
      # cmd_unmount refuses via die(), which is `exit`, not `return` — that
      # would kill this whole process before `|| warn` ever ran. A subshell
      # contains the exit to just that one disk's attempt.
      if [ "$force" = true ]; then
        ( cmd_unmount "$id" -f ) || warn "Failed to unmount $id — continuing with the rest."
      else
        ( cmd_unmount "$id" ) || warn "Failed to unmount $id — continuing with the rest."
      fi
    fi
  done
  [ "$any" = true ] || note "Nothing mounted to unmount."
}

# The everyday path: no identifier, no flags, no questions when nothing is
# wrong. Everything it needs is either derivable or already proven, and the
# only prompt left is sudo's, which no wrapper can remove.
cmd_go() {
  local mode="$1"
  shift
  local id; id="$(resolve_single_ntfs)"
  cmd_mount "$id" "--$mode" "$@"
}

cmd_off() {
  local id; id="$(resolve_single_ntfs)"
  # A mount an interrupted run never recorded is still real. Without the driver
  # probe the identifier fallback below resolves to the macOS mount point and
  # unmounts that, leaving the read-write mount live and looking like it worked.
  local mp; mp="$(driver_mountpoint "$id" || true)"
  [ -n "$mp" ] || mp="$(state_get_mountpoint "$id")"
  # By identifier when the helper is there, so the unmount goes through it.
  if [ -n "$mp" ] && is_live_mount "$mp" && ! helper_usable; then
    cmd_unmount "$mp" "$@"
    return 0
  fi
  cmd_unmount "$id" "$@"
}

# Bare `ntfsutil`: what is connected, what state it is in, and the one thing
# to type next. The full reference still lives behind -h.
cmd_overview() {
  local list count
  list="$(ntfs_list_json)"
  count="$(echo "$list" | jq 'length')"
  if [ "$count" -eq 0 ]; then
    note "No NTFS drive connected. Plug it in, then run: ntfsutil rw"
    return 0
  fi
  if [ "$count" -ne 1 ]; then
    cmd_status
    echo
    note "Mount one read-write with: ntfsutil mount <identifier> --rw"
    return 0
  fi
  local id; id="$(echo "$list" | jq -r '.[0].identifier')"
  cmd_status "$id"
  echo
  local mp; mp="$(driver_mountpoint "$id" || true)"
  [ -n "$mp" ] || mp="$(state_get_mountpoint "$id")"
  if [ -n "$mp" ] && is_live_mount "$mp"; then
    note "Already mounted by ntfsutil. Unmount with: ntfsutil off"
  else
    note "Mount read-write with: ntfsutil rw     (read-only: ntfsutil ro)"
    driver_proven || note "First run: prove the driver once with: ntfsutil selftest"
  fi
}

# ── help ─────────────────────────────────────────────────────────────────

usage_mount()   { echo "Usage: ntfsutil mount <identifier> [mountpoint] [--ro|--rw] [-n] [-f] [--accept-risk] [--accept-dirty]"; }
usage_unmount() { echo "Usage: ntfsutil unmount <identifier|mountpoint>|--all [-f]"; }

usage() {
  cat <<EOF
${C_CYA}ntfsutil${C_RST}: mount external NTFS drives read-write on macOS, via a local ntfs-3g on FUSE-T

${C_YEL}FIRST RUN${C_RST}  once per machine, and again after any driver rebuild
  1. build ntfs-3g into vendor/   $SELF_DIR/docs/building-ntfs-3g.md
  2. ntfsutil selftest            proves the driver on a throwaway image.
                                  No password, a few seconds.
  3. ntfsutil rw                  mount. Asks for your sudo password.

${C_YEL}EVERY TIME AFTER${C_RST}  plug the drive in, then
     ntfsutil rw                  mount read-write ('ro' for read-only)
     ntfsutil                     what is connected, and its current state
     ntfsutil off                 unmount when you are done

  None of these take a disk identifier. With one NTFS drive connected they
  resolve it; with several they ask which. On a healthy mount the only
  question you are asked is sudo's, which no wrapper can remove.

${C_YEL}AUTOMATIC MOUNTING${C_RST}  a menu bar app and a manager window
     ntfsutil app install         build and install the app, starting at login
     ntfsutil install-helper      one password, once: lets drives mount without one
     ntfsutil doctor              what is in place, what is not, and the fix for each
     ntfsutil uninstall-helper    remove the helper and its sudoers rule
     ntfsutil app uninstall       remove the app and its login entry

${C_YEL}FULL USAGE${C_RST}
  ntfsutil scan   [--json]
  ntfsutil status [<identifier>] [--json]
  ntfsutil mount   <identifier> [mountpoint] [--ro|--rw] [-n] [-f]
  ntfsutil unmount <identifier|mountpoint>|--all [-f]

${C_YEL}EXAMPLES${C_RST}
  ntfsutil scan                        # list connected NTFS partitions
  ntfsutil status disk4s1              # is it mounted, by what, where
  ntfsutil mount disk4s1 --rw -n       # dry run: every check, nothing changed
  ntfsutil mount disk4s1               # mount read-only (default), asks y/N
  ntfsutil mount disk4s1 --rw          # mount read-write, asks y/N
  ntfsutil mount disk4s1 ~/win --rw    # mount rw at a chosen path
  ntfsutil mount disk4s1 --rw -f       # answer yes up front (scripts, agents)
  ntfsutil unmount disk4s1             # unmount by disk identifier
  ntfsutil unmount ~/ntfs-Elements     # unmount by mount point path
  ntfsutil unmount --all -f            # unmount every NTFS drive ntfsutil sees

${C_YEL}OPTIONS${C_RST}
  --ro, --rw       Mount mode for 'mount' (default: ro)
  -n, --dry-run    Run every check, print the plan, change nothing
  -f, --force      Answer yes to the prompt (required when there is no tty)
  --json           Machine-readable output for 'scan'/'status'

${C_YEL}IF IT STOPS${C_RST}  what each refusal means, and the fix
  never been proven on this machine    ntfsutil selftest
  driver binary has changed            you rebuilt it. ntfsutil selftest
  already mounted by ntfsutil at ...   ntfsutil off, then try again
  no driver at .../vendor/bin/ntfs-3g  build it, step 1 above
  N open file handle(s)                close them, or add -f
  is an internal disk / is not NTFS    wrong target. No override exists.

${C_YEL}WHY IT WORKS THAT WAY${C_RST}
  A write mount to real media is refused until the selftest receipt holds,
  rather than warned about, because at the moment of use a warning gives you
  nothing to decide with. The receipt is keyed to the driver binary's hash,
  so rebuilding lapses it on its own. Disk images are exempt, since that is
  where the proving happens.

  Read-only is the default, root is ntfs-3g's own requirement for a real
  block device, and -f answers a y/N you would have been asked anyway. It
  never overrides a refusal.

  Full reasoning: $SELF_DIR/docs/safety-model.md
  Everything else: $SELF_DIR/README.md
EOF
}

# ── entry ────────────────────────────────────────────────────────────────

main() {
  require_deps
  state_init
  local cmd="${1:-}"
  [ $# -gt 0 ] && shift || true
  case "$cmd" in
    rw)       cmd_go rw "$@" ;;
    ro)       cmd_go ro "$@" ;;
    off)      cmd_off "$@" ;;
    selftest) exec bash "$SELF_DIR/selftest.sh" "$@" ;;
    scan)    cmd_scan "$@" ;;
    status)  cmd_status "$@" ;;
    mount)   cmd_mount "$@" ;;
    unmount) cmd_unmount "$@" ;;
    install-helper)   cmd_install_helper ;;
    uninstall-helper) cmd_uninstall_helper ;;
    app)     cmd_app "$@" ;;
    doctor)  cmd_doctor ;;
    "")      cmd_overview ;;
    -h|--help) usage ;;
    *) die "Unknown command: $cmd (see 'ntfsutil -h')" ;;
  esac
}

main "$@"
