#!/bin/bash
# Laeuft IM Container (wird von lib.sh hineinkopiert): installiert oder aktualisiert den
# Web-Noten-Manager WeNoM (aus dem SVWS-Server-Release, gleiche Version wie SVWS) auf Port 8445.
#   https://<Container>:8445/   WeNoM (Vue-Client + PHP-API, SQLite-Datenbank in /var/www/wenom/db)
# Bei einem Update bleiben db/app.sqlite und db/client.sec erhalten.
# Zertifikat: dasselbe wie der SVWS-Server (aus dessen Keystore).
# Aufruf: bash wenom-ct.sh <SVWS-Version> <Keystore-Passwort>
set -euo pipefail
V=$1; KSPW=$2
export DEBIAN_FRONTEND=noninteractive
ZIEL=/var/www/wenom
URL="https://github.com/SVWS-NRW/SVWS-Server/releases/download/v$V/WeNoM-$V.zip"

if ! command -v nginx >/dev/null || ! command -v unzip >/dev/null || ! ls /run/php/php*-fpm.sock >/dev/null 2>&1; then
  apt-get update -qq
  apt-get install -y -qq nginx unzip openssl php-fpm php-sqlite3 php-curl php-mbstring >/dev/null
fi
rm -f /etc/nginx/sites-enabled/default
PHPV=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
SOCK=/run/php/php$PHPV-fpm.sock
# PHP: groessere Uploads (Notendaten vom SVWS-Server), wenig RAM im Leerlauf
cat > /etc/php/$PHPV/fpm/conf.d/90-wenom.ini <<'INI'
upload_max_filesize = 200M
post_max_size = 200M
memory_limit = 512M
max_execution_time = 300
INI
POOL=/etc/php/$PHPV/fpm/pool.d/www.conf
sed -i -E 's/^pm = .*/pm = ondemand/; s/^;?pm.process_idle_timeout = .*/pm.process_idle_timeout = 60s/; s/^pm.max_children = .*/pm.max_children = 5/' "$POOL"

# Anwendung laden und austauschen (Datenbank behalten)
TMP=$(mktemp -d)
curl -fsSL --retry 2 -o "$TMP/w.zip" "$URL" || { echo "Download fehlgeschlagen: $URL" >&2; exit 2; }
mkdir "$TMP/neu"; unzip -q "$TMP/w.zip" -d "$TMP/neu"
[ -f "$TMP/neu/public/wenom.php" ] || { echo "public/wenom.php fehlt im Archiv" >&2; exit 3; }
mkdir -p "$TMP/neu/db"
if [ -d "$ZIEL/db" ]; then cp -a "$ZIEL/db/." "$TMP/neu/db/"; fi
echo "$V" > "$TMP/neu/VERSION"
chown -R root:root "$TMP/neu"; chmod -R a+rX "$TMP/neu"
chown -R www-data:www-data "$TMP/neu/db"; chmod 750 "$TMP/neu/db"
rm -rf "$ZIEL.alt"; [ -d "$ZIEL" ] && mv "$ZIEL" "$ZIEL.alt"
mv "$TMP/neu" "$ZIEL"; rm -rf "$ZIEL.alt" "$TMP"

# Zertifikat des SVWS-Servers fuer nginx (auch von der Konferenzuebersicht genutzt)
if [ ! -s /etc/nginx/svws/key.pem ]; then
  KS=/etc/app/svws/conf/keystore/keystore
  mkdir -p /etc/nginx/svws
  P12=$(mktemp -u).p12
  keytool -importkeystore -noprompt -srckeystore "$KS" -srcstorepass "$KSPW" -srcalias svws \
    -destkeystore "$P12" -deststoretype PKCS12 -deststorepass "$KSPW" -destkeypass "$KSPW" >/dev/null 2>&1
  openssl pkcs12 -in "$P12" -passin "pass:$KSPW" -nokeys -clcerts -out /etc/nginx/svws/cert.pem 2>/dev/null
  openssl pkcs12 -in "$P12" -passin "pass:$KSPW" -nocerts -nodes -out /etc/nginx/svws/key.pem 2>/dev/null
  rm -f "$P12"; chmod 600 /etc/nginx/svws/key.pem
fi

# Proxmox-Host (Gateway) darf das Client-Secret lesen, fuer die Startseite des Teilnehmers
GW=$(ip -4 route show default | awk '{print $3; exit}')
cat > /etc/nginx/sites-available/wenom <<NGX
# WeNoM (Schulung) - erzeugt von wenom-ct.sh; entspricht public/.htaccess
server {
    listen 8445 ssl;
    ssl_certificate     /etc/nginx/svws/cert.pem;
    ssl_certificate_key /etc/nginx/svws/key.pem;
    root $ZIEL/public;
    index index.html;
    client_max_body_size 200m;
    add_header X-Robots-Tag "noindex, nofollow" always;
    location ~ /\. { deny all; }
    # Client-Secret nur fuer den Proxmox-Host (Startseite /tln/n holt es ueber /modulstatus/NN/wenom-secret)
    location = /schulung-secret {
        allow 127.0.0.1; allow ${GW:-172.31.10.1}; deny all;
        default_type text/plain; add_header Cache-Control "no-store" always;
        alias $ZIEL/db/client.sec;
    }
    location ~ ^/(api|oauth)(/|\$) {
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$document_root/wenom.php;
        fastcgi_param SCRIPT_NAME /wenom.php;
        fastcgi_param HTTP_AUTHORIZATION \$http_authorization;
        fastcgi_param HTTPS on;
        fastcgi_pass unix:$SOCK;
        fastcgi_read_timeout 300s;
    }
    location = /wenom.php { return 404; }
    location /assets/ { try_files \$uri =404; }
    location / { try_files \$uri /index.html; }
}
NGX
ln -sf /etc/nginx/sites-available/wenom /etc/nginx/sites-enabled/wenom
nginx -t 2>&1 | tail -1
systemctl enable nginx php$PHPV-fpm >/dev/null 2>&1 || true
systemctl restart php$PHPV-fpm
systemctl restart nginx
# SVWS-Server (Java) muss WeNoM unter https://localhost:8445 vertrauen (Synchronisation Notenmodul):
# Schulungszertifikat in den System-Zertifikatsspeicher; das Paket adoptium-ca-certificates uebertraegt es
# ins Java-cacerts. Falls nicht, direkt mit keytool eintragen. Danach SVWS neu starten.
# Erkennung ueber den SHA-256-Fingerabdruck (keytool -list gibt ihn als AB:CD:... aus).
cp /etc/nginx/svws/cert.pem /usr/local/share/ca-certificates/svws-schulung.crt
update-ca-certificates >/dev/null 2>&1 || true
FP=$(openssl x509 -in /etc/nginx/svws/cert.pem -noout -fingerprint -sha256 | cut -d= -f2)
if ! keytool -list -cacerts -storepass changeit 2>/dev/null | grep -qF "(SHA-256): $FP"; then
  keytool -importcert -noprompt -cacerts -storepass changeit -alias svws-schulung -file /etc/nginx/svws/cert.pem >/dev/null 2>&1 || echo "WARNUNG: Zertifikat nicht ins Java-cacerts eingetragen"
fi
if ! [ -f /etc/app/svws/.cacerts-ok ] || ! cmp -s /etc/nginx/svws/cert.pem /etc/app/svws/.cacerts-ok; then
  cp /etc/nginx/svws/cert.pem /etc/app/svws/.cacerts-ok
  systemctl restart svws
fi

# Erster Aufruf legt Datenbank und Client-Secret an (Antwort 401/403 ist hier normal)
curl -sk -o /dev/null -X POST https://127.0.0.1:8445/oauth/token || true
[ -s "$ZIEL/db/client.sec" ] && echo "Client-Secret: $ZIEL/db/client.sec" || echo "WARNUNG: client.sec wurde (noch) nicht angelegt"
echo "WeNoM $V bereit auf Port 8445 (PHP $PHPV)"
