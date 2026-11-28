#!/bin/bash
# Prueft, ob es eine SVWS-Version auf GitHub gibt (install-<V>.sh und linux-installer-<V>.tar.gz).
# Aendert nichts.  Aufruf: ./svws-version-pruefen.sh 1.5.2
source "$(dirname "$0")/lib.sh"
V=${1:-}
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "Version bitte im Format 1.2.3 angeben."
log "Installierte Version laut schulung.conf: $SVWS_VERSION"
basis="https://github.com/SVWS-NRW/SVWS-Server/releases/download/v$V"
ok=1
for datei in "install-$V.sh" "linux-installer-$V.tar.gz" $( [ "${WENOM:-nein}" = "ja" ] && echo "WeNoM-$V.zip" ); do
  code=$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 30 "$basis/$datei" || echo 000)
  if [ "$code" = "200" ]; then log "  ok      $datei"; else log "  FEHLT   $datei (HTTP $code)"; ok=0; fi
done
[ $ok -eq 1 ] || fehler "SVWS $V ist auf GitHub nicht (vollstaendig) vorhanden: https://github.com/SVWS-NRW/SVWS-Server/releases"
log "SVWS $V ist verfuegbar."
