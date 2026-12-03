#!/bin/bash
# Installiert die SVWS-Schulungsskripte auf einem Proxmox-Host (als root ausfuehren).
#
# Direkt aus GitHub (Standard: Fassung fuer den Schulungsserver svwsadh):
#   curl -fsSL https://raw.githubusercontent.com/klakoe555/svws-schulungsserver/main/install.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/klakoe555/svws-schulungsserver/main/install.sh | bash -s -- --einrichten
# Aus einem Klon:
#   git clone https://github.com/klakoe555/svws-schulungsserver.git && bash svws-schulungsserver/install.sh
#
# Optionen:
#   --variante svwsadh|pve-test  welche Fassung (Standard: svwsadh = echter Schulungsserver, pve-test = Testserver pve)
#   --ziel ORDNER                Zielordner auf dem Host (Standard: /root/schulung)
#   --einrichten                 danach ohne Rueckfrage komplett einrichten (Netz, Vorlage, Datenbanken, Teilnehmer, Webseiten, Admin)
#   --nur-dateien                nur Dateien kopieren und pruefen.sh, keine Einrichtung, keine Rueckfrage dazu
#   --neue-konfig                vorhandene schulung.conf durch die aus dem Repository ersetzen (Passwoerter werden uebernommen)
#   --ohne-backups               Datenbanken (backups/*.sqlite) nicht kopieren
#   --zweig NAME                 Git-Zweig beim Herunterladen (Standard: main)
#   -y                           keine Rueckfragen, Standardantworten nehmen
#
# Was erhalten bleibt, wenn der Zielordner schon existiert (Aktualisierung):
#   schulung.conf, pc-zuordnung.conf, svws-keystore, SVWS-Schulung.cer und alle Datenbanken in backups/.
#   Vorher wird der ganze Ordner (ohne backups/) nach /root/schulung-sicherung-<Datum>.tgz gesichert.
set -euo pipefail

REPO=klakoe555/svws-schulungsserver
VARIANTE=svwsadh
ZIEL=/root/schulung
ZWEIG=main
EINRICHTEN=frage      # frage | ja | nein
NEUE_KONFIG=0
BACKUPS=1
JA=0

while [ $# -gt 0 ]; do
  case "$1" in
    --variante) VARIANTE=${2:?}; shift ;;
    --ziel) ZIEL=${2:?}; shift ;;
    --zweig) ZWEIG=${2:?}; shift ;;
    --einrichten) EINRICHTEN=ja ;;
    --nur-dateien) EINRICHTEN=nein ;;
    --neue-konfig) NEUE_KONFIG=1 ;;
    --ohne-backups) BACKUPS=0 ;;
    -y|--ja) JA=1 ;;
    -h|--help) sed -n 2,23p "${BASH_SOURCE[0]:-/dev/null}" 2>/dev/null || echo "Hilfe: siehe README im Repository $REPO"; exit 0 ;;
    *) echo "Unbekannte Option: $1 (Hilfe: --help)" >&2; exit 1 ;;
  esac
  shift
done

LOGDATEI=/var/log/svws-schulung-install.log
log()    { echo "[$(date +%H:%M:%S)] $*"; }
fehler() { echo "FEHLER: $*" >&2; exit 1; }

# Rueckfrage ueber das Terminal (funktioniert auch bei "curl ... | bash"); ohne Terminal oder mit -y: Standardwert
TTY=0
if [ "$JA" = 0 ] && { : </dev/tty; } 2>/dev/null; then TTY=1; fi
frage() {   # $1 = Frage, $2 = Standard -> Ergebnis in ANTWORT
  ANTWORT=""
  if [ "$TTY" = 1 ]; then read -r -p "$1 [$2]: " ANTWORT </dev/tty || true; fi
  ANTWORT=${ANTWORT:-$2}
  [ "$TTY" = 1 ] || echo "$1 [$2] -> $ANTWORT"
}
ja_nein() { frage "$1 (j/n)" "$2"; [[ "$ANTWORT" =~ ^[jJyY] ]]; }

# --- Voraussetzungen ----------------------------------------------------------
[ "$(id -u)" = "0" ] || fehler "Bitte als root ausfuehren."
command -v pct >/dev/null && command -v pveversion >/dev/null || fehler "Das ist kein Proxmox-Host (pct/pveversion fehlen)."
case "$VARIANTE" in svwsadh|pve-test) ;; *) fehler "Unbekannte Variante '$VARIANTE' (svwsadh oder pve-test)." ;; esac
[[ "$ZIEL" == /* ]] || fehler "--ziel muss ein absoluter Pfad sein."
for b in curl tar openssl awk sed ip ss; do command -v "$b" >/dev/null || fehler "Programm '$b' fehlt."; done

exec > >(tee -a "$LOGDATEI") 2>&1
echo
log "=== SVWS-Schulung installieren: Variante $VARIANTE -> $ZIEL ($(hostname), $(pveversion | head -1)) ==="

# --- Quelle: dieser Klon oder Download von GitHub ---------------------------------
QUELLE=""
HIER="$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" 2>/dev/null && pwd || true)"
if [ -n "$HIER" ] && [ -f "$HIER/$VARIANTE/lib.sh" ] && [ -f "$HIER/install.sh" ]; then
  QUELLE="$HIER"
  log "Quelle: lokaler Ordner $QUELLE"
else
  TMP=$(mktemp -d /tmp/svws-schulung-XXXXXX)
  trap 'rm -rf "$TMP"' EXIT
  # Buildnummer = Anzahl der Commits auf dem Zweig; genau diesen Stand laden
  API="https://api.github.com/repos/$REPO/commits"
  BUILD_SHA=$(curl -fsS --retry 2 -H "Accept: application/vnd.github.sha" "$API/$ZWEIG" 2>/dev/null | head -c 40 || true)
  if [[ "$BUILD_SHA" =~ ^[0-9a-f]{40}$ ]]; then
    BUILD_NR=$(curl -fsSI --retry 2 "$API?sha=$BUILD_SHA&per_page=1" 2>/dev/null | tr -d '\r' | sed -n 's/^[Ll]ink:.*[?&]page=\([0-9]*\)>; rel="last".*/\1/p')
    BUILD_DATUM=$(curl -fsS --retry 2 "$API/$BUILD_SHA" 2>/dev/null | sed -n 's/.*"date": *"\([0-9-]*\)T.*/\1/p' | head -1)
    URL="https://codeload.github.com/$REPO/tar.gz/$BUILD_SHA"
  else
    BUILD_SHA=""
    URL="https://codeload.github.com/$REPO/tar.gz/refs/heads/$ZWEIG"
  fi
  log "Lade $URL ..."
  curl -fsSL --retry 3 "$URL" | tar -xz -C "$TMP" || fehler "Download von GitHub fehlgeschlagen (Internet/Proxy pruefen)."
  QUELLE=$(find "$TMP" -mindepth 1 -maxdepth 1 -type d | head -1)
  [ -f "$QUELLE/$VARIANTE/lib.sh" ] || fehler "Variante $VARIANTE nicht im Download gefunden."
fi
SRC="$QUELLE/$VARIANTE"

# --- Vorhandenen Zielordner sichern ------------------------------------------------
ALTE_CONF=""
if [ -d "$ZIEL" ] && [ -n "$(ls -A "$ZIEL" 2>/dev/null)" ]; then
  SICHERUNG="/root/$(basename "$ZIEL")-sicherung-$(date +%Y%m%d-%H%M%S).tgz"
  tar -C "$(dirname "$ZIEL")" --exclude="$(basename "$ZIEL")/backups" -czf "$SICHERUNG" "$(basename "$ZIEL")"
  log "Vorhandener Ordner gesichert: $SICHERUNG (ohne backups/)"
  [ -f "$ZIEL/schulung.conf" ] && ALTE_CONF="$ZIEL/schulung.conf"
fi
mkdir -p "$ZIEL/admin" "$ZIEL/backups"

# --- Dateien kopieren (schulung.conf und pc-zuordnung.conf bleiben erhalten) --------
for f in "$SRC"/*.sh "$SRC"/*.md; do
  [ -e "$f" ] || continue
  install -m 755 "$f" "$ZIEL/"
done
for f in "$SRC"/admin/*; do
  [ -f "$f" ] || continue
  case "$f" in *.sh|*.py) m=755 ;; *) m=644 ;; esac
  install -m "$m" "$f" "$ZIEL/admin/"
done
install -m 755 "$QUELLE/install.sh" "$ZIEL/install.sh"
[ -f "$ZIEL/pc-zuordnung.conf" ] || install -m 644 "$SRC/pc-zuordnung.conf" "$ZIEL/pc-zuordnung.conf"
# Windows-Zeilenenden entfernen, falls die Dateien ueber einen PC kamen
sed -i 's/\r$//' "$ZIEL"/*.sh "$ZIEL"/admin/*.sh "$ZIEL"/admin/*.py "$ZIEL/pc-zuordnung.conf"
if [ -z "${BUILD_SHA:-}" ] && command -v git >/dev/null && git -C "$QUELLE" rev-parse HEAD >/dev/null 2>&1; then
  BUILD_SHA=$(git -C "$QUELLE" rev-parse HEAD); BUILD_NR=$(git -C "$QUELLE" rev-list --count HEAD); BUILD_DATUM=$(git -C "$QUELLE" log -1 --format=%cs)
fi
# Versionsnummer: 3.1 = Commit Nr. 34 im Repository, jede weitere Aenderung zaehlt um eins hoch
# (3.1 ... 3.9, dann 4.0, 4.1 ... 4.9, 5.0 ...)
VERSION_BASIS=34
if [[ "${BUILD_NR:-}" =~ ^[0-9]+$ ]] && (( BUILD_NR >= VERSION_BASIS )); then
  v=$(( BUILD_NR - VERSION_BASIS + 31 )); VERSION="$(( v / 10 )).$(( v % 10 ))"
else VERSION="?"; fi
printf 'version=%s\nnr=%s\nsha=%s\ndatum=%s\nvariante=%s\ninstalliert=%s\n' "$VERSION" "${BUILD_NR:-?}" "${BUILD_SHA:0:7}" "${BUILD_DATUM:-}" "$VARIANTE" "$(date '+%Y-%m-%d %H:%M')" > "$ZIEL/BUILD"
log "Skripte nach $ZIEL kopiert (Version $VERSION, Build ${BUILD_NR:-?}${BUILD_SHA:+, ${BUILD_SHA:0:7}})."

if [ "$BACKUPS" = 1 ]; then
  n=0
  for f in "$QUELLE"/backups/*.sqlite; do
    [ -e "$f" ] || continue
    # in der Admin-Oberflaeche geloeschte Backups nicht wieder hineinkopieren
    if [ -f "$ZIEL/backups/geloescht.txt" ] && tr -d '\r' < "$ZIEL/backups/geloescht.txt" | grep -qxF -- "$(basename "$f")"; then continue; fi
    if [ ! -e "$ZIEL/backups/$(basename "$f")" ]; then install -m 644 "$f" "$ZIEL/backups/"; n=$((n + 1)); fi
  done
  log "Datenbanken: $n neu nach $ZIEL/backups kopiert, vorhandene und geloeschte nicht ueberschrieben ($(ls "$ZIEL"/backups/*.sqlite 2>/dev/null | wc -l) insgesamt)."
fi

# Laufende Admin-Oberflaeche auf den neuen Stand bringen (Zertifikat und erlaubte Netze bleiben unveraendert)
if systemctl is-active --quiet svws-admin 2>/dev/null; then
  [ -f "$ZIEL/admin/nginx-hochladen.sh" ] && { bash "$ZIEL/admin/nginx-hochladen.sh" || true; }
  systemctl restart svws-admin && log "Admin-Oberflaeche neu gestartet (Version $VERSION)."
fi

# --- schulung.conf ---------------------------------------------------------------
wert() { sed -n "s/^$1=\"\{0,1\}\([^\" ]*\)\"\{0,1\}.*/\1/p" "$2" | head -1; }
setze() {  # $1 = Schluessel, $2 = Wert, $3 = Datei (nur einfache Werte: Buchstaben, Ziffern, . - _ /)
  [[ "$2" =~ ^[A-Za-z0-9._/-]+$ ]] || fehler "Ungueltiger Wert fuer $1: $2"
  sed -i -E "s|^($1=)[^ #]*|\1$2|" "$3"
}
pw() { openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 20; }

CONF="$ZIEL/schulung.conf"
if [ -n "$ALTE_CONF" ] && [ "$NEUE_KONFIG" = 0 ]; then
  log "Vorhandene schulung.conf bleibt erhalten. Fassung aus dem Repository: $ZIEL/schulung.conf.repo"
  install -m 600 "$SRC/schulung.conf" "$ZIEL/schulung.conf.repo"
  fehlend=$(grep -oE '^[A-Z_][A-Z0-9_]*=' "$SRC/schulung.conf" | while read -r k; do grep -q "^$k" "$CONF" || echo "${k%=}"; done | tr '\n' ' ')
  [ -n "$fehlend" ] && log "HINWEIS: In der vorhandenen schulung.conf fehlen neue Eintraege: $fehlend(siehe schulung.conf.repo oder --neue-konfig)"
  alt_name=$(wert SERVER_NAME "$CONF"); neu_name=$(wert SERVER_NAME "$SRC/schulung.conf")
  [ "$alt_name" = "$neu_name" ] || log "HINWEIS: Vorhandene schulung.conf ist fuer '$alt_name', die Variante $VARIANTE fuer '$neu_name'."
else
  if [ -n "$ALTE_CONF" ]; then
    cp "$CONF" "$ZIEL/schulung.conf.alt"
    log "schulung.conf wird ersetzt (alte Datei: schulung.conf.alt); Passwoerter werden uebernommen."
  fi
  install -m 600 "$SRC/schulung.conf" "$CONF"
  if [ -n "$ALTE_CONF" ]; then
    for k in CT_ROOT_PASSWORT MARIADB_ROOT_PASSWORT KEYSTORE_PASSWORT DNS; do
      v=$(wert "$k" "$ZIEL/schulung.conf.alt"); [ -n "$v" ] && [[ "$v" != *@@* ]] && setze "$k" "$v" "$CONF"
    done
  fi
fi
chmod 600 "$CONF"

# Platzhalter fuellen: Passwoerter zufaellig, DNS vom Host
for k in CT_ROOT_PASSWORT MARIADB_ROOT_PASSWORT KEYSTORE_PASSWORT; do
  if [[ "$(wert "$k" "$CONF")" == *@@* ]]; then setze "$k" "$(pw)" "$CONF"; log "$k zufaellig erzeugt (steht in $CONF)."; fi
done
if [[ "$(wert DNS "$CONF")" == *@@* ]]; then
  dns=$(awk '/^nameserver/ && $2 !~ /^127\./ && $2 ~ /^[0-9.]+$/ {print $2; exit}' /etc/resolv.conf)
  frage "DNS-Server fuer die Container" "${dns:-1.1.1.1}"
  setze DNS "$ANTWORT" "$CONF"
fi

# Server-IP, Name und Uplink pruefen
SERVER_IP=$(wert SERVER_IP "$CONF"); SERVER_NAME=$(wert SERVER_NAME "$CONF"); UPLINK=$(wert UPLINK "$CONF")
HOST_IPS=" $(hostname -I 2>/dev/null) "
if [[ "$HOST_IPS" != *" $SERVER_IP "* ]] && [ "$(wert SERVER_IP_ZUSATZ "$CONF")" = ja ]; then
  log "SERVER_IP $SERVER_IP ist noch keine Adresse dieses Hosts - netz-einrichten.sh traegt sie zusaetzlich auf $UPLINK ein (SERVER_IP_ZUSATZ=ja)."
elif [[ "$HOST_IPS" != *" $SERVER_IP "* ]]; then
  log "ACHTUNG: SERVER_IP $SERVER_IP ist keine Adresse dieses Hosts (Adressen:$HOST_IPS)."
  vorschlag=$(ip -4 -o addr show "$UPLINK" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
  frage "IP, unter der die Teilnehmer-PCs diesen Server erreichen" "${vorschlag:-$SERVER_IP}"
  SERVER_IP=$ANTWORT; setze SERVER_IP "$SERVER_IP" "$CONF"
fi
if [ "$(hostname -s)" != "$SERVER_NAME" ] && [ "$(wert SERVER_IP_ZUSATZ "$CONF")" = ja ]; then
  log "HINWEIS: Interner Hostname bleibt '$(hostname -s)'; im Netz und im Zertifikat heisst der Server '$SERVER_NAME' ($(wert SERVER_DNS "$CONF"))."
elif [ "$(hostname -s)" != "$SERVER_NAME" ]; then
  log "HINWEIS: Hostname ist '$(hostname -s)', SERVER_NAME in schulung.conf ist '$SERVER_NAME' (steht im Zertifikat)."
  frage "Servername fuer das Zertifikat" "$SERVER_NAME"
  SERVER_NAME=$ANTWORT; setze SERVER_NAME "$SERVER_NAME" "$CONF"
fi
dev=$(ip -4 -o addr show | awk -v ip="$SERVER_IP" '{split($4, a, "/"); if (a[1] == ip) {print $2; exit}}')
if [ -n "$dev" ] && [ "$dev" != "$UPLINK" ]; then
  log "SERVER_IP $SERVER_IP liegt auf $dev, nicht auf $UPLINK - UPLINK wird auf $dev gesetzt."
  setze UPLINK "$dev" "$CONF"
fi
log "Konfiguration: SERVER_NAME=$SERVER_NAME SERVER_IP=$SERVER_IP UPLINK=$(wert UPLINK "$CONF") NETZ=$(wert NETZ_PREFIX "$CONF").0/24 BRIDGE=$(wert BRIDGE "$CONF") DNS=$(wert DNS "$CONF")"

# --- Pruefen (nur lesend) -----------------------------------------------------------
echo
log "=== pruefen.sh (aendert nichts) ==="
PRUEF=$(cd "$ZIEL" && bash ./pruefen.sh 2>&1) || true
echo "$PRUEF"
ACHTUNG=$(grep -c 'ACHTUNG' <<<"$PRUEF" || true)

# --- Einrichtung ---------------------------------------------------------------------
NAECHSTE="cd $ZIEL && ./netz-einrichten.sh && ./vorlage-erstellen.sh && ./backups-importieren.sh && ./vorlage-abschliessen.sh && ./teilnehmer-erstellen.sh alle && bash schild3-web.sh <Anzahl> && bash admin/admin-installieren.sh"
if [ "$EINRICHTEN" = frage ]; then
  echo
  if [ "$(wert NETZ_MODUS "$CONF")" = direkt ]; then
    echo "Modus direkt: Die Container bekommen eigene Adressen an $(wert BRIDGE "$CONF"). Sonst wird am Netz des Hosts nichts geaendert,"
    echo "ausser: SERVER_IP $(wert SERVER_IP "$CONF") wird als zusaetzliche Adresse eingetragen, falls sie fehlt (SERVER_IP_ZUSATZ=$(wert SERVER_IP_ZUSATZ "$CONF"))."
    echo "Die Einrichtung baut die Vorlage (ca. 15 Min., braucht Internet),"
  else
    echo "Die Einrichtung legt die Bridge $(wert BRIDGE "$CONF") mit NAT an, baut die Vorlage (ca. 15 Min., braucht Internet),"
  fi
  echo "legt $(wert ANZAHL "$CONF") Teilnehmer-Container an und installiert Startseite (Port 80) und Admin-Oberflaeche."
  [ "$ACHTUNG" -gt 0 ] && echo "pruefen.sh meldet $ACHTUNG Punkt(e) mit ACHTUNG - bitte erst ansehen."
  if [ "$TTY" = 1 ] && ja_nein "Jetzt einrichten?" n; then EINRICHTEN=ja; else EINRICHTEN=nein; fi
fi
if [ "$EINRICHTEN" != ja ]; then
  echo
  log "Dateien sind installiert. Einrichtung spaeter mit:  bash $ZIEL/install.sh --variante $VARIANTE --einrichten  oder Schritt fuer Schritt:"
  echo "  $NAECHSTE"
  exit 0
fi

cd "$ZIEL"
VORLAGE_ID=$(wert VORLAGE_ID "$CONF"); ANZAHL=$(wert ANZAHL "$CONF")
schritt() { echo; log "=== $* ==="; "$@" || fehler "Schritt '$*' fehlgeschlagen. Nach der Korrektur bash $ZIEL/install.sh --variante $VARIANTE --einrichten erneut starten (fertige Schritte werden uebersprungen)."; }

schritt ./netz-einrichten.sh
if pct config "$VORLAGE_ID" 2>/dev/null | grep -q '^template: 1'; then
  log "Vorlage $VORLAGE_ID ist schon ein Template - Bau und Import werden uebersprungen."
elif pct status "$VORLAGE_ID" >/dev/null 2>&1; then
  fehler "Container $VORLAGE_ID existiert, ist aber noch kein Template (abgebrochener Bau?). Pruefen und ggf. ./alles-loeschen.sh, dann erneut."
else
  schritt ./vorlage-erstellen.sh
  schritt ./backups-importieren.sh
  schritt ./vorlage-abschliessen.sh
fi
schritt ./teilnehmer-erstellen.sh alle
schritt bash schild3-web.sh "$ANZAHL"
schritt bash admin/admin-installieren.sh
schritt ./status.sh

IP=$(wert SERVER_IP "$CONF")
echo
log "=== Fertig ==="
echo "  Startseite:        http://$IP/"
echo "  Admin-Oberflaeche: https://$IP:$(wert ADMIN_PORT "$CONF")/  (Proxmox-Benutzer root)"
if [ "$(wert NETZ_MODUS "$CONF")" = direkt ]; then
  T1="$(wert NETZ_PREFIX "$CONF").$(( $(wert TN_IP_BASIS "$CONF") + 1 ))"
  echo "  Teilnehmer 1:      https://$T1:8443  (SVWS), MariaDB $T1:3306  - Teilnehmer n: eigene Adresse, gleiche Ports"
else
  echo "  Teilnehmer 1:      https://$IP:$(( $(wert SVWS_PORT_BASIS "$CONF") + 1 ))  (SVWS), MariaDB $IP:$(( $(wert DB_PORT_BASIS "$CONF") + 1 ))  - Teilnehmer n: Basis + n"
fi
echo "  Zertifikat fuer die Teilnehmer-PCs: $ZIEL/SVWS-Schulung.cer (auch auf der Startseite zum Herunterladen)"
echo "  Protokoll dieser Installation: $LOGDATEI"
