#!/bin/bash
# Sichert die Vorlage (Container 9000) mit vzdump auf den Speicher BACKUP_SPEICHER (Standard: local).
# Aufruf: ./vorlage-sichern.sh
source "$(dirname "$0")/lib.sh"
SPEICHER=${BACKUP_SPEICHER:-local}
ist_schulungs_ct "$VORLAGE_ID" || fehler "Vorlage $VORLAGE_ID fehlt oder gehoert nicht zur Schulung - nichts zu sichern."
# Platz: eine Sicherung der Vorlage ist etwa 1 GB gross; mindestens 4 GB frei lassen
frei_kb=$(pvesm status --storage "$SPEICHER" 2>/dev/null | awk 'NR==2 {print $6}')
[ -n "$frei_kb" ] || fehler "Speicher '$SPEICHER' nicht gefunden."
(( frei_kb > 4000000 )) || fehler "Zu wenig Platz auf '$SPEICHER': frei $((frei_kb/1024)) MB. Alte Sicherungen loeschen."
log "Sichere Vorlage $VORLAGE_ID (SVWS $SVWS_VERSION) nach '$SPEICHER' ..."
vzdump "$VORLAGE_ID" --storage "$SPEICHER" --mode stop --compress zstd \
  --notes-template "$MARKER Vorlage, SVWS $SVWS_VERSION" 2>&1 | grep -vE '^INFO: +[0-9]+%' || true
datei=$(ls -t /var/lib/vz/dump/vzdump-lxc-"$VORLAGE_ID"-*.tar.zst 2>/dev/null | head -1)
[ -n "$datei" ] && [ "$(stat -c %Y "$datei")" -gt $(( $(date +%s) - 3600 )) ] || fehler "Sicherung fehlgeschlagen."
log "Fertig: $(basename "$datei") ($(du -h "$datei" | cut -f1)). Frei auf $SPEICHER: $(df -h --output=avail /var/lib/vz | tail -1 | tr -d ' ')"
