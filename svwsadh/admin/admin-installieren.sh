#!/bin/bash
# Installiert die Admin-Oberflaeche der SVWS-Schulung auf dem Proxmox-Host (als root ausfuehren):
#   bash admin/admin-installieren.sh
# Danach: https://<SERVER_IP>:<ADMIN_PORT>/  (Anmeldung mit dem Proxmox-Benutzer root)
# Mehrfach ausfuehrbar (aktualisiert die Dateien). Entfernen: bash admin/admin-entfernen.sh
#
# Werte aus schulung.conf (optional, sonst Standard):
#   ADMIN_PORT=8450                 HTTPS-Port der Oberflaeche
#   ADMIN_NETZ="192.168.0.0/16"     nur diese Netze duerfen zugreifen (Leerzeichen-getrennt)
#   ADMIN_BENUTZER=root@pam         Proxmox-Benutzer, die sich anmelden duerfen (Komma-getrennt)
set -euo pipefail
ADMIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKRIPT_DIR="$(dirname "$ADMIN_DIR")"
[ "$(id -u)" = "0" ] || { echo "Bitte als root ausfuehren." >&2; exit 1; }
command -v pct >/dev/null || { echo "Das ist kein Proxmox-Host (pct fehlt)." >&2; exit 1; }
[ -f "$SKRIPT_DIR/schulung.conf" ] || { echo "schulung.conf fehlt in $SKRIPT_DIR" >&2; exit 1; }

eval "$(set +u; source "$SKRIPT_DIR/schulung.conf"; echo "ADMIN_PORT=${ADMIN_PORT:-8450}; ADMIN_NETZ='${ADMIN_NETZ:-192.168.0.0/16}'; ADMIN_BENUTZER='${ADMIN_BENUTZER:-root@pam}'; SERVER_IP=${SERVER_IP:-}")"
INTERN_PORT=8451
[[ "$ADMIN_PORT" =~ ^[0-9]+$ ]] || { echo "ADMIN_PORT ungueltig" >&2; exit 1; }
for netz in $ADMIN_NETZ; do
  [[ "$netz" =~ ^[0-9a-fA-F:.]+(/[0-9]+)?$ ]] || { echo "ADMIN_NETZ ungueltig: $netz" >&2; exit 1; }
done
[[ "$ADMIN_BENUTZER" =~ ^[A-Za-z0-9@._,-]+$ ]] || { echo "ADMIN_BENUTZER ungueltig" >&2; exit 1; }

echo "==> Pruefe Ports"
for p in "$ADMIN_PORT" "$INTERN_PORT"; do
  if ss -Hltn "sport = :$p" | grep -q . && ! systemctl is-active --quiet svws-admin; then
    if ! grep -qs "listen $p " /etc/nginx/sites-enabled/svws-admin; then
      echo "Port $p ist schon belegt - ADMIN_PORT in schulung.conf aendern." >&2; exit 1
    fi
  fi
done
command -v nginx >/dev/null || { echo "==> nginx installieren"; apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y nginx >/dev/null; }
command -v python3 >/dev/null || { echo "python3 fehlt" >&2; exit 1; }

echo "==> Zertifikat (Kopie des Proxmox-Zertifikats)"
install -d -m 700 /etc/svws-admin
install -m 644 /etc/pve/local/pve-ssl.pem /etc/svws-admin/cert.pem
install -m 600 /etc/pve/local/pve-ssl.key /etc/svws-admin/key.pem

chmod 755 "$SKRIPT_DIR"/*.sh "$ADMIN_DIR"/*.sh 2>/dev/null || true
install -d -m 700 /var/log/svws-admin

echo "==> Dienst svws-admin"
cat > /etc/systemd/system/svws-admin.service <<EOF
[Unit]
Description=Admin-Oberflaeche SVWS-Schulung
After=network.target pve-cluster.service

[Service]
Type=simple
Environment=SVWS_SKRIPT_DIR=$SKRIPT_DIR
Environment=SVWS_ADMIN_PORT=$INTERN_PORT
Environment=SVWS_ADMIN_BENUTZER=$ADMIN_BENUTZER
Environment=PYTHONDONTWRITEBYTECODE=1
ExecStart=/usr/bin/python3 $ADMIN_DIR/svws-admin.py
Restart=on-failure
KillMode=process

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable svws-admin >/dev/null 2>&1
systemctl restart svws-admin

echo "==> nginx (Port $ADMIN_PORT, HTTPS, nur aus: $ADMIN_NETZ)"
ERLAUBT="    allow 127.0.0.1;
    allow ::1;"
for netz in $ADMIN_NETZ; do ERLAUBT+="
    allow $netz;"; done
cat > /etc/nginx/sites-available/svws-admin <<EOF
# Admin-Oberflaeche SVWS-Schulung (erzeugt von admin-installieren.sh)
server {
    listen $ADMIN_PORT ssl;
    listen [::]:$ADMIN_PORT ssl;
    server_name _;
    ssl_certificate     /etc/svws-admin/cert.pem;
    ssl_certificate_key /etc/svws-admin/key.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
$ERLAUBT
    deny all;
    client_max_body_size 16k;
    error_page 497 =301 https://\$host:$ADMIN_PORT\$request_uri;
    access_log /var/log/nginx/svws-admin.access.log;
    location / {
        proxy_pass http://127.0.0.1:$INTERN_PORT;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header Host \$host;
        proxy_read_timeout 60s;
        add_header Strict-Transport-Security "max-age=31536000" always;
    }
}
EOF
ln -sf /etc/nginx/sites-available/svws-admin /etc/nginx/sites-enabled/svws-admin
bash "$ADMIN_DIR/nginx-hochladen.sh" >/dev/null || true
nginx -t
systemctl enable nginx >/dev/null 2>&1 || true
systemctl reload nginx || systemctl restart nginx

sleep 1
if curl -sk -o /dev/null -w '%{http_code}' "https://127.0.0.1:$ADMIN_PORT/" | grep -q 200; then
  echo "==> Fertig: https://${SERVER_IP:-<Server-IP>}:$ADMIN_PORT/  (Anmeldung: $ADMIN_BENUTZER mit dem Proxmox-Passwort)"
else
  echo "WARNUNG: Die Oberflaeche antwortet nicht. Pruefen mit: systemctl status svws-admin; journalctl -u svws-admin" >&2
  exit 1
fi
