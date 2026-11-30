#!/usr/bin/env bash
# Reset the specific USB adapter and try a WPA2/802.11g compatibility profile.
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C
umask 077
cd -- "$(dirname -- "$(readlink -f -- "$0")")"
die() { echo "Ошибка: $*" >&2; exit 1; }
(( EUID == 0 )) || die 'Запусти через sudo.'
ip -4 route show default >/dev/null || die 'Запусти в обычном терминале Ubuntu: здесь нет сетевых полномочий.'
[[ -f /etc/wifi-share/settings && -f wifi-share-runtime ]] || die 'Сначала требуется установка wifi-share.'
source /etc/wifi-share/settings

find_radio() {
  IFACE=
  for path in /sys/class/net/*; do
    if [[ -e $path/phy80211 && $(cat "$path/address") == "$WIFI_MAC" ]]; then
      IFACE=${path##*/}
      return 0
    fi
  done
  return 1
}
ready() {
  for ((attempt=0; attempt<45; attempt++)); do
    if find_radio && hostapd_cli -p /run/wifi-share/hostapd -i "$IFACE" status 2>/dev/null | grep -q '^state=ENABLED$'; then
      return 0
    fi
    sleep 1
  done
  return 1
}

if [[ ${1:-} == --undo ]]; then
  backup=$(cat /etc/wifi-share/last-repair-backup)
  [[ $backup == /etc/wifi-share/repair.* && -f $backup/settings && -f $backup/runtime ]] || die 'Резервная копия не найдена.'
  systemctl stop wifi-share.service
  install -m 600 "$backup/settings" /etc/wifi-share/settings
  install -m 755 "$backup/runtime" /usr/local/libexec/wifi-share-runtime
  systemctl reset-failed wifi-share.service
  systemctl start wifi-share.service
  ready || die 'Настройки восстановлены, но радио не запустилось. Выполни sudo wifi-share status.'
  echo 'Предыдущие настройки восстановлены.'
  exit 0
fi
[[ $# == 0 ]] || die 'Допустимы запуск без аргументов или --undo.'
find_radio || die 'USB Wi-Fi-адаптер не найден.'
device=$(readlink -f "/sys/class/net/$IFACE/device")
driver=$(readlink -f "$device/driver")
usb_interface=${device##*/}
[[ $driver == /sys/bus/usb/drivers/rt2800usb ]] || die 'Ожидался USB-драйвер rt2800usb. Сброс отменён.'
[[ $(cat "${device%/*}/idVendor") == 148f && $(cat "${device%/*}/idProduct") == 5370 ]] || die 'Это другой USB-адаптер. Сброс отменён.'
[[ -w $driver/unbind && -w $driver/bind ]] || die 'Нет доступа к перезапуску USB-драйвера.'
backup=$(mktemp -d /etc/wifi-share/repair.XXXXXX)
install -m 600 /etc/wifi-share/settings "$backup/settings"
install -m 700 /usr/local/libexec/wifi-share-runtime "$backup/runtime"
printf '%s\n' "$backup" > /etc/wifi-share/last-repair-backup
rebind_needed=0
rollback() {
  local rc=$?
  trap - ERR INT TERM
  set +e
  journalctl -u wifi-share.service -n 150 --no-pager > /root/wifi/wifi-repair-error.txt 2>&1
  if (( rebind_needed )); then printf '%s' "$usb_interface" > "$driver/bind"; fi
  systemctl stop wifi-share.service
  install -m 600 "$backup/settings" /etc/wifi-share/settings
  install -m 755 "$backup/runtime" /usr/local/libexec/wifi-share-runtime
  systemctl reset-failed wifi-share.service
  systemctl start wifi-share.service
  echo 'Попытка не завершилась: возвращены предыдущие файлы настройки.' >&2
  echo 'Журнал сохранён: /root/wifi/wifi-repair-error.txt' >&2
  (( rc != 0 )) || rc=1
  exit "$rc"
}
trap rollback ERR
trap 'false' INT TERM

echo 'Перезапускаю драйвер только USB Wi-Fi-адаптера...'
systemctl stop wifi-share.service
printf '%s' "$usb_interface" > "$driver/unbind"
rebind_needed=1
sleep 1
printf '%s' "$usb_interface" > "$driver/bind"
rebind_needed=0

COMPAT_MODE=1
HOSTAPD_DEBUG=1
declare -p WIFI_MAC SSID PASSWORD CHANNEL AP_NETWORK AP_GATEWAY AP_CIDR DHCP_START DHCP_END COMPAT_MODE HOSTAPD_DEBUG > /etc/wifi-share/settings
chmod 600 /etc/wifi-share/settings
install -m 755 wifi-share-runtime /usr/local/libexec/wifi-share-runtime
systemctl reset-failed wifi-share.service
systemctl start wifi-share.service
ready
trap - ERR INT TERM
echo 'Радио включено в режиме 802.11g. WPA2 и пароль сохранены.'
echo 'Теперь проверим подключение телефона.'
if [[ -f wifi-connection-debug.txt ]]; then
  cp -p wifi-connection-debug.txt wifi-connection-debug-before-repair.txt
fi
bash ./debug-wifi.sh
if hostapd_cli -p /run/wifi-share/hostapd -i "$IFACE" all_sta | grep -q '\[AUTHORIZED\]'; then
  echo 'Телефон авторизовался. Проверь открытие сайта с отключённым мобильным интернетом.'
else
  echo 'Авторизованный клиент пока не обнаружен. Журнал для анализа сохранён.'
fi
echo 'Откат изменений: sudo bash /root/wifi/repair-wifi.sh --undo'
