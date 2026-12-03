#!/bin/bash
# Schritt 2: Baut den Vorlage-Container (Debian 13 + MariaDB + SVWS-Server + Konferenzuebersicht + WeNoM).
# Danach: backups-importieren.sh, dann vorlage-abschliessen.sh
source "$(dirname "$0")/lib.sh"

ID=$VORLAGE_ID
IP=$(vorlage_ip)

if id_belegt "$ID"; then
  if ist_schulungs_ct "$ID"; then
    fehler "Vorlage $ID existiert bereits. Erst Teilnehmer und Vorlage loeschen (alles-loeschen.sh)."
  fi
  fehler "ID $ID ist von einem anderen Gast belegt. VORLAGE_ID in schulung.conf aendern."
fi
ip_frei_oder_fehler "$IP" "$ID" "Vorlage"
ip link show "$BRIDGE" >/dev/null 2>&1 || fehler "Bridge $BRIDGE fehlt. Erst ./netz-einrichten.sh ausfuehren."

# Namen/Adressen im Zertifikat: Proxmox-Host (SERVER_NAME, SERVER_DNS, SERVER_IP, SERVER_WEITERE_IPS),
# im Modus direkt zusaetzlich alle moeglichen Teilnehmer-Adressen
SAN_IPS="$(server_san)"
PRUEF_IP=$SERVER_IP
if netz_direkt; then
  # alle Adressen, die Teilnehmer bekommen koennen (hoechstens 20, unterhalb der Vorlage-Adresse)
  bis=$(( TN_IP_BASIS + 20 )); (( VORLAGE_IP_ENDE > TN_IP_BASIS && VORLAGE_IP_ENDE - 1 < bis )) && bis=$(( VORLAGE_IP_ENDE - 1 ))
  (( bis > 254 )) && bis=254
  for (( i = TN_IP_BASIS + 1; i <= bis; i++ )); do SAN_IPS+=",IP:${NETZ_PREFIX}.$i"; done
  PRUEF_IP=$(tn_ip "$ANZAHL")
fi

log "Suche Container-Vorlage '$CT_VORLAGE_MUSTER' ..."
pveam update >/dev/null || log "WARNUNG: pveam update meldet Fehler - nehme die vorhandene Liste"
ARCH=$(dpkg --print-architecture)
TEMPLATE=$(pveam available --section system | awk '{print $2}' | grep -E "^${CT_VORLAGE_MUSTER}_.*_${ARCH}\.tar\.(zst|xz|gz)$" | sort -V | tail -1)
[ -n "$TEMPLATE" ] || fehler "Keine Container-Vorlage '$CT_VORLAGE_MUSTER' fuer $ARCH gefunden."
if ! pveam list "$VORLAGEN_SPEICHER" | grep -q "$TEMPLATE"; then
  log "Lade $TEMPLATE ..."
  pveam download "$VORLAGEN_SPEICHER" "$TEMPLATE" >/dev/null
fi

log "Lege Container $ID an (IP $IP, $RAM_MB MB RAM)"
pct create "$ID" "$VORLAGEN_SPEICHER:vztmpl/$TEMPLATE" \
  --hostname svws --cores "$CORES" --memory "$RAM_MB" --swap "$SWAP_MB" \
  --rootfs "$STORAGE:$DISK_GB" \
  --net0 "name=eth0,bridge=$BRIDGE,ip=$IP/$NETZ_MASKE,gw=$GATEWAY" --nameserver "$DNS" \
  --unprivileged 1 --features nesting=1 --timezone Europe/Berlin \
  --password "$CT_ROOT_PASSWORT" \
  --description "$MARKER Vorlage (Debian 13, MariaDB, SVWS $SVWS_VERSION, Konferenz ${KONFERENZ_VERSION:-keine}, WeNoM $WENOM)" >/dev/null
pct start "$ID"
log "Warte auf Netz im Container ..."
warte_auf_netz "$ID"

log "Schreibe Installationsdateien in den Container"
TMP=$(mktemp -d)
cat > "$TMP/env" <<EOF
CREATE_MARIADB=J
CREATE_KEYSTORE=J
MARIADB_ROOT_PASSWORD=${MARIADB_ROOT_PASSWORT}
MARIADB_HOST=localhost
APP_PATH=/opt/app/svws
CONF_PATH=/etc/app/svws/conf
APP_PORT=8443
SVWS_TLS_KEYSTORE_PATH=/etc/app/svws/conf/keystore
SVWS_TLS_KEYSTORE_PASSWORD=${KEYSTORE_PASSWORT}
SVWS_TLS_KEY_ALIAS=svws
INPUT_COMMON_NAME=${SERVER_NAME}
INPUT_ORGANIZATIONAL_UNIT=Schulung
INPUT_ORGANIZATION=SVWS-Schulung
INPUT_LOCALITY=NRW
INPUT_STATE=NRW
INPUT_COUNTRY=DE
validity_days=3650
EOF
cat > "$TMP/cnf" <<EOF
[mariadb]
bind-address = 0.0.0.0
skip-name-resolve = ON
innodb_buffer_pool_size = ${INNODB_MB}M
innodb_log_file_size = 128M
innodb_flush_log_at_trx_commit = 2
EOF
cat > "$TMP/run.sh" <<EOF
#!/bin/bash
set -ex
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y wget curl unzip gettext ca-certificates
echo "mariadb-server mariadb-server/feedback boolean false" | debconf-set-selections
cd /root/svws-install
V=${SVWS_VERSION}
wget -q https://github.com/SVWS-NRW/SVWS-Server/releases/download/v\$V/install-\$V.sh
wget -q https://github.com/SVWS-NRW/SVWS-Server/releases/download/v\$V/linux-installer-\$V.tar.gz
chmod +x install-\$V.sh
./install-\$V.sh
# Zertifikat fuer alle Namen/IPs, unter denen die Teilnehmer den Server erreichen
# Vorhandenen Schulungs-Keystore wiederverwenden (dann bleibt SVWS-Schulung.cer auf den PCs gueltig),
# aber nur, wenn er sich oeffnen laesst und SERVER_IP, (falls gesetzt) SERVER_DNS und (Modus direkt) die Teilnehmer-Adressen enthaelt.
KS=/etc/app/svws/conf/keystore/keystore
ALT=/root/svws-install/keystore-alt
if [ -f \$ALT ] && keytool -list -v -keystore \$ALT -alias svws -storepass ${KEYSTORE_PASSWORT} 2>/dev/null > /root/svws-install/ks.txt \\
   && grep -q "IPAddress: ${PRUEF_IP}\$" /root/svws-install/ks.txt && grep -q "IPAddress: ${SERVER_IP}\$" /root/svws-install/ks.txt \\
   && { [ -z "${SERVER_DNS}" ] || grep -q "DNSName: ${SERVER_DNS}\$" /root/svws-install/ks.txt; }; then
  echo "Verwende vorhandenen Schulungs-Keystore"
  cp \$ALT \$KS
else
rm -f \$KS
keytool -genkey -noprompt -alias svws -validity 3650 -keyalg RSA -keysize 2048 \\
  -dname "CN=${SERVER_NAME}, OU=Schulung, O=SVWS-Schulung, C=DE" \\
  -ext "SAN=${SAN_IPS},DNS:localhost,IP:127.0.0.1,DNS:svws" \\
  -keystore \$KS -storepass ${KEYSTORE_PASSWORT} -keypass ${KEYSTORE_PASSWORT}
fi
keytool -export -rfc -keystore \$KS -alias svws -file /root/SVWS-Schulung.cer -storepass ${KEYSTORE_PASSWORT}
chown -R svws:svws /etc/app/svws/conf
# MariaDB: Einstellungen der Schulung, root auch aus dem Netz (nur Schulung!)
mkdir -p /etc/mysql/mariadb.conf.d
cp /root/svws-install/90-schulung.cnf /etc/mysql/mariadb.conf.d/90-schulung.cnf
mariadb -uroot -p'${MARIADB_ROOT_PASSWORT}' -e "CREATE USER IF NOT EXISTS 'root'@'%' IDENTIFIED BY '${MARIADB_ROOT_PASSWORT}'; GRANT ALL PRIVILEGES ON *.* TO 'root'@'%' WITH GRANT OPTION; ALTER USER 'root'@'localhost' IDENTIFIED VIA mysql_native_password USING PASSWORD('${MARIADB_ROOT_PASSWORT}') OR unix_socket; FLUSH PRIVILEGES;"
systemctl restart mariadb
systemctl restart svws
EOF
gast "$ID" "mkdir -p /root/svws-install"
pct push "$ID" "$TMP/env" /root/svws-install/.env --perms 600
pct push "$ID" "$TMP/cnf" /root/svws-install/90-schulung.cnf --perms 644
pct push "$ID" "$TMP/run.sh" /root/svws-install/run.sh --perms 755
KEYSTORE_DATEI="$SKRIPT_DIR/svws-keystore"
if [ -f "$KEYSTORE_DATEI" ]; then
  log "Gesicherter Keystore vorhanden - wird wiederverwendet, wenn er $PRUEF_IP enthaelt"
  pct push "$ID" "$KEYSTORE_DATEI" /root/svws-install/keystore-alt --perms 600
fi
rm -rf "$TMP"

log "Installiere MariaDB und SVWS-Server im Container (dauert einige Minuten) ..."
if ! gast "$ID" "bash /root/svws-install/run.sh < /dev/null > /root/svws-install/run.log 2>&1"; then
  gast "$ID" "tail -30 /root/svws-install/run.log" || true
  fehler "Installation im Container $ID fehlgeschlagen (Protokoll im Container: /root/svws-install/run.log)"
fi
warte_auf_svws "$IP"
konferenz_installieren "$ID" || fehler "Konferenzuebersicht konnte in der Vorlage nicht installiert werden."
wenom_installieren "$ID" || fehler "WeNoM konnte in der Vorlage nicht installiert werden."
if gast "$ID" "grep -q 'Verwende vorhandenen Schulungs-Keystore' /root/svws-install/run.log"; then
  log "Zertifikat unveraendert (gesicherter Keystore) - SVWS-Schulung.cer auf den PCs bleibt gueltig."
else
  log "NEUES Zertifikat erzeugt - SVWS-Schulung.cer muss neu auf die Teilnehmer-PCs."
fi
pct pull "$ID" /root/SVWS-Schulung.cer "$SKRIPT_DIR/SVWS-Schulung.cer"
pct pull "$ID" /etc/app/svws/conf/keystore/keystore "$KEYSTORE_DATEI"
chmod 600 "$KEYSTORE_DATEI"
log "Vorlage-Container laeuft: SVWS unter https://$IP:8443"
log "Zertifikat fuer die Teilnehmer-PCs: $SKRIPT_DIR/SVWS-Schulung.cer"
log "Weiter mit: ./backups-importieren.sh"
