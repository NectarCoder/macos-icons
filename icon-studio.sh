#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$REPO_ROOT/Icon Studio"
APP_BUNDLE="$APP_DIR/build/Icon Studio.app"
BINARY="$APP_BUNDLE/Contents/MacOS/IconStudio"
BUILD_SCRIPT="$APP_DIR/build.sh"
SRC_DIR="$APP_DIR/src"
RES_DIR="$APP_DIR/Resources"

needs_build=false
if [[ ! -x "$BINARY" ]]; then
  needs_build=true
else
  for f in "$SRC_DIR"/*.swift "$SRC_DIR"/*.m "$RES_DIR/Info.plist" "$RES_DIR"/AppIcon-Foreground.png; do
    if [[ -f "$f" && "$f" -nt "$BINARY" ]]; then
      needs_build=true
      break
    fi
  done
fi

if [[ "$needs_build" == true ]]; then
  "$BUILD_SCRIPT"
fi

if [[ $# -gt 0 ]]; then
  open -a "$APP_BUNDLE" --args "$@"
else
  open -a "$APP_BUNDLE"
fi
