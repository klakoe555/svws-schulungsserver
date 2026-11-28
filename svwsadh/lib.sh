#!/bin/bash
# Gemeinsame Hilfsfunktionen der Schulungsskripte (Container-Variante, LXC)
set -euo pipefail
SKRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCHULUNG_CONF:-$SKRIPT_DIR/schulung.conf}"

SNIPPET_DIR=/var/lib/vz/snippets
SNIPPET_STORAGE=local

log() { echo "[$(date +%H:%M:%S)] $*"; }
fehler() { echo "FEHLER: $*" >&2; exit 1; }

# Platzhalter aus dem Repository (@@...@@) muessen durch install.sh ersetzt sein
for _v in CT_ROOT_PASSWORT MARIADB_ROOT_PASSWORT KEYSTORE_PASSWORT DNS; do
  if [[ "${!_v:-}" == *@@* ]]; then fehler "$_v in schulung.conf ist noch ein Platzhalter - bitte install.sh ausfuehren (siehe README)."; fi
done
unset _v

# Teilnehmernummer (1..ANZAHL) -> Container-ID, IP, Ports, Name
tn_id()   { echo $(( ERSTE_ID + $1 - 1 )); }
tn_ip()   { echo "$NETZ_PREFIX.$(( 100 + $1 ))"; }
tn_name() { printf '%s%02d' "$NAME_PREFIX" "$1"; }
tn_svws_port() { echo $(( SVWS_PORT_BASIS + $1 )); }
tn_db_port()   { echo $(( DB_PORT_BASIS + $1 )); }
# Konferenzuebersicht (SVWS-Conference): Host-Port KONFERENZ_PORT_BASIS+n -> Container:8444
KONFERENZ_VERSION=${KONFERENZ_VERSION:-}
KONFERENZ_PORT_BASIS=${KONFERENZ_PORT_BASIS:-8500}
tn_konf_port() { echo $(( KONFERENZ_PORT_BASIS + $1 )); }
# WeNoM (Web-Noten-Manager, Version = SVWS_VERSION): Host-Port WENOM_PORT_BASIS+n -> Container:8445
WENOM=${WENOM:-nein}
WENOM_PORT_BASIS=${WENOM_PORT_BASIS:-8600}
tn_wenom_port() { echo $(( WENOM_PORT_BASIS + $1 )); }
vorlage_ip() { echo "$NETZ_PREFIX.200"; }

ct_existiert() { pct status "$1" >/dev/null 2>&1; }
ist_template() { pct config "$1" 2>/dev/null | grep -q '^template: 1'; }

# --- Schutz bestehender Gaeste -------------------------------------------
MARKER=${MARKER:-SVWS-Schulung}
GESCHUETZTE_IDS=${GESCHUETZTE_IDS:-}

id_geschuetzt() { [[ " $GESCHUETZTE_IDS " == *" $1 "* ]]; }

# Ist die ID im Cluster schon vergeben (VM oder Container, auf irgendeinem Knoten)?
id_belegt() {
  compgen -G "/etc/pve/nodes/*/qemu-server/$1.conf" >/dev/null || compgen -G "/etc/pve/nodes/*/lxc/$1.conf" >/dev/null
}

# Ist die ID ein Container dieser Schulung? (lokaler Container, nicht geschuetzt, Vermerk in der Beschreibung)
ist_schulungs_ct() {
  local id=$1
  id_geschuetzt "$id" && return 1
  [ -f "/etc/pve/lxc/$id.conf" ] || return 1
  pct config "$id" 2>/dev/null | grep -q "^description: .*$MARKER"
}

# Beim Laden: keine Schulungs-ID darf auf einer geschuetzten ID liegen
konfig_pruefen() {
  local n id
  id_geschuetzt "$VORLAGE_ID" && fehler "VORLAGE_ID $VORLAGE_ID steht in GESCHUETZTE_IDS - schulung.conf korrigieren."
  for n in $(seq 1 "$ANZAHL"); do
    id=$(tn_id "$n")
    id_geschuetzt "$id" && fehler "Teilnehmer $n haette ID $id - die steht in GESCHUETZTE_IDS. ERSTE_ID/ANZAHL in schulung.conf aendern."
    [ "$id" = "$VORLAGE_ID" ] && fehler "Teilnehmer $n haette die ID der Vorlage ($VORLAGE_ID)."
  done
  return 0
}
konfig_pruefen

# Ist ein TCP-Port auf dem Host schon belegt (lauschender Dienst oder fremde Weiterleitung)?
# $1 = Port, $2 = Ziel-IP, die fuer diesen Port erlaubt ist
port_belegt() {
  local port=$1 ziel=$2
  ss -Hltn "sport = :$port" 2>/dev/null | grep -q . && return 0
  iptables -t nat -S PREROUTING 2>/dev/null | grep -- "--dport $port " | grep -vq -- "--to-destination $ziel:" && return 0
  return 1
}

# Ist die IP schon einem anderen Gast zugeordnet? $1 = IP, $2 = eigene ID (wird ignoriert)
ip_belegt() {
  local ip=$1 eigene=${2:-} f id
  for f in /etc/pve/nodes/*/lxc/*.conf /etc/pve/nodes/*/qemu-server/*.conf; do
    [ -f "$f" ] || continue
    id=$(basename "$f" .conf); [ "$id" = "$eigene" ] && continue
    grep -qE "(^net[0-9]+:.*|^ipconfig[0-9]+: )ip=$ip/" "$f" && return 0
  done
  return 1
}

ports_pruefen() {
  local n=$1 ip; ip=$(tn_ip "$n")
  port_belegt "$(tn_svws_port "$n")" "$ip" && fehler "Host-Port $(tn_svws_port "$n") ist schon belegt (Teilnehmer $n). SVWS_PORT_BASIS aendern."
  port_belegt "$(tn_db_port "$n")" "$ip" && fehler "Host-Port $(tn_db_port "$n") ist schon belegt (Teilnehmer $n). DB_PORT_BASIS aendern."
  if [ -n "$KONFERENZ_VERSION" ]; then
    port_belegt "$(tn_konf_port "$n")" "$ip" && fehler "Host-Port $(tn_konf_port "$n") ist schon belegt (Teilnehmer $n). KONFERENZ_PORT_BASIS aendern."
  fi
  if [ "$WENOM" = "ja" ]; then
    port_belegt "$(tn_wenom_port "$n")" "$ip" && fehler "Host-Port $(tn_wenom_port "$n") ist schon belegt (Teilnehmer $n). WENOM_PORT_BASIS aendern."
  fi
  return 0
}

# Speicher "local" muss Snippets (Hookscript) aufnehmen koennen
snippets_aktivieren() {
  local inhalt
  inhalt=$(pvesh get /storage/$SNIPPET_STORAGE --output-format json | sed -n 's/.*"content":"\([^"]*\)".*/\1/p')
  if [[ ",$inhalt," != *",snippets,"* ]]; then
    log "Aktiviere Snippets auf Speicher '$SNIPPET_STORAGE'"
    pvesm set "$SNIPPET_STORAGE" --content "$inhalt,snippets"
  fi
  mkdir -p "$SNIPPET_DIR"
}

# Befehl im Container ausfuehren
gast() {
  local id=$1; shift
  pct exec "$id" -- env DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 LC_ALL=C.UTF-8 bash -c "$*"
}

warte_auf_netz() {
  local id=$1 max=${2:-120} i=0
  until gast "$id" "getent hosts github.com" >/dev/null 2>&1; do
    (( i += 2 )); (( i > max )) && fehler "Container $id hat keinen Internetzugang (NAT/DNS pruefen)"
    sleep 2
  done
}

warte_auf_svws() {
  local ip=$1 max=${2:-300} i=0
  until curl -sk -o /dev/null --max-time 5 "https://$ip:8443/status/alive"; do
    (( i += 5 )); (( i > max )) && fehler "SVWS-Server unter $ip antwortet nicht"
    sleep 5
  done
}

# Hookscript: setzt beim Start eines Teilnehmer-Containers die Portweiterleitungen auf dem Host
hookscript_schreiben() {
  cat > "$SNIPPET_DIR/svws-tn-hook.sh" <<HOOK
#!/bin/bash
# Proxmox-Hookscript der SVWS-Schulung (erzeugt von lib.sh)
VMID=\$1; PHASE=\$2
[ "\$PHASE" = "post-start" ] || exit 0
N=\$(( VMID - $ERSTE_ID + 1 ))
IP=$NETZ_PREFIX.\$(( 100 + N ))
regel() { iptables -w -t nat -C PREROUTING "\$@" 2>/dev/null || iptables -w -t nat -A PREROUTING "\$@"; }
regel -m addrtype --dst-type LOCAL -p tcp --dport \$(( $SVWS_PORT_BASIS + N )) -j DNAT --to-destination \$IP:8443
regel -m addrtype --dst-type LOCAL -p tcp --dport \$(( $DB_PORT_BASIS + N )) -j DNAT --to-destination \$IP:3306
regel -m addrtype --dst-type LOCAL -p tcp --dport \$(( $KONFERENZ_PORT_BASIS + N )) -j DNAT --to-destination \$IP:8444
regel -m addrtype --dst-type LOCAL -p tcp --dport \$(( $WENOM_PORT_BASIS + N )) -j DNAT --to-destination \$IP:8445
exit 0
HOOK
  chmod +x "$SNIPPET_DIR/svws-tn-hook.sh"
}

# Teilnehmer-Container n als verknuepften Klon der Vorlage anlegen und starten
tn_anlegen() {
  local n=$1 id ip name
  id=$(tn_id "$n"); ip=$(tn_ip "$n"); name=$(tn_name "$n")
  id_belegt "$id" && fehler "ID $id ist bereits vergeben - Teilnehmer $n wird nicht angelegt."
  ip_belegt "$ip" "$id" && fehler "IP $ip ist schon einem anderen Gast zugeordnet - Teilnehmer $n wird nicht angelegt."
  ports_pruefen "$n"
  log "Teilnehmer $n: Container $id ($name), IP $ip, SVWS-Port $(tn_svws_port "$n"), DB-Port $(tn_db_port "$n")"
  pct clone "$VORLAGE_ID" "$id" --hostname "$name" --description "$MARKER Teilnehmer $n" >/dev/null
  pct set "$id" --net0 "name=eth0,bridge=$BRIDGE,ip=$ip/24,gw=$GATEWAY" \
    --onboot 1 --hookscript "$SNIPPET_STORAGE:snippets/svws-tn-hook.sh" >/dev/null
  pct start "$id"
  konferenz_sicherstellen "$id"
  wenom_sicherstellen "$id"
}

# --- Konferenzuebersicht (SVWS-Conference) ---------------------------------
# Installiert/aktualisiert die Konferenzuebersicht im laufenden Container $1 (Version KONFERENZ_VERSION)
konferenz_installieren() {
  local id=$1
  [ -n "$KONFERENZ_VERSION" ] || { log "KONFERENZ_VERSION leer - Konferenzuebersicht wird nicht installiert."; return 0; }
  log "Container $id: Konferenzuebersicht $KONFERENZ_VERSION installieren"
  pct push "$id" "$SKRIPT_DIR/konferenz-ct.sh" /root/konferenz-ct.sh --perms 700
  gast "$id" "bash /root/konferenz-ct.sh '$KONFERENZ_VERSION' '$KEYSTORE_PASSWORT' && rm -f /root/konferenz-ct.sh"
}
# Installierte Version im Container (leer = keine)
konferenz_version() { gast "$1" "cat /var/www/konferenz/VERSION 2>/dev/null" 2>/dev/null || true; }
# Nur installieren, wenn die Version im Container nicht passt (z. B. Klon einer aelteren Vorlage)
konferenz_sicherstellen() {
  local id=$1
  [ -n "$KONFERENZ_VERSION" ] || return 0
  [ "$(konferenz_version "$id")" = "$KONFERENZ_VERSION" ] && return 0
  ( warte_auf_netz "$id" ) || { log "WARNUNG: Container $id ohne Netz - Konferenzuebersicht nicht installiert"; return 0; }
  konferenz_installieren "$id" || log "WARNUNG: Konferenzuebersicht in Container $id nicht installiert (spaeter: ./konferenz-aktualisieren.sh)"
}
# Portweiterleitung fuer einen laufenden Teilnehmer sofort setzen (das Hookscript wirkt erst beim naechsten Start)
konferenz_weiterleitung() {
  local n=$1 ip port; ip=$(tn_ip "$n"); port=$(tn_konf_port "$n")
  iptables -w -t nat -C PREROUTING -m addrtype --dst-type LOCAL -p tcp --dport "$port" -j DNAT --to-destination "$ip:8444" 2>/dev/null ||
    iptables -w -t nat -A PREROUTING -m addrtype --dst-type LOCAL -p tcp --dport "$port" -j DNAT --to-destination "$ip:8444"
}

# --- WeNoM (Web-Noten-Manager, gleiche Version wie der SVWS-Server) ------------
wenom_installieren() {
  local id=$1
  [ "$WENOM" = "ja" ] || { log "WENOM=nein - WeNoM wird nicht installiert."; return 0; }
  log "Container $id: WeNoM $SVWS_VERSION installieren"
  pct push "$id" "$SKRIPT_DIR/wenom-ct.sh" /root/wenom-ct.sh --perms 700
  gast "$id" "bash /root/wenom-ct.sh '$SVWS_VERSION' '$KEYSTORE_PASSWORT' && rm -f /root/wenom-ct.sh"
}
wenom_version() { gast "$1" "cat /var/www/wenom/VERSION 2>/dev/null" 2>/dev/null || true; }
wenom_sicherstellen() {
  local id=$1
  [ "$WENOM" = "ja" ] || return 0
  [ "$(wenom_version "$id")" = "$SVWS_VERSION" ] && return 0
  ( warte_auf_netz "$id" ) || { log "WARNUNG: Container $id ohne Netz - WeNoM nicht installiert"; return 0; }
  wenom_installieren "$id" || log "WARNUNG: WeNoM in Container $id nicht installiert (spaeter: ./wenom-aktualisieren.sh)"
}
wenom_weiterleitung() {
  local n=$1 ip port; ip=$(tn_ip "$n"); port=$(tn_wenom_port "$n")
  iptables -w -t nat -C PREROUTING -m addrtype --dst-type LOCAL -p tcp --dport "$port" -j DNAT --to-destination "$ip:8445" 2>/dev/null ||
    iptables -w -t nat -A PREROUTING -m addrtype --dst-type LOCAL -p tcp --dport "$port" -j DNAT --to-destination "$ip:8445"
}

# Teilnehmer-Container n stoppen und loeschen - aber nur, wenn er zur Schulung gehoert.
# Rueckgabe 0 = geloescht oder war nicht da, 1 = fremder Gast, nicht angefasst.
tn_loeschen() {
  local id; id=$(tn_id "$1")
  id_belegt "$id" || return 0
  if ! ist_schulungs_ct "$id"; then
    log "WARNUNG: ID $id gehoert nicht zur Schulung (kein Container mit Vermerk '$MARKER' oder geschuetzt) - wird NICHT geloescht."
    return 1
  fi
  pct stop "$id" --skiplock 1 >/dev/null 2>&1 || true
  pct destroy "$id" --purge 1 >/dev/null
}

# Argument "alle" oder Liste von Nummern -> Nummernliste
tn_liste() {
  if [ "${1:-}" = "alle" ]; then seq 1 "$ANZAHL"; return; fi
  [ $# -gt 0 ] || fehler "Bitte Teilnehmernummer(n) oder 'alle' angeben."
  local n
  for n in "$@"; do
    [[ "$n" =~ ^[0-9]+$ ]] && (( n >= 1 && n <= ANZAHL )) || fehler "Ungueltige Teilnehmernummer: $n (1..$ANZAHL)"
    echo "$n"
  done
}
