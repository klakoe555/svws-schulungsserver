#!/bin/bash
# Ergaenzt die nginx-Seite der Admin-Oberflaeche um das Hochladen von sqlite-Backups
# (eigener Abschnitt mit grossem Upload-Limit; sonst bleibt alles bei 16k). Mehrfach ausfuehrbar.
# Wird von admin-installieren.sh und install.sh aufgerufen; aendert sonst nichts (Zertifikat, erlaubte Netze bleiben).
set -euo pipefail
SITE=/etc/nginx/sites-available/svws-admin
[ -f "$SITE" ] || { echo "nginx-Seite $SITE fehlt (Admin-Oberflaeche nicht installiert) - nichts zu tun."; exit 0; }
if grep -q "location = /api/backup-hochladen" "$SITE"; then
  echo "nginx: Hochladen von Backups ist schon eingerichtet."
  exit 0
fi
INTERN=$(sed -n 's#.*proxy_pass http://127.0.0.1:\([0-9]*\);.*#\1#p' "$SITE" | head -1)
INTERN=${INTERN:-8451}
cp "$SITE" "$SITE.vor-hochladen"
BLOCK="    location = /api/backup-hochladen {
        client_max_body_size 1100m;
        proxy_request_buffering off;
        proxy_pass http://127.0.0.1:$INTERN;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header Host \$host;
        proxy_read_timeout 900s;
        proxy_send_timeout 900s;
        add_header Strict-Transport-Security \"max-age=31536000\" always;
    }"
awk -v block="$BLOCK" '/^    location \/ \{/ && !done { print block; done = 1 } { print }' "$SITE.vor-hochladen" > "$SITE"
if nginx -t 2>/dev/null; then
  systemctl reload nginx
  echo "nginx: Hochladen von Backups eingerichtet (bis 1 GB je Datei)."
else
  cp "$SITE.vor-hochladen" "$SITE"
  echo "WARNUNG: nginx-Pruefung fehlgeschlagen, alte Seite wiederhergestellt. Hochladen geht noch nicht." >&2
  exit 1
fi
