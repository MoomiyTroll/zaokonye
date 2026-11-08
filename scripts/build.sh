#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
export CLANG_MODULE_CACHE_PATH="$PROJECT_DIR/.build/module-cache"
export SWIFT_MODULECACHE_PATH="$PROJECT_DIR/.build/module-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$PROJECT_DIR/build"

BUILD_ARGS=(--product Tryflake --configuration release -debug-info-format none --disable-sandbox --cache-path "$PROJECT_DIR/.build/cache" --config-path "$PROJECT_DIR/.build/config" --security-path "$PROJECT_DIR/.build/security")
if [[ "${1:-}" == "--universal" ]]; then
    BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi
swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
APP_DIR="$PROJECT_DIR/build/Tryflake.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/Tryflake" "$APP_DIR/Contents/MacOS/Tryflake"
ditto "$BIN_DIR/Tryflake_Tryflake.bundle" "$APP_DIR/Contents/Resources/Tryflake_Tryflake.bundle"
cp "$PROJECT_DIR/packaging/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$PROJECT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE"
if [[ ! -f "$PROJECT_DIR/build/AppIcon.icns" ]]; then
    swift "$PROJECT_DIR/scripts/MakeIcon.swift" "$PROJECT_DIR/build"
    iconutil -c icns "$PROJECT_DIR/build/AppIcon.iconset" -o "$PROJECT_DIR/build/AppIcon.icns"
fi
cp "$PROJECT_DIR/build/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP_DIR"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$PROJECT_DIR/build/Tryflake.zip"
printf '\nBuilt: %s\nArchive: %s\n' "$APP_DIR" "$PROJECT_DIR/build/Tryflake.zip"
