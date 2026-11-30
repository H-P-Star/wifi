#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
version=$(cat "$root/VERSION")
out=${1:-dist}
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$root/packaging/install-linux.sh" "$work"
install -d -m755 "$work/DEBIAN"
cat > "$work/DEBIAN/control" <<CONTROL
Package: wifiown
Version: $version
Architecture: all
Section: net
Priority: optional
Maintainer: H-P-Star <H-P-Star@users.noreply.github.com>
Depends: python3, python3-gi, gir1.2-gtk-3.0, network-manager, dnsmasq-base
Homepage: https://github.com/H-P-Star/wifi
Description: Wi-Fi hotspot desktop app powered by NetworkManager
 WifiOwn starts and stops a WPA2 access point on a dedicated adapter.
CONTROL
chmod 755 "$work"
dpkg-deb --root-owner-group --build "$work" "$out/wifiown_${version}_all.deb"
