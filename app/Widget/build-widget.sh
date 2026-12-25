#!/usr/bin/env bash
# Builds the desktop widget into an app bundle, or draws it to pictures.
#
#   app/Widget/build-widget.sh <path to .app>
#   app/Widget/build-widget.sh --preview <folder>
set -euo pipefail
ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/sdk.sh"
source "$ROOT/Vendor/ClaudeMacWidget/build.sh"

W_MODULE=NTFSUtilWidget
W_ID=io.github.alcatraz627.ntfsutil.widget
W_NAME=NTFSUtil
W_VERSION="$(tr -d '[:space:]' < "$ROOT/../VERSION")"
W_WORK="$ROOT/build"
W_ICON="$ROOT/AppIcon.icns"
W_READS=("/Library/Application Support/ntfsutil/widget/" "/Library/Application Support/sys-monitor/shared/")
W_INTENTS=()
W_SOURCES=("$ROOT/Widget/DrivesWidget.swift" "$ROOT/Sources/DriveState.swift" "$ROOT/Vendor/ClaudeMacWidget/WidgetParts.swift" "$ROOT/Vendor/ClaudeMacKit/AppCost.swift")

if [ "${1:-}" = "--preview" ]; then
  widget_preview "${2:?a folder}" "$ROOT/Widget/Preview.swift"
else
  # Half a widget breaks the app's signature, so a failed build leaves none.
  widget_build "${1:?the path to an .app}" || {
    trash "$1/Contents/PlugIns" 2>/dev/null || rm -rf "$1/Contents/PlugIns"
    exit 1
  }
fi
