#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="${0:A:h}"
WORKFLOW_NAME="De-Notch Wallpaper.workflow"
BUILD_DIR="$ROOT_DIR/build"
BUILD_WORKFLOW="$BUILD_DIR/$WORKFLOW_NAME"
SERVICES_DIR="$HOME/Library/Services"
INSTALLED_WORKFLOW="$SERVICES_DIR/$WORKFLOW_NAME"

mkdir -p "$BUILD_DIR"

echo "Compiling denotch binary..."
SWIFT_FLAGS=(-O "$ROOT_DIR/Sources/main.swift" -o "$BUILD_DIR/denotch")
if ! swiftc "${SWIFT_FLAGS[@]}" 2>/dev/null; then
  CLANG_MODULE_CACHE_PATH="/tmp/denotch-clang-cache" \
    swiftc -module-cache-path "/tmp/denotch-swift-cache" "${SWIFT_FLAGS[@]}"
fi

echo "Building $WORKFLOW_NAME..."
rm -rf "$BUILD_WORKFLOW"
mkdir -p "$BUILD_WORKFLOW/Contents/Resources"
cp "$ROOT_DIR/QuickAction/Info.plist" "$BUILD_WORKFLOW/Contents/Info.plist"
cp "$ROOT_DIR/QuickAction/document.wflow" "$BUILD_WORKFLOW/Contents/Resources/document.wflow"
cp "$BUILD_DIR/denotch" "$BUILD_WORKFLOW/Contents/Resources/denotch"
chmod +x "$BUILD_WORKFLOW/Contents/Resources/denotch"

plutil -lint "$BUILD_WORKFLOW/Contents/Info.plist" >/dev/null
plutil -lint "$BUILD_WORKFLOW/Contents/Resources/document.wflow" >/dev/null

if [[ "${1:-}" == "--build-only" ]]; then
  echo "Built workflow at: $BUILD_WORKFLOW"
  exit 0
fi

echo "Installing to $INSTALLED_WORKFLOW..."
mkdir -p "$SERVICES_DIR"
rm -rf "$INSTALLED_WORKFLOW"
cp -R "$BUILD_WORKFLOW" "$INSTALLED_WORKFLOW"

if [[ -x "/System/Library/CoreServices/pbs" ]]; then
  "/System/Library/CoreServices/pbs" -update >/dev/null 2>&1 || true
fi

echo "Done! Right-click any image in Finder -> Quick Actions -> De-Notch Wallpaper."
