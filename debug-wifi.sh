#!/usr/bin/env bash
# Capture one client connection attempt without changing the AP configuration.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C
umask 077
(( EUID == 0 )) || { echo 'Запусти: sudo bash /root/wifi/debug-wifi.sh' >&2; exit 1; }
source /etc/wifi-share/settings
IFACE=
for path in /sys/class/net/*; do
  if [[ -e $path/phy80211 && $(cat "$path/address") == "$WIFI_MAC" ]]; then
    IFACE=${path##*/}
    break
  fi
done
[[ -n $IFACE ]] || { echo 'USB Wi-Fi-адаптер не найден.' >&2; exit 1; }
report=/root/wifi/wifi-connection-debug.txt
cli() { hostapd_cli -p /run/wifi-share/hostapd -i "$IFACE" "$@"; }
previous_level=$(cli log_level | sed -n 's/^Current level: //p')
capture_since=$(date -u '+%Y-%m-%d %H:%M:%S UTC')
restore() {
  [[ -z $previous_level ]] || cli log_level "$previous_level" >/dev/null 2>&1 || true
}
trap restore EXIT
trap 'exit 130' INT TERM
cli log_level DEBUG
{
  echo '=== Before connection attempt ==='
  date -u
  cli status || true
  journalctl -u wifi-share.service -n 80 --no-pager || true
} > "$report" 2>&1
printf '\nСеть: %s\nПароль: %s\n\n' "$SSID" "$PASSWORD"
echo 'На телефоне удали сохранённую сеть WiFi-VM и подключись заново с указанным паролем.'
echo 'После появления результата нажми Enter здесь (либо подожди 60 секунд).'
read -r -t 60 _ || true
{
  echo '=== After connection attempt ==='
  date -u
  systemctl --no-pager --full status wifi-share.service || true
  echo '=== AP status and clients ==='
  cli status || true
  cli all_sta || true
  iw dev "$IFACE" station dump || true
  echo '=== Interface and routes ==='
  ip -br addr || true
  ip -4 route || true
  echo '=== DHCP leases ==='
  cat /var/lib/wifi-share/leases 2>/dev/null || true
  echo '=== Firewall counters ==='
  iptables-save -c || true
  echo '=== Wi-Fi logs ==='
  journalctl -u wifi-share.service --since "$capture_since" --no-pager || true
  echo '=== Kernel logs ==='
  journalctl -k -n 150 --no-pager || true
} >> "$report" 2>&1
echo "Диагностика сохранена: $report"
echo 'Сообщи, что проверка завершена, и напиши ошибку на телефоне. Файл я прочитаю сам.'
