# Fassung svwsadh: Änderungen gegenüber pve-test

Grundlage: Skripte vom Testserver pve, Stand 27.11.2026 (Container-Variante, auf pve getestet).

| Datei | Änderung |
|---|---|
| `schulung.conf` | `SERVER_NAME=svwsadh`, `SERVER_IP=10.30.2.2`; `ANZAHL=15` (= Teilnehmer-PCs); internes Netz `NETZ_PREFIX=172.31.10`, `GATEWAY=172.31.10.1`, `NETZ_VORHANDEN=nein` (netz-einrichten.sh legt vmbr1 mit NAT über vmbr0 an); `GESCHUETZTE_IDS=""`; `DNS`, `CT_ROOT_PASSWORT`, `MARIADB_ROOT_PASSWORT`, `KEYSTORE_PASSWORT` sind Platzhalter, die install.sh füllt; `ADMIN_NETZ="10.10.207.1 10.30.2.0/24"` |
| `pc-zuordnung.conf` | Schulungsraum: 10.10.207.2–16 = Teilnehmer 1–15 (ohne den Testeintrag 192.168.178.27 von pve) |
| `lib.sh` | bricht mit Hinweis ab, solange in schulung.conf noch Platzhalter `@@…@@` stehen (gleiche Prüfung auch in pve-test) |
| `schild3-web.sh` | Abschlussmeldung nennt `SERVER_IP` aus schulung.conf statt der Adresse von vmbr0 |
| `wenom-ct.sh` | Ersatzwert für das Gateway 172.31.10.1 statt 10.10.10.1 (normalerweise wird es im Container ermittelt) |
| `admin/index.html`, `admin/app.js`, `pc-zuordnung.sh` | Beispiel-Adressen 10.10.207.x statt 192.168.178.x |

Nicht auf svwsadh getestet: Die Skripte sind auf pve gelaufen. Auf svwsadh haben sich nur die oben genannten Werte geändert.
Vor dem ersten Einsatz die Einrichtung einmal komplett durchlaufen lassen und von einem Teilnehmer-PC prüfen:
`http://10.30.2.2/`, `https://10.30.2.2:8401` ohne Zertifikatswarnung, SchILD3 mit der Verbindungsdatei von Teilnehmer 1.

## 29.11.2026: Dokumentations-Knöpfe und Admin-Reiter „Termine“

Gleiche Änderung wie in `pve-test/AENDERUNGEN.md` (29.11.2026): Reiter „Termine“ in der Admin-Oberfläche, Kasten „Dokumentation“ auf /tln/n, `doku-termine.json` → `/var/www/schild3/doku.json`. Die Beispiel-Adressen 10.10.207.x in `admin/index.html` und `admin/app.js` sind erhalten. Auf svwsadh nicht getestet.

## 29.11.2026: Admin-Reiter „Moderation“, Teilnehmer-Kacheln auf der Startseite

Gleiche Änderung wie in `pve-test/AENDERUNGEN.md` (29.11.2026, Moderation): Reiter „Moderation“ (10 Moderatoren, Schalter aktiv), `moderation.json` → `/var/www/schild3/moderation.json`, Hauptseite mit Teilnehmer-Kacheln nach vorhandenen Containern (`/teilnehmer.json`, vom Admin-Dienst alle 20 s aktualisiert) und Moderation auf Hauptseite und /tln/n. Auf svwsadh noch nicht eingespielt.

Nachtrag: Reiter „Moderation“ mit ▲ ▼ zum Verschieben (Reihenfolge gilt auch auf den Startseiten); Kasten „Moderation“ auf /tln/n oben über „Dokumentation“.

Nachtrag: Reiter „Vorlage“: „Module der Vorlage“ als einheitliche Tabelle (Modul | Version | in der Vorlage | neue Version | Knöpfe), nur Versionsnummern, Beschreibungstexte entfernt (Hinweis als Tooltip an der Überschrift).

## 01.12.2026: Umstellung auf den Proxmox-Host pve (10.100.1.100)

Erfassung im Schulungsnetz am 01.12.2026 (siehe `_Dokumentation/Netzwerk_Schulungsnetz.pdf`): Der Proxmox-Host heißt `pve` und hat 10.100.1.100 (vmbr0, Netz 10.0.0.0/8, Gateway/DNS 10.0.0.1). `svwsadh` ist dort nur Container 1002 (10.100.1.1) mit dem bisherigen SVWS-Server 1.2.2. Der DNS-Eintrag svwsadh → 10.30.2.2 ist veraltet.

| Datei | Änderung |
|---|---|
| `schulung.conf` | `SERVER_NAME=pve`, `SERVER_IP=10.100.1.100`; `GESCHUETZTE_IDS` = alle vorhandenen Gäste (100 302 1001 1002 2001 2002 3001–3008 3901–3913); `ADMIN_NETZ="10.10.207.1 10.100.1.0/24 10.254.0.0/16"` (10.254.x = Schulungs-WLAN, damit der Referenten-Laptop per DHCP-Adresse die Admin-Oberfläche öffnen kann; Anmeldung weiterhin nur mit Proxmox-root). Unverändert: IDs 9000/101–115 (auf pve frei), vmbr1 172.31.10.0/24 (auf pve noch nicht vorhanden), Ports 84xx/34xx/85xx/86xx/8450 (auf pve frei). |
| `verteilung/Verbindungsdateien holen.cmd`, `LIESMICH.txt` | `SCHULUNGSSERVER=10.100.1.100` |
| `README.md` | Adressen und Installationshinweis auf pve 10.100.1.100 |

Noch nicht auf pve ausgeführt. Vorher prüfen: `bash /root/schulung/pruefen.sh` (ändert nichts).

## 01.12.2026: Modus „direkt“ – Container im bestehenden Schulnetz, ohne Netzänderung am Host

Wunsch: Die bestehende Netzkonfiguration der Schulung darf nicht verändert werden. Neue Einstellung `NETZ_MODUS` in `schulung.conf`:
`nat` = bisherige Variante (eigene Bridge + NAT + Portweiterleitungen), `direkt` = Container hängen wie svwsadh direkt an vmbr0.

| Datei | Änderung |
|---|---|
| `schulung.conf` | `NETZ_MODUS=direkt`, `BRIDGE=vmbr0`, `NETZ_PREFIX=10.100.1`, `NETZ_MASKE=8`, `TN_IP_BASIS=1` (TN n = 10.100.1.(1+n), also 10.100.1.2–16), `VORLAGE_IP_ENDE=20`, `GATEWAY=10.0.0.1`, neu `IP_ALT_IDS` (ausgeschaltete Alt-Container 100, 3001–3008, 3901–3913 mit 10.100.1.1–13: ihre IP zählt nur, solange sie laufen) |
| `lib.sh` | `netz_direkt`, `tn_adresse`; Ports im Modus direkt 8443/3306/8444/8445; `tn_ip`/`vorlage_ip` aus `TN_IP_BASIS`/`VORLAGE_IP_ENDE`; Maske aus `NETZ_MASKE`; im Modus direkt kein Hookscript, keine iptables-Regeln, keine Snippet-Aktivierung; `ip_belegt` berücksichtigt `IP_ALT_IDS`; neu `ip_antwortet`/`ip_frei_oder_fehler` (Ping vor Anlegen); Konfigurationsprüfung (Vorlage nicht im TN-Bereich, keine TN-Adresse = SERVER_IP) |
| `netz-einrichten.sh` | Modus direkt: prüft nur Bridge/Gateway, ändert nichts |
| `vorlage-erstellen.sh` | Ping-Prüfung der Vorlage-Adresse; Zertifikat zusätzlich mit allen Teilnehmer-Adressen (10.100.1.2–19); Keystore wird nur wiederverwendet, wenn er die Teilnehmer-Adressen enthält |
| `teilnehmer-steuern.sh` | Start/Neustart verweigert, wenn die Adresse im Netz schon antwortet |
| `pruefen.sh`, `status.sh`, `verbindungsdateien-erstellen.sh`, `konferenz-/wenom-aktualisieren.sh` | Adressen/Ports je Teilnehmer über `tn_adresse` (.con: `Server=10.100.1.(1+n)`, `Port=3306`, `SVWSServerURL=10.100.1.(1+n):8443`) |
| `schild3-web.sh` | `config.js` mit `direkt: true`; `/tln/n` zeigt die Container-Adresse mit Standard-Ports; Modulstatus-Proxy je Teilnehmer auf 10.100.1.(1+n) |
| `admin/svws-admin.py`, `admin/app.js` | Adresse je Teilnehmer (`adresse`), Ports im Modus direkt; Knopf „Netz prüfen“ |
| `../install.sh` | Hinweis vor der Einrichtung je nach Modus |

Getestet am 01.12.2026 lokal in Docker (debian:trixie) mit nachgebildeten Proxmox-Befehlen: 35/35 Prüfungen, u. a. `/etc/network/interfaces` unverändert, nie `iptables`/`ifup`/`pvesm set`, belegte oder antwortende Adressen führen zum Abbruch. Auf pve noch nicht ausgeführt.


## 01.12.2026: Server heißt svwsadh, zusätzliche Adresse 10.30.2.2

Wunsch: Der Proxmox-Host soll im Netz unter `svwsadh.adh.schulen-bochum.nrw` (IServ-DNS → 10.30.2.2) erreichbar sein. 10.30.2.2 ist laut Klaus frei. Der alte Container 1002 „svwsadh“ (10.100.1.1, 15 Datenbanken) bleibt unberührt und wird später abgeschaltet. Der interne Proxmox-Knotenname bleibt `pve`, 10.100.1.100 bleibt ebenfalls.

| Datei | Änderung |
|---|---|
| `schulung.conf` | `SERVER_NAME=svwsadh`, `SERVER_IP=10.30.2.2`; neu `SERVER_DNS=svwsadh.adh.schulen-bochum.nrw`, `SERVER_WEITERE_IPS=10.100.1.100` (beide nur fürs Zertifikat), `SERVER_IP_ZUSATZ=ja` |
| `lib.sh` | `server_ip_vorhanden`, `server_san` (Zertifikatsnamen aus SERVER_NAME/SERVER_DNS/SERVER_IP/SERVER_WEITERE_IPS); Prüfung von `SERVER_IP_ZUSATZ` und `SERVER_IP` |
| `netz-einrichten.sh` | Fehlt SERVER_IP auf dem Host und ist `SERVER_IP_ZUSATZ=ja`: Ping-Prüfung (bricht ab, wenn die Adresse im Netz antwortet), Sicherung `/etc/network/interfaces.vor-zusatz-ip`, zwei Zeilen unter `iface vmbr0` (`post-up ip addr add 10.30.2.2/8 dev vmbr0`, `pre-down ip addr del …`, mit Kennzeile), dann sofort `ip addr add` – **kein** ifreload, vmbr0 und die Gäste laufen ohne Unterbrechung weiter. Sonst ändert sich am Host-Netz nichts. |
| `vorlage-erstellen.sh` | Zertifikat mit `svwsadh`, `svwsadh.adh.schulen-bochum.nrw`, 10.30.2.2, 10.100.1.100 und 10.100.1.2–19; vorhandener Keystore wird nur wiederverwendet, wenn er SERVER_IP und SERVER_DNS enthält |
| `pruefen.sh` | meldet „SERVER_IP frei – wird zusätzlich eingetragen“ bzw. ACHTUNG, wenn die Adresse im Netz antwortet; zeigt die Zertifikatsnamen |
| `../install.sh` | fragt bei `SERVER_IP_ZUSATZ=ja` nicht nach einer anderen IP bzw. einem anderen Hostnamen; Abschlussmeldung im Modus direkt mit Container-Adresse |
| `../verteilung/Verbindungsdateien holen.cmd`, `LIESMICH.txt` | `SCHULUNGSSERVER=10.30.2.2` |
| `../README.md` | Adressen 10.30.2.2 / svwsadh |

Unverändert: Startseite und Admin-Oberfläche lauschen auf allen Adressen des Hosts (erreichbar unter 10.30.2.2 und 10.100.1.100), PC-Zuordnung (kein NAT), .con-Dateien (zeigen direkt auf die Container 10.100.1.2–16), `ADMIN_NETZ`.
Netzplan: `_Dokumentation/Netzplan_Schulungsnetz_svwsadh.pdf`. Noch nicht auf dem Host ausgeführt.

## 02.12.2026: Verbindungsdateien nach H:\

Im Schulungsraum liegt das SVWS-Arbeitsverzeichnis auf **H:** (Benutzerlaufwerk). `Verbindungsdateien holen.cmd` hat dafür oben die neue Zeile `set ZIELORDNER=H:\SVWS-Arbeitsverzeichnis\Connection-Files` und übergibt sie mit `-Ziel` an `verbindungsdateien-holen.ps1` (Standardwert dort ebenfalls H:\). Hinweistexte angepasst in `tln.html` (Kasten Anmeldung, in `schild3-web.sh` neu gepackt), `admin/index.html`, `verbindungsdateien-erstellen.sh`, `LIESMICH.txt`, README. Auf pve wirksam nach `--nur-dateien`-Update und `bash schild3-web.sh 15`.

## 02.12.2026: SchILD3-Client auf die Teilnehmer-PCs verteilen

Der Server kann die PCs nicht erreichen, der Lehrer-PC schon (Admin-Freigabe `\PC\C$`). Daher zwei Teile:

| Datei | Änderung |
|---|---|
| `schild3-client.sh` (neu) | `pruefen [V]` listet die neuesten Versionen von github.com/SVWS-NRW/Schild-NRW-3 und prüft V; `laden V` lädt `Setup_SchILD3_vV.zip`, prüft sie (ZIP heil, `SchILD30.exe` vorhanden) und speichert sie mit `vV.json` (Version, Größe, SHA-256) unter `/var/www/schild3/schild3-client/`; geladene Versionen bleiben erhalten. `waehlen V` legt fest, welche verteilt wird (`aktuell.json`, die erste geladene wird automatisch ausgewählt), `loeschen V` entfernt eine Version (nicht die ausgewählte). Vor dem Laden: mind. 500 MB frei. nginx liefert den Ordner über die vorhandene Regel `location /` aus, `schild3-web.sh` muss nicht neu laufen. |
| `admin/svws-admin.py`, `app.js`, `index.html` | Reiter Server, Abschnitt „SchILD3-Client für die Teilnehmer-PCs“: Version, „Auf GitHub prüfen“, „Auf den Server laden“; Liste der gespeicherten Versionen mit „Zur Installation auswählen“ und „Löschen“ (mit Rückfrage) |
| `../verteilung/SchILD3-Client verteilen.cmd`, `schild3-client-verteilen.ps1` (neu) | Lehrer-PC: holt `aktuell.json` und die ZIP (Zwischenspeicher `%LOCALAPPDATA%\SchILD3-Verteilung`, SHA-256-Prüfung), entpackt sie einmal und kopiert sie mit robocopy nach `\PC\C$\Program Files (x86)\SchILD-NRW3` auf 10.10.207.2–16. Je PC: Port-445-Test (1,5 s), installierte Version (`SchILD30.exe`), gleiche Version wird übersprungen, geöffnetes SchILD3 (Datei gesperrt) und PCs ohne Installation werden als Fehler gemeldet. Optionen `-NurPruefen`, `-PCs`, `-Erzwingen`, `-Benutzer`. Protokoll im Zwischenspeicher. |

Getestet am 02.12.2026 lokal: `schild3-client.sh pruefen/laden/waehlen/loeschen` (3.6.0 und 3.6.1 gespeichert, Auswahl wechseln, ausgewählte nicht löschbar, unbekannte Version abgelehnt), Verteilskript gegen nachgebildete PC-Ordner (veraltet → aktualisiert, nicht installiert, gesperrt, schon aktuell, nicht erreichbar, Server nicht erreichbar), Admin-Oberfläche im Testmodus. Auf svwsadh und im Schulungsraum noch nicht ausgeführt.

**Nachtrag 02.12.2026:** Die Teilnehmer-PCs starten SchILD3 alle aus dem gemeinsamen Ordner `G:\SchILD-Schulung\SchILD-NRW3`. `SchILD3-Client verteilen.cmd` hat dafür `ZIELORDNER=G:\SchILD-Schulung\SchILD-NRW3` (Standard) und ruft das Skript mit `-Zielordner` auf: nur dieser Ordner wird aktualisiert, der alte Stand vorher nach `…\SchILD-NRW3_Sicherung_<alte Version>` kopiert (einmal je Version, nie automatisch gelöscht), bei geöffnetem SchILD3 (gesperrte `SchILD30.exe`) Abbruch ohne Änderung. Mit leerem `ZIELORDNER` gilt weiter die Kopie über `\PC\C$`. SHA-256 und Entpacken jetzt über .NET statt `Get-FileHash`/`Expand-Archive` (die fehlten, wenn PowerShell-Skriptmodule nicht laden). Lokal getestet: abweichend → gesichert + aktualisiert, gesperrt, schon aktuell, eigene Dateien im Ordner bleiben erhalten.

## 02.12.2026: Fernzugang per VPN (WireGuard)

Von außen zeigt `svwsadh.adh.schulen-bochum.nrw` (öffentlicher Sammeleintrag `*.adh…`) auf den IServ 5.63.63.241; dort sind nur 22/80/443 offen, eine Weiterleitung zu svwsadh gibt es nicht. Klaus und bis zu 20 Teilnehmer sollen von zu Hause zugreifen. Entscheidung: VPN statt ~42 offener Ports.

| Datei | Änderung |
|---|---|
| `schulung.conf` | neuer Abschnitt Fernzugang: `VPN_ID=9001`, `VPN_IP=10.100.1.40`, `VPN_PORT=51820`, `VPN_ENDPOINT=svwsadh.adh.schulen-bochum.nrw`, `VPN_NETZ=10.250.250`, `VPN_ANZAHL=20` |
| `vpn.sh` (neu) | `einrichten`: lädt auf dem Host das Kernelmodul `wireguard` (+ `/etc/modules-load.d/svws-vpn.conf`), legt bei Bedarf den Container 9001 an (Debian, 256 MB, 2 GB, unprivilegiert, onboot, Vermerk `SVWS-Schulung VPN`; ID/IP werden wie bei den Teilnehmern auf Belegung geprüft), kopiert `vpn-ct.sh` hinein und holt die Client-Dateien nach `/root/schulung/vpn/` (700/600). `status`: wer ist/war verbunden. `neu <name>`: neuer Schlüssel für einen Zugang. `entfernen`: Container löschen (nur mit Vermerk). |
| `vpn-ct.sh` (neu) | im Container: wireguard-tools + nftables, Schlüssel je Zugang (`admin`, `tln01`…`tln20`, bleiben bei erneutem Lauf erhalten), `wg0` 10.250.250.1/24, Clients: admin .2, tln n .(10+n). nftables: admin darf alles, Teilnehmer n nur Startseite (Port 80 auf 10.30.2.2/10.100.1.100) und den eigenen Container (8443/3306/8444/8445), Masquerade nach eth0 – im Schulnetz muss nichts geroutet werden. Client-Dateien mit Split-Tunnel (AllowedIPs nur Host-Adressen + 10.100.1.2–21). |
| `admin/…` | Reiter Server, „Fernzugang (VPN)“: einrichten/aktualisieren, „Wer ist verbunden?“, Downloads: Admin-Zugang, Paket je Teilnehmer `Fernzugang_TlnNN.zip` (VPN-Datei, .con-Dateien, ANLEITUNG.txt), alle als ZIP. `/api/vpn?name=…` |
| `../.gitignore` | `vpn/` (private Schlüssel) |

Nur einmal im IServ/Router nötig: **UDP 51820 → 10.100.1.40:51820**. `alles-loeschen.sh` lässt den VPN-Container stehen.

Getestet am 02.12.2026 in Docker (debian:trixie, echtes WireGuard): zweimaliger Lauf ohne neue Schlüssel; tln01 erreicht Startseite :80 und eigenen Container 8443/3306, nicht Container 2 und nicht 8006; admin erreicht 80/8006/8450 und alle Container; Status-Ausgabe; Admin-Downloads (Paket, alle, ungültiger Name, fehlender Zugang). Auf svwsadh noch nicht ausgeführt; VPN_IP 10.100.1.40 laut Klaus frei.

## 02.12.2026: Ablaufdatum für die Teilnehmer-Zugänge (VPN)

| Datei | Änderung |
|---|---|
| `vpn.sh` | `gueltig JJJJ-MM-TT` / `gueltig aus` speichert das Datum in `vpn/gueltig_bis` und richtet die Firewall neu ein; `neu alle-tln` erzeugt neue Schlüssel für alle Teilnehmer (alte Dateien ungültig); `status` zeigt „gültig bis“ bzw. „ABGELAUFEN“ |
| `vpn-ct.sh` | neue Parameter `VPN_GUELTIG_BIS`: nftables-Regel ganz oben in `forward` sperrt 10.250.250.11–30 ab dem Folgetag 00:00 (`meta time`), auch bestehende Verbindungen; admin (.2) nie |
| `admin/…` | Karte „Fernzugang (VPN)“: Auswahl + „Neuer Schlüssel“ für einzelne Teilnehmer (vpn.sh neu tlnNN, mit Bestätigung, z. B. bei weitergegebener Datei); Datumsfeld „Teilnehmer-Zugang gültig bis“ + Speichern / Ohne Ablauf, „Neue Schlüssel für alle Teilnehmer“ (mit Bestätigung), Anzeige gültig/abgelaufen; ANLEITUNG.txt im Paket nennt das Datum |

Seit 02.12.2026 abends steht alles in einem eigenen Reiter „VPN“ (vorher Reiter Server).
Getestet am 02.12.2026 in Docker mit echtem WireGuard: Datum gestern → tln01 gesperrt (Container und Startseite), admin erreicht weiter 8006; Datum heute → tln01 erreicht alles Erlaubte; ohne Datum → keine Sperrregel. Admin-Oberfläche im Testmodus: Anzeige, ungültiges Datum → 400, „Neue Schlüssel“ ohne Bestätigung → 400.

## 02.12.2026: Laptop-Test auf pve 192.168.178.12

Schulnetz nachgebaut: Bridge `vmbr2` 10.100.1.100/24 mit NAT über vmbr0 und Weiterleitung UDP 51820 → 10.100.1.40 (Block „SVWS-Schulungsnetz-Nachbau“ in /etc/network/interfaces). svwsadh-Fassung mit angepasster schulung.conf (BRIDGE/UPLINK vmbr2, GATEWAY 10.100.1.100, SERVER_IP 10.100.1.100, VPN_ENDPOINT 192.168.178.12). 15 Teilnehmer 10.100.1.2–16, Vorlage .20, VPN .40.
Gefunden und behoben in `vpn.sh`: Liegt die Endpoint-Adresse unter den erlaubten Zielen (hier 192.168.178.12 in SERVER_WEITERE_IPS), lief WireGuard in den eigenen Tunnel – die Endpoint-Adresse wird jetzt aus AllowedIPs weggelassen.
VPN-Test vom Laptop (Docker mit WireGuard): tln01 erreicht Startseite, eigenen SVWS (200) und MariaDB, nicht Container 2, 8006 und 8450; admin erreicht alles.

## 02.12.2026: Modul SVWS-Laufbahnplanung

| Datei | Änderung |
|---|---|
| `laufbahnplanung.sh` (neu) | `pruefen|installieren [Version]` (Standard SVWS_VERSION), `entfernen`, `stand`. Lädt `SVWS-Laufbahnplanung-<V>.zip` aus dem SVWS-Server-Release, prüft index.html/assets, legt sie nach `/var/www/schild3/laufbahnplanung/` (+ version.json). Reine Browser-App (öffnet die .lp-Datei lokal), daher einmal auf dem Host statt in jedem Container: `http://<SERVER_IP>/laufbahnplanung/`, über VPN wie die Startseite erreichbar. |
| `admin/…` | Reiter Server, Abschnitt „SVWS-Laufbahnplanung“: Version, prüfen, installieren, entfernen, Anzeige mit Link |

Getestet am 02.12.2026 auf dem Laptop-pve: 9.9.9 → „gibt es nicht“, 1.5.2 installiert, Seite lädt im Browser (Edge headless: Startbildschirm „Laufbahnplanung Oberstufe“, v1.5.2).
Nachtrag: `schild3-web.sh` (eingebettete tln.html): Kachel „SVWS-Laufbahnplanung“ (lila) auf /tln/n und Zeile unter „Alle Adressen“, nur sichtbar, wenn /laufbahnplanung/version.json existiert; Status „bereit · Version“. Auf dem Laptop-pve mit `bash schild3-web.sh 15` eingespielt und im Browser geprüft.

## 02.12.2026: Versionsnummer in der Kopfleiste

`install.sh` schreibt bei jeder Aktualisierung `BUILD` mit `version=X.Y` (3.1 = Commit Nr. 34, danach je Commit eins weiter: 3.9 → 4.0 → 4.1 …; vorher 2.0–2.10) und Build-Nr./Stand. Die Admin-Oberfläche zeigt „Version X.Y“ links in der Kopfleiste (auch vor der Anmeldung, `/api/version`), Details als Tooltip. Wichtig: nur Aktualisierungen mit `install.sh` zählen; von Hand kopierte Dateien ändern die Nummer nicht.
Nachtrag: Startseite /tln/n nennt für den SVWS-Admin-Client jetzt den Datenbank-Benutzer (svwsschulung + Datenbank-Kennwort) statt „Admin, Kennwort leer“ (das gilt nur für den Web-Client).

## 03.12.2026: Datenbanken für die Vorlage auswählen

Reiter „Vorlage“ hat die Tabelle „Datenbanken für die Vorlage (sqlite-Backups)“: alle `.sqlite`-Dateien in `backups/` mit Schema-Name, Größe und Stand, je ein Haken, Knopf „Auswahl speichern“. Abgewählte Dateien stehen in `backups/nicht-importieren.txt` (bleibt bei `install.sh` erhalten, neue Dateien sind automatisch ausgewählt). `backups-importieren.sh` überspringt sie und damit auch „Vorlage aktualisieren“. Warnung, wenn zwei angehakte Dateien denselben Schema-Namen ergeben. Neue API `POST /api/backups` (nur vorhandene Dateinamen, mindestens eine Datei, nicht während eines Auftrags).

## 03.12.2026: Backups hochladen/löschen, Termine bearbeiten mit Moderation

- Reiter „Vorlage“: sqlite-Backups hochladen (Dateiauswahl oder Ziehen, bis 1 GB, Prüfung auf SQLite-Kopf, Rückfrage beim Ersetzen) und je Zeile „Löschen“. Gelöschte Namen stehen in `backups/geloescht.txt`, `install.sh` kopiert sie nicht wieder hinein. Neuer nginx-Abschnitt `location = /api/backup-hochladen` mit großem Upload-Limit (`admin/nginx-hochladen.sh`, wird von `admin-installieren.sh` und `install.sh` aufgerufen; sonst bleibt das 16k-Limit).
- `install.sh` startet eine laufende Admin-Oberfläche nach dem Kopieren selbst neu (vorher von Hand `systemctl restart svws-admin`).
- Reiter „Termine“: „+ Neuer Termin“ und „Bearbeiten“ je Termin (Fortbildung, von/bis, ohne Sa/So, Moderation aus der Liste im Reiter „Moderation“, „Termin löschen“). Die Moderation je Tag steht in `doku-termine.json` unter `moderation`. An diesen Tagen zeigt `/moderation.json` (Hauptseite und /tln/n) die Personen des Termins, sonst die im Reiter „Moderation“ aktiven; der Admin-Dienst aktualisiert die Datei alle 20 s (Tageswechsel).
- Reiter „Vorlage“: Rahmen der Modul-Tabelle je Zeile geschlossen (wie bei den anderen Tabellen).

## 03.12.2026: root-Passwörter der Container aus schulung.conf setzen

`lib.sh` `root_passwoerter_setzen`: setzt `CT_ROOT_PASSWORT` (Linux-root, chpasswd) und `MARIADB_ROOT_PASSWORT` (MariaDB root@localhost zusätzlich mit unix_socket, root@%) im laufenden Container; wird beim Anlegen jedes Teilnehmers aufgerufen. Neues Skript `passwoerter-setzen.sh <n...|alle>` und Knopf „root-Passwörter setzen“ im Reiter „Container“. Neuer optionaler Eintrag `MARIADB_ROOT_PASSWORT_ALT` (bisheriges Passwort der Vorlage/Container für die Umstellung). Vorlage: root@localhost bekommt beim Bau zusätzlich unix_socket. Im öffentlichen Repository bleiben die Passwörter Platzhalter; ein einfaches Passwort wird nur in der `schulung.conf` auf dem Server eingetragen.
