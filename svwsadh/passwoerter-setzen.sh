#!/bin/bash
# Setzt die root-Passwoerter aus schulung.conf in laufenden Teilnehmer-Containern:
#   CT_ROOT_PASSWORT       Linux-Benutzer root
#   MARIADB_ROOT_PASSWORT  MariaDB-Benutzer root (Anmeldung "root" im SVWS-Admin-Client)
# Aufruf: ./passwoerter-setzen.sh <Nummern...|alle>
# Fasst nur Container mit dem Vermerk aus schulung.conf an (MARKER), geschuetzte IDs nie.
# Hatten die Container bisher ein anderes MariaDB-root-Passwort, dieses vorher als
# MARIADB_ROOT_PASSWORT_ALT in schulung.conf eintragen.
source "$(dirname "$0")/lib.sh"
[ $# -gt 0 ] || fehler "Teilnehmer fehlen: ./passwoerter-setzen.sh 1 2 3  oder  ./passwoerter-setzen.sh alle"
LISTE=$(tn_liste "$@")
FEHLER=0
for n in $LISTE; do
  id=$(tn_id "$n")
  if ! id_belegt "$id"; then log "Teilnehmer $n: Container $id gibt es nicht - uebersprungen."; continue; fi
  if ! ist_schulungs_ct "$id"; then log "WARNUNG: ID $id gehoert nicht zur Schulung - wird NICHT angefasst."; FEHLER=1; continue; fi
  if [ "$(pct status "$id" 2>/dev/null | awk '{print $2}')" != "running" ]; then
    log "Teilnehmer $n: Container $id laeuft nicht - uebersprungen (erst starten)."; FEHLER=1; continue
  fi
  root_passwoerter_setzen "$id" || FEHLER=1
done
[ $FEHLER -eq 0 ] || fehler "Nicht bei allen Teilnehmern gesetzt (siehe oben)."
log "Fertig. SVWS-Admin-Client: Benutzer root, Passwort wie MARIADB_ROOT_PASSWORT in schulung.conf."
