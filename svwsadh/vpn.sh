#!/bin/bash
# Fernzugang per VPN (WireGuard) fuer die Moderation und die Teilnehmer.
# Ein kleiner Container (VPN_ID, Adresse VPN_IP) nimmt die VPN-Verbindungen an. Im IServ/Router der Schule
# muss nur EINE Weiterleitung eingetragen werden:  UDP VPN_PORT (oeffentlich)  ->  VPN_IP:VPN_PORT
# Danach erreicht
#   - der Zugang "admin" alles: Proxmox (8006), Admin-Oberflaeche (8450), Startseite, alle Teilnehmer-Container
#   - der Zugang "tlnNN" nur die Startseite (Port 80) und seinen eigenen Container (SVWS, Datenbank, Konferenz, WeNoM)
# Die Konfigurationsdateien fuer die WireGuard-App liegen danach in  vpn/admin.conf, vpn/tln01.conf ...
# (Admin-Oberflaeche, Reiter Server: Download je Teilnehmer zusammen mit den Verbindungsdateien).
#
# Aufruf:
#   ./vpn.sh einrichten        Container anlegen (falls noetig) und WireGuard einrichten/aktualisieren
#   ./vpn.sh status            Zugaenge und letzte Verbindung anzeigen
#   ./vpn.sh neu <name ...>    neuen Schluessel fuer Zugaenge (z. B. tln07 admin, alle-tln) - alte Datei wird ungueltig
#   ./vpn.sh gueltig JJJJ-MM-TT  Teilnehmer-Zugaenge gelten bis einschliesslich diesem Tag (admin immer)
#   ./vpn.sh gueltig aus       Teilnehmer-Zugaenge ohne Ablauf
#   ./vpn.sh entfernen         VPN-Container loeschen (nur mit Vermerk $MARKER)
source "$(dirname "$0")/lib.sh"

VPN_ID=${VPN_ID:-}
VPN_IP=${VPN_IP:-}
VPN_PORT=${VPN_PORT:-51820}
VPN_NETZ=${VPN_NETZ:-10.250.250}
VPN_ANZAHL=${VPN_ANZAHL:-$ANZAHL}
VPN_ENDPOINT=${VPN_ENDPOINT:-$SERVER_DNS}
VPN_DIR="$SKRIPT_DIR/vpn"
# Ablaufdatum der Teilnehmer-Zugaenge (Admin-Oberflaeche oder ./vpn.sh gueltig): vpn/gueltig_bis
VPN_GUELTIG_BIS=""
[ -s "$VPN_DIR/gueltig_bis" ] && VPN_GUELTIG_BIS=$(tr -d ' \r\n' < "$VPN_DIR/gueltig_bis")
AKTION=${1:-status}; shift || true

[ -n "$VPN_ID" ] && [ -n "$VPN_IP" ] || fehler "VPN_ID und VPN_IP fehlen in schulung.conf (Abschnitt Fernzugang)."
[ -n "$VPN_ENDPOINT" ] || fehler "VPN_ENDPOINT fehlt in schulung.conf (oeffentlicher Name oder Adresse der Schule)."
[[ "$VPN_NETZ" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "VPN_NETZ ungueltig: $VPN_NETZ (drei Zahlen, z. B. 10.250.250)"
(( VPN_ANZAHL >= 1 && VPN_ANZAHL <= 20 )) || fehler "VPN_ANZAHL muss 1..20 sein."
id_geschuetzt "$VPN_ID" && fehler "VPN_ID $VPN_ID steht in GESCHUETZTE_IDS."

vpn_ct_ok() { ct_existiert "$VPN_ID" && ist_schulungs_ct "$VPN_ID"; }

# Ziele fuer die Firewall und die AllowedIPs der Clients (aus den Teilnehmer-Adressen dieser Schulung)
ziele() {
  local n ports erlaubt="" ip
  TN_ZIELE=""
  for n in $(seq 1 "$VPN_ANZAHL"); do
    ports="$(tn_svws_port "$n"),$(tn_db_port "$n")"
    [ -n "${KONFERENZ_VERSION:-}" ] && ports+=",$(tn_konf_port "$n")"
    [ "${WENOM:-nein}" = "ja" ] && ports+=",$(tn_wenom_port "$n")"
    TN_ZIELE+="$n $(tn_adresse "$n") $ports"$'\n'
  done
  STARTSEITE_IPS="$SERVER_IP"
  for ip in ${SERVER_WEITERE_IPS//,/ }; do STARTSEITE_IPS+=" $ip"; done
  for ip in $STARTSEITE_IPS $(for n in $(seq 1 "$VPN_ANZAHL"); do tn_adresse "$n"; done); do
    # die Endpoint-Adresse selbst darf nicht in den Tunnel (sonst laeuft WireGuard in sich selbst, z. B. im Heimnetz-Test)
    [ "$ip" = "$VPN_ENDPOINT" ] && continue
    [[ " $erlaubt " == *" $ip/32 "* ]] || erlaubt+=" $ip/32"
  done
  VPN_ERLAUBT_IPS=$(echo $erlaubt | sed 's/ /, /g')
}

container_anlegen() {
  if id_belegt "$VPN_ID"; then
    vpn_ct_ok || fehler "ID $VPN_ID ist von einem anderen Gast belegt. VPN_ID in schulung.conf aendern."
    return 0
  fi
  ip_frei_oder_fehler "$VPN_IP" "$VPN_ID" "VPN-Container"
  log "Suche Container-Vorlage '$CT_VORLAGE_MUSTER' ..."
  pveam update >/dev/null || log "WARNUNG: pveam update meldet Fehler - nehme die vorhandene Liste"
  local arch template
  arch=$(dpkg --print-architecture)
  template=$(pveam available --section system | awk '{print $2}' | grep -E "^${CT_VORLAGE_MUSTER}_.*_${arch}\.tar\.(zst|xz|gz)$" | sort -V | tail -1)
  [ -n "$template" ] || fehler "Keine Container-Vorlage '$CT_VORLAGE_MUSTER' gefunden."
  pveam list "$VORLAGEN_SPEICHER" | grep -q "$template" || pveam download "$VORLAGEN_SPEICHER" "$template" >/dev/null
  log "Lege VPN-Container $VPN_ID an (IP $VPN_IP, 256 MB RAM)"
  pct create "$VPN_ID" "$VORLAGEN_SPEICHER:vztmpl/$template" \
    --hostname vpn --cores 1 --memory 256 --swap 256 --rootfs "$STORAGE:2" \
    --net0 "name=eth0,bridge=$BRIDGE,ip=$VPN_IP/$NETZ_MASKE,gw=$GATEWAY" --nameserver "$DNS" \
    --unprivileged 1 --features nesting=1 --timezone Europe/Berlin --onboot 1 \
    --password "$CT_ROOT_PASSWORT" \
    --description "$MARKER VPN (WireGuard, Port $VPN_PORT/udp)" >/dev/null
}

einrichten() {
  # WireGuard steckt im Proxmox-Kernel; das Modul muss auf dem Host geladen sein
  if ! lsmod | grep -q '^wireguard'; then
    modprobe wireguard || fehler "Kernelmodul wireguard laesst sich nicht laden."
  fi
  [ -f /etc/modules-load.d/svws-vpn.conf ] || echo wireguard > /etc/modules-load.d/svws-vpn.conf
  container_anlegen
  if [ "$(pct status "$VPN_ID" | awk '{print $2}')" != "running" ]; then
    ip_frei_oder_fehler "$VPN_IP" "$VPN_ID" "VPN-Container"
    pct start "$VPN_ID"
  fi
  warte_auf_netz "$VPN_ID"
  ziele
  local tmp; tmp=$(mktemp -d)
  {
    printf 'VPN_NETZ=%q\nVPN_PORT=%q\nVPN_ENDPOINT=%q\nVPN_ANZAHL=%q\n' "$VPN_NETZ" "$VPN_PORT" "$VPN_ENDPOINT" "$VPN_ANZAHL"
    printf 'VPN_ERLAUBT_IPS=%q\nSTARTSEITE_IPS=%q\nTN_ZIELE=%q\n' "$VPN_ERLAUBT_IPS" "$STARTSEITE_IPS" "$TN_ZIELE"
    printf 'VPN_GUELTIG_BIS=%q\n' "$VPN_GUELTIG_BIS"
  } > "$tmp/vpn.env"
  pct push "$VPN_ID" "$SKRIPT_DIR/vpn-ct.sh" /root/vpn-ct.sh
  pct push "$VPN_ID" "$tmp/vpn.env" /root/vpn.env
  rm -rf "$tmp"
  log "Richte WireGuard im Container ein ..."
  gast "$VPN_ID" "bash /root/vpn-ct.sh /root/vpn.env"
  dateien_holen
  if [ -n "$VPN_GUELTIG_BIS" ]; then
    log "Teilnehmer-Zugaenge gelten bis einschliesslich $(date -d "$VPN_GUELTIG_BIS" +%d.%m.%Y) (Admin-Zugang unbegrenzt)."
  else
    log "Teilnehmer-Zugaenge ohne Ablaufdatum."
  fi
  log "Fertig. Im IServ/Router der Schule muss eingetragen sein:  UDP $VPN_PORT  ->  $VPN_IP:$VPN_PORT"
  log "Teilnehmer verbinden sich mit $VPN_ENDPOINT:$VPN_PORT (Dateien: $VPN_DIR, Admin-Oberflaeche Reiter Server)."
}

# Client-Dateien auf den Host holen (fuer die Admin-Oberflaeche)
dateien_holen() {
  local name n
  mkdir -p "$VPN_DIR"; chmod 700 "$VPN_DIR"
  rm -f "$VPN_DIR"/*.conf
  for name in admin $(for n in $(seq 1 "$VPN_ANZAHL"); do printf 'tln%02d ' "$n"; done); do
    pct pull "$VPN_ID" "/etc/wireguard/clients/$name.conf" "$VPN_DIR/$name.conf"
    chmod 600 "$VPN_DIR/$name.conf"
  done
  date '+%d.%m.%Y %H:%M' > "$VPN_DIR/stand"
  log "$(ls "$VPN_DIR"/*.conf | wc -l) Konfigurationsdateien in $VPN_DIR"
}

case "$AKTION" in
  einrichten)
    einrichten
    ;;
  status)
    vpn_ct_ok || { log "Kein VPN-Container ($VPN_ID) vorhanden. Einrichten mit: ./vpn.sh einrichten"; exit 0; }
    log "VPN-Container $VPN_ID ($VPN_IP): $(pct status "$VPN_ID" | awk '{print $2}'), oeffentlich $VPN_ENDPOINT:$VPN_PORT/udp"
    if [ -z "$VPN_GUELTIG_BIS" ]; then log "Teilnehmer-Zugaenge: ohne Ablaufdatum"
    elif [[ "$(date +%F)" > "$VPN_GUELTIG_BIS" ]]; then log "Teilnehmer-Zugaenge: ABGELAUFEN seit $(date -d "$VPN_GUELTIG_BIS + 1 day" +%d.%m.%Y)"
    else log "Teilnehmer-Zugaenge: gueltig bis einschliesslich $(date -d "$VPN_GUELTIG_BIS" +%d.%m.%Y)"; fi
    gast "$VPN_ID" '
      declare -A NAME
      for f in /etc/wireguard/peers/*.key; do NAME[$(wg pubkey < "$f")]=$(basename "$f" .key); done
      jetzt=$(date +%s)
      wg show wg0 latest-handshakes 2>/dev/null | sort -k1 | while read -r pub t; do
        n=${NAME[$pub]:-?}
        if [ "$t" = 0 ]; then z="noch nie verbunden"
        else s=$(( jetzt - t )); if (( s < 180 )); then z="VERBUNDEN (vor ${s} s)"; else z="zuletzt $(date -d @$t "+%d.%m. %H:%M")"; fi; fi
        printf "  %-7s %s\n" "$n" "$z"
      done | sort' || fehler "WireGuard laeuft nicht im Container."
    ;;
  neu)
    vpn_ct_ok || fehler "Kein VPN-Container vorhanden."
    [ $# -gt 0 ] || fehler "Welche Zugaenge? z. B.: ./vpn.sh neu tln07"
    for name in "$@"; do
      if [ "$name" = "alle-tln" ]; then
        gast "$VPN_ID" "rm -f /etc/wireguard/peers/tln*.key"
        log "Alle Teilnehmer-Zugaenge bekommen neue Schluessel - die alten Dateien funktionieren nicht mehr."
        continue
      fi
      [[ "$name" =~ ^(admin|tln[0-9]{2})$ ]] || fehler "Unbekannter Zugang: $name (admin, tln01 ..., alle-tln)"
      gast "$VPN_ID" "rm -f /etc/wireguard/peers/$name.key"
      log "Zugang $name bekommt einen neuen Schluessel - die alte Datei funktioniert nicht mehr."
    done
    einrichten
    ;;
  gueltig)
    d=${1:-}
    mkdir -p "$VPN_DIR"; chmod 700 "$VPN_DIR"
    if [ "$d" = "aus" ]; then
      rm -f "$VPN_DIR/gueltig_bis"; VPN_GUELTIG_BIS=""
    else
      [[ "$d" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && date -d "$d" >/dev/null 2>&1 || fehler "Datum bitte als JJJJ-MM-TT angeben (oder: aus)."
      echo "$d" > "$VPN_DIR/gueltig_bis"; VPN_GUELTIG_BIS=$d
    fi
    if vpn_ct_ok; then einrichten; else log "Gespeichert. Wirkt beim naechsten ./vpn.sh einrichten."; fi
    ;;
  entfernen)
    vpn_ct_ok || { log "Kein VPN-Container ($VPN_ID) mit Vermerk $MARKER vorhanden."; exit 0; }
    pct stop "$VPN_ID" >/dev/null 2>&1 || true
    pct destroy "$VPN_ID" --purge >/dev/null
    rm -rf "$VPN_DIR"
    log "VPN-Container $VPN_ID geloescht. Die Weiterleitung im IServ kann entfernt werden."
    ;;
  *)
    fehler "Aufruf: $0 einrichten | status | neu <name ...|alle-tln> | gueltig JJJJ-MM-TT|aus | entfernen"
    ;;
esac
