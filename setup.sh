# shellcheck shell=bash
# setup.sh: the parts of ntfsutil that install, remove and check the optional
# pieces: the privileged helper, the menu bar app, and a health check.
#
# Sourced by ntfsutil.sh, which supplies die/ok/note/warn, the colour
# variables, SELF_DIR and VENDOR_BIN. Nothing here runs at source time.
#
# Once `ntfsutil install-helper` has been run, real drives are mounted and
# unmounted through the helper: no password, and the same checks the menu bar
# app gets (dirty and hibernated volumes refused, the record of a write session
# that never closed). Without it, the CLI works as it always did.

HELPER_BASE="/Library/PrivilegedHelperTools/ntfsutil"
HELPER="$HELPER_BASE/ntfsutil-root"
SUDOERS_FILE="/etc/sudoers.d/ntfsutil"
SESSION_STATE="/var/db/ntfsutil"
# Everything install-helper puts in place, so uninstall can remove exactly
# these and nothing found by a wildcard.
HELPER_BINS="ntfs-3g mkntfs ntfsfix ntfsinfo ntfscat"
HELPER_LIB="libntfs-3g.90.dylib"

helper_usable() { [ -x "$HELPER" ] && sudo -n "$HELPER" version >/dev/null 2>&1; }
# helper <verb> [args]: prints the helper's JSON line; the exit status is its code.
helper() { sudo -n "$HELPER" "$@" 2>/dev/null; }
jget() { printf '%s' "$1" | jq -r "$2 // empty" 2>/dev/null; }

# Mount a real drive through the helper. Returns 0 when it handled the request
# (successfully or by refusing with a message), 1 when the caller should use
# the direct path instead.
helper_mount() {
  local id="$1" mode="$2" accept_risk="$3" vol_name="$4" accept_dirty="$5"
  local hfacts hserial hout hcode=0 hargs hmp hactual
  hfacts="$(helper facts "$id")" || die "The helper could not read $id: $(jget "$hfacts" .message)"
  hserial="$(jget "$hfacts" .serial)"
  hargs=(mount "$id" "$hserial" "$mode")
  [ "$accept_risk" = true ] && hargs+=(--accept-risk)
  [ "$accept_dirty" = true ] && hargs+=(--accept-dirty)
  hout="$(helper "${hargs[@]}")" || hcode=$?
  if [ "$hcode" -eq 0 ]; then
    hmp="$(jget "$hout" .mount_point)"; hactual="$(jget "$hout" .mode_actual)"
    state_set "$id" "$hmp" "$hactual"
    if [ "$hactual" != "$mode" ]; then
      warn "Asked for $mode, but the driver mounted it $hactual ($(jget "$hout" .reason)). Windows needs a full shutdown on this drive."
    fi
    ok "Mounted $vol_name ($id) $hactual at $hmp"
    return 0
  fi
  if [ "$hcode" -eq 22 ]; then
    die "REFUSED: $(jget "$hout" .message)
    Check it on Windows with chkdsk if it matters. To write anyway: ntfsutil mount $id --rw --accept-risk"
  fi
  if [ "$hcode" -eq 24 ] && [ "$accept_dirty" != true ]; then
    die "REFUSED: $(jget "$hout" .message)
    Clear it on Windows with chkdsk if it matters. To write anyway: ntfsutil mount $id --rw --accept-dirty"
  fi
  die "REFUSED: $(jget "$hout" .message)"
}

# Unmount an ntfs-3g mount of a real drive through the helper, so its session
# record is closed properly. Returns 1 when there is nothing of that kind to
# unmount, and the caller carries on with the direct path.
helper_unmount() {
  local id="$1" force="$2" hfacts hout hcode=0 hargs
  hfacts="$(helper facts "$id")" || return 1
  [ "$(jget "$hfacts" .driver_running)" = "true" ] || return 1
  [ "$(jget "$hfacts" .bus)" != "Disk Image" ] || return 1
  hargs=(unmount "$id" "$(jget "$hfacts" .serial)")
  [ "$force" = true ] && hargs+=(--force)
  hout="$(helper "${hargs[@]}")" || hcode=$?
  case "$hcode" in
    0) state_remove_by_mountpoint "$(jget "$hfacts" .mount_point)"; ok "Unmounted $(jget "$hfacts" .mount_point)"; return 0 ;;
    20) die "Files on the drive are still open: $(jget "$hout" .holders). Close them, or add -f." ;;
    *) die "$(jget "$hout" .message)" ;;
  esac
}

# Install the root-owned helper, a root-owned copy of the proven driver, and
# the one sudoers line that lets this account run the helper without a password.
cmd_install_helper() {
  [ -t 0 ] || die "This asks for your password once, so it has to be run from a terminal."
  [ -x "$VENDOR_BIN/ntfs-3g" ] || die "No driver at $VENDOR_BIN/ntfs-3g. Build it first: $SELF_DIR/docs/building-ntfs-3g.md"
  [ -e /usr/local/lib/libfuse-t.dylib ] || die "FUSE-T is not installed. Get it from https://www.fuse-t.org, then run this again."
  "$VENDOR_BIN/ntfs-3g" --version >/dev/null 2>&1 || die "The driver does not start. Run: bash $SELF_DIR/relink.sh"

  note "1 of 4  Proving the driver on a temporary image (no password)."
  bash "$SELF_DIR/selftest.sh" >/dev/null 2>&1 || die "The driver failed its self-test, so nothing was installed. See: ntfsutil selftest"
  ok "driver passed its self-test"

  note "2 of 4  Installing to $HELPER_BASE. sudo asks for your password now."
  sudo -v || die "No password, nothing installed."
  sudo mkdir -p "$HELPER_BASE/bin" "$HELPER_BASE/lib" "$SESSION_STATE/sessions"
  local b
  for b in $HELPER_BINS; do sudo cp -f "$VENDOR_BIN/$b" "$HELPER_BASE/bin/$b"; done
  sudo cp -f "$SELF_DIR/vendor/lib/$HELPER_LIB" "$HELPER_BASE/lib/$HELPER_LIB"
  sudo cp -f "$SELF_DIR/root/ntfsutil-root" "$HELPER"
  sudo chown -R root:wheel "$HELPER_BASE" "$SESSION_STATE"
  sudo chmod -R u=rwX,go=rX "$HELPER_BASE"
  sudo chmod 700 "$SESSION_STATE" "$SESSION_STATE/sessions"
  ok "helper and driver copied, owned by root"

  note "3 of 4  Allowing $(id -un) to run the helper, and only the helper, without a password."
  local tmp; tmp="$(mktemp "${TMPDIR:-/tmp}/ntfsutil-sudoers.XXXXXX")"
  printf '# Installed by ntfsutil install-helper. Remove with: ntfsutil uninstall-helper\n%s ALL=(root) NOPASSWD: %s\n' "$(id -un)" "$HELPER" > "$tmp"
  # A sudoers file with a mistake in it can lock sudo for the whole machine,
  # so the line is checked by visudo before it goes anywhere near /etc.
  if ! sudo visudo -cf "$tmp" >/dev/null 2>&1; then
    unlink "$tmp"
    die "The sudoers line did not pass visudo's check, so it was not installed."
  fi
  sudo install -m 0440 -o root -g wheel "$tmp" "$SUDOERS_FILE"
  unlink "$tmp"
  ok "sudoers rule installed at $SUDOERS_FILE"

  note "4 of 4  Proving the installed copy, as root."
  local out code=0
  out="$(helper prove)" || code=$?
  [ "$code" -eq 0 ] || die "The installed driver failed its self-test: $(jget "$out" .message)"
  ok "installed driver passed its self-test"
  echo
  ok "Done. Drives can now be mounted for writing without a password."
  note "The menu bar app picks this up by itself. If it is not installed yet: ntfsutil app install"
}

cmd_uninstall_helper() {
  [ -t 0 ] || die "This asks for your password, so it has to be run from a terminal."
  if helper_usable; then
    local open; open="$(jget "$(helper sessions)" '[.sessions[] | select(.live)] | length')"
    [ "${open:-0}" = "0" ] || die "A drive is still mounted for writing. Unmount it first: ntfsutil off"
  fi
  sudo -v || die "No password, nothing removed."
  # Named files only, then the now-empty folders. Nothing is removed by
  # pattern, so a stray file in there stops the folder being removed instead
  # of being deleted along with it.
  sudo unlink "$SUDOERS_FILE" 2>/dev/null || true
  local b
  for b in $HELPER_BINS; do sudo unlink "$HELPER_BASE/bin/$b" 2>/dev/null || true; done
  sudo unlink "$HELPER_BASE/lib/$HELPER_LIB" 2>/dev/null || true
  sudo unlink "$HELPER" 2>/dev/null || true
  sudo unlink "$HELPER_BASE/driver-proof" 2>/dev/null || true
  sudo rmdir "$HELPER_BASE/bin" "$HELPER_BASE/lib" "$HELPER_BASE" 2>/dev/null || warn "$HELPER_BASE holds files this did not install, so the folder was left."
  ok "Removed the helper and its sudoers rule."
  note "Kept: $SESSION_STATE, the record of write sessions that never closed. It is evidence, and harmless to leave."
}

cmd_app() {
  [ -f "$SELF_DIR/app/build.sh" ] || die "The app sources are not in this copy of the repo."
  case "${1:-status}" in
    install)   exec bash "$SELF_DIR/app/build.sh" --install ;;
    uninstall) exec bash "$SELF_DIR/app/build.sh" --uninstall ;;
    build)     exec bash "$SELF_DIR/app/build.sh" ;;
    status)    exec bash "$SELF_DIR/app/build.sh" --status ;;
    *) die "Usage: ntfsutil app install|uninstall|build|status" ;;
  esac
}

# One screen that says what works and what does not, with the fix for each.
cmd_doctor() {
  local bad=0
  # line ok <text>  |  line no <text> <fix>
  line() {
    if [ "$1" = ok ]; then ok "$2"; else bad=$((bad + 1)); printf '%s✗ %s%s\n    %s\n' "$C_RED" "$2" "$C_RST" "$3"; fi
  }
  if "$VENDOR_BIN/ntfs-3g" --version >/dev/null 2>&1; then line ok "driver loads"
  elif [ -x "$VENDOR_BIN/ntfs-3g" ]; then line no "driver does not start" "This usually means the repo folder moved. Run: bash $SELF_DIR/relink.sh"
  else line no "no driver in vendor/" "Build it: $SELF_DIR/docs/building-ntfs-3g.md"
  fi
  if [ -e /usr/local/lib/libfuse-t.dylib ]; then line ok "FUSE-T is installed"; else line no "FUSE-T is missing" "Install it from https://www.fuse-t.org"; fi
  if driver_proven; then line ok "driver proven here on $(proof_date)"; else line no "driver not proven since it last changed" "Run: ntfsutil selftest"; fi

  if [ ! -x "$HELPER" ]; then
    line no "helper not installed, so a real drive needs your password each time and cannot mount by itself" "Run: ntfsutil install-helper"
  elif ! helper_usable; then
    line no "helper is installed but sudo will not run it without a password" "Run: ntfsutil install-helper"
  else
    local v s
    v="$(helper version)"
    line ok "helper installed (version $(jget "$v" .version))"
    if [ "$(jget "$v" .proven)" = "true" ]; then line ok "installed driver proven on $(jget "$v" .proven_at)"
    else line no "installed driver not proven since it, its library or FUSE-T changed" "Use Run self-test in the app, or: sudo -n $HELPER prove"
    fi
    [ "$(jget "$v" .libraries_safe)" = "true" ] || line no "a file root would load can be changed by another account" "Reinstall FUSE-T, then: ntfsutil install-helper"
    s="$(jget "$(helper sessions)" '.sessions[] | select(.live | not) | "\(.label) (opened \(.since))"')"
    [ -z "$s" ] || line no "write session never closed: $s" "It mounts read-only until you decide. Check it on Windows, or: ntfsutil mount <disk> --rw --accept-risk"
  fi

  if pgrep -x NTFSUtil >/dev/null 2>&1; then line ok "menu bar app is running"
  elif [ -d "$HOME/Applications/NTFSUtil.app" ]; then line no "menu bar app is installed but not running" "Run: open ~/Applications/NTFSUtil.app"
  else line no "menu bar app is not installed, so nothing mounts automatically or unmounts before sleep" "Run: ntfsutil app install"
  fi
  if [ "$bad" -eq 0 ]; then echo; ok "Everything is in place."; fi
  return 0
}
