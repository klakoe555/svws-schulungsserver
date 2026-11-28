#!/bin/bash
# Installiert oder aktualisiert WeNoM (Version = SVWS_VERSION aus schulung.conf) in laufenden
# Teilnehmer-Containern, ohne die Vorlage neu zu bauen. Setzt auch die Portweiterleitung
# (Host-Port WENOM_PORT_BASIS+n). Die WeNoM-Datenbank im Container bleibt erhalten.
# Bei einem SVWS-Update (vorlage-aktualisieren.sh) wird WeNoM automatisch mit erneuert.
# Aufruf: ./wenom-aktualisieren.sh            alle laufenden Teilnehmer
#         ./wenom-aktualisieren.sh 3 7        nur Teilnehmer 3 und 7
source "$(dirname "$0")/lib.sh"
[ "$WENOM" = "ja" ] || fehler "WENOM=ja in schulung.conf setzen."
URL="https://github.com/SVWS-NRW/SVWS-Server/releases/download/v$SVWS_VERSION/WeNoM-$SVWS_VERSION.zip"
code=$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 30 "$URL" || echo 000)
[ "$code" = "200" ] || fehler "WeNoM $SVWS_VERSION nicht auf GitHub gefunden (HTTP $code): $URL"
log "WeNoM $SVWS_VERSION ist verfuegbar."
snippets_aktivieren
hookscript_schreiben
LISTE=$(tn_liste "${@:-alle}")
FEHLER=0
for n in $LISTE; do
  id=$(tn_id "$n")
  ist_schulungs_ct "$id" || continue
  if [ "$(pct status "$id" | awk '{print $2}')" != "running" ]; then
    log "Teilnehmer $n gestoppt - uebersprungen."; continue
  fi
  wenom_weiterleitung "$n"
  if [ "$(wenom_version "$id")" = "$SVWS_VERSION" ]; then log "Teilnehmer $n: WeNoM $SVWS_VERSION schon installiert."; continue; fi
  wenom_installieren "$id" || { log "FEHLER bei Teilnehmer $n"; FEHLER=1; }
done
log "Fertig. Adresse fuer Teilnehmer n: https://$SERVER_IP:$WENOM_PORT_BASIS+n  (z. B. https://$SERVER_IP:$(tn_wenom_port 1))"
exit $FEHLER
