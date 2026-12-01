#!/bin/bash
# Schritt 1 (einmalig, nur auf dem echten Proxmox-Server):
# legt die interne Bridge fuer die Teilnehmer mit NAT ins Schulnetz an.
# Bricht ab, wenn Bridge-Name oder Subnetz schon fuer etwas anderes benutzt werden.
source "$(dirname "$0")/lib.sh"
KENNUNG="# $MARKER: internes Netz der Teilnehmer"

# Modus direkt: Container haengen an der vorhandenen Bridge - geprueft wird alles, geaendert hoechstens
# die zusaetzliche SERVER_IP (SERVER_IP_ZUSATZ=ja)
# SERVER_IP als zusaetzliche Adresse auf UPLINK (SERVER_IP_ZUSATZ=ja): nur diese eine Adresse wird ergaenzt,
# alle vorhandenen Adressen, Bridges und Gaeste bleiben unveraendert.
zusatz_ip_einrichten() {
  if server_ip_vorhanden; then
    log "SERVER_IP $SERVER_IP ist bereits eine Adresse dieses Hosts."
    return 0
  fi
  [ "$SERVER_IP_ZUSATZ" = ja ] || { log "WARNUNG: SERVER_IP $SERVER_IP ist keine Adresse dieses Hosts (SERVER_IP_ZUSATZ=nein)."; return 0; }
  ip link show "$UPLINK" >/dev/null 2>&1 || fehler "UPLINK $UPLINK fehlt - zusaetzliche Adresse $SERVER_IP kann nicht eingerichtet werden."
  grep -q "^iface $UPLINK " /etc/network/interfaces || fehler "In /etc/network/interfaces gibt es keinen Abschnitt 'iface $UPLINK'."
  ip_antwortet "$SERVER_IP" && fehler "IP $SERVER_IP antwortet im Netz (ein anderes Geraet benutzt sie) - wird nicht eingerichtet."
  local maske=${NETZ_MASKE:-24}
  if ! grep -qF "$ZUSATZ_IP_KENNUNG" /etc/network/interfaces; then
    cp /etc/network/interfaces /etc/network/interfaces.vor-zusatz-ip
    # direkt unter "iface UPLINK ..." einfuegen, damit die Zeilen zum richtigen Abschnitt gehoeren
    awk -v iface="$UPLINK" -v kenn="$ZUSATZ_IP_KENNUNG" -v ip="$SERVER_IP/$maske" '
      { print }
      $1 == "iface" && $2 == iface && !fertig {
        print "\t" kenn
        print "\tpost-up   ip addr add " ip " dev " iface " || true"
        print "\tpre-down  ip addr del " ip " dev " iface " || true"
        fertig = 1
      }' /etc/network/interfaces.vor-zusatz-ip > /etc/network/interfaces.neu
    mv /etc/network/interfaces.neu /etc/network/interfaces
    log "Zusaetzliche Adresse $SERVER_IP/$maske fuer $UPLINK in /etc/network/interfaces eingetragen (Sicherung: interfaces.vor-zusatz-ip)."
  fi
  # sofort aktivieren, ohne die Schnittstelle neu zu starten (kein ifreload, Gaeste bleiben verbunden)
  ip addr add "$SERVER_IP/$maske" dev "$UPLINK"
  log "Adresse $SERVER_IP/$maske auf $UPLINK aktiv. Rueckgaengig: Zeilen mit '$ZUSATZ_IP_KENNUNG' entfernen bzw. interfaces.vor-zusatz-ip zurueckkopieren, dann ip addr del $SERVER_IP/$maske dev $UPLINK."
}

if netz_direkt; then
  ip link show "$BRIDGE" >/dev/null 2>&1 || fehler "Bridge $BRIDGE fehlt (NETZ_MODUS=direkt)."
  zusatz_ip_einrichten
  ip -4 route show default | grep -q "via $GATEWAY " || log "WARNUNG: Standard-Gateway des Hosts ist nicht $GATEWAY."
  ping -c 1 -W 2 -q "$GATEWAY" >/dev/null 2>&1 || fehler "Gateway $GATEWAY antwortet nicht."
  log "Modus direkt: Container bekommen $(tn_ip 1)-$(tn_ip "$ANZAHL") (Vorlage $(vorlage_ip)) an $BRIDGE, Gateway $GATEWAY."
  log "Sonst wurde am Netz des Hosts nichts geaendert (keine Bridge, kein NAT, keine Portweiterleitung)."
  exit 0
fi

zusatz_ip_einrichten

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
