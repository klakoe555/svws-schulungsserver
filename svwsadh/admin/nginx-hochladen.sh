#!/bin/bash
# Ergaenzt die nginx-Seite der Admin-Oberflaeche um Abschnitte mit groesserem Upload-Limit:
#   /api/backup-hochladen  sqlite-Backups hochladen (bis 1 GB)
#   /api/konfig            schulung.conf speichern (bis 512 KB)
# Sonst bleibt das Limit bei 16k. Mehrfach ausfuehrbar; fehlende Abschnitte werden nachgetragen.
# Wird von admin-installieren.sh und install.sh aufgerufen; aendert sonst nichts (Zertifikat, erlaubte Netze bleiben).
set -euo pipefail
SITE=/etc/nginx/sites-available/svws-admin
[ -f "$SITE" ] || { echo "nginx-Seite $SITE fehlt (Admin-Oberflaeche nicht installiert) - nichts zu tun."; exit 0; }
INTERN=$(sed -n 's#.*proxy_pass http://127.0.0.1:\([0-9]*\);.*#\1#p' "$SITE" | head -1)
INTERN=${INTERN:-8451}

block() {   # $1 = Pfad, $2 = Limit, $3 = Zeitlimit
  printf '%s\n' "    location = $1 {" \
    "        client_max_body_size $2;" \
    "        proxy_request_buffering off;" \
    "        proxy_pass http://127.0.0.1:$INTERN;" \
    "        proxy_set_header X-Real-IP \$remote_addr;" \
    "        proxy_set_header Host \$host;" \
    "        proxy_read_timeout $3;" \
    "        proxy_send_timeout $3;" \
    "        add_header Strict-Transport-Security \"max-age=31536000\" always;" \
    "    }"
}

NEU=""
grep -q "location = /api/backup-hochladen" "$SITE" || NEU+="$(block /api/backup-hochladen 1100m 900s)"$'\n'
grep -q "location = /api/konfig" "$SITE" || NEU+="$(block /api/konfig 512k 60s)"$'\n'
if [ -z "$NEU" ]; then
  echo "nginx: Abschnitte fuer Hochladen/Konfiguration sind schon eingerichtet."
  exit 0
fi
cp "$SITE" "$SITE.vor-hochladen-$(date +%Y%m%d-%H%M%S)"
printf '%s' "$NEU" > "$SITE.block"
# Abschnitte vor "location / {" einfuegen (Datei statt awk -v, damit Sonderzeichen unveraendert bleiben)
awk -v bf="$SITE.block" '/^    location \/ \{/ && !done { while ((getline z < bf) > 0) print z; done = 1 } { print }' "$SITE" > "$SITE.neu"
rm -f "$SITE.block"
cp "$SITE" "$SITE.alt"
mv "$SITE.neu" "$SITE"
if nginx -t 2>/dev/null; then
  rm -f "$SITE.alt"
  systemctl reload nginx
  echo "nginx: Abschnitte fuer Hochladen (bis 1 GB) und Konfiguration (bis 512 KB) eingerichtet."
else
  mv "$SITE.alt" "$SITE"
  echo "WARNUNG: nginx-Pruefung fehlgeschlagen, alte Seite wiederhergestellt." >&2
  exit 1
fi
