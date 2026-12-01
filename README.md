# SVWS-Schulungsserver (Proxmox, Container)

Skripte für eine SVWS/SchILD3-Schulungsumgebung auf einem Proxmox-Server: Jeder Teilnehmer bekommt einen eigenen Container
mit SVWS-Server, MariaDB, Konferenzübersicht und WeNoM, dazu eine Startseite (Port 80) und eine Admin-Oberfläche (Port 8450).

| Ordner | Wofür |
|---|---|
| `svwsadh/` | **Schulungsnetz**: Proxmox-Host `svwsadh` (10.30.2.2 = `svwsadh.adh.schulen-bochum.nrw`, zusätzlich 10.100.1.100; interner Proxmox-Name `pve`) im Schulungsraum, Standard für `install.sh` |
| `pve-test/` | Testserver `pve` (192.168.178.12), Stand vom 27.11.2026 |
| `backups/` | Schul-Datenbanken (Testdaten), die in die Vorlage importiert werden |
| `install.sh` | Installiert eine der beiden Fassungen auf einem Proxmox-Host |

## Installation im Schulungsnetz (svwsadh, 10.30.2.2)

Auf dem Proxmox-Host als `root` (Shell per SSH `root@10.100.1.100` oder Proxmox → Rechenzentrum → pve → Shell, **nicht** in der Shell des alten Containers 1002 „svwsadh“). Die Adresse 10.30.2.2 richtet erst `netz-einrichten.sh` ein:

```bash
curl -fsSL https://raw.githubusercontent.com/klakoe555/svws-schulungsserver/main/install.sh | bash
```

Das Skript

1. lädt das Repository herunter und kopiert `svwsadh/` nach `/root/schulung`, die Datenbanken nach `/root/schulung/backups`,
2. erzeugt zufällige Passwörter (Container-root, MariaDB-root, Keystore) und trägt sie in `/root/schulung/schulung.conf` ein (nur für root lesbar),
3. übernimmt den DNS-Server des Hosts, prüft `SERVER_IP` und `SERVER_NAME` gegen den Host und fragt bei Abweichung nach,
4. führt `pruefen.sh` aus (ändert nichts) und fragt dann, ob die Einrichtung starten soll.

Die Einrichtung (ca. 20 Minuten, braucht Internet) läuft so ab:
`netz-einrichten.sh` → `vorlage-erstellen.sh` → `backups-importieren.sh` → `vorlage-abschliessen.sh` → `teilnehmer-erstellen.sh alle` → `schild3-web.sh` → `admin/admin-installieren.sh`.
Ist ein Schritt fehlgeschlagen, kann man nach der Korrektur `bash /root/schulung/install.sh --einrichten` erneut starten. Fertige Schritte werden übersprungen.

Ohne Rückfrage direkt einrichten:

```bash
curl -fsSL https://raw.githubusercontent.com/klakoe555/svws-schulungsserver/main/install.sh | bash -s -- --einrichten
```

Ohne Internet auf dem Server: Das Repository als ZIP herunterladen (GitHub → Code → Download ZIP), mit WinSCP/FileZilla auf den Server kopieren, entpacken und `bash svws-schulungsserver-main/install.sh` aufrufen. Für den Bau der Vorlage braucht der Server trotzdem Internet (Debian-Pakete, SVWS von GitHub).

### Optionen von install.sh

| Option | Wirkung |
|---|---|
| `--variante svwsadh\|pve-test` | welche Fassung (Standard `svwsadh`) |
| `--ziel ORDNER` | Zielordner (Standard `/root/schulung`) |
| `--einrichten` | nach dem Kopieren ohne Rückfrage komplett einrichten |
| `--nur-dateien` | nur kopieren und prüfen |
| `--neue-konfig` | vorhandene `schulung.conf` durch die aus dem Repository ersetzen (Passwörter und DNS werden übernommen, alte Datei: `schulung.conf.alt`) |
| `--ohne-backups` | Datenbanken nicht kopieren |
| `-y` | keine Rückfragen |

### Aktualisieren

Den gleichen Befehl noch einmal ausführen. Vorher wird `/root/schulung` (ohne `backups/`) nach `/root/schulung-sicherung-<Datum>.tgz` gesichert.
`schulung.conf`, `pc-zuordnung.conf`, `svws-keystore`, `SVWS-Schulung.cer` und vorhandene Datenbanken bleiben unverändert.
Die neue `schulung.conf` aus dem Repository liegt daneben als `schulung.conf.repo`. Fehlen in der vorhandenen Datei neue Einträge, meldet das Skript das.
Laufende Container werden beim Aktualisieren nicht angefasst.

## Unterschiede svwsadh ↔ pve-test

| Einstellung | pve-test | svwsadh |
|---|---|---|
| `SERVER_NAME` / `SERVER_IP` | pve / 192.168.178.12 | svwsadh / **10.30.2.2** (zusätzliche Adresse auf vmbr0, `SERVER_IP_ZUSATZ=ja`; 10.100.1.100 bleibt, `SERVER_WEITERE_IPS`), `SERVER_DNS=svwsadh.adh.schulen-bochum.nrw` |
| Netz der Container | 10.10.10.0/24 mit NAT (`NETZ_MODUS=nat`, mit den alten Containern 200/201 geteilt) | **`NETZ_MODUS=direkt`**: direkt an vmbr0 im Schulnetz 10.0.0.0/8, **keine** Änderung am Netz des Hosts (keine Bridge, kein NAT, keine Portweiterleitung) |
| `ANZAHL` (Teilnehmer) | 20 (auf pve laufen 10) | 15 (= Teilnehmer-PCs) |
| Container-IPs | 10.10.10.101–120, Vorlage .200 | **10.100.1.2–16** (Teilnehmer n = 10.100.1.(1+n), passend zu PC 10.10.207.(1+n)), Vorlage 10.100.1.20; 10.100.1.1 bleibt bei svwsadh |
| Teilnehmer-Adresse | 192.168.178.12 : 8400+n / 3400+n | **eigene IP des Containers : 8443 / 3306** (Konferenz 8444, WeNoM 8445) |
| `GESCHUETZTE_IDS` | 200 201 202 203 | alle vorhandenen Gäste auf pve (100, 302, 1001, 1002 svwsadh, 2001, 2002, 3001–3008, 3901–3913) |
| `DNS` | 1.1.1.1 | DNS des Hosts (Schul-DNS), von install.sh eingetragen |
| `ADMIN_NETZ` | 192.168.0.0/16 | Lehrer-PC 10.10.207.1, 10.100.1.0/24 und Schulungs-WLAN 10.254.0.0/16 (Referenten-Laptop) |
| PC-Zuordnung | Testeintrag 192.168.178.27 = Tln 1 (nur auf pve) | 10.10.207.2–16 = Teilnehmer 1–15 |

Gleich bleiben: Container-IDs (Vorlage 9000, Teilnehmer ab 101) und Software-Versionen. Die Ports 8400+n/3400+n/8500+n/8600+n gibt es nur im Modus `nat`.
Die Änderungen an den Skripten selbst stehen in [svwsadh/AENDERUNGEN-svwsadh.md](svwsadh/AENDERUNGEN-svwsadh.md).

## Netz im Schulungsraum

- Teilnehmer-PCs: 10.10.207.2–16 (= Teilnehmer 1–15), Lehrer-PC 10.10.207.1. Proxmox-Host svwsadh: **10.30.2.2** (neu, zusätzlich) und 10.100.1.100 (Netz 10.0.0.0/8, Gateway/DNS 10.0.0.1). Der bisherige SVWS-Server „svwsadh (alt)“ läuft daneben als Container 1002 mit 10.100.1.1 und wird später abgeschaltet.
- Teilnehmer-Container (Modus direkt): 10.100.1.2–16 = Teilnehmer 1–15 (CT 101–115), Vorlage CT 9000 = 10.100.1.20. Die alten, ausgeschalteten Container mit 10.100.1.1–13 (`IP_ALT_IDS`) blockieren das nicht, solange sie aus sind; vor jedem Anlegen/Starten prüfen die Skripte per Ping, dass die Adresse frei ist.
- Von 10.10.207.0/24 zu **10.100.1.2–16** müssen diese TCP-Ports offen sein: **8443** (SVWS/SchILD3), **3306** (MariaDB), **8444** (Konferenzübersicht), **8445** (WeNoM). Zu **10.30.2.2**: **80** (Startseite), **8450** (Admin-Oberfläche, vom Lehrer-PC und aus dem Schulungs-WLAN 10.254.x) und **8006** (Proxmox).
- Die persönliche Startseite je PC (`/start`) funktioniert nur, wenn der Server die echten PC-Adressen sieht. Zwischen Schulungsraum und Server darf also kein NAT liegen.

## Nach der Einrichtung

- **Zertifikat:** `vorlage-erstellen.sh` erzeugt ein neues Zertifikat für `svwsadh`, `svwsadh.adh.schulen-bochum.nrw`, `10.30.2.2`, `10.100.1.100` und die Teilnehmer-Adressen `10.100.1.2–19`. Die Datei `/root/schulung/SVWS-Schulung.cer` muss auf jedem Teilnehmer-PC als vertrauenswürdige Stammzertifizierungsstelle importiert werden. Sie steht auch auf der Startseite zum Herunterladen. Das Zertifikat vom Testserver pve gilt dort nicht.
- **SchILD3-Verbindungsdateien:** `./verbindungsdateien-erstellen.sh` oder per Knopf in der Admin-Oberfläche. Danach holt sich jeder PC aus der PC-Zuordnung unter `http://10.30.2.2/verbindungsdateien.zip` nur seine eigenen Dateien. Am PC erledigt das [verteilung/](verteilung/) (`Verbindungsdateien holen.cmd` + `verbindungsdateien-holen.ps1`, in den gemeinsamen Ordner „Schild-Schulung“ legen): Die Dateien landen in `C:\SVWS-Arbeitsverzeichnis\Connection-Files`, per Doppelklick oder mit `-Still` im Autostart bzw. Anmeldeskript.
- **Admin-Oberfläche:** `https://10.30.2.2:8450/`, Anmeldung mit dem Proxmox-Benutzer `root`.

## Sicherheit

- Das Repository ist öffentlich. Container-root-, MariaDB-root- und Keystore-Passwort stehen deshalb **nicht** im Repository. `install.sh` erzeugt sie auf dem Server (`/root/schulung/schulung.conf`, Rechte 600).
- `SCHEMA_PASSWORT` (Schema-Benutzer `svwsschulung`) steht im Repository. Es wird den Teilnehmern ohnehin mitgeteilt und ist fest mit `SCHILD_PASSWORT_CON` (verschlüsselte Zeile für die SchILD3-Verbindungsdateien) verknüpft.
- Die Datenbanken in `backups/` enthalten nur Testdaten.
- Die Skripte löschen nur Container mit dem Vermerk `SVWS-Schulung` in der Beschreibung, nie IDs aus `GESCHUETZTE_IDS`.
