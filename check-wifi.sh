#!/usr/bin/env bash
set -euo pipefail

if (( EUID != 0 )); then
  echo "Запусти: sudo bash /root/wifi/check-wifi.sh" >&2
  exit 1
fi

if ! command -v iw >/dev/null 2>&1; then
  apt-get update
  apt-get install -y iw
fi

report="$(dirname -- "$(readlink -f -- "$0")")/wifi-diagnostics.txt"
{
  date -u
  echo '=== Wi-Fi capabilities ==='
  iw list
  echo '=== Wi-Fi interfaces ==='
  iw dev
  echo '=== Addresses ==='
  ip -br addr
  echo '=== IPv4 routes ==='
  ip -4 route
  echo '=== IPv6 routes ==='
  ip -6 route
} | tee "$report"
echo "Диагностика сохранена: $report"
