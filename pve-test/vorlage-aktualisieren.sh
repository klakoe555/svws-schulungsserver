#!/bin/bash
# Baut die Vorlage mit einer neuen SVWS-Version neu und legt die Teilnehmer danach wieder an.
# Ablauf (bricht beim ersten Fehler ab):
#   1. Version auf GitHub pruefen          (vor jeder Aenderung)
#   2. alte Vorlage sichern (vzdump)        (wenn es eine gibt)
#   3. SVWS_VERSION in schulung.conf setzen
#   4. alle Teilnehmer und die Vorlage loeschen
#   5. Vorlage bauen, Backups importieren, Vorlage abschliessen  (ca. 12 Minuten)
#   6. die vorher vorhandenen Teilnehmer neu anlegen
# Zurueck zur alten Version: ./vorlage-wiederherstellen.sh <Sicherung>, dann ./teilnehmer-erstellen.sh alle
# Aufruf: ./vorlage-aktualisieren.sh 1.5.2 [-y]
source "$(dirname "$0")/lib.sh"
V=${1:-}; JA=${2:-}
D="$SKRIPT_DIR"
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "Version bitte im Format 1.2.3 angeben."
ALT=$SVWS_VERSION

schritt() { echo; log "===== $* ====="; }

schritt "1/6 Version $V pruefen"
bash "$D/svws-version-pruefen.sh" "$V"

VORHER=""; GESTOPPT=""
for n in $(seq 1 "$ANZAHL"); do
  id=$(tn_id "$n")
  if ist_schulungs_ct "$id"; then
    VORHER+="$n "
    [ "$(pct status "$id" | awk '{print $2}')" = "running" ] || GESTOPPT+="$n "
  fi
done
log "Vorhandene Teilnehmer: ${VORHER:-keine}  (davon gestoppt: ${GESTOPPT:-keine})"
# Zertifikat erhalten: Keystore aus einem Teilnehmer sichern, falls noch nicht geschehen
if [ ! -f "$D/svws-keystore" ] && [ -n "$VORHER" ]; then
  erster=$(tn_id "${VORHER%% *}")
  if pct status "$erster" | grep -q running && pct pull "$erster" /etc/app/svws/conf/keystore/keystore "$D/svws-keystore" 2>/dev/null; then
    chmod 600 "$D/svws-keystore"; log "Keystore aus Container $erster gesichert (Zertifikat bleibt nach dem Update gleich)."
  else
    log "WARNUNG: Keystore konnte nicht gesichert werden - nach dem Update gibt es ein NEUES Zertifikat."
  fi
fi
if [ "$JA" != "-y" ]; then
  echo "Alle Teilnehmer-Container werden geloescht und mit SVWS $V neu gebaut. Fortfahren? (j/N)"
  read -r a; [ "$a" = "j" ] || [ "$a" = "J" ] || { echo "Abgebrochen."; exit 0; }
fi

schritt "2/6 alte Vorlage sichern"
if ist_schulungs_ct "$VORLAGE_ID"; then
  bash "$D/vorlage-sichern.sh"
else
  log "Keine Vorlage vorhanden - nichts zu sichern."
fi

schritt "3/6 SVWS_VERSION $ALT -> $V"
sed -i -E "s/^SVWS_VERSION=[0-9.]+/SVWS_VERSION=$V/" "$D/schulung.conf"
grep -q "^SVWS_VERSION=$V" "$D/schulung.conf" || fehler "SVWS_VERSION konnte nicht gesetzt werden."

schritt "4/6 Teilnehmer und alte Vorlage loeschen"
echo LOESCHEN | bash "$D/alles-loeschen.sh"
id_belegt "$VORLAGE_ID" && fehler "Die alte Vorlage $VORLAGE_ID ist noch da - Abbruch."

hinweis() { echo; log "ABBRUCH. Zurueck zur alten Version $ALT: Vorlage wiederherstellen (letzte Sicherung), dann Teilnehmer anlegen."; }
trap hinweis ERR

schritt "5/6 Vorlage mit SVWS $V bauen (ca. 4 Min.)"
bash "$D/vorlage-erstellen.sh"
schritt "5/6 Backups importieren (ca. 7 Min.)"
bash "$D/backups-importieren.sh"
schritt "5/6 Vorlage abschliessen"
bash "$D/vorlage-abschliessen.sh"

schritt "6/6 Teilnehmer neu anlegen: ${VORHER:-keine}"
# shellcheck disable=SC2086
[ -n "$VORHER" ] && bash "$D/teilnehmer-erstellen.sh" $VORHER
if [ -n "$GESTOPPT" ]; then
  log "Vorher gestoppte Teilnehmer wieder stoppen: $GESTOPPT"
  # shellcheck disable=SC2086
  bash "$D/teilnehmer-steuern.sh" stop $GESTOPPT
fi
trap - ERR
echo
log "Fertig: Vorlage mit SVWS $V gebaut. Verbindungsdateien muessen nicht neu erstellt werden (Ports bleiben gleich)."
log "WICHTIG: Die Kopie von schulung.conf auf dem PC (und fuer den Zielserver) auf SVWS_VERSION=$V aendern."
