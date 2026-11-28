#!/bin/bash
# Persoenliche Startseite je Teilnehmer-PC: ordnet die feste IP eines PCs einer Teilnehmernummer zu.
# Ruft ein zugeordneter PC http://<Server>/start auf (oder, wenn eingeschaltet, schon http://<Server>/),
# leitet nginx ihn direkt auf seine Seite /tln/n weiter. Unbekannte PCs bekommen die normale Auswahl.
# HINWEIS: Das ist Bequemlichkeit, kein Zugriffsschutz. /tln/5 von Hand eingetippt geht weiterhin.
#
# Die Zuordnung steht in pc-zuordnung.conf (neben diesem Skript). Aufrufe:
#   bash pc-zuordnung.sh                         # anzeigen
#   bash pc-zuordnung.sh setzen 192.168.178.101 1
#   bash pc-zuordnung.sh entfernen 192.168.178.101
#   bash pc-zuordnung.sh schema 192.168.178.101 [Anzahl]   # erste IP = Tln 1, naechste = Tln 2, ... (ersetzt alle Eintraege)
#   bash pc-zuordnung.sh leeren                  # alle Eintraege entfernen
#   bash pc-zuordnung.sh startseite ja|nein      # ja = auch http://<Server>/ leitet weiter
#   bash pc-zuordnung.sh anwenden                # nginx-Datei neu schreiben und nginx neu laden
# Jede Aenderung wird auf dem Proxmox-Host sofort angewendet (wenn nginx vorhanden ist).
# Die Hauptstartseite bleibt fuer alle unter http://<Server>/index.html erreichbar.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATEI="$DIR/pc-zuordnung.conf"
NGX="/etc/nginx/conf.d/schild3-pc-zuordnung.conf"
ANZAHL=$(set +u; source "$DIR/schulung.conf" 2>/dev/null; echo "${ANZAHL:-20}")

fehler() { echo "FEHLER: $*" >&2; exit 1; }

ip_ok() {
  local ip=$1 o
  [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for o in "${BASH_REMATCH[@]:1}"; do [ $((10#$o)) -le 255 ] || return 1; done
  # keine fuehrenden Nullen (nginx vergleicht die Adresse als Text)
  [ "$ip" = "$((10#${BASH_REMATCH[1]})).$((10#${BASH_REMATCH[2]})).$((10#${BASH_REMATCH[3]})).$((10#${BASH_REMATCH[4]}))" ]
}
hat_ip() { awk -v ip="$1" '$1==ip {f=1} END {exit !f}' <<<"$EINTRAEGE"; }
ohne_ip() { awk -v ip="$1" '$1!=ip && NF' <<<"$EINTRAEGE"; }
tn_ok() { [[ "$1" =~ ^[0-9]{1,2}$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 20 ]; }

neue_datei() {
  cat > "$DATEI" <<'TXT'
# Zuordnung Teilnehmer-PC -> persoenliche Startseite /tln/n (gepflegt mit pc-zuordnung.sh oder in der Admin-Oberflaeche)
# Bequemlichkeit, kein Zugriffsschutz: /tln/n von Hand eingetippt geht weiterhin.
# STARTSEITE_UMLEITEN=ja: auch http://<Server>/ leitet zugeordnete PCs weiter; nein: nur http://<Server>/start
STARTSEITE_UMLEITEN=ja
# IP-Adresse des PCs   Teilnehmernummer
TXT
}

lesen() {  # setzt UMLEITEN und EINTRAEGE ("ip n" je Zeile, nach Nummer sortiert)
  [ -f "$DATEI" ] || neue_datei
  UMLEITEN=$(sed -n 's/^[[:space:]]*STARTSEITE_UMLEITEN=\([a-z]*\).*/\1/p' "$DATEI" | tail -1)
  [ "$UMLEITEN" = "nein" ] || UMLEITEN=ja
  EINTRAEGE=""
  local zeile ip n nr=0
  while IFS= read -r zeile || [ -n "$zeile" ]; do
    nr=$((nr + 1))
    zeile=${zeile%%#*}; zeile=${zeile//$'\r'/}
    [[ "$zeile" =~ ^[[:space:]]*$ ]] && continue
    [[ "$zeile" =~ ^[[:space:]]*STARTSEITE_UMLEITEN= ]] && continue
    read -r ip n _ <<<"$zeile"
    ip_ok "$ip" && tn_ok "${n:-}" || { echo "WARNUNG: Zeile $nr in pc-zuordnung.conf ungueltig, wird ignoriert: $zeile" >&2; continue; }
    if hat_ip "$ip"; then echo "WARNUNG: $ip steht doppelt in pc-zuordnung.conf, nur der erste Eintrag gilt." >&2; continue; fi
    EINTRAEGE+="$ip $((10#$n))"$'\n'
  done < "$DATEI"
  EINTRAEGE=$(printf '%s' "$EINTRAEGE" | sort -k2,2n -k1,1V)
}

schreiben() {
  local tmp="$DATEI.neu"
  {
    grep -E '^[[:space:]]*#' "$DATEI" 2>/dev/null | grep -v 'IP-Adresse des PCs' || true
    echo "STARTSEITE_UMLEITEN=$UMLEITEN"
    echo "# IP-Adresse des PCs   Teilnehmernummer"
    [ -n "$EINTRAEGE" ] && awk '{printf "%-20s %s\n", $1, $2}' <<<"$EINTRAEGE"
  } > "$tmp"
  mv -f "$tmp" "$DATEI"
}

anzeigen() {
  lesen
  echo "Zuordnung aus $DATEI"
  echo "Auch http://<Server>/ leitet weiter: $UMLEITEN   (immer: http://<Server>/start)"
  if [ -z "$EINTRAEGE" ]; then echo "Keine PCs zugeordnet - alle bekommen die normale Auswahl."; return; fi
  printf '%-17s %-4s %s\n' "PC-IP" "TN" "Startseite"
  while read -r ip n; do printf '%-17s %-4s /tln/%s (svws%02d)\n' "$ip" "$n" "$n" "$n"; done <<<"$EINTRAEGE"
  local fehlend=""
  for n in $(seq 1 "$ANZAHL"); do awk -v n="$n" '$2==n {f=1} END {exit !f}' <<<"$EINTRAEGE" || fehlend+=" $n"; done
  [ -z "$fehlend" ] || echo "Ohne PC: Teilnehmer$fehlend"
}

nginx_datei() {  # schreibt die map-Datei fuer nginx (http-Kontext, conf.d)
  lesen
  [ -d /etc/nginx/conf.d ] || { echo "Kein nginx auf diesem Rechner - nur pc-zuordnung.conf geaendert."; return 1; }
  local tmp; tmp=$(mktemp)
  {
    echo "# erzeugt von pc-zuordnung.sh aus $DATEI - nicht von Hand aendern"
    echo "map \$remote_addr \$schild3_pc_tln {"
    echo "    default \"\";"
    [ -n "$EINTRAEGE" ] && awk '{printf "    %s %s;\n", $1, $2}' <<<"$EINTRAEGE"
    echo "}"
    echo "# fuer http://<Server>/ (STARTSEITE_UMLEITEN=$UMLEITEN)"
    if [ "$UMLEITEN" = "ja" ]; then
      echo "map \$remote_addr \$schild3_pc_root { default \$schild3_pc_tln; }"
    else
      echo "map \$remote_addr \$schild3_pc_root { default \"\"; }"
    fi
  } > "$tmp"
  if [ -f "$NGX" ]; then cp -f "$NGX" "$NGX.vorher"; fi
  install -m 644 "$tmp" "$NGX"; rm -f "$tmp"
}

anwenden() {
  if ! nginx_datei; then return 0; fi
  if ! grep -qs 'schild3_pc_tln' /etc/nginx/sites-available/schild3; then
    echo "HINWEIS: Die Startseite kennt die Weiterleitung noch nicht. Einmal 'bash schild3-web.sh' ausfuehren (bzw. 'Startseite neu erzeugen')."
  fi
  if nginx -t >/dev/null 2>&1; then
    systemctl reload nginx
    echo "Angewendet: nginx neu geladen."
  else
    nginx -t || true
    if [ -f "$NGX.vorher" ]; then cp -f "$NGX.vorher" "$NGX"; else rm -f "$NGX"; fi
    fehler "nginx lehnt die neue Zuordnung ab - alte Fassung wiederhergestellt."
  fi
}

befehl=${1:-anzeigen}; shift || true
case "$befehl" in
  anzeigen|"") anzeigen ;;
  setzen)
    [ $# -eq 2 ] || fehler "Aufruf: pc-zuordnung.sh setzen <IP> <Teilnehmernummer>"
    ip_ok "$1" || fehler "Ungueltige IP-Adresse: $1"
    tn_ok "$2" || fehler "Teilnehmernummer muss 1-20 sein: $2"
    lesen
    EINTRAEGE=$( { ohne_ip "$1"; echo "$1 $((10#$2))"; } | sort -k2,2n -k1,1V)
    schreiben; echo "Gesetzt: $1 -> /tln/$((10#$2))"; anwenden; anzeigen ;;
  entfernen)
    [ $# -eq 1 ] || fehler "Aufruf: pc-zuordnung.sh entfernen <IP>"
    lesen
    hat_ip "$1" || fehler "$1 ist nicht zugeordnet."
    EINTRAEGE=$(ohne_ip "$1")
    schreiben; echo "Entfernt: $1"; anwenden; anzeigen ;;
  schema)
    [ $# -ge 1 ] || fehler "Aufruf: pc-zuordnung.sh schema <IP von Teilnehmer 1> [Anzahl]"
    ip_ok "$1" || fehler "Ungueltige IP-Adresse: $1"
    anz=${2:-$ANZAHL}; tn_ok "$anz" || fehler "Anzahl muss 1-20 sein: $anz"
    vorn=${1%.*}; letzte=${1##*.}
    [ $((letzte + anz - 1)) -le 254 ] || fehler "Mit $anz PCs ab $1 wuerde die letzte Stelle ueber 254 gehen."
    lesen; EINTRAEGE=""
    for n in $(seq 1 "$anz"); do EINTRAEGE+="$vorn.$((letzte + n - 1)) $n"$'\n'; done
    EINTRAEGE=${EINTRAEGE%$'\n'}
    schreiben; echo "Schema: $1 = Tln 1 ... $vorn.$((letzte + anz - 1)) = Tln $anz"; anwenden; anzeigen ;;
  leeren)
    lesen; EINTRAEGE=""; schreiben; echo "Alle Eintraege entfernt."; anwenden; anzeigen ;;
  startseite)
    [[ "${1:-}" =~ ^(ja|nein)$ ]] || fehler "Aufruf: pc-zuordnung.sh startseite ja|nein"
    lesen; UMLEITEN=$1; schreiben; echo "Auch http://<Server>/ leitet weiter: $UMLEITEN"; anwenden ;;
  anwenden) lesen; anwenden; anzeigen ;;
  nginx-datei) nginx_datei || true ;;   # fuer schild3-web.sh: nur Datei schreiben, nginx nicht neu laden
  -h|--help) sed -n 2,16p "$0" ;;
  *) fehler "Unbekannter Befehl: $befehl (anzeigen, setzen, entfernen, schema, leeren, startseite, anwenden)" ;;
esac
