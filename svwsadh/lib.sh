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

# --- Netz-Modus ----------------------------------------------------------
# nat    = eigene Bridge (BRIDGE) mit NAT, Teilnehmer erreichbar ueber SERVER_IP + Port (bisherige Variante)
# direkt = Container haengen direkt an der vorhandenen Bridge (BRIDGE, z. B. vmbr0) und haben eine eigene
#          Adresse im Schulnetz; Teilnehmer n erreichbar unter tn_ip(n) mit den Standard-Ports 8443/3306/8444/8445.
#          Am Host wird dabei nichts am Netz geaendert (keine Bridge, kein NAT, keine Portweiterleitung).
NETZ_MODUS=${NETZ_MODUS:-nat}
NETZ_MASKE=${NETZ_MASKE:-24}            # Praefixlaenge der Container-Adressen (direkt im Schulnetz z. B. 8)
TN_IP_BASIS=${TN_IP_BASIS:-100}         # Teilnehmer n -> NETZ_PREFIX.(TN_IP_BASIS + n)
VORLAGE_IP_ENDE=${VORLAGE_IP_ENDE:-200} # Vorlage -> NETZ_PREFIX.VORLAGE_IP_ENDE
IP_ALT_IDS=${IP_ALT_IDS:-}              # ausgeschaltete Alt-Gaeste, deren eingetragene IP ignoriert wird (nur solange sie NICHT laufen)
netz_direkt() { [ "$NETZ_MODUS" = "direkt" ]; }

# --- Adressen des Proxmox-Hosts ---------------------------------------------
SERVER_DNS=${SERVER_DNS:-}                  # voller DNS-Name des Hosts (zusaetzlich im Zertifikat)
SERVER_WEITERE_IPS=${SERVER_WEITERE_IPS:-}  # weitere Host-Adressen fuers Zertifikat (Komma-getrennt)
SERVER_IP_ZUSATZ=${SERVER_IP_ZUSATZ:-nein}  # ja = netz-einrichten.sh traegt SERVER_IP zusaetzlich auf UPLINK ein
ZUSATZ_IP_KENNUNG="# ${MARKER:-SVWS-Schulung}: zusaetzliche Adresse des Schulungsservers"
# Liegt SERVER_IP schon auf einer Schnittstelle dieses Hosts?
server_ip_vorhanden() { ip -4 -o addr show 2>/dev/null | awk '{split($4, a, "/"); print a[1]}' | grep -qx "$SERVER_IP"; }
# Subject Alternative Names fuers Zertifikat: Name, voller DNS-Name, SERVER_IP und weitere Host-Adressen
server_san() {
  local san="DNS:${SERVER_NAME},IP:${SERVER_IP}" x
  [ -n "$SERVER_DNS" ] && san+=",DNS:${SERVER_DNS}"
  for x in ${SERVER_WEITERE_IPS//,/ }; do [ "$x" != "$SERVER_IP" ] && san+=",IP:$x"; done
  echo "$san"
}

# Teilnehmernummer (1..ANZAHL) -> Container-ID, IP, Ports, Name
tn_id()   { echo $(( ERSTE_ID + $1 - 1 )); }
tn_ip()   { echo "$NETZ_PREFIX.$(( TN_IP_BASIS + $1 ))"; }
tn_name() { printf '%s%02d' "$NAME_PREFIX" "$1"; }
# Adresse, unter der die Teilnehmer-PCs Teilnehmer n erreichen (nat: Proxmox-Host, direkt: der Container selbst)
tn_adresse() { if netz_direkt; then tn_ip "$1"; else echo "$SERVER_IP"; fi; }
tn_svws_port() { if netz_direkt; then echo 8443; else echo $(( SVWS_PORT_BASIS + $1 )); fi; }
tn_db_port()   { if netz_direkt; then echo 3306; else echo $(( DB_PORT_BASIS + $1 )); fi; }
# Konferenzuebersicht (SVWS-Conference): Host-Port KONFERENZ_PORT_BASIS+n -> Container:8444
KONFERENZ_VERSION=${KONFERENZ_VERSION:-}
KONFERENZ_PORT_BASIS=${KONFERENZ_PORT_BASIS:-8500}
tn_konf_port() { if netz_direkt; then echo 8444; else echo $(( KONFERENZ_PORT_BASIS + $1 )); fi; }
# WeNoM (Web-Noten-Manager, Version = SVWS_VERSION): Host-Port WENOM_PORT_BASIS+n -> Container:8445
WENOM=${WENOM:-nein}
WENOM_PORT_BASIS=${WENOM_PORT_BASIS:-8600}
tn_wenom_port() { if netz_direkt; then echo 8445; else echo $(( WENOM_PORT_BASIS + $1 )); fi; }
vorlage_ip() { echo "$NETZ_PREFIX.$VORLAGE_IP_ENDE"; }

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
  case "$NETZ_MODUS" in nat|direkt) ;; *) fehler "NETZ_MODUS muss nat oder direkt sein (ist: $NETZ_MODUS).";; esac
  [[ "$NETZ_MASKE" =~ ^[0-9]+$ ]] && (( NETZ_MASKE >= 8 && NETZ_MASKE <= 30 )) || fehler "NETZ_MASKE ungueltig: $NETZ_MASKE"
  (( VORLAGE_IP_ENDE >= 1 && VORLAGE_IP_ENDE <= 254 )) || fehler "VORLAGE_IP_ENDE ungueltig: $VORLAGE_IP_ENDE"
  local letzte=$(( TN_IP_BASIS + ANZAHL ))
  (( TN_IP_BASIS >= 0 && letzte <= 254 )) || fehler "Teilnehmer-Adressen $NETZ_PREFIX.$(( TN_IP_BASIS + 1 ))-$letzte passen nicht ins Netz (TN_IP_BASIS/ANZAHL)."
  if (( VORLAGE_IP_ENDE > TN_IP_BASIS && VORLAGE_IP_ENDE <= letzte )); then
    fehler "Vorlage-Adresse $(vorlage_ip) liegt im Bereich der Teilnehmer ($(tn_ip 1)-$(tn_ip "$ANZAHL")). TN_IP_BASIS/ANZAHL/VORLAGE_IP_ENDE aendern."
  fi
  if netz_direkt; then
    for n in $(seq 1 "$ANZAHL"); do
      [ "$(tn_ip "$n")" = "$SERVER_IP" ] && fehler "Teilnehmer $n haette die Adresse des Proxmox-Hosts ($SERVER_IP)."
    done
    [ "$(vorlage_ip)" = "$SERVER_IP" ] && fehler "Die Vorlage haette die Adresse des Proxmox-Hosts ($SERVER_IP)."
  fi
  case "$SERVER_IP_ZUSATZ" in ja|nein) ;; *) fehler "SERVER_IP_ZUSATZ muss ja oder nein sein (ist: $SERVER_IP_ZUSATZ).";; esac
  [[ "$SERVER_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "SERVER_IP ungueltig: $SERVER_IP"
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
# Gaeste aus IP_ALT_IDS zaehlen nur, solange sie laufen (sie werden nicht mehr gestartet und spaeter geloescht).
ip_belegt() {
  local ip=$1 eigene=${2:-} f id
  for f in /etc/pve/nodes/*/lxc/*.conf /etc/pve/nodes/*/qemu-server/*.conf; do
    [ -f "$f" ] || continue
    id=$(basename "$f" .conf); [ "$id" = "$eigene" ] && continue
    grep -qE "(^net[0-9]+:.*|^ipconfig[0-9]+: )ip=$ip/" "$f" || continue
    if [[ " $IP_ALT_IDS " == *" $id "* ]] && ! gast_laeuft "$id" "$f"; then continue; fi
    return 0
  done
  return 1
}
# Laeuft der Gast $1 (Konfigurationsdatei $2)?
gast_laeuft() {
  local st
  case "$2" in
    */lxc/*) st=$(pct status "$1" 2>/dev/null | awk '{print $2}') ;;
    *)       st=$(qm status "$1" 2>/dev/null | awk '{print $2}') ;;
  esac
  [ "$st" = "running" ]
}
# Antwortet die IP im Netz (ein Geraet benutzt sie gerade)?
ip_antwortet() { ping -c 2 -W 1 -q "$1" >/dev/null 2>&1; }
# Vor dem Anlegen/Starten eines Containers mit Adresse $1: darf weder vergeben noch im Netz aktiv sein
ip_frei_oder_fehler() {
  local ip=$1 id=$2 was=$3
  ip_belegt "$ip" "$id" && fehler "IP $ip ist schon einem anderen Gast zugeordnet - $was wird nicht angelegt/gestartet."
  ip_antwortet "$ip" && fehler "IP $ip antwortet im Netz (ein anderes Geraet benutzt sie) - $was wird nicht angelegt/gestartet."
  return 0
}

ports_pruefen() {
  netz_direkt && return 0   # direkt: keine Ports auf dem Host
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
  netz_direkt && return 0   # direkt: kein Hookscript noetig, Speicher bleibt unveraendert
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
    (( i += 2 )); (( i > max )) && fehler "Container $id hat keinen Internetzugang ($(netz_direkt && echo "Gateway $GATEWAY, DNS $DNS, ggf. Freigabe im IServ" || echo "NAT/DNS") pruefen)"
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
  netz_direkt && return 0   # direkt: keine Portweiterleitungen
  cat > "$SNIPPET_DIR/svws-tn-hook.sh" <<HOOK
#!/bin/bash
# Proxmox-Hookscript der SVWS-Schulung (erzeugt von lib.sh)
VMID=\$1; PHASE=\$2
[ "\$PHASE" = "post-start" ] || exit 0
N=\$(( VMID - $ERSTE_ID + 1 ))
IP=$NETZ_PREFIX.\$(( $TN_IP_BASIS + N ))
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
  ip_frei_oder_fehler "$ip" "$id" "Teilnehmer $n"
  ports_pruefen "$n"
  log "Teilnehmer $n: Container $id ($name), IP $ip, SVWS $(tn_adresse "$n"):$(tn_svws_port "$n"), DB-Port $(tn_db_port "$n")"
  pct clone "$VORLAGE_ID" "$id" --hostname "$name" --description "$MARKER Teilnehmer $n" >/dev/null
  if netz_direkt; then
    pct set "$id" --net0 "name=eth0,bridge=$BRIDGE,ip=$ip/$NETZ_MASKE,gw=$GATEWAY" --onboot 1 >/dev/null
  else
    pct set "$id" --net0 "name=eth0,bridge=$BRIDGE,ip=$ip/$NETZ_MASKE,gw=$GATEWAY" \
      --onboot 1 --hookscript "$SNIPPET_STORAGE:snippets/svws-tn-hook.sh" >/dev/null
  fi
  pct start "$id"
  root_passwoerter_setzen "$id" || log "WARNUNG: root-Passwoerter in Container $id nicht gesetzt (spaeter: ./passwoerter-setzen.sh $n)"
  konferenz_sicherstellen "$id"
  wenom_sicherstellen "$id"
}

# --- root-Passwoerter (CT_ROOT_PASSWORT, MARIADB_ROOT_PASSWORT) im laufenden Container $1 setzen ----
# MariaDB-root wird mit dem neuen, dem bisherigen (MARIADB_ROOT_PASSWORT_ALT) oder per unix_socket angemeldet.
# root@localhost bekommt zusaetzlich unix_socket, damit spaetere Aenderungen ohne altes Passwort gehen.
root_passwoerter_setzen() {
  local id=$1 i=0 pw ok="" sql
  case "$CT_ROOT_PASSWORT$MARIADB_ROOT_PASSWORT" in *"'"*|*'"'*|*'\'*|*'$'*|*'`'*) fehler "Passwoerter in schulung.conf ohne ' \" \\ \$ \` eintragen.";; esac
  printf 'root:%s\n' "$CT_ROOT_PASSWORT" | pct exec "$id" -- chpasswd
  until gast "$id" "systemctl is-active --quiet mariadb"; do (( i += 2 )); (( i > 60 )) && return 1; sleep 2; done
  for pw in "" "$MARIADB_ROOT_PASSWORT" "${MARIADB_ROOT_PASSWORT_ALT:-}"; do
    if [ -z "$pw" ]; then gast "$id" "mariadb -uroot -e 'SELECT 1'" >/dev/null 2>&1 && { ok="sock"; break; }
    else gast "$id" "mariadb -uroot -p'$pw' -e 'SELECT 1'" >/dev/null 2>&1 && { ok="$pw"; break; }; fi
  done
  [ -n "$ok" ] || { log "Container $id: MariaDB-root laesst sich weder mit dem neuen noch mit MARIADB_ROOT_PASSWORT_ALT anmelden."; return 1; }
  sql="ALTER USER 'root'@'localhost' IDENTIFIED VIA mysql_native_password USING PASSWORD('$MARIADB_ROOT_PASSWORT') OR unix_socket; CREATE USER IF NOT EXISTS 'root'@'%' IDENTIFIED BY '$MARIADB_ROOT_PASSWORT'; ALTER USER 'root'@'%' IDENTIFIED BY '$MARIADB_ROOT_PASSWORT'; GRANT ALL PRIVILEGES ON *.* TO 'root'@'%' WITH GRANT OPTION; FLUSH PRIVILEGES;"
  if [ "$ok" = sock ]; then gast "$id" "mariadb -uroot -e \"$sql\""; else gast "$id" "mariadb -uroot -p'$ok' -e \"$sql\""; fi
  log "Container $id: root-Passwoerter gesetzt (Linux und MariaDB)."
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
  netz_direkt && return 0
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
  netz_direkt && return 0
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
