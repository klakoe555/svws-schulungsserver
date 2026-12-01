#!/bin/bash
# Schritt 0: Prueft NUR LESEND, ob die Werte aus schulung.conf auf diesem Proxmox-Server frei sind.
# Veraendert nichts. Vor netz-einrichten.sh und vor jedem Testlauf aufrufen.
source "$(dirname "$0")/lib.sh"
set +e
PROBLEME=0
ok()    { echo "  ok      $*"; }
warn()  { echo "  ACHTUNG $*"; PROBLEME=$((PROBLEME + 1)); }
info()  { echo "  info    $*"; }

echo "== Server"
info "$(hostname) / $(pveversion 2>/dev/null | head -1)"
info "IP-Adressen: $(hostname -I 2>/dev/null)"
if server_ip_vorhanden; then ok "SERVER_IP $SERVER_IP gehoert zu diesem Host"
elif [ "$SERVER_IP_ZUSATZ" = ja ]; then
  if ip_antwortet "$SERVER_IP"; then warn "SERVER_IP $SERVER_IP antwortet im Netz, gehoert aber nicht zu diesem Host (anderes Geraet?) - netz-einrichten.sh wuerde abbrechen"
  else ok "SERVER_IP $SERVER_IP ist frei - netz-einrichten.sh traegt sie zusaetzlich auf $UPLINK ein (SERVER_IP_ZUSATZ=ja)"; fi
else warn "SERVER_IP $SERVER_IP ist keine Adresse dieses Hosts"; fi
info "Zertifikat fuer: $(server_san)"

echo "== Bestehende Gaeste (werden nicht angefasst)"
qm list 2>/dev/null | sed 's/^/  /'
pct list 2>/dev/null | sed 's/^/  /'
info "Geschuetzt laut schulung.conf: ${GESCHUETZTE_IDS:-keine}"

echo "== IDs der Schulung"
pruefe_id() {
  local id=$1 was=$2
  if ! id_belegt "$id"; then ok "ID $id frei ($was)"
  elif ist_schulungs_ct "$id"; then ok "ID $id ist bereits Schulungs-Container ($was)"
  else warn "ID $id ist von einem FREMDEN Gast belegt ($was)"; fi
}
pruefe_id "$VORLAGE_ID" Vorlage
for n in $(seq 1 "$ANZAHL"); do pruefe_id "$(tn_id "$n")" "Teilnehmer $n"; done

echo "== Netz (Modus $NETZ_MODUS)"
if netz_direkt; then
  ip link show "$BRIDGE" >/dev/null 2>&1 && ok "Bridge $BRIDGE vorhanden (wird nur mitbenutzt)" || warn "Bridge $BRIDGE fehlt"
  ip -4 route show default | grep -q "via $GATEWAY " && ok "Gateway des Hosts ist $GATEWAY" || warn "Gateway des Hosts ist nicht $GATEWAY"
  info "Teilnehmer-Adressen $(tn_ip 1)-$(tn_ip "$ANZAHL")/$NETZ_MASKE, Vorlage $(vorlage_ip), Ports 8443/3306/8444/8445 je Container"
  info "Am Netz des Hosts wird sonst nichts geaendert (keine Bridge, kein NAT, keine Portweiterleitung)."
elif [ "${NETZ_VORHANDEN:-nein}" = "ja" ]; then
  ip -4 addr show "$BRIDGE" 2>/dev/null | grep -q "inet $GATEWAY/" && ok "Vorhandene Bridge $BRIDGE ($GATEWAY) wird mitbenutzt" || warn "Bridge $BRIDGE mit $GATEWAY fehlt"
  iptables -t nat -S POSTROUTING 2>/dev/null | grep -q -- "-s $NETZ_PREFIX.0/24 .*MASQUERADE" && ok "NAT fuer $NETZ_PREFIX.0/24 vorhanden" || warn "Keine NAT-Regel fuer $NETZ_PREFIX.0/24"
elif grep -q "^iface $BRIDGE " /etc/network/interfaces; then
  grep -qF "# $MARKER: internes Netz" /etc/network/interfaces && ok "Bridge $BRIDGE gehoert zur Schulung" || warn "Bridge $BRIDGE existiert schon und gehoert NICHT zur Schulung"
elif ip link show "$BRIDGE" >/dev/null 2>&1; then warn "Netzwerkgeraet $BRIDGE existiert schon (nicht in /etc/network/interfaces)"
else ok "Bridge $BRIDGE frei"; fi
ip link show "$UPLINK" >/dev/null 2>&1 && ok "Uplink $UPLINK vorhanden" || warn "Uplink $UPLINK fehlt"
if netz_direkt || [ "${NETZ_VORHANDEN:-nein}" = "ja" ]; then :
elif ip -4 addr show | grep -q "inet $NETZ_PREFIX\."; then
  ip -4 addr show "$BRIDGE" 2>/dev/null | grep -q "inet $GATEWAY/" && ok "Subnetz $NETZ_PREFIX.0/24 liegt auf $BRIDGE" || warn "Subnetz $NETZ_PREFIX.0/24 ist schon anderweitig vergeben"
else ok "Subnetz $NETZ_PREFIX.0/24 frei"; fi
info "Bridges: $(ip -br link show type bridge 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
info "Proxmox-Firewall (Datacenter): $(grep -s -m1 '^enable' /etc/pve/firewall/cluster.fw || echo 'nicht aktiviert')"

pruefe_ip() {
  local ip=$1 id=$2 was=$3
  if ip_belegt "$ip" "$id"; then warn "IP $ip ist schon einem anderen Gast zugeordnet ($was)"; return; fi
  if ip_antwortet "$ip"; then
    if ist_schulungs_ct "$id" && gast_laeuft "$id" "/etc/pve/lxc/$id.conf"; then ok "IP $ip gehoert dem laufenden Schulungs-Container $id ($was)"
    else warn "IP $ip antwortet im Netz - ein anderes Geraet benutzt sie ($was)"; fi
    return
  fi
  ok "IP $ip frei ($was)"
}
[ -n "${IP_ALT_IDS:-}" ] && info "Alt-Gaeste, deren IP ignoriert wird, solange sie aus sind: $IP_ALT_IDS"
pruefe_ip "$(vorlage_ip)" "$VORLAGE_ID" Vorlage
for n in $(seq 1 "$ANZAHL"); do pruefe_ip "$(tn_ip "$n")" "$(tn_id "$n")" "Teilnehmer $n"; done

echo "== Ports auf dem Host"
if netz_direkt; then info "Modus direkt: keine Ports auf dem Host noetig"; else
belegt=0
for n in $(seq 1 "$ANZAHL"); do
  ip=$(tn_ip "$n")
  for p in "$(tn_svws_port "$n")" "$(tn_db_port "$n")"; do
    port_belegt "$p" "$ip" && { warn "Port $p belegt (Teilnehmer $n)"; belegt=1; }
  done
done
[ $belegt -eq 0 ] && ok "Ports $(tn_svws_port 1)-$(tn_svws_port "$ANZAHL") und $(tn_db_port 1)-$(tn_db_port "$ANZAHL") frei"
fi

echo "== Ressourcen"
gesamt_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
frei_mb=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
bedarf_mb=$(( (ANZAHL + 1) * RAM_MB ))
info "RAM gesamt ${gesamt_mb} MB, verfuegbar ${frei_mb} MB, Obergrenze fuer $ANZAHL TN + Vorlage ${bedarf_mb} MB (tatsaechlich meist deutlich weniger)"
(( frei_mb < bedarf_mb )) && warn "Zu wenig freier RAM fuer alle $ANZAHL Teilnehmer gleichzeitig (Testlauf mit wenigen TN geht trotzdem)"
info "CPU-Threads: $(nproc)"
if pvesm status 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$STORAGE"; then
  ok "Speicher $STORAGE vorhanden"
  pvesm status 2>/dev/null | awk -v s="$STORAGE" 'NR==1 || $1==s' | sed 's/^/  /'
else warn "Speicher $STORAGE gibt es nicht. Vorhanden: $(pvesm status 2>/dev/null | awk 'NR>1 {print $1}' | tr '\n' ' ')"; fi

echo "== Internet (fuer den Bau der Vorlage)"
curl -s -o /dev/null --max-time 10 -I https://github.com && ok "github.com erreichbar" || warn "github.com nicht erreichbar"

echo
if [ $PROBLEME -eq 0 ]; then log "Keine Konflikte gefunden."; else log "$PROBLEME Punkt(e) mit ACHTUNG - vor dem Weitermachen klaeren."; fi
