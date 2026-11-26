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

SWIFTC_ARGS=(
  -O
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

if [[ -f "$RES_DIR/AppIcon.icns" ]]; then
  cp "$RES_DIR/AppIcon.icns" "$APP_RES_DIR/AppIcon.icns"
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

echo "Built: $APP_BUNDLE"
