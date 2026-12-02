#!/bin/bash
# SVWS-Laufbahnplanung (Oberstufe) fuer alle Teilnehmer: reine Web-App aus dem SVWS-Server-Release
# (SVWS-Laufbahnplanung-<V>.zip), laeuft komplett im Browser und laedt die .lp-Datei eines Schuelers
# lokal - ein Server-Dienst ist nicht noetig. Sie wird deshalb nur EINMAL auf dem Host abgelegt:
#   http://<SERVER_IP>/laufbahnplanung/      (auch ueber das VPN erreichbar, wie die Startseite)
#
# Aufruf: ./laufbahnplanung.sh pruefen [Version]      gibt es die Datei auf GitHub? (Standard: SVWS_VERSION)
#         ./laufbahnplanung.sh installieren [Version] laden, pruefen, einspielen (ersetzt die vorige Version)
#         ./laufbahnplanung.sh entfernen
#         ./laufbahnplanung.sh stand
source "$(dirname "$0")/lib.sh"
WEBROOT=${LAUFBAHNPLANUNG_WEBROOT:-/var/www/schild3}
ZIEL="$WEBROOT/laufbahnplanung"
url() { echo "https://github.com/SVWS-NRW/SVWS-Server/releases/download/v$1/SVWS-Laufbahnplanung-$1.zip"; }
version_ok() { [[ "$1" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,4}$ ]] || fehler "Version bitte im Format 1.2.3 angeben (ist: '$1')."; }
stand() { if [ -f "$ZIEL/version.json" ]; then sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$ZIEL/version.json"; fi; }

aktion=${1:-stand}; V=${2:-$SVWS_VERSION}
case "$aktion" in
  pruefen)
    version_ok "$V"
    code=$(curl -sSL -o /dev/null -w '%{http_code}' -r 0-0 "$(url "$V")" || true)
    case "$code" in
      200|206) log "SVWS-Laufbahnplanung $V gibt es auf GitHub: $(url "$V")" ;;
      404) fehler "SVWS-Laufbahnplanung $V gibt es nicht (siehe github.com/SVWS-NRW/SVWS-Server/releases)." ;;
      *) fehler "GitHub nicht erreichbar oder unerwartete Antwort ($code)." ;;
    esac
    a=$(stand); log "Installiert: ${a:-keine}"
    ;;
  installieren)
    version_ok "$V"
    [ -d "$WEBROOT" ] || fehler "$WEBROOT fehlt - zuerst die Startseite einrichten (schild3-web.sh)."
    TMP=$(mktemp -d /tmp/laufbahnplanung-XXXXXX); trap 'rm -rf "$TMP"' EXIT
    log "Lade $(url "$V") ..."
    curl -fsSL --retry 3 -o "$TMP/lp.zip" "$(url "$V")" || fehler "Download fehlgeschlagen (Version $V vorhanden? Internet?)."
    python3 - "$TMP/lp.zip" "$TMP/neu" <<'PY' || fehler "Die ZIP-Datei ist keine SVWS-Laufbahnplanung."
import sys, zipfile, os
z = zipfile.ZipFile(sys.argv[1])
namen = z.namelist()
if "index.html" not in namen or not any(n.startswith("assets/") for n in namen):
    sys.exit(1)
for n in namen:  # nur harmlose Pfade
    if n.startswith("/") or ".." in n.split("/"):
        sys.exit(1)
z.extractall(sys.argv[2])
PY
    printf '{"version": "%s", "stand": "%s", "quelle": "%s"}\n' "$V" "$(date '+%Y-%m-%d %H:%M')" "$(url "$V")" > "$TMP/neu/version.json"
    chmod -R u=rwX,go=rX "$TMP/neu"
    alt=$(stand)
    rm -rf "$ZIEL.alt"; [ -d "$ZIEL" ] && mv "$ZIEL" "$ZIEL.alt"
    mv "$TMP/neu" "$ZIEL"; rm -rf "$ZIEL.alt"
    log "SVWS-Laufbahnplanung $V installiert${alt:+ (vorher $alt)}: http://$SERVER_IP/laufbahnplanung/"
    ;;
  entfernen)
    [ -d "$ZIEL" ] || { log "Keine Laufbahnplanung installiert."; exit 0; }
    rm -rf "$ZIEL"; log "SVWS-Laufbahnplanung entfernt."
    ;;
  stand)
    a=$(stand); log "SVWS-Laufbahnplanung: ${a:-nicht installiert}${a:+ - http://$SERVER_IP/laufbahnplanung/}"
    ;;
  *) fehler "Aufruf: $0 pruefen|installieren [Version] | entfernen | stand" ;;
esac
