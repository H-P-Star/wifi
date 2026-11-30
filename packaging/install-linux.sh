#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dest=${1:?Pass the package staging directory}
prefix=${2:-/usr}
prefix=${prefix%/}
install -Dm755 "$root/linux/wifiown.py" "$dest$prefix/bin/wifiown"
install -Dm644 "$root/linux/wifiown.desktop" "$dest$prefix/share/applications/io.github.hpstar.WifiOwn.desktop"
install -Dm644 "$root/brand/wifiown.svg" "$dest$prefix/share/icons/hicolor/scalable/apps/wifiown.svg"
