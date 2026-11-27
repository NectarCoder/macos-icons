#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC_DIR="$SCRIPT_DIR/src"
RES_DIR="$SCRIPT_DIR/Resources"
BUILD_DIR="$SCRIPT_DIR/build"
APP_NAME="Icon Studio.app"
APP_BUNDLE="$BUILD_DIR/$APP_NAME"
MACOS_DIR="$APP_BUNDLE/Contents/MacOS"
APP_RES_DIR="$APP_BUNDLE/Contents/Resources"
BINARY="$MACOS_DIR/IconStudio"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: 'swiftc' not found. Install Apple Command Line Tools with: xcode-select --install" >&2
  exit 1
fi

mkdir -p "$MACOS_DIR" "$APP_RES_DIR/Templates"

echo "Building $APP_NAME (zero external dependencies)..."

ARCH="$(uname -m)"
SWIFTC_ARGS=(
  -O
  -target "${ARCH}-apple-macosx26.0"
  -framework SwiftUI
  -framework AppKit
  -framework CoreGraphics
  -framework ImageIO
  -framework UniformTypeIdentifiers
)

if [[ -n "${CLANG_MODULE_CACHE_PATH:-}" ]]; then
  SWIFTC_ARGS+=(-module-cache-path "$CLANG_MODULE_CACHE_PATH")
fi

swiftc "${SWIFTC_ARGS[@]}" \
  "$SRC_DIR/ShadowEngine.swift" \
  "$SRC_DIR/CLIRunner.swift" \
  "$SRC_DIR/IconStudioApp.swift" \
  "$SRC_DIR/main.swift" \
  -o "$BINARY"

cp "$RES_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# Remove any stale static .icns files so macOS renders the icon natively from Assets.car
rm -f "$APP_RES_DIR"/AppIcon*.icns

# Compile layered Assets.car from the raw foreground artwork so macOS itself renders
# the OS-native squircle, Liquid Glass corner highlights, drop shadow, and Light/Dark/Tinted modes.
if command -v clang >/dev/null 2>&1 \
   && [[ -f "$SRC_DIR/BuildAssetCatalog.m" ]] \
   && [[ -f "$RES_DIR/AppIcon-Foreground.png" ]]; then
  CAR_TOOL="$BUILD_DIR/build-asset-catalog"
  if [[ ! -x "$CAR_TOOL" || "$SRC_DIR/BuildAssetCatalog.m" -nt "$CAR_TOOL" ]]; then
    clang -O2 -fobjc-arc \
      -framework Foundation \
      -framework CoreGraphics \
      -framework ImageIO \
      "$SRC_DIR/BuildAssetCatalog.m" \
      -o "$CAR_TOOL"
  fi
  "$CAR_TOOL" \
    "$RES_DIR/AppIcon-Foreground.png" \
    "$APP_RES_DIR/Assets.car"
fi

# Bundle templates from Resources/Templates/ and _templates/ as standalone fallback
# so Icon Studio.app works cleanly even when copied to /Applications
for tmpl_dir in "$RES_DIR/Templates" "$REPO_ROOT/_templates"; do
  if [[ -d "$tmpl_dir" ]]; then
    for tmpl in "$tmpl_dir"/*.icns "$tmpl_dir"/*.png; do
      if [[ -f "$tmpl" ]]; then
        cp "$tmpl" "$APP_RES_DIR/Templates/"
      fi
    done
  fi
done

# Ad-hoc codesign so macOS treats the app bundle cleanly
if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

touch "$APP_BUNDLE"
echo "Built: $APP_BUNDLE"
