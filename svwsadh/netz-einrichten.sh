#!/bin/bash
# Schritt 1 (einmalig, nur auf dem echten Proxmox-Server):
# legt die interne Bridge fuer die Teilnehmer mit NAT ins Schulnetz an.
# Bricht ab, wenn Bridge-Name oder Subnetz schon fuer etwas anderes benutzt werden.
source "$(dirname "$0")/lib.sh"
KENNUNG="# $MARKER: internes Netz der Teilnehmer"

# Modus direkt: Container haengen an der vorhandenen Bridge - hier wird NUR geprueft, nichts geaendert
if netz_direkt; then
  ip link show "$BRIDGE" >/dev/null 2>&1 || fehler "Bridge $BRIDGE fehlt (NETZ_MODUS=direkt)."
  ip -4 addr show "$BRIDGE" | grep -q "inet $SERVER_IP/" || log "WARNUNG: SERVER_IP $SERVER_IP liegt nicht auf $BRIDGE."
  ip -4 route show default | grep -q "via $GATEWAY " || log "WARNUNG: Standard-Gateway des Hosts ist nicht $GATEWAY."
  ping -c 1 -W 2 -q "$GATEWAY" >/dev/null 2>&1 || fehler "Gateway $GATEWAY antwortet nicht."
  log "Modus direkt: Container bekommen $(tn_ip 1)-$(tn_ip "$ANZAHL") (Vorlage $(vorlage_ip)) an $BRIDGE, Gateway $GATEWAY."
  log "Am Netz des Hosts wurde nichts geaendert (keine Bridge, kein NAT, /etc/network/interfaces unberuehrt)."
  exit 0
fi

# Vorhandenes Netz mitbenutzen: nur pruefen, nichts aendern
if [ "${NETZ_VORHANDEN:-nein}" = "ja" ]; then
  ip link show "$BRIDGE" >/dev/null 2>&1 || fehler "Bridge $BRIDGE fehlt (NETZ_VORHANDEN=ja)."
  ip -4 addr show "$BRIDGE" | grep -q "inet $GATEWAY/" || fehler "Bridge $BRIDGE hat nicht die Adresse $GATEWAY."
  [ "$(cat /proc/sys/net/ipv4/ip_forward)" = "1" ] || fehler "IP-Forwarding ist aus."
  iptables -t nat -S POSTROUTING | grep -q -- "-s $NETZ_PREFIX.0/24 .*MASQUERADE" || fehler "Keine NAT-Regel fuer $NETZ_PREFIX.0/24."
  log "Vorhandenes Netz $BRIDGE ($GATEWAY/24) mit NAT wird mitbenutzt - nichts geaendert."
  exit 0
fi

if grep -q "^iface $BRIDGE " /etc/network/interfaces; then
  if grep -qF "$KENNUNG" /etc/network/interfaces; then
    log "Bridge $BRIDGE ist bereits fuer die Schulung eingerichtet."; exit 0
  fi
  fehler "Bridge $BRIDGE gibt es schon, aber nicht von der Schulung. BRIDGE in schulung.conf aendern (z. B. vmbr9)."
fi
ip link show "$BRIDGE" >/dev/null 2>&1 && fehler "Netzwerkgeraet $BRIDGE existiert bereits (z. B. SDN). BRIDGE in schulung.conf aendern."
ip -4 addr show | grep -q "inet $NETZ_PREFIX\." && fehler "Subnetz $NETZ_PREFIX.0/24 ist auf diesem Host schon vergeben. NETZ_PREFIX/GATEWAY aendern."
ip -4 route show | grep -q "^$NETZ_PREFIX\.0/24" && fehler "Fuer $NETZ_PREFIX.0/24 gibt es schon eine Route. NETZ_PREFIX/GATEWAY aendern."
ip link show "$UPLINK" >/dev/null 2>&1 || fehler "Uplink-Bridge $UPLINK fehlt. UPLINK in schulung.conf pruefen."

cp /etc/network/interfaces "/etc/network/interfaces.vor-schulung"
cat >> /etc/network/interfaces <<NETZ

$KENNUNG (NAT ueber $UPLINK)
auto $BRIDGE
iface $BRIDGE inet static
	address $GATEWAY/24
	bridge-ports none
	bridge-stp off
	bridge-fd 0
	post-up   echo 1 > /proc/sys/net/ipv4/ip_forward
	post-up   iptables -t nat -A POSTROUTING -s '$NETZ_PREFIX.0/24' -o $UPLINK -j MASQUERADE
	post-down iptables -t nat -D POSTROUTING -s '$NETZ_PREFIX.0/24' -o $UPLINK -j MASQUERADE
NETZ
# Nur die neue Bridge hochfahren - bestehende Schnittstellen bleiben unberuehrt
ifup "$BRIDGE"
log "Bridge $BRIDGE ($GATEWAY/24) mit NAT ueber $UPLINK angelegt. Sicherung: /etc/network/interfaces.vor-schulung"
