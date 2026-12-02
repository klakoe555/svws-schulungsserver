#!/bin/bash
# Laeuft IM VPN-Container (wird von vpn.sh hineinkopiert): richtet WireGuard ein bzw. aktualisiert es.
# Idempotent: vorhandene Schluessel bleiben erhalten, fehlende werden erzeugt.
#   /etc/wireguard/server.key         Schluessel des Servers
#   /etc/wireguard/peers/<name>.key   Schluessel je Zugang (admin, tln01 ... tlnNN)
#   /etc/wireguard/clients/<name>.conf  fertige Konfiguration fuer die WireGuard-App
# Firewall (nftables): admin darf alle Ziele, Teilnehmer n nur die Startseite und den eigenen Container.
# Alle Verbindungen gehen mit der Adresse dieses Containers ins Schulnetz (NAT), dort muss nichts geroutet werden.
#
# Aufruf: bash vpn-ct.sh <Parameterdatei>
#   Parameterdatei (Shell-Variablen): VPN_NETZ VPN_PORT VPN_ENDPOINT VPN_ANZAHL VPN_ERLAUBT_IPS VPN_GUELTIG_BIS (JJJJ-MM-TT, leer = unbegrenzt)
#                                    STARTSEITE_IPS TN_ZIELE (Zeilen "n adresse port,port,...")
set -euo pipefail
# shellcheck disable=SC1090
source "$1"
export DEBIAN_FRONTEND=noninteractive
W=/etc/wireguard

if ! command -v wg >/dev/null || ! command -v nft >/dev/null || ! command -v sysctl >/dev/null; then
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends wireguard-tools nftables iproute2 procps >/dev/null
fi
umask 077
mkdir -p "$W/peers" "$W/clients"
[ -s "$W/server.key" ] || wg genkey > "$W/server.key"
SERVER_PUB=$(wg pubkey < "$W/server.key")

peer_ip() { if [ "$1" = admin ]; then echo "$VPN_NETZ.2"; else echo "$VPN_NETZ.$(( 10 + 10#${1#tln} ))"; fi; }
NAMEN="admin"
for n in $(seq 1 "$VPN_ANZAHL"); do NAMEN+=" $(printf 'tln%02d' "$n")"; done

# Zugaenge, die es nicht mehr geben soll (VPN_ANZAHL verkleinert), entfernen
for f in "$W"/peers/*.key; do
  [ -e "$f" ] || continue
  name=$(basename "$f" .key)
  [[ " $NAMEN " == *" $name "* ]] || { rm -f "$f" "$W/clients/$name.conf"; echo "  Zugang $name entfernt"; }
done

# Server-Konfiguration + Client-Dateien
{
  echo "# erzeugt von vpn-ct.sh - Aenderungen hier werden ueberschrieben"
  echo "[Interface]"
  echo "Address = $VPN_NETZ.1/24"
  echo "ListenPort = $VPN_PORT"
  echo "PrivateKey = $(cat "$W/server.key")"
} > "$W/wg0.conf.neu"
for name in $NAMEN; do
  [ -s "$W/peers/$name.key" ] || { wg genkey > "$W/peers/$name.key"; echo "  neuer Schluessel: $name"; }
  key=$(cat "$W/peers/$name.key"); pub=$(wg pubkey <<< "$key"); ip=$(peer_ip "$name")
  printf '\n[Peer]\n# %s\nPublicKey = %s\nAllowedIPs = %s/32\n' "$name" "$pub" "$ip" >> "$W/wg0.conf.neu"
  cat > "$W/clients/$name.conf" <<EOF
# SVWS-Schulung - Fernzugang $name
# In der WireGuard-App: "Tunnel aus Datei importieren", dann "Aktivieren".
[Interface]
PrivateKey = $key
Address = $ip/32

[Peer]
PublicKey = $SERVER_PUB
Endpoint = $VPN_ENDPOINT:$VPN_PORT
AllowedIPs = $VPN_ERLAUBT_IPS
PersistentKeepalive = 25
EOF
done
mv -f "$W/wg0.conf.neu" "$W/wg0.conf"

# Weiterleiten im Container (eigener Netz-Namensraum)
mkdir -p /etc/sysctl.d; echo "net.ipv4.ip_forward = 1" > /etc/sysctl.d/90-vpn.conf
sysctl -q -w net.ipv4.ip_forward=1 2>/dev/null || [ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] || { echo "IP-Weiterleitung im Container laesst sich nicht einschalten" >&2; exit 4; }

# Firewall
{
  echo "#!/usr/sbin/nft -f"
  echo "# erzeugt von vpn-ct.sh"
  echo "flush ruleset"
  echo "table inet vpn {"
  echo "  chain input {"
  echo "    type filter hook input priority 0; policy drop;"
  echo "    ct state established,related accept"
  echo "    iif lo accept"
  echo "    meta l4proto icmp accept"
  echo "    udp dport $VPN_PORT accept"
  echo "    iifname \"eth0\" tcp dport 22 accept"
  echo "  }"
  echo "  chain forward {"
  echo "    type filter hook forward priority 0; policy drop;"
  if [ -n "${VPN_GUELTIG_BIS:-}" ]; then
    # Zugang der Teilnehmer endet nach dem Tag VPN_GUELTIG_BIS (Ortszeit des Containers); greift auch fuer
    # schon bestehende Verbindungen. Der Admin-Zugang (.2) ist nicht betroffen.
    echo "    iifname \"wg0\" ip saddr $VPN_NETZ.11-$VPN_NETZ.30 meta time >= \"$(date -d "$VPN_GUELTIG_BIS + 1 day" +%Y-%m-%d) 00:00:00\" drop"
  fi
  echo "    ct state established,related accept"
  echo "    iifname \"wg0\" ip saddr $VPN_NETZ.2 accept"
  echo "    iifname \"wg0\" ip saddr $VPN_NETZ.0/24 ip daddr { ${STARTSEITE_IPS// /, } } tcp dport 80 accept"
  echo "    iifname \"wg0\" icmp type echo-request accept"
  while read -r n adr ports; do
    [ -n "${n:-}" ] || continue
    (( n <= VPN_ANZAHL )) || continue
    echo "    iifname \"wg0\" ip saddr $(peer_ip "$(printf 'tln%02d' "$n")") ip daddr $adr tcp dport { ${ports//,/, } } accept"
  done <<< "$TN_ZIELE"
  echo "  }"
  echo "}"
  echo "table ip vpn_nat {"
  echo "  chain postrouting {"
  echo "    type nat hook postrouting priority 100;"
  echo "    oifname \"eth0\" ip saddr $VPN_NETZ.0/24 masquerade"
  echo "  }"
  echo "}"
} > /etc/nftables.conf
nft -c -f /etc/nftables.conf
nft -f /etc/nftables.conf
systemctl enable nftables >/dev/null 2>&1 || true

# WireGuard starten bzw. ohne Unterbrechung neu einlesen
systemctl enable wg-quick@wg0 >/dev/null 2>&1 || true
if ip link show wg0 >/dev/null 2>&1; then
  wg syncconf wg0 <(wg-quick strip wg0)
else
  wg-quick up wg0 >/dev/null 2>&1 || systemctl start wg-quick@wg0
fi
wg show wg0 >/dev/null
echo "  WireGuard laeuft: $(wg show wg0 peers | wc -l) Zugaenge, Port $VPN_PORT/udp, Server-Schluessel $SERVER_PUB"
