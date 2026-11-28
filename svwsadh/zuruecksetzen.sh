#!/bin/bash
# Setzt Teilnehmer-Container auf den Ausgangszustand der Vorlage zurueck
# (Container loeschen und neu aus der Vorlage klonen - alle Aenderungen gehen verloren).
# Aufruf: ./zuruecksetzen.sh alle        oder  ./zuruecksetzen.sh 4 12
#         ./zuruecksetzen.sh alle -y     (ohne Rueckfrage)
source "$(dirname "$0")/lib.sh"
JA=0; ARGS=()
for a in "$@"; do [ "$a" = "-y" ] && JA=1 || ARGS+=("$a"); done
LISTE=$(tn_liste "${ARGS[@]}")
ist_schulungs_ct "$VORLAGE_ID" || fehler "Vorlage $VORLAGE_ID fehlt oder gehoert nicht zur Schulung."
ist_template "$VORLAGE_ID" || fehler "Vorlage $VORLAGE_ID ist noch kein Template."
if [ $JA -eq 0 ]; then
  echo "Zuruecksetzen von Teilnehmer: $(echo $LISTE)"
  echo "Alle Aenderungen in diesen Containern gehen verloren."
  read -r -p "Fortfahren? (j/N) " antwort
  [ "$antwort" = "j" ] || [ "$antwort" = "J" ] || { echo "Abgebrochen."; exit 0; }
fi
snippets_aktivieren
hookscript_schreiben
for n in $LISTE; do
  log "Setze Teilnehmer $n zurueck ..."
  if tn_loeschen "$n"; then tn_anlegen "$n"; else log "Teilnehmer $n uebersprungen."; fi
done
log "Fertig. SVWS braucht nach dem Start ca. 20 Sekunden. Uebersicht: ./status.sh"
