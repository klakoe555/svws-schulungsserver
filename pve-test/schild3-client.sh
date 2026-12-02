#!/bin/bash
# SchILD3-Client (Windows) fuer die Teilnehmer-PCs bereitstellen.
# Der Server laedt ZIP-Ausgaben von GitHub (SVWS-NRW/Schild-NRW-3) und hebt sie unter
#   /var/www/schild3/schild3-client/  =  http://<Server>/schild3-client/
# auf (Setup_SchILD3_v<V>.zip + v<V>.json je Version).  Eine davon ist "zur Installation ausgewaehlt"
# (aktuell.json).  Verteilt wird vom Lehrer-PC aus mit "SchILD3-Client verteilen.cmd" (Ordner verteilung/),
# das die ausgewaehlte Version holt und ueber \\PC\C$ in den Programmordner der Teilnehmer-PCs kopiert.
#
# Aufruf:
#   ./schild3-client.sh pruefen [V]   neueste Versionen auf GitHub anzeigen, ggf. V pruefen (aendert nichts)
#   ./schild3-client.sh laden V       Version V herunterladen, pruefen und aufheben
#                                     (die erste geladene Version wird automatisch ausgewaehlt)
#   ./schild3-client.sh waehlen V     gespeicherte Version V zur Installation auswaehlen
#   ./schild3-client.sh loeschen V    gespeicherte Version V entfernen (nicht die ausgewaehlte)
#   ./schild3-client.sh stand         gespeicherte und ausgewaehlte Versionen anzeigen
source "$(dirname "$0")/lib.sh"

REPO="SVWS-NRW/Schild-NRW-3"
ZIEL="${SCHILD3_CLIENT_DIR:-/var/www/schild3/schild3-client}"
AKTION=${1:-stand}
V=${2:-}

zip_url() { echo "https://github.com/$REPO/releases/download/v$1/Setup_SchILD3_v$1.zip"; }
version_pruefen() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "Version bitte im Format 1.2.3 angeben."; }
ausgewaehlt() { [ -f "$ZIEL/aktuell.json" ] && sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$ZIEL/aktuell.json" || true; }

stand() {
  local a f
  a=$(ausgewaehlt)
  log "Zur Installation ausgewaehlt: ${a:-keine}"
  log "Gespeichert auf dem Server:"
  ls "$ZIEL"/v*.json >/dev/null 2>&1 || { log "  (keine)"; return 0; }
  for f in $(ls "$ZIEL"/v*.json | sort -V); do
    log "  $(tr -d '\n' < "$f")"
  done
}

waehlen() {
  [ -f "$ZIEL/v$1.json" ] && [ -f "$ZIEL/Setup_SchILD3_v$1.zip" ] || fehler "Version $1 ist nicht auf dem Server gespeichert (erst laden)."
  cp -f "$ZIEL/v$1.json" "$ZIEL/.aktuell.json"
  mv -f "$ZIEL/.aktuell.json" "$ZIEL/aktuell.json"
  chmod 644 "$ZIEL/aktuell.json"
  log "SchILD3 $1 ist jetzt zur Installation ausgewaehlt."
  log "Am Lehrer-PC \"SchILD3-Client verteilen.cmd\" starten."
}

case "$AKTION" in
  stand)
    stand
    ;;
  pruefen)
    stand
    log "Neueste Versionen auf GitHub (https://github.com/$REPO/releases):"
    curl -fsSL --max-time 30 "https://api.github.com/repos/$REPO/releases?per_page=5" 2>/dev/null \
      | python3 -c '
import json, sys
for r in json.load(sys.stdin):
    zips = [a for a in r.get("assets", []) if a["name"].endswith(".zip")]
    groesse = "%.0f MB" % (zips[0]["size"] / 1e6) if zips else "keine ZIP"
    print("  %-10s %s  %-10s %s" % (r["tag_name"].lstrip("v"), r["published_at"][:10], groesse, r.get("name") or ""))
' || log "  (GitHub-Liste nicht abrufbar)"
    if [ -n "$V" ]; then
      version_pruefen "$V"
      code=$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 30 "$(zip_url "$V")" || echo 000)
      [ "$code" = "200" ] || fehler "Setup_SchILD3_v$V.zip gibt es auf GitHub nicht (HTTP $code)."
      log "Setup_SchILD3_v$V.zip ist auf GitHub vorhanden."
    fi
    ;;
  laden)
    version_pruefen "$V"
    mkdir -p "$ZIEL"
    datei="Setup_SchILD3_v$V.zip"
    tmp="$ZIEL/.$datei.part"
    frei=$(df -Pm "$ZIEL" | awk 'NR==2 {print $4}')
    [ "${frei:-0}" -ge 500 ] || fehler "Zu wenig Platz in $ZIEL (${frei:-?} MB frei, mind. 500 MB). Alte Versionen loeschen."
    log "Lade $(zip_url "$V") ..."
    curl -fsSL --max-time 900 --retry 2 -o "$tmp" "$(zip_url "$V")" || { rm -f "$tmp"; fehler "Download fehlgeschlagen (gibt es die Version auf GitHub?)."; }
    log "Pruefe die ZIP ..."
    python3 - "$tmp" <<'PY' || { rm -f "$tmp"; fehler "Die ZIP ist beschaedigt oder enthaelt kein SchILD30.exe."; }
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
schlecht = z.testzip()
if schlecht:
    sys.exit("beschaedigt: " + schlecht)
namen = z.namelist()
if "SchILD30.exe" not in namen:
    sys.exit("SchILD30.exe fehlt (erwartet im obersten Ordner der ZIP)")
print("  %d Eintraege, SchILD30.exe vorhanden" % len(namen))
PY
    mv -f "$tmp" "$ZIEL/$datei"
    sha=$(sha256sum "$ZIEL/$datei" | cut -d' ' -f1)
    groesse=$(stat -c %s "$ZIEL/$datei")
    printf '{"version": "%s", "datei": "%s", "groesse": %s, "sha256": "%s", "stand": "%s"}\n' \
      "$V" "$datei" "$groesse" "$sha" "$(date '+%Y-%m-%d %H:%M')" > "$ZIEL/.v$V.json"
    mv -f "$ZIEL/.v$V.json" "$ZIEL/v$V.json"
    chmod 644 "$ZIEL/$datei" "$ZIEL/v$V.json"
    log "SchILD3 $V gespeichert ($((groesse / 1000000)) MB)."
    a=$(ausgewaehlt)
    if [ -z "$a" ] || [ "$a" = "$V" ]; then
      waehlen "$V"
    else
      log "Zur Installation ist weiterhin $a ausgewaehlt. Umstellen mit \"Zur Installation auswaehlen\"."
    fi
    ;;
  waehlen)
    version_pruefen "$V"
    waehlen "$V"
    ;;
  loeschen)
    version_pruefen "$V"
    [ -f "$ZIEL/v$V.json" ] || fehler "Version $V ist nicht auf dem Server gespeichert."
    [ "$(ausgewaehlt)" != "$V" ] || fehler "$V ist zur Installation ausgewaehlt und kann nicht geloescht werden. Erst eine andere Version auswaehlen."
    rm -f "$ZIEL/Setup_SchILD3_v$V.zip" "$ZIEL/v$V.json"
    log "SchILD3 $V vom Server geloescht."
    ;;
  *)
    fehler "Aufruf: $0 pruefen [V] | laden V | waehlen V | loeschen V | stand"
    ;;
esac
