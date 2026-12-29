# WireGuard VPN

Remote access to the home network. It runs as a system service on
`cluster-master` (`192.168.1.14`), outside K3s, so it keeps working when the
cluster does not. Argo CD does not manage it.

| Item | Value |
| --- | --- |
| Endpoint | `vpn.bru-li.me:51820/udp` |
| VPN subnet | `10.8.0.0/24` (server `10.8.0.1`) |
| Reachable through the VPN | `192.168.1.20:80,443` (Traefik), `192.168.1.19:6443` (K3s API) |

`wg-firewall` enforces the reachable addresses on the server. systemd runs it
before `wg-quick`, whose AppArmor profile does not allow custom scripts. The MTU is 1412
because the home line uses PPPoE (1492 minus 80 bytes of WireGuard overhead).

## Install or update

From this repository, on a computer with SSH access:

```bash
scp -r infra/wireguard casa:/tmp/
ssh -t casa sudo /tmp/wireguard/install.sh
```

Then, once:

1. Router: forward UDP `51820` to `192.168.1.14:51820`.
   On the Movistar router the rule must use interface `ip2` (PPPoE, the one with
   the public IP). `ip1` is accepted but does nothing.
2. Cloudflare: create an API token limited to the `bru-li.me` zone with
   `Zone:Read` and `DNS:Edit`, and give it to the server. This creates the
   `vpn.bru-li.me` record (DNS only) and updates it every 5 minutes:

   ```bash
   ssh -t casa sudo wg-ddns set-token
   ```

## Devices

Each device has its own key. The private key is shown once and not stored on
the server.

```bash
ssh -t casa sudo wg-peer add mobil --qr
ssh -t casa sudo wg-peer list
ssh -t casa sudo wg-peer remove mobil
```

On Linux with NetworkManager:

```bash
(umask 077 && ssh -T casa sudo wg-peer add portatil > ~/casa.conf)
nmcli connection import type wireguard file ~/casa.conf
rm ~/casa.conf
```

Use `nmcli connection up casa` and `nmcli connection down casa` afterwards.

## Troubleshooting

```bash
ssh casa sudo wg show wg0
ssh casa sudo journalctl -u wg-quick@wg0 -u wg-ddns --since today
```

No handshake usually means that the port is not forwarded or that
`vpn.bru-li.me` does not have the current public IP. SSH through the Cloudflare
Tunnel is the fallback access.
