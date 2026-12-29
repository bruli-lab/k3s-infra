#!/usr/bin/env bash
# Installs the VPN server on cluster-master. Safe to run again: it keeps the
# server key and the devices.
set -euo pipefail
umask 077
[ "$(id -u)" -eq 0 ] || { echo "Run it with sudo" >&2; exit 1; }
cd "$(dirname "$(readlink -f "$0")")"

# Only list the services that need a restart, never restart them
NEEDRESTART_MODE=l apt-get install -y --no-install-recommends wireguard-tools qrencode
install -m 0755 wg-firewall wg-peer wg-ddns /usr/local/sbin/
install -m 0644 wg-ddns.service wg-ddns.timer /etc/systemd/system/
install -D -m 0644 wg-quick-firewall.conf /etc/systemd/system/wg-quick@wg0.service.d/firewall.conf
systemctl daemon-reload

conf=/etc/wireguard/wg0.conf
if [ ! -e "$conf" ]; then
  key="$(wg genkey)"
  cat > "$conf" <<EOF
[Interface]
Address = 10.8.0.1/24
ListenPort = 51820
MTU = 1412
PrivateKey = $key

EOF
fi
systemctl enable wg-quick@wg0
systemctl restart wg-quick@wg0
wg show wg0
