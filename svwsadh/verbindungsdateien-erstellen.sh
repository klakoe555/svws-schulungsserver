#!/bin/bash
# Erstellt die SchILD3-Verbindungsdateien (*.con) fuer alle Teilnehmer und alle Datenbanken neu.
# Ergebnis: ./verbindungsdateien/Tln_NN/<schema>_Tln_NN.con  und  ./verbindungsdateien/verbindungsdateien.zip
# Die Teilnehmer kopieren ihre Dateien nach C:\SVWS-Arbeitsverzeichnis\Connection-Files\
#
# Das Kennwort steht in den .con-Dateien verschluesselt. SchILD3 verschluesselt es selbst; das verschluesselte
# Kennwort wird deshalb einmal aus einer mit SchILD3 erzeugten Datei uebernommen (SCHILD_PASSWORT_CON in schulung.conf).
# Fehlt es, bleibt das Kennwort leer und muss in SchILD3 eingetragen werden.
source "$(dirname "$0")/lib.sh"
ZIEL="$SKRIPT_DIR/verbindungsdateien"
PW="${SCHILD_PASSWORT_CON:-}"
[[ "$PW" =~ ^[A-Za-z0-9+/=]*$ ]] || fehler "SCHILD_PASSWORT_CON in schulung.conf enthaelt ungueltige Zeichen."

shopt -s nullglob
SCHEMATA=()
for f in "$SKRIPT_DIR"/backups/*.sqlite; do
  SCHEMATA+=("$(basename "$f" .sqlite | sed -E 's/_[0-9]{8}_[0-9]{4,6}$//' | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_\n' '_')")
done
[ ${#SCHEMATA[@]} -gt 0 ] || fehler "Keine Datenbanken (backups/*.sqlite) gefunden."

rm -rf "$ZIEL"; mkdir -p "$ZIEL"
for n in $(seq 1 "$ANZAHL"); do
  nn=$(printf '%02d' "$n"); dir="$ZIEL/Tln_$nn"; mkdir -p "$dir"
  for s in "${SCHEMATA[@]}"; do
    printf '%s\r\n' "[SchILDconnection]" "ProviderName=MYSQL" "ProviderType=MARIADB" \
      "Server=$(tn_adresse "$n")" "Port=$(tn_db_port "$n")" "Database=$s" "Username=$SCHEMA_BENUTZER" \
      "Password=$PW" "SVWSServerURL=$(tn_adresse "$n"):$(tn_svws_port "$n")" > "$dir/${s}_Tln_$nn.con"
  done
done
cat > "$ZIEL/LIESMICH.txt" <<EOF
SchILD3-Verbindungsdateien der SVWS-Schulung (erstellt $(date '+%d.%m.%Y %H:%M'))

$(if netz_direkt; then echo "Teilnehmer n: Ordner Tln_nn, Server $NETZ_PREFIX.($TN_IP_BASIS+n) (Teilnehmer 1 = $(tn_ip 1)), Datenbank-Port 3306, SVWS-Port 8443"; else echo "Teilnehmer n: Ordner Tln_nn, Datenbank-Port $DB_PORT_BASIS+n, SVWS-Port $SVWS_PORT_BASIS+n, Server $SERVER_IP"; fi)
Benutzer: $SCHEMA_BENUTZER   Datenbanken: ${SCHEMATA[*]}

Einrichtung am Teilnehmer-PC:
1. "Verbindungsdateien holen.cmd" ausfuehren (holt die eigenen Dateien von http://$SERVER_IP/verbindungsdateien.zip)
   oder die Dateien aus dem eigenen Ordner Tln_nn von Hand nach C:\\SVWS-Arbeitsverzeichnis\\Connection-Files\\ kopieren.
2. SchILD3 starten und die gewuenschte Verbindung (z. B. rs_02_2026_Tln_nn) auswaehlen.
EOF
sed -i 's/$/\r/' "$ZIEL/LIESMICH.txt"
python3 - "$ZIEL" <<'PY'
import os, sys, zipfile
ziel = sys.argv[1]
with zipfile.ZipFile(os.path.join(ziel, "verbindungsdateien.zip"), "w", zipfile.ZIP_DEFLATED) as z:
    for wurzel, _, dateien in os.walk(ziel):
        for d in sorted(dateien):
            if d.endswith(".zip"): continue
            pfad = os.path.join(wurzel, d)
            z.write(pfad, os.path.relpath(pfad, ziel))
# je Teilnehmer eine ZIP nur mit seinen .con-Dateien (fuer den Abruf durch die PCs): pc/tln_<n>.zip, n ohne fuehrende Null
os.makedirs(os.path.join(ziel, "pc"), exist_ok=True)
for ordner in sorted(os.listdir(ziel)):
    if not ordner.startswith("Tln_"): continue
    n = int(ordner[4:])
    with zipfile.ZipFile(os.path.join(ziel, "pc", f"tln_{n}.zip"), "w", zipfile.ZIP_DEFLATED) as z:
        for d in sorted(os.listdir(os.path.join(ziel, ordner))):
            if d.endswith(".con"):
                z.write(os.path.join(ziel, ordner, d), d)
PY

# Bereitstellung fuer die Teilnehmer-PCs (nur wenn nginx da ist, also auf dem Server): nginx liefert jedem in
# pc-zuordnung.conf eingetragenen PC unter http://<Server>/verbindungsdateien.zip nur seine eigene ZIP-Datei.
PC_VD_DIR=${PC_VD_DIR:-/var/lib/schild3-verbindungsdateien}
if [ -d /etc/nginx ]; then
  rm -rf "$PC_VD_DIR.neu" "$PC_VD_DIR.alt"
  install -d -m 755 "$PC_VD_DIR.neu"
  install -m 644 "$ZIEL"/pc/tln_*.zip "$PC_VD_DIR.neu"/
  [ -d "$PC_VD_DIR" ] && mv "$PC_VD_DIR" "$PC_VD_DIR.alt"
  mv "$PC_VD_DIR.neu" "$PC_VD_DIR"; rm -rf "$PC_VD_DIR.alt"
  log "Fuer die PCs bereitgestellt: http://$SERVER_IP/verbindungsdateien.zip (jeder zugeordnete PC bekommt nur seine Dateien)"
  grep -qs 'verbindungsdateien.zip' /etc/nginx/sites-available/schild3 || \
    log "HINWEIS: Die Startseite kennt /verbindungsdateien.zip noch nicht. Einmal 'bash schild3-web.sh' ausfuehren."
fi
log "${#SCHEMATA[@]} Datenbanken x $ANZAHL Teilnehmer = $(( ${#SCHEMATA[@]} * ANZAHL )) Dateien in $ZIEL"
log "Datenbanken: ${SCHEMATA[*]}"
[ -n "$PW" ] || log "HINWEIS: SCHILD_PASSWORT_CON fehlt in schulung.conf - Kennwort in den Dateien ist leer."
log "Download: verbindungsdateien.zip"
