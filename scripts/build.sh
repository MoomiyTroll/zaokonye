#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
export CLANG_MODULE_CACHE_PATH="$PROJECT_DIR/.build/module-cache"
export SWIFT_MODULECACHE_PATH="$PROJECT_DIR/.build/module-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$PROJECT_DIR/build"

BUILD_ARGS=(--product Sugrob --configuration release -debug-info-format none --disable-sandbox --cache-path "$PROJECT_DIR/.build/cache" --config-path "$PROJECT_DIR/.build/config" --security-path "$PROJECT_DIR/.build/security")
swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
UNIVERSAL_BIN=""
if [[ "${1:-}" == "--universal" ]]; then
    # One build per architecture, then lipo. (A multi-arch `swift build` goes through xcbuild, which
    # wants the separate Metal Toolchain for Snow.metal; the shader is compiled at run time anyway.)
    swift build "${BUILD_ARGS[@]}" --triple x86_64-apple-macosx14.0
    X86_DIR="$(swift build "${BUILD_ARGS[@]}" --triple x86_64-apple-macosx14.0 --show-bin-path)"
    UNIVERSAL_BIN="$PROJECT_DIR/.build/Sugrob-universal"
    lipo -create "$BIN_DIR/Sugrob" "$X86_DIR/Sugrob" -output "$UNIVERSAL_BIN"
fi
APP_DIR="$PROJECT_DIR/build/Sugrob.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "${UNIVERSAL_BIN:-$BIN_DIR/Sugrob}" "$APP_DIR/Contents/MacOS/Sugrob"
ditto "$BIN_DIR/Sugrob_Sugrob.bundle" "$APP_DIR/Contents/Resources/Sugrob_Sugrob.bundle"
cp "$PROJECT_DIR/packaging/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$PROJECT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE"
if [[ ! -f "$PROJECT_DIR/build/AppIcon.icns" ]]; then
    swift "$PROJECT_DIR/scripts/MakeIcon.swift" "$PROJECT_DIR/build"
    iconutil -c icns "$PROJECT_DIR/build/AppIcon.iconset" -o "$PROJECT_DIR/build/AppIcon.icns"
fi
cp "$PROJECT_DIR/build/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP_DIR"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$PROJECT_DIR/build/Sugrob.zip"
printf '\nBuilt: %s\nArchive: %s\n' "$APP_DIR" "$PROJECT_DIR/build/Sugrob.zip"
