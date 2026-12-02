#!/bin/bash
# SchILD3-Client (Windows) fuer die Teilnehmer-PCs bereitstellen.
# Der Server laedt die ZIP-Ausgabe von GitHub (SVWS-NRW/Schild-NRW-3) und legt sie unter
#   http://<Server>/schild3-client/   (aktuell.json + Setup_SchILD3_v<V>.zip)
# ab.  Verteilt wird vom Lehrer-PC aus mit "SchILD3-Client verteilen.cmd" (Ordner verteilung/),
# der die ZIP holt und ueber \\PC\C$ in den Programmordner der Teilnehmer-PCs kopiert.
#
# Aufruf:
#   ./schild3-client.sh pruefen [V]   neueste Versionen auf GitHub anzeigen, ggf. V pruefen (aendert nichts)
#   ./schild3-client.sh laden V       Version V herunterladen, pruefen und als aktuelle Version bereitstellen
#   ./schild3-client.sh stand         bereitgestellte Version anzeigen
source "$(dirname "$0")/lib.sh"

REPO="SVWS-NRW/Schild-NRW-3"
ZIEL="${SCHILD3_CLIENT_DIR:-/var/www/schild3/schild3-client}"
AKTION=${1:-stand}
V=${2:-}

zip_url() { echo "https://github.com/$REPO/releases/download/v$1/Setup_SchILD3_v$1.zip"; }

stand() {
  if [ -f "$ZIEL/aktuell.json" ]; then
    log "Bereitgestellt: $(tr -d '\n' < "$ZIEL/aktuell.json")"
  else
    log "Noch keine Version bereitgestellt."
  fi
}

version_pruefen() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fehler "Version bitte im Format 1.2.3 angeben."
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
    log "Lade $(zip_url "$V") ..."
    curl -fsSL --max-time 900 --retry 2 -o "$tmp" "$(zip_url "$V")" || { rm -f "$tmp"; fehler "Download fehlgeschlagen."; }
    log "Pruefe die ZIP ..."
    python3 - "$tmp" <<'PY' || { rm -f "$tmp"; fehler "Die ZIP ist beschaedigt oder enthaelt kein SchILD30.exe."; }
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
schlecht = z.testzip()
if schlecht:
    sys.exit(f"beschaedigt: {schlecht}")
namen = z.namelist()
if "SchILD30.exe" not in namen:
    sys.exit("SchILD30.exe fehlt (erwartet im obersten Ordner der ZIP)")
print(f"  {len(namen)} Eintraege, SchILD30.exe vorhanden")
PY
    mv -f "$tmp" "$ZIEL/$datei"
    sha=$(sha256sum "$ZIEL/$datei" | cut -d' ' -f1)
    groesse=$(stat -c %s "$ZIEL/$datei")
    printf '{"version": "%s", "datei": "%s", "groesse": %s, "sha256": "%s", "stand": "%s"}\n' \
      "$V" "$datei" "$groesse" "$sha" "$(date '+%Y-%m-%d %H:%M')" > "$ZIEL/.aktuell.json"
    mv -f "$ZIEL/.aktuell.json" "$ZIEL/aktuell.json"
    chmod 644 "$ZIEL/$datei" "$ZIEL/aktuell.json"
    # aeltere ZIPs entfernen (nur unsere eigenen Dateien in diesem Ordner)
    find "$ZIEL" -maxdepth 1 -name 'Setup_SchILD3_v*.zip' ! -name "$datei" -print -delete | sed 's/^/  entfernt: /'
    log "SchILD3-Client $V bereitgestellt: http://$SERVER_IP/schild3-client/$datei"
    log "Jetzt am Lehrer-PC \"SchILD3-Client verteilen.cmd\" starten."
    ;;
  *)
    fehler "Aufruf: $0 pruefen [V] | laden V | stand"
    ;;
esac
