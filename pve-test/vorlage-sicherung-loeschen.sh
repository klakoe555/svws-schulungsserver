#!/bin/bash
# Loescht eine Sicherung der Vorlage (Datei in /var/lib/vz/dump).  Aufruf: ./vorlage-sicherung-loeschen.sh <Datei>
source "$(dirname "$0")/lib.sh"
NAME=${1:-}
[[ "$NAME" =~ ^vzdump-lxc-${VORLAGE_ID}-[0-9_-]+\.tar\.zst$ ]] || fehler "Ungueltiger Dateiname: $NAME"
[ -f "/var/lib/vz/dump/$NAME" ] || fehler "Sicherung $NAME nicht gefunden."
rm -f "/var/lib/vz/dump/$NAME" "/var/lib/vz/dump/${NAME%.tar.zst}.log" "/var/lib/vz/dump/$NAME.notes"
log "Sicherung $NAME geloescht. Frei: $(df -h --output=avail /var/lib/vz | tail -1 | tr -d ' ')"
