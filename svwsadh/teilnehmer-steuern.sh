#!/bin/bash
# Einzelne Teilnehmer-Container steuern (wird auch von der Admin-Oberflaeche benutzt).
# Fasst nur Container mit dem Vermerk aus schulung.conf an (MARKER), geschuetzte IDs nie.
# Aufruf: ./teilnehmer-steuern.sh start|stop|neustart|loeschen|log  <Nummern...|alle>
#         ./teilnehmer-steuern.sh loeschen 3 -y     (ohne Rueckfrage)
source "$(dirname "$0")/lib.sh"
AKTION=${1:-}; shift || true
case "$AKTION" in start|stop|neustart|loeschen|log) ;; *) fehler "Aktion fehlt: start, stop, neustart, loeschen oder log";; esac
JA=0; ARGS=()
for a in "$@"; do [ "$a" = "-y" ] && JA=1 || ARGS+=("$a"); done
LISTE=$(tn_liste "${ARGS[@]}")

if [ "$AKTION" = "loeschen" ] && [ $JA -eq 0 ]; then
  echo "Loeschen von Teilnehmer: $(echo $LISTE) (Container und Daten gehen verloren)"
  read -r -p "Fortfahren? (j/N) " antwort
  [ "$antwort" = "j" ] || [ "$antwort" = "J" ] || { echo "Abgebrochen."; exit 0; }
fi

FEHLER=0
for n in $LISTE; do
  id=$(tn_id "$n")
  if ! id_belegt "$id"; then log "Teilnehmer $n: Container $id gibt es nicht - uebersprungen."; continue; fi
  if ! ist_schulungs_ct "$id"; then
    log "WARNUNG: ID $id gehoert nicht zur Schulung - wird NICHT angefasst."; FEHLER=1; continue
  fi
  st=$(pct status "$id" 2>/dev/null | awk '{print $2}')
  case "$AKTION" in
    start)
      if [ "$st" = "running" ]; then log "Teilnehmer $n laeuft bereits."
      else
        if netz_direkt && ip_antwortet "$(tn_ip "$n")"; then
          log "FEHLER: Adresse $(tn_ip "$n") antwortet im Netz - Teilnehmer $n wird nicht gestartet."; FEHLER=1; continue
        fi
        log "Starte Teilnehmer $n (Container $id) ..."; pct start "$id" || FEHLER=1
      fi ;;
    stop)
      if [ "$st" != "running" ]; then log "Teilnehmer $n ist bereits gestoppt."
      else log "Stoppe Teilnehmer $n (Container $id) ..."; pct shutdown "$id" --timeout 60 || pct stop "$id" || FEHLER=1; fi ;;
    neustart)
      log "Starte Teilnehmer $n (Container $id) neu ..."
      if [ "$st" = "running" ]; then pct shutdown "$id" --timeout 60 || pct stop "$id" || true; fi
      if netz_direkt && ip_antwortet "$(tn_ip "$n")"; then
        log "FEHLER: Adresse $(tn_ip "$n") antwortet im Netz - Teilnehmer $n wird nicht gestartet."; FEHLER=1; continue
      fi
      pct start "$id" || FEHLER=1 ;;
    loeschen)
      log "Loesche Teilnehmer $n (Container $id) ..."
      tn_loeschen "$n" || FEHLER=1 ;;
    log)
      echo "===== Teilnehmer $n (Container $id): letzte 80 Zeilen SVWS-Protokoll ====="
      if [ "$st" = "running" ]; then
        pct exec "$id" -- journalctl -u svws -n 80 --no-pager 2>&1 || echo "(kein Protokoll lesbar)"
      else echo "(Container laeuft nicht)"; fi ;;
  esac
done
[ "$AKTION" = "log" ] || log "Fertig."
exit $FEHLER
