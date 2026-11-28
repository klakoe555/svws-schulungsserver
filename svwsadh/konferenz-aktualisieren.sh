#!/bin/bash
# Installiert oder aktualisiert die SVWS-Konferenzuebersicht in laufenden Teilnehmer-Containern,
# ohne die Vorlage neu zu bauen. Setzt auch die Portweiterleitung (Host-Port KONFERENZ_PORT_BASIS+n).
# Neue Version: wird vorher auf GitHub geprueft und dann in schulung.conf eingetragen.
# Aufruf: ./konferenz-aktualisieren.sh                 alle laufenden Teilnehmer, Version aus schulung.conf
#         ./konferenz-aktualisieren.sh 1.0.2           neue Version fuer alle laufenden Teilnehmer
#         ./konferenz-aktualisieren.sh 1.0.1 3 7       nur Teilnehmer 3 und 7
#         ./konferenz-aktualisieren.sh pruefen 1.0.2   nur pruefen, ob es die Version gibt
source "$(dirname "$0")/lib.sh"
url() { echo "https://github.com/SVWS-NRW/SVWS-Conference/releases/download/v$1/SVWS-Conference-$1-webserver.zip"; }
pruefen() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "Version bitte im Format 1.2.3 angeben."
  local code; code=$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 30 "$(url "$1")" || echo 000)
  [ "$code" = "200" ] || fehler "Konferenzuebersicht $1 nicht auf GitHub gefunden (HTTP $code): $(url "$1")"
  log "Konferenzuebersicht $1 ist verfuegbar."
}
if [ "${1:-}" = "pruefen" ]; then pruefen "${2:-}"; exit 0; fi

V=$KONFERENZ_VERSION
if [[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then V=$1; shift; fi
[ -n "$V" ] || fehler "Keine Version: KONFERENZ_VERSION in schulung.conf setzen oder Version angeben."
pruefen "$V"
if [ "$V" != "$KONFERENZ_VERSION" ]; then
  if grep -q '^KONFERENZ_VERSION=' "$SKRIPT_DIR/schulung.conf"; then
    sed -i -E "s/^KONFERENZ_VERSION=[0-9.]*/KONFERENZ_VERSION=$V/" "$SKRIPT_DIR/schulung.conf"
  else
    echo "KONFERENZ_VERSION=$V" >> "$SKRIPT_DIR/schulung.conf"
  fi
  log "schulung.conf: KONFERENZ_VERSION=$V (PC-Kopie von schulung.conf bitte ebenso anpassen)"
  KONFERENZ_VERSION=$V
fi

snippets_aktivieren
hookscript_schreiben
LISTE=$(tn_liste "${@:-alle}")
FEHLER=0
for n in $LISTE; do
  id=$(tn_id "$n")
  ist_schulungs_ct "$id" || continue
  if [ "$(pct status "$id" | awk '{print $2}')" != "running" ]; then
    log "Teilnehmer $n gestoppt - wird beim naechsten Anlegen/Aktualisieren versorgt."; continue
  fi
  konferenz_weiterleitung "$n"
  if [ "$(konferenz_version "$id")" = "$V" ]; then log "Teilnehmer $n: Version $V schon installiert."; continue; fi
  konferenz_installieren "$id" || { log "FEHLER bei Teilnehmer $n"; FEHLER=1; }
done
if ist_schulungs_ct "$VORLAGE_ID" && ist_template "$VORLAGE_ID"; then
  log "Hinweis: Die Vorlage $VORLAGE_ID (Template) enthaelt die Konferenzuebersicht erst nach dem naechsten Neubau."
  log "         Neue Teilnehmer bekommen sie trotzdem: teilnehmer-erstellen.sh installiert sie nach."
fi
log "Fertig. Adresse fuer Teilnehmer n: https://$SERVER_IP:$KONFERENZ_PORT_BASIS+n  (z. B. https://$SERVER_IP:$(tn_konf_port 1))"
exit $FEHLER
