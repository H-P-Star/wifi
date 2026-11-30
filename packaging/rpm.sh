#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
version=$(cat "$root/VERSION")
variant=${1:?Use fedora or opensuse}
case "$variant" in fedora) suse=0 ;; opensuse) suse=1 ;; *) exit 2 ;; esac
out=${2:-dist}
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
install -d "$work/SOURCES" "$work/wifiown-$version"
cp -R "$root/linux" "$root/brand" "$root/packaging" "$work/wifiown-$version/"
tar -czf "$work/SOURCES/wifiown-$version.tar.gz" -C "$work" "wifiown-$version"
rpmbuild -bb --define "_topdir $work" --define "wifiown_version $version" --define "wifiown_opensuse $suse" "$root/packaging/wifiown.spec"
cp "$work/RPMS/noarch/"*.rpm "$out/wifiown-$version-$variant.noarch.rpm"
