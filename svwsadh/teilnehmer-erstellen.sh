#!/bin/bash
# Schritt 5: Legt die Teilnehmer-Container als verknuepfte Klone der Vorlage an.
# Aufruf: ./teilnehmer-erstellen.sh alle      oder  ./teilnehmer-erstellen.sh 3 7
source "$(dirname "$0")/lib.sh"
ist_schulungs_ct "$VORLAGE_ID" || fehler "Vorlage $VORLAGE_ID fehlt oder gehoert nicht zur Schulung."
ist_template "$VORLAGE_ID" || fehler "Vorlage $VORLAGE_ID ist noch kein Template (vorlage-abschliessen.sh)."
snippets_aktivieren
hookscript_schreiben
LISTE=$(tn_liste "${@:-alle}")
for n in $LISTE; do
  id=$(tn_id "$n")
  if ist_schulungs_ct "$id"; then log "Teilnehmer $n existiert bereits - uebersprungen"; continue; fi
  if id_belegt "$id"; then log "WARNUNG: ID $id ist von einem fremden Gast belegt - Teilnehmer $n uebersprungen"; continue; fi
  tn_anlegen "$n"
done
log "Fertig. SVWS braucht nach dem Start ca. 20 Sekunden. Uebersicht: ./status.sh"
