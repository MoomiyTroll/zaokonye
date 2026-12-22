#!/bin/bash
# Builds build/Zaokonye.app. With --universal: Apple Silicon + Intel, plus a zip and its SHA-256.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
APP="Zaokonye"
UNIVERSAL="${1:-}"
OUT="$PROJECT_DIR/build"
APP_DIR="$OUT/$APP.app"
mkdir -p "$OUT"

ARGS=(--product "$APP" --configuration release -debug-info-format none -Xswiftc -file-prefix-map -Xswiftc "$PROJECT_DIR=.")
BINARIES=()
if [[ "$UNIVERSAL" == "--universal" ]]; then
    ARCHS=(arm64 x86_64)
else
    ARCHS=("$(uname -m)")
fi
for ARCH in "${ARCHS[@]}"; do
    swift build "${ARGS[@]}" --triple "$ARCH-apple-macosx14.0"
    BINARIES+=("$(swift build "${ARGS[@]}" --triple "$ARCH-apple-macosx14.0" --show-bin-path)/$APP")
done

if [[ -d "$APP_DIR" ]]; then rm -r "$APP_DIR"; fi
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
lipo -create "${BINARIES[@]}" -output "$APP_DIR/Contents/MacOS/$APP"
strip -x "$APP_DIR/Contents/MacOS/$APP"
cp packaging/Info.plist "$APP_DIR/Contents/Info.plist"
cp -R packaging/ru.lproj packaging/en.lproj "$APP_DIR/Contents/Resources/"
cp Sources/Zaokonye/Resources/Snow.metal LICENSE "$APP_DIR/Contents/Resources/"
if [[ ! -f "$OUT/AppIcon.icns" || scripts/MakeIcon.swift -nt "$OUT/AppIcon.icns" ]]; then
    swift scripts/MakeIcon.swift "$OUT"
    iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"
fi
cp "$OUT/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
printf '\nBuilt: %s (%s)\n' "$APP_DIR" "$(lipo -archs "$APP_DIR/Contents/MacOS/$APP")"

if [[ "$UNIVERSAL" == "--universal" ]]; then
    (cd "$OUT" && ditto -c -k --norsrc --noextattr --keepParent "$APP.app" "$APP.zip" && shasum -a 256 "$APP.zip" | tee SHA256SUMS)
fi
