#!/bin/bash
# Entfernt die Admin-Oberflaeche wieder (Dienst, nginx-Eintrag, Zertifikatskopie).
# Die Protokolle in /var/log/svws-admin bleiben erhalten. Container werden nicht angefasst.
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "Bitte als root ausfuehren." >&2; exit 1; }
systemctl disable --now svws-admin 2>/dev/null || true
rm -f /etc/systemd/system/svws-admin.service
systemctl daemon-reload
rm -f /etc/nginx/sites-enabled/svws-admin /etc/nginx/sites-available/svws-admin
nginx -t && systemctl reload nginx
rm -rf /etc/svws-admin
echo "Admin-Oberflaeche entfernt (Protokolle bleiben in /var/log/svws-admin)."
