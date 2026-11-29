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
