#!/usr/bin/env bash
set -Eeuo pipefail
stage=setup
trap 'printf "macOS build failed at %s (line %s)\n" "$stage" "$LINENO" >&2' ERR
cd "$(dirname "$0")/.."
version=$(cat VERSION)
out=${1:-dist}
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/WifiOwn.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/WifiOwn.iconset"
for arch in x86_64 arm64; do
    stage="compile $arch"
    echo "$stage"
    xcrun swiftc -O -target "$arch-apple-macos12.0" macos/main.swift -o "$work/WifiOwn-$arch"
done
stage="create universal executable"
echo "$stage"
xcrun lipo -create "$work/WifiOwn-x86_64" "$work/WifiOwn-arm64" -output "$app/Contents/MacOS/WifiOwn"
xcrun lipo "$app/Contents/MacOS/WifiOwn" -verify_arch x86_64 arm64
sed "s/@VERSION@/$version/g" macos/Info.plist > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
stage="generate application icon"
echo "$stage"
python3 - "$work/WifiOwn.iconset" <<'PY'
from pathlib import Path
import sys
from brand.logo import write_png

icons = Path(sys.argv[1])
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        suffix = "@2x" if scale == 2 else ""
        write_png(icons / f"icon_{size}x{size}{suffix}.png", size * scale)
PY
iconutil -c icns "$work/WifiOwn.iconset" -o "$app/Contents/Resources/WifiOwn.icns"
stage="sign application"
echo "$stage"
if [[ -n ${WIFIOWN_MAC_APP_IDENTITY:-} ]]; then
    codesign --force --options runtime --timestamp --sign "$WIFIOWN_MAC_APP_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
stage="build installer package"
echo "$stage"
set -- --component "$app" /Applications
if [[ -n ${WIFIOWN_MAC_INSTALLER_IDENTITY:-} ]]; then
    set -- "$@" --sign "$WIFIOWN_MAC_INSTALLER_IDENTITY"
fi
productbuild "$@" "$out/WifiOwn-$version-macos-universal.pkg"
