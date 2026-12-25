#!/usr/bin/env bash
#
# Builds NTFSUtil.app, the menu bar app, and optionally installs it.
#
#   app/build.sh              build into app/build/
#   app/build.sh --install    build, copy to ~/Applications, start at login
#   app/build.sh --uninstall  stop it and remove the installed app and its login entry
#   app/build.sh --status     what is running and what is installed
#
# Needs only the Xcode command line tools (swiftc). Installing here needs no
# password; the privileged helper is a separate step (ntfsutil install-helper).

set -euo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$ROOT")"
APP_NAME="NTFSUtil"
BUNDLE_ID="io.github.alcatraz627.ntfsutil"
VERSION="$(tr -d '[:space:]' < "$REPO/VERSION" 2>/dev/null || echo 0.1.0)"
BUILD_APP="$ROOT/build/$APP_NAME.app"
INSTALL_APP="$HOME/Applications/$APP_NAME.app"
PLIST="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
LOG="$HOME/Library/Logs/ntfsutil/app.log"
MODE="${1:-}"
source "$ROOT/sdk.sh"   # an SDK the command line tools can build SwiftUI with
source "$ROOT/Vendor/ClaudeMacWidget/sign.sh"   # app_sign, so macOS keeps the permissions it was given

discard() { if command -v trash >/dev/null 2>&1; then trash "$@"; else rm -rf "$@"; fi; }

stop_running() {
  launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
  pkill -x "$APP_NAME" 2>/dev/null || true
  for _ in 1 2 3 4 5; do pgrep -x "$APP_NAME" >/dev/null || return 0; sleep 0.3; done
}

case "$MODE" in
  --status)
    echo "Running:   $(pgrep -x "$APP_NAME" | tr '\n' ' ' || true)"
    echo "Installed: $([ -d "$INSTALL_APP" ] && echo "$INSTALL_APP" || echo no)"
    echo "At login:  $([ -f "$PLIST" ] && echo "yes ($PLIST)" || echo no)"
    exit 0 ;;
  --uninstall)
    stop_running
    [ -f "$PLIST" ] && discard "$PLIST" || true
    [ -d "$INSTALL_APP" ] && discard "$INSTALL_APP" || true
    echo "Removed the app and its login entry. Rules and the activity log in ~/Library/Application Support/ntfsutil are kept."
    exit 0 ;;
esac

# Vendor/ClaudeMacKit is a copy of the shared kit, compiled with the app's own
# sources. When the kit sits beside the repo, say so if the copy has drifted.
# A warning only: a fresh clone has no kit.
KIT_SYNC="$HOME/Code/Claude/claude-mac-kit/scripts/kit-sync.sh"
if [ -x "$KIT_SYNC" ]; then
  "$KIT_SYNC" --check "$ROOT" >/dev/null ||
    echo "[build] WARN: Vendor/ClaudeMacKit differs from the kit; run $KIT_SYNC"
fi

SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources" "$ROOT/Vendor/ClaudeMacKit" -name '*.swift' | sort)

echo "Building $APP_NAME $VERSION"
STAGE="$ROOT/build/.stage"
[ -d "$STAGE" ] && rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

# The target is pinned: a beta toolchain otherwise stamps the binary for an OS
# newer than the one it runs on, and macOS refuses to open it.
/usr/bin/swiftc -O -target arm64-apple-macos14.0 "${SOURCES[@]}" -o "$STAGE/Contents/MacOS/$APP_NAME"
COMMIT="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo dev)"
cat > "$STAGE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$COMMIT</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
# Where the repo is, so the Setup tab can show the exact command to run.
printf '%s\n' "$REPO" > "$STAGE/Contents/Resources/repo-path"
# What the About page shows as release notes.
cp "$REPO/CHANGELOG.md" "$STAGE/Contents/Resources/CHANGELOG.md"
# The app icon, made from assets/icon.svg by make-icon.sh.
cp "$REPO/app/AppIcon.icns" "$STAGE/Contents/Resources/AppIcon.icns"
# Without our certificate, the bundle id as the requirement carries a
# permission (notifications) over to the next build.
ADHOC=(-r="designated => identifier \"$BUNDLE_ID\"")
app_sign "$STAGE" "${ADHOC[@]}"
[ -d "$BUILD_APP" ] && rm -rf "$BUILD_APP"
mv -f "$STAGE" "$BUILD_APP"
echo "  built $BUILD_APP"

if [ "$MODE" = "--install" ]; then
  stop_running
  mkdir -p "$HOME/Applications" "$(dirname "$PLIST")" "$(dirname "$LOG")"
  [ -d "$INSTALL_APP" ] && discard "$INSTALL_APP"
  cp -R "$BUILD_APP" "$INSTALL_APP"
  # The widget goes into the installed copy only: two bundles with the same
  # widget would both register it. The app is signed again after it, and not
  # with --deep, which would take the widget's sandbox away.
  if "$ROOT/Widget/build-widget.sh" "$INSTALL_APP"; then
    app_sign "$INSTALL_APP" "${ADHOC[@]}"
  else
    echo "[build] WARN: widget not built; the app is installed without it"
  fi
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$BUNDLE_ID</string>
  <key>ProgramArguments</key><array><string>$INSTALL_APP/Contents/MacOS/$APP_NAME</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
  # Launch at login may be switched off, and then macOS refuses to load the
  # entry. An update leaves that switch alone and just opens the app.
  case "$(launchctl print-disabled "gui/$(id -u)" 2>/dev/null)" in
    *"\"$BUNDLE_ID\" => disabled"*)
      open "$INSTALL_APP"
      echo "  installed $INSTALL_APP, launch at login is off" ;;
    *)
      launchctl bootstrap "gui/$(id -u)" "$PLIST"
      echo "  installed $INSTALL_APP, starts at login" ;;
  esac
fi
