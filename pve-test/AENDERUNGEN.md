# Änderungen an den Schulungsskripten

## 27.11.2026: Schritt 1, Anpassung an pve und Lösch-Sperre (nur lokal)

Sicherung des alten Stands: `_sicherung_2026-11-27\`

| Datei | Änderung |
|---|---|
| schulung.conf | `SERVER_NAME=pve`, `SERVER_IP=192.168.178.12`; neu: `MARKER=SVWS-Schulung` und `GESCHUETZTE_IDS="200 201 202 203"` |
| lib.sh | neue Prüfungen: `id_belegt` (VM oder CT im ganzen Cluster), `ist_schulungs_vm` (nur VMs mit Vermerk, nie geschützte IDs), `konfig_pruefen` (bricht ab, wenn eine Schulungs-ID auf einer geschützten ID läge), `port_belegt` / `ports_pruefen`. `tn_loeschen` löscht nur noch Schulungs-VMs, `tn_anlegen` prüft ID und Ports vorher. |
| netz-einrichten.sh | bricht ab, wenn die Bridge, das Subnetz oder eine Route schon anderweitig belegt ist; fährt mit `ifup` nur die neue Bridge hoch statt `ifreload -a` |
| vorlage-erstellen.sh | bricht ab, wenn die Vorlagen-ID von einem fremden Gast belegt ist oder die Bridge fehlt |
| vorlage-abschliessen.sh, backups-importieren.sh | arbeiten nur mit einer Vorlage, die den Vermerk trägt |
| teilnehmer-erstellen.sh | überspringt IDs fremder Gäste mit einer Warnung |
| zuruecksetzen.sh, alles-loeschen.sh | löschen nur Gäste mit dem Vermerk, fremde werden mit einer Warnung übersprungen |
| status.sh | zeigt die IP statt des Namens und „FREMD“ bei fremden Gästen |
| **pruefen.sh (neu)** | prüft nur lesend: Gäste, freie IDs, Bridge, Subnetz, Ports, RAM, Speicher, Internet |

Getestet: `bash -n` für alle Skripte und die Schutzlogik mit Platzhalter-Befehlen am PC. Auf pve ist noch nichts ausgeführt.

## 27.11.2026: Netz und Testlauf mit 2 VMs auf pve

- `schulung.conf`: `BRIDGE=vmbr1`, `NETZ_PREFIX=10.10.10`, neu `NETZ_VORHANDEN=ja` (das vorhandene Netz der Container-Variante wird mitbenutzt, `/etc/network/interfaces` bleibt unverändert). `GESCHUETZTE_IDS` um 500 ergänzt.
- `lib.sh`: neu `ip_belegt` (keine VM bekommt eine IP, die ein anderer Gast schon hat).
- `netz-einrichten.sh`: Bei `NETZ_VORHANDEN=ja` prüft es nur Bridge, Gateway, Forwarding und NAT.

Testlauf auf pve (VMs 9000, 101, 102):

| Test | Ergebnis |
|---|---|
| Vorlage bauen (Debian 13, MariaDB 12.3.4, SVWS 1.5.1) | ok, 4 Minuten |
| 5 Backups importieren (bk_entenhausen, gs_lindenhof, gy_stadtwall, rs_02_2026, sk_hammerbach) | ok, 5,5 Minuten, Revision 80 |
| Template + VMs 101/102 anlegen | ok, je 3 Sekunden |
| Vom PC: https://192.168.178.12:8401 und :8402, Anmeldung Admin ohne Passwort | ok (HTTP 200), falsches Passwort wird abgelehnt (401) |
| Vom PC: MariaDB über 3401/3402 | ok (MariaDB 12.3.4 antwortet) |
| Zertifikat | enthält pve, 192.168.178.12, localhost, svws |
| Zurücksetzen von Teilnehmer 1 | ok, 8 Sekunden, Änderung weg, SVWS nach 20 Sekunden wieder bereit |
| Lösch-Sperre (200, 201, 500 auch ohne Schutzliste als fremd erkannt) | ok |
| Konfiguration der Container 200, 201, 500, Netzwerkdatei, schild3-nat.sh, NAT-Regeln | unverändert (Prüfsummen gleich) |

## 27.11.2026: Umstellung auf Container (LXC)

Grund: Der Zielserver (64 GB RAM, 24 Kerne) soll 20 Teilnehmer gleichzeitig tragen. VMs mit je 3 GB wären zu knapp. Die VM-Fassung liegt in `_sicherung_vm-variante_2026-11-27\`.

- Alle Skripte arbeiten jetzt mit `pct` statt `qm`. Vorlage = Container 9000 aus der Proxmox-Vorlage `debian-13-standard` (unprivilegiert, nesting=1), Teilnehmer = verknüpfte Klone 101–120.
- Nummern, IPs und Ports sind gleich geblieben: Container 100+n, 10.10.10.(100+n), SVWS 8400+n, MariaDB 3400+n.
- `schulung.conf`: `RAM_MB=2560` (Obergrenze), `SWAP_MB=512`, `INNODB_MB=256`, `DISK_GB=12`, `CT_VORLAGE_MUSTER`, `VORLAGEN_SPEICHER`, `CT_ROOT_PASSWORT`. Container 500 ist gelöscht und nicht mehr in der Schutzliste.
- `status.sh` zeigt den RAM-Verbrauch je Container.
- `schild3-web.sh` (neu im Ordner): liest Ports, IPs, Benutzer und Datenbanken aus `schulung.conf` und `backups\`.
- Test-VMs 101, 102, 9000 auf pve gelöscht.

Testlauf (Container) auf pve: Vorlage 4 Min., Import 7 Min., Klone je 4 s, Anmeldung über 8401/8402 ok, MariaDB 3401/3402 ok, Zurücksetzen 9–13 s, nach pve-Neustart automatisch wieder da, RAM je Container 0,6 GB (Leerlauf) bis 0,86 GB (nach Abfragen).

## 27.11.2026: Admin-Oberfläche (Weboberfläche für alle Skripte)

Adresse: **https://192.168.178.12:8450/**, Anmeldung mit dem Proxmox-Benutzer `root` und dem Proxmox-Passwort (wie unter Port 8006).

| Datei | Änderung |
|---|---|
| **admin/** (neu) | `svws-admin.py` (kleiner Webdienst, nur Python-Standardbibliothek, lauscht nur auf 127.0.0.1:8451), `index.html`, `app.js`, `app.css`, `admin-installieren.sh`, `admin-entfernen.sh` |
| **teilnehmer-steuern.sh** (neu) | `start`, `stop`, `neustart`, `loeschen`, `log` für einzelne Teilnehmer; fasst nur Container mit Vermerk an |
| schulung.conf | neu (optional): `ADMIN_PORT=8450`, `ADMIN_NETZ="192.168.0.0/16"`, `ADMIN_BENUTZER=root@pam`. Sicherung auf pve: `/root/schulung/schulung.conf.vor-admin` |

Die übrigen Skripte sind unverändert. Die Oberfläche ruft immer die Skripte auf, die Löschsperre greift also weiter.

Funktionen: Übersicht aller Teilnehmer (Zustand, SVWS bereit, IP, Ports, RAM), je Teilnehmer und für eine Auswahl Starten, Stoppen, Neu starten, Anlegen, Zurücksetzen, Löschen, SVWS-Protokoll; Vorlage bauen, Backups importieren, Vorlage abschließen; status.sh, pruefen.sh, Netz prüfen, Startseite neu erzeugen, Alles löschen (nur mit Eintippen von LOESCHEN). Jede Aktion läuft als Auftrag mit Live-Ausgabe, frühere Aufträge bleiben abrufbar.

Absicherung: nur HTTPS (Kopie des Proxmox-Zertifikats in /etc/svws-admin), nur aus 192.168.0.0/16 (Teilnehmer-Container 10.10.10.x werden abgewiesen), Anmeldung wird von Proxmox geprüft, nach 5 Fehlversuchen 5 Minuten Sperre, Abmeldung nach 2 Stunden ohne Klick, keine freie Befehlseingabe (feste Aktionsliste, Teilnehmernummern 1..ANZAHL), Schutz gegen fremde Seiten (CSRF-Token), Rückfrage bei Zurücksetzen/Löschen. Protokolle und Prüfspur (wer hat wann was ausgelöst): `/var/log/svws-admin/` (`audit.log`).

Auf pve installiert und getestet: Seite über HTTPS 200, ohne Anmeldung 401, falsches Passwort 403, http auf 8450 wird auf https umgeleitet, aus Container 101 gesperrt (403), Startseite :80 und SVWS :8401 unverändert erreichbar, 200/201 als gesperrt erkannt, Stoppen/Starten von Teilnehmer 2 und SVWS-Protokoll über den Auftragsweg ok, Statusabfrage 1 Sekunde.

Zielserver: Ordner wie gehabt kopieren, ggf. `ADMIN_NETZ` in schulung.conf anpassen, dann `bash admin/admin-installieren.sh`. Entfernen: `bash admin/admin-entfernen.sh`.

## 27.11.2026: Admin-Oberfläche – Rahmen je Zeile und SchILD3-Verbindungsdateien

- `admin/app.css`: jede Teilnehmer-Zeile hat einen Rahmen mit abgerundeten Ecken.
- **verbindungsdateien-erstellen.sh** (neu): erzeugt für jeden Teilnehmer und jede Datenbank aus `backups\` eine SchILD3-Verbindungsdatei `<schema>_Tln_NN.con` (Server SERVER_IP, Port 3400+n, Benutzer svwsschulung, SVWS SERVER_IP:8400+n) in `verbindungsdateien/Tln_NN/` und eine `verbindungsdateien.zip`. Format wie von SchILD3 erzeugt (CRLF), geprüft gegen `RS_02_2026_Tln_02.con`.
- `schulung.conf`: neu `SCHILD_PASSWORT_CON` = das Kennwort SvwsSchema2026, wie SchILD3 es verschlüsselt (übernommen aus `RS_02_2026_Tln_01.con`). SchILD3 verschlüsselt mit Zufallsanteil, das Verfahren ist nicht offen; deshalb wird der verschlüsselte Wert aus einer echten Datei übernommen. Ändert sich SCHEMA_PASSWORT, in SchILD3 eine Verbindung mit dem neuen Kennwort speichern und deren `Password=`-Zeile hier eintragen.
- Admin-Oberfläche: Knopf „Verbindungsdateien neu erstellen“, Download „Alle als ZIP“ und je Teilnehmer der Link „.con“ (ZIP mit seinen 5 Dateien). Downloads nur nach Anmeldung, im audit.log vermerkt.

## 27.11.2026: SVWS-Update und Sicherung der Vorlage per Klick

Neue Skripte (alle nutzen die Löschsperre aus lib.sh):

| Datei | Zweck |
|---|---|
| svws-version-pruefen.sh `<V>` | nur lesend: gibt es `install-<V>.sh` und `linux-installer-<V>.tar.gz` im GitHub-Release v`<V>`? |
| vorlage-sichern.sh | `vzdump 9000 --storage local --mode stop --compress zstd`, Notiz mit SVWS-Version; bricht ab bei weniger als 4 GB frei. Sicherung ca. 575 MB, 20 Sekunden |
| vorlage-wiederherstellen.sh `<Datei>` | nur wenn keine Teilnehmer-Container existieren; ersetzt die Vorlage 9000 durch die Sicherung und setzt SVWS_VERSION in schulung.conf auf deren Version zurück |
| vorlage-sicherung-loeschen.sh `<Datei>` | löscht eine Sicherung (mit Log und Notiz) |
| vorlage-aktualisieren.sh `<V>` | 1. Version prüfen (vor jeder Änderung), 2. alte Vorlage sichern, 3. SVWS_VERSION setzen, 4. alles löschen, 5. Vorlage bauen, Backups importieren, abschließen, 6. die vorher vorhandenen Teilnehmer neu anlegen. Bricht beim ersten Fehler ab und nennt den Weg zurück |

Admin-Oberfläche: Bereich „Vorlage und SVWS-Update“ mit Versionsfeld, „Version prüfen“, „Vorlage aktualisieren …“ (UPDATE eintippen), „Vorlage jetzt sichern“, Liste der Sicherungen mit „Wiederherstellen“ und „Löschen“; die bisherigen Einzelschritte sind darunter aufklappbar. Dateinamen und Versionen werden im Dienst und in den Skripten geprüft.

Getestet auf pve: Version 1.5.1 gefunden, 9.9.9 abgelehnt (404); Sicherung der Vorlage ok (574 MB, 18 s, / danach 21 GB frei); Wiederherstellen verweigert, solange Teilnehmer existieren; ungültiger Dateiname abgelehnt; schulung.conf unverändert. Nicht getestet: der komplette Durchlauf „Vorlage aktualisieren“ und das tatsächliche Wiederherstellen (beide löschen alle Teilnehmer-Container).

Nachträge nach Prüfung durch den Update-Thread:
- **Zertifikat bleibt gleich:** `vorlage-erstellen.sh` verwendet `/root/schulung/svws-keystore` wieder, wenn er sich öffnen lässt und für SERVER_IP ausgestellt ist; sonst wird wie bisher ein neuer erzeugt (z. B. auf dem Zielserver mit anderer IP). Nach jedem Bau wird der Keystore dorthin gesichert, das Protokoll sagt, ob das Zertifikat neu ist. Der aktuelle Keystore wurde aus Container 101 geholt; sein Fingerabdruck stimmt mit der verteilten SVWS-Schulung.cer überein (A6:FB:…:B8:D5). `vorlage-aktualisieren.sh` holt ihn sonst selbst aus einem laufenden Teilnehmer. Sicherung der alten Fassung: `_sicherung_2026-11-27\vorlage-erstellen_vor-keystore.sh`.
- **Gestoppte Teilnehmer bleiben gestoppt:** `vorlage-aktualisieren.sh` merkt sich den Zustand und stoppt diese nach dem Neuanlegen wieder.
- **schulung.conf auf dem PC:** `vorlage-aktualisieren.sh` und `vorlage-wiederherstellen.sh` ändern SVWS_VERSION nur auf pve und weisen am Ende darauf hin, die PC-Kopie anzupassen.
- **Zertifikat auf dem PC war veraltet:** `SVWS-Schulung.cer` im PC-Ordner stammte noch aus der VM-Variante (Fingerabdruck 5F:61:…:AD:72). Ersetzt durch das aktuelle von pve (A6:FB:…:B8:D5, das liefern die Container über 8401 aus). Alte Datei: `_sicherung_2026-11-27\SVWS-Schulung_vm-variante.cer`.

## 27.11.2026, 15:15: Vorfall „kein Datenbankzugriff“ und Wiederherstellung

- **Ursache:** Die über die Admin-Oberfläche neu gebaute Vorlage (14:56) wurde ohne Datenbank-Import abgeschlossen (15:01). Die Teilnehmer hatten nur die System-Datenbanken, keine Schemata und keinen Benutzer svwsschulung. Der SchILD3-Client meldete deshalb „#28000 Access denied for user 'svwsschulung'“.
- **Schutz:** `vorlage-abschliessen.sh` bricht jetzt ab, wenn in der Vorlage keine Datenbanken sind (zählt die Schemata per SHOW DATABASES, bevor das Template entsteht).
- **Behoben:** Die 10 leeren Teilnehmer-Container wurden gelöscht, die Vorlage aus der Sicherung vom 14:28 (SVWS 1.5.1, 5 Datenbanken, Zertifikat A6:FB:…:B8:D5) wiederhergestellt und die Teilnehmer 1–10 mit `teilnehmer-erstellen.sh` neu angelegt. Freigabe von Klaus im Thread („Vorlage aus Sicherung 14:28 wiederherstellen“).
- **Geprüft:** Alle 5 Datenbanken vorhanden; Benutzer svwsschulung mit Rechten auf alle 5 Schemata; Anmeldung als svwsschulung in Container 101 ok; SVWS in Containern antwortet (200); Portweiterleitungen 8401/8410 aus dem Netz 200, Datenbankports 3401/3402 aus dem Netz offen; Keystore in Container 101 = gesicherte Datei.
- **Offen:** Ob die verschlüsselte Passwortzeile aus `RS_02_2026_Tln_01.con` mit SvwsSchema2026 funktioniert, prüft Klaus im SchILD3-Client. Hinweis: Auf pve lassen sich die Portweiterleitungen nicht mit curl auf die eigene Adresse testen (der Verkehr läuft nicht über PREROUTING); Tests aus dem Netz sind maßgeblich.
- Umbenannt: Knopf „Backups importieren“ heißt in der Admin-Oberfläche jetzt „sqlite-Backups importieren“ (Anleitung und Oberfläche). Die Funktion ist unverändert, es ist dasselbe Skript `backups-importieren.sh`.

## 27.11.2026, 15:37: backups-importieren.sh mit HTTP/1.1

- Ursache für Fehlercode 92 (curl): Beim Hochladen der 88 MB großen bk_entenhausen-Datei brach die HTTP/2-Verbindung ab. Das Skript brach daraufhin ab, der SVWS-Server schrieb aber weiter.
- Änderung: curl mit `--http1.1 --retry 2 --retry-all-errors`. Ein Import ersetzt das Schema gleichen Namens, daher ist ein erneuter Versuch unbedenklich.
- Vorher-Fassung: `_sicherung_2026-11-27\backups-importieren_vor-http11.sh`. Eingespielt auf pve auf Freigabe von Klaus im Thread.

## 27.11.2026, 16:17: Admin-Oberfläche mit Schulungszertifikat

- Ursache der Sicherheitswarnung: admin-installieren.sh hatte das Proxmox-Zertifikat von pve (`/etc/pve/local/pve-ssl.pem`) kopiert. Der Browser kennt die Proxmox-CA nicht, Klaus' importierte SVWS-Schulung.cer passte nicht.
- Änderung auf pve (auf Freigabe von Klaus im Thread): `/etc/svws-admin/cert.pem` und `key.pem` enthalten jetzt das Schulungszertifikat aus `svws-keystore` (Fingerabdruck A6:FB:…:B8:D5, gleich wie SVWS-Schulung.cer). Die bisherigen Dateien liegen als `/root/svws-admin-cert-proxmox.bak` und `/root/svws-admin-key-proxmox.bak`. nginx neu geladen.
- Geprüft: Port 8450 liefert A6:FB:…:B8:D5, mit der SVWS-Schulung.cer als CA wird die Seite mit HTTP 200 akzeptiert.
- Hinweis: admin-installieren.sh kopiert weiterhin das Proxmox-Zertifikat. Beim nächsten Lauf der Installation auf dem Zielserver muss die Zeile angepasst oder das Schulungszertifikat wieder eingesetzt werden. Das ist noch nicht im Skript umgesetzt.

## 27.11.2026, 16:21: Proxmox-Webzertifikat durch Schulungszertifikat ersetzt

Auf Freigabe von Klaus im Thread („Freigabe: Proxmox-Webzertifikat durch Schulungszertifikat ersetzen“).

- Port 8006 (Proxmox-Oberfläche) liefert jetzt das Schulungszertifikat (Fingerabdruck A6:FB:…:B8:D5), gleich wie SVWS-Schulung.cer. Mit dieser Datei als Vertrauensanker antwortet 8006 mit HTTP 200.
- Dateien: `/etc/pve/local/pve-ssl.pem` und `pve-ssl.key` (Besitzer root:www-data, Rechte unverändert 640). Gelesen aus `svws-keystore`, Schlüssel und Zertifikat geprüft (gleiche Modulus).
- Sicherung der alten Dateien: `/root/pve-ssl-backup-20261127/` (pve-ssl.pem, pve-ssl.key). Zurück: die beiden Dateien dorthin kopieren und `systemctl restart pveproxy`.
- `pveproxy` neu gestartet (nur die Web-Oberfläche, Gäste laufen weiter). Gäste 101–110 laufen, 200/201 unverändert gestoppt.
- Ausnahme: `install` funktioniert auf /etc/pve nicht (pmxcfs). Deshalb wurde der Inhalt mit `cat` geschrieben.

## 27.11.2026, 17:40: Konferenzübersicht und WeNoM im Container, Admin-Oberfläche, Anleitung

- **Konferenzübersicht** (SVWS-Conference, `KONFERENZ_VERSION=1.0.1`, Host-Port 8500+n → Container 8444): `konferenz-ct.sh` (im Container: nginx, App, impressum.js, Proxy /db, /status an SVWS 8443, gleiches Zertifikat), `konferenz-aktualisieren.sh [V] [TN…]` / `pruefen V`.
- **WeNoM** (`WENOM=ja`, Version = SVWS_VERSION aus dem SVWS-Release, Host-Port 8600+n → Container 8445): `wenom-ct.sh` (nginx + PHP 8.4-FPM, Regeln der .htaccess, db/ bleibt bei Update erhalten, Schulungszertifikat in Java-cacerts per update-ca-certificates, SVWS-Neustart nur bei neuem Zertifikat), `wenom-aktualisieren.sh [TN…]`. Ein eigenes WeNoM-Installationsskript gibt es auf GitHub nicht (install-1.5.1.sh installiert nur SVWS).
- `lib.sh`: Ports, Hookscript-Regeln 8500+n/8600+n, `tn_anlegen` installiert fehlende Module nach. `vorlage-erstellen.sh` installiert beide Module. `status.sh` mit Spalten Konferenz/WeNoM. `svws-version-pruefen.sh` prüft auch WeNoM-<V>.zip. Neu: `module-einstellen.sh konferenz <V>|aus`, `wenom ja|nein`.
- Admin-Oberfläche: „Module der Vorlage“, Spalten Konferenz/WeNoM (Link oder „–“), Sammelknöpfe „Konferenz einspielen“ / „WeNoM einspielen“. Sicherung `_sicherung_2026-11-27\admin_vor-module\`, auf pve `/root/schulung/admin.vor-module`.
- Auf pve getestet und eingespielt (Freigaben von Klaus im Thread): beide Module nur in CT 101 (8501/8601 vom PC 200), Teilnehmer 2–10 bewusst noch ohne Module. Vorlage 9000 unverändert (enthält die Module erst beim nächsten Neubau).
- Anleitung: Kapitel 7 „Teilnehmerliste und Links“, neues Kapitel 7b, Kapitel 8–11 ergänzt. Neu: `Teilnehmer-Links.pdf` (Übersicht und 20 Kärtchen zum Ausschneiden). Alte Anleitung: `_sicherung_2026-11-27\SVWS-Schulungsumgebung_pve_vor-module.*`.
- Fehler „faecher[19]: kuerzel muss ein String sein“ (Konferenzübersicht): Fach PraLern in rs_02_2026 ohne Statistik-Kürzel; 29 Fächer betroffen. Testkopie `D:\Desktop\Studio-BRA\enm_korrigiert.json`.

## 27.11.2026 abends: Persönliche Startseite je Teilnehmer-PC (lokal gebaut)

Sicherung: `_sicherung_2026-11-27\schild3-web_vor-pc-zuordnung.sh`, `_sicherung_2026-11-27\admin_vor-pc-zuordnung\`

| Datei | Änderung |
|---|---|
| **pc-zuordnung.sh (neu)** | pflegt `pc-zuordnung.conf` (Zeilen „IP Nummer“, `STARTSEITE_UMLEITEN=ja/nein`) und schreibt `/etc/nginx/conf.d/schild3-pc-zuordnung.conf` (nginx-`map` auf `$remote_addr`), danach `nginx -t` und `reload`; bei Fehler alte Fassung zurück |
| schild3-web.sh | neu `location = /start` (eingetragener PC → /tln/n, sonst /tln/) und `location = /` (eingetragener PC → /tln/n, wenn STARTSEITE_UMLEITEN=ja); legt die map-Datei an, falls sie fehlt; prüft /start. Hauptseite für alle unter /index.html |
| admin/ | Karte „Server“ → „Persönliche Startseite je PC“: Liste bearbeiten, fortlaufend füllen, „Diesen PC hinzufügen“, Speichern und anwenden (`/api/pc-zuordnung`, Aktion `pc_anwenden`) |
| SVWS-Schulungsumgebung_pve.html/.pdf | neues Kapitel 7a, Skript-Übersicht und Admin-Tabelle ergänzt |

Kein Zugriffsschutz: /tln/n von Hand bleibt erreichbar.

## 27.11.2026 abends: Admin-Oberfläche mit Karteireitern

admin/index.html, app.js, app.css: Reiter Container, Vorlage, Server, Startseiten (Reiter steht in der Adresse, z. B. #vorlage); „Startseite neu erzeugen“ und die PC-Zuordnung liegen jetzt unter Startseiten. Sicherung: `_sicherung_2026-11-27\admin_vor-reitern\`. Anleitung Kapitel 9b angepasst.

## 28.11.2026: Verbindungsdateien holen die PCs selbst vom Server (auf pve eingespielt)

| Datei | Änderung |
|---|---|
| verbindungsdateien-erstellen.sh | erzeugt zusätzlich `verbindungsdateien/pc/tln_<n>.zip` (nur die .con-Dateien eines Teilnehmers) und legt sie, wenn nginx da ist, nach `/var/lib/schild3-verbindungsdateien/` (Austausch des Ordners in einem Schritt) |
| schild3-web.sh | neu `location = /verbindungsdateien.zip`: PC aus `pc-zuordnung.conf` bekommt nur `tln_<n>.zip`, nicht zugeordnete PCs 403, noch nicht erstellt 404; Kopfzeile `X-SchILD3-Teilnehmer`; Prüfung „127.0.0.1 bekommt 403“ |
| **verteilung/ (neu)** | Inhalt für den Ordner „Schild-Schulung“ im Schulungsraum: `Verbindungsdateien holen.cmd` (Server-Adresse oben eintragen; `-Still` für Autostart) und `verbindungsdateien-holen.ps1` (lädt ohne Proxy, prüft die ZIP, entfernt alte `*_Tln_nn.con` anderer Teilnehmer, schreibt nach `C:\SVWS-Arbeitsverzeichnis\Connection-Files`). Ältere Freigabe-Variante in `verteilung\_alt-freigabe-variante\` |

Gleiche Änderung in `github/svws-schulungsserver/pve-test` und `svwsadh`.
Getestet in Docker (Debian trixie + nginx, Windows-PC als Teilnehmer 5): 403, 404, Probelauf, echter Lauf über die .cmd, Server aus; Dateien bytegleich.
Auf dem Server einspielen: Skripte nach /root/schulung, `bash schild3-web.sh`, dann `bash verbindungsdateien-erstellen.sh` (oder Admin-Knopf). Kein Zugriffsschutz über die IP hinaus.
Am 28.11.2026 11:55 nach Klaus' Freigabe auf pve eingespielt: beide Skripte nach /root/schulung, `schild3-web.sh` und `verbindungsdateien-erstellen.sh` gelaufen (alle Prüfungen OK, 20 ZIPs in /var/lib/schild3-verbindungsdateien). Sicherung: `/root/vd-verteilung-sicherung-20261128/` (alte Skripte, nginx+webroot-tgz, alte verbindungsdateien). Vom PC 192.168.178.27 (Testeintrag Tln 1) über die .cmd geholt: 6 Dateien, bytegleich mit dem Server; Startseite und Admin-Oberfläche unverändert erreichbar.

## 28.11.2026 mittags: Knopf „Verbindungsdateien holen“ auf der persönlichen Startseite (auf pve eingespielt)

| Datei | Änderung |
|---|---|
| schild3-web.sh (eingebettete tln.html) | Karte „SchILD3“: Knopf „Verbindungsdateien holen“ (Adresse `svws-holen:holen`) und Prüfzeile per HEAD `/verbindungsdateien.zip`: „Für diesen PC: Teilnehmer n“ / Warnung, wenn der PC zu einem anderen Teilnehmer gehört / Knopf grau bei 403 bzw. 404; Hinweistext und Link „Dateien als ZIP herunterladen“. Sicherung der alten Fassung: Scratchpad `schild3-web.sh.vor-knopf`, außerdem Git-Stand 12780e1 |
| verteilung/verbindungsdateien-holen.ps1 | meldet bei jedem Lauf (außer Probelauf) für den Windows-Benutzer die Adresse `svws-holen:` an (HKCU\Software\Classes\svws-holen → `"…\Verbindungsdateien holen.cmd" -Knopf`), keine Adminrechte; neuer Schalter `-Knopf` |
| verteilung/Verbindungsdateien holen.cmd | `-Knopf`: Fenster schließt sich nach Erfolg nach 5 s, bei Fehler bleibt es offen |

Getestet in Docker + eingebautem Browser: Anzeige Teilnehmer 5, Warnung auf /tln/3, grauer Knopf ohne Zuordnung; `svws-holen:holen` über die Windows-Shell startet das Skript und holt die Dateien (Testeintrag in HKCU danach wieder entfernt). Der eingebaute Browser der Claude-App gibt solche Adressen nicht an Windows weiter, der Klick in Edge/Chrome ist noch ungetestet.
Am 28.11.2026 12:10 nach Klaus' Freigabe auf pve eingespielt (nur schild3-web.sh; Sicherung `/root/knopf-sicherung-20261128/`: alte schild3-web.sh, nginx+webroot-tgz). Alle Prüfungen OK; von Klaus' PC: /tln/1 zeigt Knopf und „Für diesen PC: Teilnehmer 1.“
Nachtrag 28.11.2026 12:20 (auf pve eingespielt): Hinweistext unter dem Knopf, Link „Dateien als ZIP herunterladen“ und Zeile „Ports nicht vertauschen …“ auf Klaus' Wunsch aus der SchILD3-Karte entfernt. Vorherige Fassung: `/root/knopf-sicherung-20261128/schild3-web.sh.mit-hinweistext`.
Nachtrag 28.11.2026 12:30 (auf pve eingespielt): Knöpfe „← Zurück“ (oben und unten) und „Startseite“ aus tln.html entfernt, gilt auch für die Auswahlseite /tln/. Vorherige Fassung: `/root/knopf-sicherung-20261128/schild3-web.sh.mit-zurueck-knoepfen`.

## 29.11.2026: Dokumentations-Knöpfe auf den Teilnehmerseiten, Admin-Reiter „Termine“ (auf pve eingespielt)

| Datei | Änderung |
|---|---|
| admin/index.html, app.js, app.css | neuer Reiter **Termine** (`#termine`): Schalter „Offizielle Dokumentation“ (https://svws.nrw.de/dokumentation) an/aus; „Unsere Dokumentation“: nach Terminkalender / immer S1 / immer R1 / immer R2 / aus; Vorschau „Heute sehen die Teilnehmer …“; Kalender mit zwei Monaten (Farbe wählen, Tage anklicken oder darüberziehen, zweiter Klick leert); Liste „Nächste Termine“ |
| admin/svws-admin.py | `GET/POST /api/termine` (prüft Datum, s1/r1/r2, Modus, CSRF; höchstens 1000 Tage), speichert `doku-termine.json` neben schulung.conf und veröffentlicht sie als `/var/www/schild3/doku.json` (`SVWS_WEBROOT`); Audit-Zeile `TERMINE …`; Anfragen bis 100 kB |
| schild3-web.sh (eingebettete tln.html) | Kasten **Dokumentation** oben auf /tln/n: „Offizielle Dokumentation“ und „Unsere Dokumentation S1/R1/R2“ → `/anleitung/s1/` usw. Liest `/doku.json` alle 30 s, „heute“ nach der Serverzeit. Ohne Knopf verschwindet der Kasten |
| schild3-web.sh | kopiert `doku-termine.json` nach `$WEBROOT/doku.json`, sonst Standard (offiziell an, eigene nach Kalender); Prüfung `/doku.json` |

Lokal im Testmodus getestet, am 29.11.2026 auf pve eingespielt (dort mit der Passwort-Tabelle der Teilnehmerseite, die im Repo bewusst fehlt). Im Repo nur die Doku-Teile in die vorhandene tln.html eingesetzt.

## 29.11.2026: Admin-Reiter „Moderation“, Teilnehmer-Kacheln auf der Startseite

| Datei | Änderung |
|---|---|
| admin/index.html, app.js, app.css | neuer Reiter **Moderation**: 10 Zeilen Name + E-Mail, „Speichern“, je Zeile Schalter **aktiv/inaktiv** (Klick speichert sofort) |
| admin/svws-admin.py | `GET/POST /api/moderation` (≤ 10 Zeilen, Prüfung von Name/E-Mail, CSRF), `moderation.json` neben schulung.conf, veröffentlicht nur die aktiven als `/var/www/schild3/moderation.json`; Hintergrund-Thread schreibt alle 20 s `/var/www/schild3/teilnehmer.json` (vorhandene Teilnehmer-Container) |
| schild3-web.sh (eingebettete Seiten) | Hauptseite: Kacheln svws01 … svwsNN nach vorhandenen Containern und Bereich „Moderation“ aus `/moderation.json`; /tln/ ebenso; /tln/n mit Karte „Moderation“. Aktualisierung alle 30 s ohne Neubau der Container |
| schild3-web.sh | erzeugt `/moderation.json` und `/teilnehmer.json`, beide in der Abschlussprüfung |

Lokal im Testmodus getestet und am 29.11.2026 auf pve eingespielt.

Nachtrag: Reiter „Moderation“ mit ▲ ▼ zum Verschieben (Reihenfolge gilt auch auf den Startseiten); Kasten „Moderation“ auf /tln/n oben über „Dokumentation“.

Nachtrag: Reiter „Vorlage“: „Module der Vorlage“ als einheitliche Tabelle (Modul | Version | in der Vorlage | neue Version | Knöpfe), nur Versionsnummern, Beschreibungstexte entfernt (Hinweis als Tooltip an der Überschrift).

## 02.12.2026: SchILD3-Client verteilen

Wie svwsadh (siehe `../svwsadh/AENDERUNGEN-svwsadh.md`): `schild3-client.sh`, Admin-Reiter Server „SchILD3-Client für die Teilnehmer-PCs“, Lehrer-PC-Skript in `../verteilung/`.
