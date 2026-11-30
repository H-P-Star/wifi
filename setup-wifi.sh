#!/usr/bin/env bash
# Install from the normal Ubuntu terminal: sudo bash /root/wifi/setup-wifi.sh
set -Eeuo pipefail
export LC_ALL=C
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077
cd -- "$(dirname -- "$(readlink -f -- "$0")")"
die() { echo "Ошибка: $*" >&2; exit 1; }
(( EUID == 0 )) || die 'Нужен запуск через sudo.'
[[ -d /run/systemd/system ]] || die 'Требуется Ubuntu с systemd.'
ip -4 route show default >/dev/null || die 'Нет доступа к сетевым операциям. Запусти в обычном терминале Ubuntu.'
[[ -w /etc && -w /usr/local/sbin ]] || die 'Системные каталоги доступны только для чтения.'
for f in wifi-share-runtime wifi-share wifi-share.service; do
  [[ -f $f ]] || die "Рядом со скриптом отсутствует $f"
done

IFACE=${1:-wlx7cdd907ce7ba}
[[ $IFACE =~ ^[a-zA-Z0-9_.:-]+$ && -e /sys/class/net/$IFACE/phy80211 ]] || die "Wi-Fi-интерфейс $IFACE не найден."
WIFI_MAC=$(cat "/sys/class/net/$IFACE/address")
UPLINK=$(ip -4 route show default | awk 'NR==1 {for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1);exit}}')
[[ -n $UPLINK && $UPLINK != "$IFACE" ]] || die 'Нужен отдельный интерфейс с интернетом.'

packages=()
for pair in iw:iw hostapd:hostapd dnsmasq:dnsmasq-base iptables:iptables; do
  command -v "${pair%%:*}" >/dev/null || packages+=("${pair#*:}")
done
if (( ${#packages[@]} )); then
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}"
fi
PHY=$(basename "$(readlink -f "/sys/class/net/$IFACE/phy80211")")
iw phy "$PHY" info | grep -Eq '^[[:space:]]+\* AP$' || die 'Драйвер не поддерживает AP.'

# Keep generated credentials and subnet on repeat installs.
if [[ -f /etc/wifi-share/settings ]]; then
  # This file is root-owned and contains shell-quoted assignments only.
  source /etc/wifi-share/settings
  [[ $WIFI_MAC == "$(cat "/sys/class/net/$IFACE/address")" ]] || die 'Сохранена настройка другого адаптера.'
else
  SSID=WiFi-VM
  PASSWORD=$(python3 -c 'import secrets,string; print("".join(secrets.choice(string.ascii_letters+string.digits) for _ in range(20)))')
  CHANNEL=6
  # Pick an unused subnet, considering both connected and routed networks.
  AP_NETWORK=$(ip -j -4 route show table all | python3 -c '
import ipaddress,json,sys
routes=json.load(sys.stdin)
used=[ipaddress.ip_network(r["dst"],strict=False) for r in routes if r.get("dst","default") != "default"]
for candidate in ["10.42.0.0/24","10.77.0.0/24","172.27.77.0/24","192.168.77.0/24"]:
    if not any(ipaddress.ip_network(candidate).overlaps(n) for n in used):
        print(candidate);break
else:
    sys.exit("Нет свободной подсети для точки доступа")
')
fi
COMPAT_MODE=${COMPAT_MODE:-0}
HOSTAPD_DEBUG=${HOSTAPD_DEBUG:-0}
PREFIX=${AP_NETWORK%0/24}
AP_GATEWAY=${PREFIX}1
AP_CIDR=$AP_GATEWAY/24
DHCP_START=${PREFIX}20
DHCP_END=${PREFIX}200

# Do not take an adapter away from an existing connection.
addresses=$(ip -4 -o addr show dev "$IFACE" | awk '{print $4}')
while IFS= read -r address; do
  [[ -z $address || $address == "$AP_CIDR" ]] || die "$IFACE уже используется с адресом $address."
done <<< "$addresses"

if systemctl is-active --quiet wifi-share.service; then
  systemctl stop wifi-share.service
fi
install -d -m 700 /etc/wifi-share
install -d -o nobody -g nogroup -m 750 /var/lib/wifi-share
install -d -m 755 /usr/local/libexec
{
  declare -p WIFI_MAC SSID PASSWORD CHANNEL AP_NETWORK AP_GATEWAY AP_CIDR DHCP_START DHCP_END COMPAT_MODE HOSTAPD_DEBUG
} > /etc/wifi-share/settings
chmod 600 /etc/wifi-share/settings
install -m 755 wifi-share-runtime /usr/local/libexec/wifi-share-runtime
install -m 755 wifi-share /usr/local/sbin/wifi-share

install -m 644 wifi-share.service /etc/systemd/system/wifi-share.service
systemctl daemon-reload
trap 'rc=$?; trap - ERR; systemctl disable --now wifi-share.service || true; journalctl -u wifi-share.service -n 70 --no-pager > /root/wifi/wifi-share-install-error.txt 2>&1 || true; echo "Запуск не удался. Лог: /root/wifi/wifi-share-install-error.txt" >&2; exit "$rc"' ERR
systemctl enable --now wifi-share.service
ready=0
for ((attempt=0; attempt<45; attempt++)); do
  if systemctl is-active --quiet wifi-share.service &&
     hostapd_cli -p /run/wifi-share/hostapd -i "$IFACE" status 2>/dev/null | grep -q '^state=ENABLED$'; then
    ready=1
    break
  fi
  sleep 1
done
if (( ready != 1 )); then
  echo 'Точка доступа не включилась.' >&2
  false # ERR trap saves the journal and disables the failed service.
fi
trap - ERR
wifi-share status >/dev/null || true
wifi-share info
echo 'Точка доступа запущена. Автозапуск включён.'
echo 'Остановить: sudo wifi-share stop; включить: sudo wifi-share start'
