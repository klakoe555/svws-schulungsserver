#!/bin/bash
# Loescht ALLE Teilnehmer-Container und die Vorlage (z. B. vor dem Neubau mit neuen Datenbanken)
source "$(dirname "$0")/lib.sh"
echo "Es werden geloescht: Teilnehmer-Container $(tn_id 1)-$(tn_id "$ANZAHL") und die Vorlage $VORLAGE_ID,"
echo "aber nur Container mit dem Vermerk '$MARKER'. Geschuetzt: ${GESCHUETZTE_IDS:-keine}."
read -r -p "Zum Bestaetigen LOESCHEN eingeben: " antwort
[ "$antwort" = "LOESCHEN" ] || { echo "Abgebrochen."; exit 0; }
for n in $(seq 1 "$ANZAHL"); do tn_loeschen "$n" || true; done
if id_belegt "$VORLAGE_ID"; then
  if ist_schulungs_ct "$VORLAGE_ID"; then pct destroy "$VORLAGE_ID" --purge 1 >/dev/null
  else log "WARNUNG: ID $VORLAGE_ID gehoert nicht zur Schulung - wird NICHT geloescht."; fi
fi
log "Alles geloescht."
