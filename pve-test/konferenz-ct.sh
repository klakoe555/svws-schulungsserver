#!/bin/bash
# Laeuft IM Container (wird von lib.sh hineinkopiert): installiert oder aktualisiert die
# SVWS-Konferenzuebersicht (github.com/SVWS-NRW/SVWS-Conference) als Webseite auf Port 8444.
#   https://<Container>:8444/          Konferenzuebersicht (HTML-Anwendung)
#   https://<Container>:8444/db/...    wird an den SVWS-Server (127.0.0.1:8443) weitergereicht,
#                                      damit "Server verbinden" ohne CORS-Probleme funktioniert
# Zertifikat: dasselbe wie der SVWS-Server (aus dessen Keystore).
# Aufruf: bash konferenz-ct.sh <Version> <Keystore-Passwort>
set -euo pipefail
V=$1; KSPW=$2
export DEBIAN_FRONTEND=noninteractive
ZIEL=/var/www/konferenz
URL="https://github.com/SVWS-NRW/SVWS-Conference/releases/download/v$V/SVWS-Conference-$V-webserver.zip"

if ! command -v nginx >/dev/null || ! command -v unzip >/dev/null; then
  apt-get update -qq
  apt-get install -y -qq nginx unzip openssl >/dev/null
fi
rm -f /etc/nginx/sites-enabled/default

# Anwendung laden und austauschen
TMP=$(mktemp -d)
curl -fsSL --retry 2 -o "$TMP/k.zip" "$URL" || { echo "Download fehlgeschlagen: $URL" >&2; exit 2; }
mkdir "$TMP/neu"; unzip -q "$TMP/k.zip" -d "$TMP/neu"
# Manche Archive haben einen Oberordner
[ -f "$TMP/neu/index.html" ] || { sub=$(dirname "$(find "$TMP/neu" -name index.html | head -1)"); mv "$sub" "$TMP/neu2"; rm -rf "$TMP/neu"; mv "$TMP/neu2" "$TMP/neu"; }
[ -f "$TMP/neu/index.html" ] || { echo "index.html fehlt im Archiv" >&2; exit 3; }
cat > "$TMP/neu/impressum.js" <<'IMP'
window.__IMPRESSUM_MARKDOWN__ = `**SVWS-Schulungsumgebung**

Diese Konferenzuebersicht laeuft im Schulungs-Container und dient nur der Fortbildung.
Es werden ausschliesslich Testdaten verwendet. Alle Daten bleiben im Browser bzw. im Schulungs-Container.`;
IMP
echo "$V" > "$TMP/neu/VERSION"
chmod -R a+rX "$TMP/neu"
rm -rf "$ZIEL.alt"; [ -d "$ZIEL" ] && mv "$ZIEL" "$ZIEL.alt"
mv "$TMP/neu" "$ZIEL"; rm -rf "$ZIEL.alt" "$TMP"

# Zertifikat des SVWS-Servers fuer nginx bereitstellen
KS=/etc/app/svws/conf/keystore/keystore
mkdir -p /etc/nginx/svws
P12=$(mktemp -u).p12
keytool -importkeystore -noprompt -srckeystore "$KS" -srcstorepass "$KSPW" -srcalias svws \
  -destkeystore "$P12" -deststoretype PKCS12 -deststorepass "$KSPW" -destkeypass "$KSPW" >/dev/null 2>&1
openssl pkcs12 -in "$P12" -passin "pass:$KSPW" -nokeys -clcerts -out /etc/nginx/svws/cert.pem 2>/dev/null
openssl pkcs12 -in "$P12" -passin "pass:$KSPW" -nocerts -nodes -out /etc/nginx/svws/key.pem 2>/dev/null
rm -f "$P12"; chmod 600 /etc/nginx/svws/key.pem

cat > /etc/nginx/sites-available/konferenz <<'NGX'
# SVWS-Konferenzuebersicht (Schulung) - erzeugt von konferenz-ct.sh
server {
    listen 8444 ssl;
    ssl_certificate     /etc/nginx/svws/cert.pem;
    ssl_certificate_key /etc/nginx/svws/key.pem;
    root /var/www/konferenz;
    index index.html;
    client_max_body_size 200m;
    # optionale Server-Hilfsschnittstelle der Desktop-Fassung gibt es hier nicht:
    # die Anwendung faellt dann auf den direkten Zugriff (gleiche Adresse) zurueck
    location ^~ /api/svws/ { return 404; }
    location = /VERSION { default_type text/plain; }
    location / { try_files $uri $uri/ @svws; }
    location @svws {
        proxy_pass https://127.0.0.1:8443;
        proxy_ssl_verify off;
        proxy_set_header Host $http_host;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 300s;
        proxy_request_buffering off;
    }
}
NGX
ln -sf /etc/nginx/sites-available/konferenz /etc/nginx/sites-enabled/konferenz
nginx -t 2>&1 | tail -1
systemctl enable nginx >/dev/null 2>&1 || true
systemctl restart nginx
echo "Konferenzuebersicht $V bereit auf Port 8444"
