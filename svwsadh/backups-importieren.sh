#!/bin/bash
# Schritt 3: Importiert alle SVWS-Backups (*.sqlite) aus dem Ordner ./backups in den Vorlage-Container.
# Schema-Name = Dateiname ohne Datum, z. B. gs_lindenhof_20261118_1934.sqlite -> gs_lindenhof
# Ein vorhandenes Schema gleichen Namens wird ersetzt.
# Dateien, die in backups/nicht-importieren.txt stehen (Auswahl in der Admin-Oberflaeche, Reiter Vorlage), werden uebersprungen.
source "$(dirname "$0")/lib.sh"
IP=$(vorlage_ip)
DIR="$SKRIPT_DIR/backups"
shopt -s nullglob
ALLE=("$DIR"/*.sqlite)
[ ${#ALLE[@]} -gt 0 ] || fehler "Keine .sqlite-Dateien in $DIR gefunden."
AUS="$DIR/nicht-importieren.txt"
DATEIEN=()
for f in "${ALLE[@]}"; do
  if [ -f "$AUS" ] && tr -d '\r' < "$AUS" | grep -qxF -- "$(basename "$f")"; then
    log "Uebersprungen (abgewaehlt): $(basename "$f")"
  else
    DATEIEN+=("$f")
  fi
done
[ ${#DATEIEN[@]} -gt 0 ] || fehler "Alle Backups sind abgewaehlt (backups/nicht-importieren.txt). Mindestens eines auswaehlen."
log "${#DATEIEN[@]} von ${#ALLE[@]} Backups werden importiert."
ist_schulungs_ct "$VORLAGE_ID" || fehler "Vorlage $VORLAGE_ID fehlt oder gehoert nicht zur Schulung."
ist_template "$VORLAGE_ID" && fehler "Die Vorlage ist schon abgeschlossen (Template). Fuer neue Datenbanken die Vorlage neu bauen."
warte_auf_svws "$IP"
FEHLER=0
for f in "${DATEIEN[@]}"; do
  schema=$(basename "$f" .sqlite | sed -E 's/_[0-9]{8}_[0-9]{4,6}$//' | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_\n' '_')
  log "Importiere $(basename "$f") -> Schema '$schema' ..."
  code=$(curl -sk --http1.1 --retry 2 --retry-all-errors -o /tmp/svws-import.txt -w '%{http_code}' --max-time 1800 \
    -u "root:$MARIADB_ROOT_PASSWORT" \
    -F "database=@$f" -F "schemaUsername=$SCHEMA_BENUTZER" -F "schemaUserPassword=$SCHEMA_PASSWORT" \
    "https://$IP:8443/api/schema/root/import/sqlite/$schema")
  if [ "$code" = "200" ] || [ "$code" = "204" ]; then
    log "  ok"
  else
    echo "  FEHLER (HTTP $code):"; head -c 2000 /tmp/svws-import.txt; echo
    FEHLER=1
  fi
done
log "Schemata im SVWS-Server:"
curl -sk -u "root:$MARIADB_ROOT_PASSWORT" "https://$IP:8443/api/schema/liste/svws" | python3 -c '
import json,sys
for s in json.load(sys.stdin): print("   ", s.get("name"), "- Revision", s.get("revision"), "- tainted" if s.get("isTainted") else "")'
[ $FEHLER -eq 0 ] || fehler "Mindestens ein Import ist fehlgeschlagen."
log "Weiter mit: ./vorlage-abschliessen.sh"
