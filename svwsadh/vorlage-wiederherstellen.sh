#!/bin/bash
# Stellt die Vorlage aus einer Sicherung wieder her (z. B. wenn ein Update schiefging).
# Geht nur, wenn KEINE Teilnehmer-Container existieren (die haengen als verknuepfte Klone an der Vorlage).
# Danach: ./teilnehmer-erstellen.sh alle
# Aufruf: ./vorlage-wiederherstellen.sh vzdump-lxc-9000-JJJJ_MM_TT-hh_mm_ss.tar.zst
source "$(dirname "$0")/lib.sh"
NAME=${1:-}
[[ "$NAME" =~ ^vzdump-lxc-${VORLAGE_ID}-[0-9_-]+\.tar\.zst$ ]] || fehler "Ungueltiger Dateiname: $NAME"
DATEI=/var/lib/vz/dump/$NAME
[ -f "$DATEI" ] || fehler "Sicherung $NAME nicht gefunden."
for n in $(seq 1 "$ANZAHL"); do
  id=$(tn_id "$n")
  ist_schulungs_ct "$id" && fehler "Teilnehmer-Container $id existiert noch. Erst alle Teilnehmer loeschen (oder 'Alles loeschen')."
done
if id_belegt "$VORLAGE_ID"; then
  ist_schulungs_ct "$VORLAGE_ID" || fehler "ID $VORLAGE_ID gehoert nicht zur Schulung - wird nicht ueberschrieben."
  log "Loesche die vorhandene Vorlage $VORLAGE_ID ..."
  pct stop "$VORLAGE_ID" >/dev/null 2>&1 || true
  pct destroy "$VORLAGE_ID" --purge 1 >/dev/null
fi
log "Stelle $NAME als Container $VORLAGE_ID wieder her (Speicher $STORAGE) ..."
pct restore "$VORLAGE_ID" "$DATEI" --storage "$STORAGE" 2>&1 | grep -vE '^ *[0-9]+%|^Progress' || true
ist_schulungs_ct "$VORLAGE_ID" || fehler "Wiederherstellung fehlgeschlagen."
ist_template "$VORLAGE_ID" || log "HINWEIS: Die Sicherung war noch kein Template. Weiter mit backups-importieren.sh / vorlage-abschliessen.sh."
v=$(pct config "$VORLAGE_ID" | sed -n 's/^description: .*SVWS \([0-9.]*\)).*/\1/p' | head -1)
if [ -n "$v" ] && [ "$v" != "$SVWS_VERSION" ]; then
  sed -i -E "s/^SVWS_VERSION=[0-9.]+/SVWS_VERSION=$v/" "$SKRIPT_DIR/schulung.conf"
  log "SVWS_VERSION in schulung.conf auf $v zurueckgesetzt."
  log "WICHTIG: Die Kopie von schulung.conf auf dem PC ebenfalls auf SVWS_VERSION=$v aendern."
fi
log "Fertig. Weiter mit: Teilnehmer anlegen (./teilnehmer-erstellen.sh alle)"
