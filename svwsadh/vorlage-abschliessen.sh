#!/bin/bash
# Schritt 4: Macht den laufenden Vorlage-Container zum Proxmox-Template.
# Danach ist der Inhalt (Datenbanken!) eingefroren = Ausgangszustand fuer alle Teilnehmer.
source "$(dirname "$0")/lib.sh"
ID=$VORLAGE_ID
ct_existiert "$ID" || fehler "Vorlage-Container $ID existiert nicht."
ist_schulungs_ct "$ID" || fehler "Container $ID gehoert nicht zur Schulung (Vermerk '$MARKER' fehlt) - wird nicht angefasst."
ist_template "$ID" && fehler "Container $ID ist bereits ein Template."

# Schutz: ohne importierte Datenbanken waere jeder Teilnehmer leer
pct status "$ID" | grep -q running || pct start "$ID"
anz=0
for i in $(seq 1 30); do
  if anz=$(gast "$ID" "mariadb -uroot -p'$MARIADB_ROOT_PASSWORT' -N -e 'SHOW DATABASES'" 2>/dev/null | grep -cvE '^(information_schema|mysql|performance_schema|sys)$'); then break; fi
  anz=0; sleep 2
done
[ "${anz:-0}" -gt 0 ] || fehler "In der Vorlage sind keine Datenbanken. Erst ./backups-importieren.sh ausfuehren."
log "Datenbanken in der Vorlage: $anz"

log "Bereinige die Vorlage (Installationsreste, Protokolle) ..."
gast "$ID" "rm -rf /root/svws-install; apt-get clean; journalctl --vacuum-time=1s >/dev/null 2>&1; : > /etc/machine-id; sync" || fehler "Bereinigung fehlgeschlagen"
log "Fahre die Vorlage herunter ..."
pct shutdown "$ID" --timeout 180 || pct stop "$ID"
pct template "$ID"
log "Vorlage $ID ist jetzt ein Template. Weiter mit: ./teilnehmer-erstellen.sh alle"
