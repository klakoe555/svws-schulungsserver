#!/bin/bash
# Legt fest, welche Zusatzmodule beim naechsten Bau der Vorlage (vorlage-erstellen.sh / vorlage-aktualisieren.sh)
# und beim Anlegen neuer Teilnehmer installiert werden. Aendert nur schulung.conf (auf diesem Server).
# Aufruf: ./module-einstellen.sh konferenz 1.0.2    Konferenzuebersicht in Version 1.0.2 (vorher auf GitHub geprueft)
#         ./module-einstellen.sh konferenz aus      keine Konferenzuebersicht
#         ./module-einstellen.sh wenom ja|nein      WeNoM (Version = SVWS_VERSION) mitinstallieren
source "$(dirname "$0")/lib.sh"
CONF="$SKRIPT_DIR/schulung.conf"
setze() {  # $1 = Schluessel, $2 = Wert (Kommentar hinter dem Wert bleibt erhalten)
  if grep -q "^$1=" "$CONF"; then
    sed -i -E "s/^$1=[^ #]*/$1=$2/" "$CONF"
  else
    echo "$1=$2" >> "$CONF"
  fi
  grep -q "^$1=$2\( \|\$\)" "$CONF" || fehler "$1 konnte nicht gesetzt werden."
  log "schulung.conf: $1=$2"
}
case "${1:-}" in
  konferenz)
    V=${2:-}
    if [ "$V" = "aus" ]; then setze KONFERENZ_VERSION ""
    else
      bash "$SKRIPT_DIR/konferenz-aktualisieren.sh" pruefen "$V"
      setze KONFERENZ_VERSION "$V"
    fi ;;
  wenom)
    case "${2:-}" in ja|nein) setze WENOM "$2" ;; *) fehler "wenom ja oder wenom nein angeben." ;; esac ;;
  *) fehler "Aufruf: $0 konferenz <Version>|aus   oder   $0 wenom ja|nein" ;;
esac
log "Wirkt beim naechsten Bau der Vorlage und beim Anlegen neuer Teilnehmer."
log "Laufende Teilnehmer: ./konferenz-aktualisieren.sh bzw. ./wenom-aktualisieren.sh"
log "WICHTIG: Die Kopie von schulung.conf auf dem PC (und fuer den Zielserver) ebenso anpassen."
