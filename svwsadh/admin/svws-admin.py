#!/usr/bin/env python3
"""Admin-Oberflaeche der SVWS-Schulungsumgebung (Proxmox, Container-Variante).

Laeuft als root nur auf 127.0.0.1 und wird von nginx per HTTPS weitergereicht.
Anmeldung mit einem Proxmox-Benutzer (Pruefung durch die Proxmox-API).
Es gibt keine freie Befehlseingabe: nur die Aktionen aus AKTIONEN mit geprueften Teilnehmernummern.
Alle Aenderungen laufen ueber die Schulungsskripte, damit die Loeschsperre (MARKER, GESCHUETZTE_IDS) greift.
Nur Python-Standardbibliothek.
"""
import datetime, json, os, re, secrets, shutil, ssl, subprocess, threading, time, glob, urllib.parse, urllib.request
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HIER = os.path.dirname(os.path.abspath(__file__))
SKRIPT_DIR = os.environ.get("SVWS_SKRIPT_DIR", os.path.dirname(HIER))
LOG_DIR = os.environ.get("SVWS_ADMIN_LOGDIR", "/var/log/svws-admin")
PORT = int(os.environ.get("SVWS_ADMIN_PORT", "8451"))
BENUTZER = [b.strip() for b in os.environ.get("SVWS_ADMIN_BENUTZER", "root@pam").split(",") if b.strip()]
PVE_API = os.environ.get("SVWS_PVE_API", "https://127.0.0.1:8006/api2/json")
SITZUNG_MIN = int(os.environ.get("SVWS_ADMIN_SITZUNG_MIN", "120"))
TESTMODUS = os.environ.get("SVWS_ADMIN_TEST") == "1"   # nur fuer Tests am PC: Login ohne Proxmox, Status ohne pct


# ---------------------------------------------------------------- Konfiguration
def lies_conf():
    werte = {}
    with open(os.path.join(SKRIPT_DIR, "schulung.conf"), encoding="utf-8") as f:
        for zeile in f:
            m = re.match(r'^\s*([A-Z_][A-Z0-9_]*)=("([^"]*)"|(\S*))', zeile)
            if m:
                werte[m.group(1)] = m.group(3) if m.group(3) is not None else m.group(4)
    return werte


def conf():
    c = lies_conf()
    return {
        "anzahl": int(c.get("ANZAHL", "20")),
        "erste_id": int(c.get("ERSTE_ID", "101")),
        "vorlage_id": int(c.get("VORLAGE_ID", "9000")),
        "prefix": c.get("NAME_PREFIX", "tn"),
        "netz": c.get("NETZ_PREFIX", "10.10.10"),
        "svws_basis": int(c.get("SVWS_PORT_BASIS", "8400")),
        "db_basis": int(c.get("DB_PORT_BASIS", "3400")),
        "server_ip": c.get("SERVER_IP", ""),
        "marker": c.get("MARKER", "SVWS-Schulung"),
        "geschuetzt": c.get("GESCHUETZTE_IDS", "").split(),
        "netz_vorhanden": c.get("NETZ_VORHANDEN", "nein"),
        "svws_version": c.get("SVWS_VERSION", "?"),
        "konferenz_version": c.get("KONFERENZ_VERSION", ""),
        "konf_basis": int(c.get("KONFERENZ_PORT_BASIS", "8500")),
        "wenom": c.get("WENOM", "nein"),
        "wenom_basis": int(c.get("WENOM_PORT_BASIS", "8600")),
        "netz_modus": c.get("NETZ_MODUS", "nat"),
        "tn_ip_basis": int(c.get("TN_IP_BASIS", "100")),
        "vorlage_ip_ende": int(c.get("VORLAGE_IP_ENDE", "200")),
        "vpn_id": c.get("VPN_ID", ""),
        "vpn_ip": c.get("VPN_IP", ""),
        "vpn_port": c.get("VPN_PORT", "51820"),
        "vpn_endpoint": c.get("VPN_ENDPOINT", "") or c.get("SERVER_DNS", ""),
        "vpn_anzahl": int(c.get("VPN_ANZAHL", "") or c.get("ANZAHL", "20")),
    }


# ---------------------------------------------------------------- Status (nur lesend)
def ct_conf_pfad(ctid):
    treffer = glob.glob(f"/etc/pve/nodes/*/lxc/{ctid}.conf") + glob.glob(f"/etc/pve/nodes/*/qemu-server/{ctid}.conf")
    return treffer[0] if treffer else None


def hat_vermerk(pfad, marker):
    """Beschreibung steht in der Container-Konfiguration als #-Zeilen vor dem ersten Abschnitt."""
    if "/lxc/" not in pfad:
        return False
    with open(pfad, encoding="utf-8", errors="replace") as f:
        for zeile in f:
            if zeile.startswith("["):
                break
            if zeile.startswith("#") and marker in urllib.parse.unquote(zeile[1:]):
                return True
    return False


def conf_werte(pfad):
    """Hauptabschnitt der Container-Konfiguration als dict (ohne Snapshots)."""
    w = {}
    with open(pfad, encoding="utf-8", errors="replace") as f:
        for zeile in f:
            if zeile.startswith("["):
                break
            if ":" in zeile and not zeile.startswith("#"):
                k, v = zeile.split(":", 1)
                w[k.strip()] = v.strip()
    return w


def laeuft(ctid):
    # Die cgroup eines Containers gibt es nur, solange er laeuft (sofort aktuell, anders als pvesh)
    return os.path.isdir(f"/sys/fs/cgroup/lxc/{ctid}")


def ram_mb(ctid):
    try:
        cur = int(open(f"/sys/fs/cgroup/lxc/{ctid}/memory.current").read())
        datei = 0
        for z in open(f"/sys/fs/cgroup/lxc/{ctid}/memory.stat"):
            if z.startswith("file "):
                datei = int(z.split()[1])
        return max(0, (cur - datei) // 1048576)
    except Exception:
        return None


def svws_bereit(ip):
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    try:
        urllib.request.urlopen(f"https://{ip}:8443/status/alive", timeout=3, context=ctx)
        return True
    except urllib.error.HTTPError:
        return True
    except Exception:
        return False


def modul_stand(ip):
    """Zusatzmodule im Container: Konferenzuebersicht (Port 8444, Version aus /VERSION) und WeNoM (Port 8445)."""
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    erg = {"konferenz": None, "wenom": False}
    try:
        with urllib.request.urlopen(f"https://{ip}:8444/VERSION", timeout=2, context=ctx) as r:
            v = r.read(40).decode("ascii", "replace").strip()
            erg["konferenz"] = v if re.fullmatch(r"\d+\.\d+\.\d+", v) else "?"
    except Exception:
        pass
    try:
        urllib.request.urlopen(f"https://{ip}:8445/", timeout=2, context=ctx)
        erg["wenom"] = True
    except urllib.error.HTTPError:
        erg["wenom"] = True
    except Exception:
        pass
    return erg


def beschreibung(ctid):
    """Beschreibung (Notiz) eines Containers, z. B. 'SVWS-Schulung Vorlage (..., Konferenz 1.0.1, WeNoM ja)'."""
    pfad = ct_conf_pfad(ctid)
    if not pfad:
        return ""
    teile = []
    with open(pfad, encoding="utf-8", errors="replace") as f:
        for zeile in f:
            if zeile.startswith("["):
                break
            if zeile.startswith("#"):
                teile.append(urllib.parse.unquote(zeile[1:]).strip())
    return " ".join(teile)


def gast_status(ctid, c):
    pfad = ct_conf_pfad(ctid)
    if TESTMODUS:
        return {"zustand": "running" if ctid % 3 else "stopped", "ram": 640, "maxram": 2560, "schulung": True}
    if not pfad:
        return {"zustand": "fehlt", "schulung": False}
    if str(ctid) in c["geschuetzt"] or not hat_vermerk(pfad, c["marker"]):
        return {"zustand": "fremd", "schulung": False}
    w = conf_werte(pfad)
    st = "running" if laeuft(ctid) else "stopped"
    d = {"zustand": st, "schulung": True, "template": w.get("template") == "1",
         "maxram": int(w["memory"]) if w.get("memory", "").isdigit() else None, "ram": None}
    if st == "running":
        d["ram"] = ram_mb(ctid)
    return d


def status_gesamt():
    c = conf()
    zeilen = []
    for n in range(1, c["anzahl"] + 1):
        ctid = c["erste_id"] + n - 1
        ip = f"{c['netz']}.{c['tn_ip_basis'] + n}"
        if c["netz_modus"] == "direkt":
            # Container mit eigener Adresse im Schulnetz, Standard-Ports
            z = {"n": n, "id": ctid, "name": f"{c['prefix']}{n:02d}", "ip": ip, "adresse": ip,
                 "svws_port": 8443, "db_port": 3306, "konf_port": 8444, "wenom_port": 8445}
        else:
            z = {"n": n, "id": ctid, "name": f"{c['prefix']}{n:02d}", "ip": ip, "adresse": c["server_ip"],
                 "svws_port": c["svws_basis"] + n, "db_port": c["db_basis"] + n,
                 "konf_port": c["konf_basis"] + n, "wenom_port": c["wenom_basis"] + n}
        z.update(gast_status(ctid, c))
        zeilen.append(z)
    with ThreadPoolExecutor(max_workers=10) as ex:
        laufend = [z for z in zeilen if z["zustand"] == "running"]
        for z, ok in zip(laufend, ex.map(lambda z: (not TESTMODUS) and svws_bereit(z["ip"]), laufend)):
            z["svws"] = ok
        for z, m in zip(laufend, ex.map(lambda z: {"konferenz": "1.0.1", "wenom": True} if TESTMODUS else modul_stand(z["ip"]), laufend)):
            z["module"] = m
    v = {"id": c["vorlage_id"], "ip": f"{c['netz']}.{c['vorlage_ip_ende']}"}
    v.update(gast_status(c["vorlage_id"], c))
    v["beschreibung"] = "" if TESTMODUS else beschreibung(c["vorlage_id"])
    host = {}
    try:
        mem = dict(re.findall(r"^(\w+):\s+(\d+)", open("/proc/meminfo").read(), re.M))
        host["ram_gesamt"] = int(mem["MemTotal"]) // 1024
        host["ram_frei"] = int(mem["MemAvailable"]) // 1024
        host["last"] = open("/proc/loadavg").read().split()[0]
        sv = os.statvfs("/")
        host["root_frei_gb"] = round(sv.f_bavail * sv.f_frsize / 1e9, 1)
    except Exception:
        pass
    return {"teilnehmer": zeilen, "vorlage": v, "host": host, "server_ip": c["server_ip"],
            "anzahl": c["anzahl"], "geschuetzt": c["geschuetzt"], "netz_vorhanden": c["netz_vorhanden"], "netz_modus": c["netz_modus"],
            "auftrag": AUFTRAEGE.laufend_id(), "verbindungsdateien": vd_stand(), "schild3_client": client_stand(), "vpn": vpn_stand(), "laufbahnplanung": lbp_stand(),
            "svws_version": c["svws_version"],
            "module": {"konferenz_version": c["konferenz_version"], "wenom": c["wenom"]},
            "sicherungen": sicherungen(c["vorlage_id"]), "backups": backups_stand(), "zeit": time.strftime("%H:%M:%S")}


DUMP_DIR = "/var/lib/vz/dump"


def sicherungen(vorlage_id):
    """Sicherungen der Vorlage, neueste zuerst."""
    liste = []
    for pfad in glob.glob(os.path.join(DUMP_DIR, f"vzdump-lxc-{vorlage_id}-*.tar.zst")):
        notiz = ""
        try:
            notiz = open(pfad + ".notes", encoding="utf-8", errors="replace").read().strip()
        except OSError:
            pass
        st = os.stat(pfad)
        liste.append({"datei": os.path.basename(pfad), "mb": st.st_size // 1048576, "zeit": st.st_mtime,
                      "datum": time.strftime("%d.%m.%Y %H:%M", time.localtime(st.st_mtime)), "notiz": notiz})
    return sorted(liste, key=lambda x: -x["zeit"])


BACKUP_DIR = os.path.join(SKRIPT_DIR, "backups")
BACKUP_AUS = os.path.join(BACKUP_DIR, "nicht-importieren.txt")   # abgewaehlte Dateien, je Zeile ein Name
BACKUP_WEG = os.path.join(BACKUP_DIR, "geloescht.txt")          # geloeschte Dateien: install.sh kopiert sie nicht wieder hinein
BACKUP_NAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.sqlite")
BACKUP_MAX = 1024 * 1048576    # 1 GB je Datei


def schema_aus_datei(name):
    """Wie backups-importieren.sh: Datum am Ende weg, klein, alles ausser a-z0-9_ (bytweise) -> _."""
    s = re.sub(r"_[0-9]{8}_[0-9]{4,6}$", "", name[:-len(".sqlite")])
    return "".join(chr(b + 32) if 65 <= b <= 90 else (chr(b) if (97 <= b <= 122 or 48 <= b <= 57 or b == 95) else "_")
                   for b in s.encode("utf-8"))


def namensliste_lesen(pfad):
    try:
        return {z.strip() for z in open(pfad, encoding="utf-8") if z.strip() and not z.startswith("#")}
    except OSError:
        return set()


def namensliste_schreiben(pfad, kopf, namen):
    tmp = pfad + ".neu"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(kopf + "".join(d + "\n" for d in sorted(namen)))
    os.replace(tmp, pfad)


def backups_abgewaehlt():
    return namensliste_lesen(BACKUP_AUS)


def backup_loeschen(name):
    os.remove(os.path.join(BACKUP_DIR, name))
    aus = backups_abgewaehlt()
    if name in aus:
        aus.discard(name)
        namensliste_schreiben(BACKUP_AUS, AUS_KOPF, aus)
    weg = namensliste_lesen(BACKUP_WEG) | {name}
    namensliste_schreiben(BACKUP_WEG, "# Geloeschte Backups (Admin-Oberflaeche). install.sh kopiert sie nicht erneut in diesen Ordner.\n", weg)


def backup_vergessen(name):
    """Hochgeladene Datei: aus der Liste der geloeschten nehmen."""
    weg = namensliste_lesen(BACKUP_WEG)
    if name in weg:
        weg.discard(name)
        namensliste_schreiben(BACKUP_WEG, "# Geloeschte Backups (Admin-Oberflaeche). install.sh kopiert sie nicht erneut in diesen Ordner.\n", weg)


def backups_stand():
    """sqlite-Backups im Ordner backups/: was beim Bau der Vorlage importiert wird."""
    aus, liste = backups_abgewaehlt(), []
    for pfad in glob.glob(os.path.join(BACKUP_DIR, "*.sqlite")):
        name, st = os.path.basename(pfad), os.stat(pfad)
        liste.append({"datei": name, "schema": schema_aus_datei(name), "mb": round(st.st_size / 1048576, 1),
                      "datum": time.strftime("%d.%m.%Y %H:%M", time.localtime(st.st_mtime)), "import": name not in aus})
    liste.sort(key=lambda x: x["datei"].lower())
    zaehler = {}
    for x in liste:
        if x["import"]:
            zaehler[x["schema"]] = zaehler.get(x["schema"], 0) + 1
    for x in liste:
        x["doppelt"] = x["import"] and zaehler[x["schema"]] > 1
    return liste


AUS_KOPF = ("# Diese Backups werden beim Bau der Vorlage NICHT importiert (Admin-Oberflaeche, Reiter Vorlage).\n"
            "# Neue Dateien im Ordner backups werden automatisch importiert.\n")


def backups_auswahl_schreiben(gewaehlt):
    alle = [x["datei"] for x in backups_stand()]
    aus = [d for d in alle if d not in gewaehlt]
    namensliste_schreiben(BACKUP_AUS, AUS_KOPF, aus)
    return len(alle) - len(aus), aus


# ---------------------------------------------------------------- schulung.conf bearbeiten (Reiter Konfiguration)
KONF_DATEI = os.path.join(SKRIPT_DIR, "schulung.conf")
KONF_SICHERUNG = os.path.join(SKRIPT_DIR, "conf-sicherungen")
KONF_MAX = 200000
KONF_PFLICHT = ("ANZAHL", "ERSTE_ID", "VORLAGE_ID", "NETZ_PREFIX", "SERVER_IP", "MARKER", "MARIADB_ROOT_PASSWORT")
KONF_ZAHLEN = ("ANZAHL", "ERSTE_ID", "VORLAGE_ID", "TN_IP_BASIS", "VORLAGE_IP_ENDE", "ADMIN_PORT", "RAM_MB")
ZEILE_RE = re.compile(r"\s*(#.*)?|\s*[A-Z_][A-Z0-9_]*=.*")


def konf_sicherungen():
    try:
        return sorted((n for n in os.listdir(KONF_SICHERUNG) if re.fullmatch(r"schulung\.conf\.\d{8}-\d{6}", n)), reverse=True)
    except OSError:
        return []


def konf_pruefen(text):
    """Fehlertext oder None. Nur Zuweisungen KEY=... und Kommentare, Bash-Syntax ok, Pflichtwerte vorhanden."""
    if len(text.encode("utf-8")) > KONF_MAX:
        return "Datei zu gross."
    for i, zeile in enumerate(text.split("\n"), 1):
        if not ZEILE_RE.fullmatch(zeile):
            return f"Zeile {i}: Erlaubt sind nur Kommentare (#) und Zuweisungen NAME=Wert: {zeile[:60]}"
    import tempfile
    if TESTMODUS and os.name == "nt":      # Test am Windows-PC: dort gibt es kein bash
        return konf_werte_pruefen(text)
    with tempfile.NamedTemporaryFile("w", suffix=".conf", delete=False, encoding="utf-8") as f:
        f.write(text)
        tmp = f.name
    try:
        r = subprocess.run(["bash", "-n", tmp], capture_output=True, text=True, timeout=10)
        if r.returncode != 0:
            return "Bash meldet einen Fehler (z. B. fehlendes Anfuehrungszeichen): " + r.stderr.replace(tmp, "schulung.conf").strip()[:300]
    except (OSError, subprocess.SubprocessError) as e:
        return f"Pruefung mit bash nicht moeglich: {e}"
    finally:
        os.remove(tmp)
    return konf_werte_pruefen(text)


def konf_werte_pruefen(text):
    werte = {}
    for zeile in text.split("\n"):
        m = re.match(r'^\s*([A-Z_][A-Z0-9_]*)=("([^"]*)"|(\S*))', zeile)
        if m:
            werte[m.group(1)] = m.group(3) if m.group(3) is not None else m.group(4)
    fehlt = [k for k in KONF_PFLICHT if not werte.get(k)]
    if fehlt:
        return "Es fehlen Werte: " + ", ".join(fehlt)
    for k in KONF_ZAHLEN:
        if k in werte and werte[k] != "" and not werte[k].isdigit():
            return f"{k} muss eine Zahl sein (jetzt: {werte[k]})."
    if not 1 <= int(werte["ANZAHL"]) <= 20:
        return "ANZAHL muss zwischen 1 und 20 liegen."
    platzhalter = [k for k, v in werte.items() if "@@" in v]
    if platzhalter:
        return "Noch Platzhalter @@...@@ bei: " + ", ".join(platzhalter)
    return None


def konf_schreiben(text):
    os.makedirs(KONF_SICHERUNG, mode=0o700, exist_ok=True)
    stempel = time.strftime("%Y%m%d-%H%M%S")
    alt = open(KONF_DATEI, encoding="utf-8").read()
    with open(os.path.join(KONF_SICHERUNG, f"schulung.conf.{stempel}"), "w", encoding="utf-8", newline="\n") as f:
        f.write(alt)
    os.chmod(os.path.join(KONF_SICHERUNG, f"schulung.conf.{stempel}"), 0o600)
    for n in konf_sicherungen()[30:]:          # die 30 neuesten behalten
        os.remove(os.path.join(KONF_SICHERUNG, n))
    tmp = KONF_DATEI + ".neu"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, KONF_DATEI)
    geaendert = sorted(k for k in set(re.findall(r"(?m)^\s*([A-Z_][A-Z0-9_]*)=(.*)$", alt)) ^ set(re.findall(r"(?m)^\s*([A-Z_][A-Z0-9_]*)=(.*)$", text)))
    return sorted({k for k, _ in geaendert})


def vd_stand():
    pfad = os.path.join(SKRIPT_DIR, "verbindungsdateien", "verbindungsdateien.zip")
    return time.strftime("%d.%m.%Y %H:%M", time.localtime(os.path.getmtime(pfad))) if os.path.exists(pfad) else None


def client_stand():
    # SchILD3-Client fuer die Teilnehmer-PCs (schild3-client.sh): je gespeicherter Version v<V>.json,
    # die zur Installation ausgewaehlte steht in aktuell.json
    ordner = os.path.join(WEBROOT, "schild3-client")
    versionen, ausgewaehlt = [], None
    try:
        for name in os.listdir(ordner):
            if re.fullmatch(r"v\d+\.\d+\.\d+\.json", name):
                try:
                    versionen.append(json.load(open(os.path.join(ordner, name), encoding="utf-8")))
                except Exception:
                    pass
        ausgewaehlt = json.load(open(os.path.join(ordner, "aktuell.json"), encoding="utf-8")).get("version")
    except Exception:
        pass
    versionen.sort(key=lambda x: [int(t) for t in str(x.get("version", "0.0.0")).split(".")], reverse=True)
    return {"versionen": versionen, "ausgewaehlt": ausgewaehlt}


VPN_DIR = os.path.join(SKRIPT_DIR, "vpn")
VPN_ANLEITUNG = """SVWS-Schulung - Fernzugang fuer Teilnehmer {n}
=================================================

In diesem Paket:
  SVWS-Schulung_tln{nn}.conf   Ihr persoenlicher VPN-Zugang (nicht weitergeben!)
  *.con                        Verbindungsdateien fuer SchILD3

1. WireGuard installieren (einmalig, kostenlos):
   https://www.wireguard.com/install/  ->  "Download Windows Installer"

2. WireGuard starten -> "Tunnel aus Datei importieren"
   -> Datei SVWS-Schulung_tln{nn}.conf auswaehlen -> "Aktivieren".
   Status "Aktiv" = Sie sind mit dem Schulungsserver verbunden.

3. Ihre persoenliche Startseite im Browser:
   http://{server}/tln/{n}

4. SVWS-Web-Client im Browser:
   https://{adresse}:{svws}/
   (Hinweis zum Zertifikat einmal bestaetigen: "Erweitert" -> "Weiter zu ...")

5. SchILD3: die .con-Dateien in den Ordner "Connection-Files" Ihres
   SVWS-Arbeitsverzeichnisses kopieren, SchILD3 starten und die Verbindung waehlen.

{bis}Nach der Schulung in WireGuard "Deaktivieren". Ohne aktiven Tunnel ist der
Schulungsserver nicht erreichbar.
"""


def lbp_stand():
    """SVWS-Laufbahnplanung (laufbahnplanung.sh): einmal auf dem Host unter WEBROOT/laufbahnplanung."""
    try:
        return json.load(open(os.path.join(WEBROOT, "laufbahnplanung", "version.json"), encoding="utf-8"))
    except (OSError, ValueError):
        return None


def vpn_gueltig_bis():
    try:
        d = open(os.path.join(VPN_DIR, "gueltig_bis"), encoding="utf-8").read().strip()
        return d if re.fullmatch(r"\d{4}-\d{2}-\d{2}", d) else None
    except OSError:
        return None


def vpn_stand():
    c = conf()
    if not c["vpn_id"]:
        return None
    stand = None
    try:
        stand = open(os.path.join(VPN_DIR, "stand"), encoding="utf-8").read().strip()
    except OSError:
        pass
    namen = sorted(d[:-5] for d in os.listdir(VPN_DIR) if d.endswith(".conf")) if os.path.isdir(VPN_DIR) else []
    return {"stand": stand, "zugaenge": namen, "gueltig_bis": vpn_gueltig_bis(), "id": c["vpn_id"], "ip": c["vpn_ip"], "port": c["vpn_port"],
            "endpoint": c["vpn_endpoint"], "anzahl": c["vpn_anzahl"]}


def vpn_paket(name):
    """ZIP fuer einen Zugang: admin -> nur admin.conf; tlnNN -> VPN-Datei + .con + Anleitung; alle -> alle Teilnehmer."""
    import io, zipfile
    if name == "alle":
        puffer = io.BytesIO()
        with zipfile.ZipFile(puffer, "w", zipfile.ZIP_DEFLATED) as z:
            for d in (sorted(os.listdir(VPN_DIR)) if os.path.isdir(VPN_DIR) else []):
                if re.fullmatch(r"tln\d\d\.conf", d):
                    z.writestr(f"Fernzugang_Tln{d[3:5]}.zip", vpn_paket(d[:-5]))
        return puffer.getvalue()
    pfad = os.path.join(VPN_DIR, name + ".conf")
    if not os.path.exists(pfad):
        return None
    if name == "admin":
        return open(pfad, "rb").read()
    n = int(name[3:])
    c = conf()
    if c["netz_modus"] == "direkt":
        adresse, svws = f"{c['netz']}.{c['tn_ip_basis'] + n}", 8443
    else:
        adresse, svws = c["server_ip"], c["svws_basis"] + n
    puffer = io.BytesIO()
    with zipfile.ZipFile(puffer, "w", zipfile.ZIP_DEFLATED) as z:
        z.write(pfad, f"SVWS-Schulung_tln{n:02d}.conf")
        ordner = os.path.join(SKRIPT_DIR, "verbindungsdateien", f"Tln_{n:02d}")
        if os.path.isdir(ordner):
            for d in sorted(os.listdir(ordner)):
                if d.endswith(".con"):
                    z.write(os.path.join(ordner, d), d)
        bis = vpn_gueltig_bis()
        bis = f"Ihr Zugang gilt bis einschliesslich {bis[8:10]}.{bis[5:7]}.{bis[0:4]}.\n\n" if bis else ""
        z.writestr("ANLEITUNG.txt", VPN_ANLEITUNG.format(n=n, nn=f"{n:02d}", server=c["server_ip"], adresse=adresse,
                                                          svws=svws, bis=bis).replace("\n", "\r\n"))
    return puffer.getvalue()


def build_info():
    """Inhalt von BUILD (schreibt install.sh): nr, sha, datum, variante, installiert."""
    info = {}
    try:
        for zeile in open(os.path.join(SKRIPT_DIR, "BUILD"), encoding="utf-8"):
            k, _, w = zeile.strip().partition("=")
            if k:
                info[k] = w
    except OSError:
        pass
    return info


def vd_zip(tn):
    """ZIP aller Verbindungsdateien (tn=None) oder nur eines Teilnehmers, im Speicher gebaut."""
    import io, zipfile
    basis = os.path.join(SKRIPT_DIR, "verbindungsdateien")
    if tn is None:
        pfad = os.path.join(basis, "verbindungsdateien.zip")
        return open(pfad, "rb").read() if os.path.exists(pfad) else None
    ordner = os.path.join(basis, f"Tln_{tn:02d}")
    if not os.path.isdir(ordner):
        return None
    puffer = io.BytesIO()
    with zipfile.ZipFile(puffer, "w", zipfile.ZIP_DEFLATED) as z:
        for d in sorted(os.listdir(ordner)):
            if d.endswith(".con"):
                z.write(os.path.join(ordner, d), d)
        liesmich = os.path.join(basis, "LIESMICH.txt")
        if os.path.exists(liesmich):
            z.write(liesmich, "LIESMICH.txt")
    return puffer.getvalue()


# ---------------------------------------------------------------- PC-Zuordnung (persoenliche Startseite je PC)
PC_DATEI = os.path.join(SKRIPT_DIR, "pc-zuordnung.conf")
PC_KOPF = ("# Zuordnung Teilnehmer-PC -> persoenliche Startseite /tln/n (gepflegt mit pc-zuordnung.sh oder in der Admin-Oberflaeche)\n"
           "# Bequemlichkeit, kein Zugriffsschutz: /tln/n von Hand eingetippt geht weiterhin.\n"
           "# STARTSEITE_UMLEITEN=ja: auch http://<Server>/ leitet zugeordnete PCs weiter; nein: nur http://<Server>/start\n")


def ip_ok(ip):
    teile = ip.split(".")
    return len(teile) == 4 and all(t.isdigit() and len(t) <= 3 and int(t) <= 255 and str(int(t)) == t for t in teile)


def pc_zuordnung_lesen():
    umleiten, eintraege, gesehen = True, [], set()
    if os.path.exists(PC_DATEI):
        for zeile in open(PC_DATEI, encoding="utf-8"):
            zeile = zeile.split("#", 1)[0].strip()
            if not zeile:
                continue
            if zeile.startswith("STARTSEITE_UMLEITEN="):
                umleiten = zeile.split("=", 1)[1].strip() != "nein"
                continue
            t = zeile.split()
            if len(t) >= 2 and ip_ok(t[0]) and t[1].isdigit() and 1 <= int(t[1]) <= 20 and t[0] not in gesehen:
                gesehen.add(t[0])
                eintraege.append({"ip": t[0], "tn": int(t[1])})
    eintraege.sort(key=lambda e: (e["tn"], [int(x) for x in e["ip"].split(".")]))
    return {"umleiten": umleiten, "eintraege": eintraege}


def pc_zuordnung_schreiben(umleiten, eintraege):
    tmp = PC_DATEI + ".neu"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(PC_KOPF + f"STARTSEITE_UMLEITEN={'ja' if umleiten else 'nein'}\n# IP-Adresse des PCs   Teilnehmernummer\n")
        for e in eintraege:
            f.write(f"{e['ip']:<20} {e['tn']}\n")
    os.replace(tmp, PC_DATEI)


# ---------------------------------------------------------------- Dokumentation auf den Teilnehmerseiten (Termine)
# doku-termine.json neben schulung.conf ist die gepflegte Fassung; veroeffentlicht wird sie als WEBROOT/doku.json,
# die die Teilnehmerseite /tln/n liest. Welcher Tag "heute" ist, entscheidet die Seite nach der Serverzeit (Date-Kopfzeile).
DOKU_DATEI = os.path.join(SKRIPT_DIR, "doku-termine.json")
WEBROOT = os.environ.get("SVWS_WEBROOT", "/var/www/schild3")
DOKU_ARTEN = ("s1", "r1", "r2")
DOKU_MODI = ("aus", "kalender") + DOKU_ARTEN
DOKU_STANDARD = {"offiziell": True, "offiziell_url": "https://svws.nrw.de/dokumentation", "eigene": "kalender", "termine": {},
                 "moderation": {}}   # moderation: Tag -> Namen aus der Moderatorenliste (leer = die aktiven aus dem Reiter Moderation)


def datum_ok(d):
    try:
        return isinstance(d, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", d) and time.strptime(d, "%Y-%m-%d") is not None
    except ValueError:
        return False


def doku_lesen():
    d = json.loads(json.dumps(DOKU_STANDARD))
    try:
        roh = json.load(open(DOKU_DATEI, encoding="utf-8"))
        if isinstance(roh.get("offiziell"), bool):
            d["offiziell"] = roh["offiziell"]
        if roh.get("eigene") in DOKU_MODI:
            d["eigene"] = roh["eigene"]
        if isinstance(roh.get("termine"), dict):
            d["termine"] = {k: v for k, v in sorted(roh["termine"].items()) if datum_ok(k) and v in DOKU_ARTEN}
        if isinstance(roh.get("moderation"), dict):
            d["moderation"] = {k: [str(n)[:80] for n in v][:MOD_ANZAHL] for k, v in sorted(roh["moderation"].items())
                               if k in d["termine"] and isinstance(v, list) and v}
    except (OSError, ValueError, AttributeError):
        pass
    return d


def doku_heute(d):
    """Welche eigene Dokumentation heute angezeigt wird (s1/r1/r2) oder None."""
    if d["eigene"] in DOKU_ARTEN:
        return d["eigene"]
    if d["eigene"] == "kalender":
        return d["termine"].get(time.strftime("%Y-%m-%d"))
    return None


def doku_schreiben(d):
    """Gepflegte Datei und veroeffentlichte Fassung schreiben (jeweils erst .neu, dann umbenennen)."""
    text = json.dumps(d, ensure_ascii=False, indent=1) + "\n"
    ziele = [DOKU_DATEI] + ([os.path.join(WEBROOT, "doku.json")] if os.path.isdir(WEBROOT) else [])
    for ziel in ziele:
        tmp = ziel + ".neu"
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        os.chmod(tmp, 0o644)
        os.replace(tmp, ziel)
    return len(ziele) > 1


# ---------------------------------------------------------------- Moderation (Startseite und Teilnehmerseiten)
# moderation.json neben schulung.conf: bis zu 10 Eintraege {name, email, aktiv}. Veroeffentlicht wird nur, wer aktiv ist,
# als WEBROOT/moderation.json {"moderatoren": [{name, email}]} - die Startseite und /tln/n lesen sie alle 30 s.
MOD_DATEI = os.path.join(SKRIPT_DIR, "moderation.json")
MOD_ANZAHL = 10
MOD_STANDARD = [{"name": "Klaus König", "email": "klaus.koenig@lfb.nrw", "aktiv": True},
                {"name": "Yvonne Algayer", "email": "yvonne.algayer@lfb.nrw", "aktiv": True}]
MAIL_RE = re.compile(r"[^@\s<>\"'()]{1,64}@[A-Za-z0-9.-]{1,190}\.[A-Za-z]{2,24}")


def mod_auffuellen(liste):
    leer = {"name": "", "email": "", "aktiv": False}
    return (liste + [dict(leer) for _ in range(MOD_ANZAHL)])[:MOD_ANZAHL]


def mod_lesen():
    try:
        roh = json.load(open(MOD_DATEI, encoding="utf-8")).get("moderatoren")
        if not isinstance(roh, list):
            raise ValueError
        liste = []
        for e in roh[:MOD_ANZAHL]:
            e = e if isinstance(e, dict) else {}
            name, email = str(e.get("name", ""))[:80].strip(), str(e.get("email", ""))[:120].strip()
            liste.append({"name": name, "email": email, "aktiv": bool(e.get("aktiv")) and bool(name)})
        return mod_auffuellen(liste)
    except (OSError, ValueError, AttributeError):
        return mod_auffuellen(json.loads(json.dumps(MOD_STANDARD)))


def mod_oeffentlich(liste, doku=None):
    """Was die Startseiten heute zeigen: beim Termin von heute eingetragene Moderatoren, sonst die aktiven."""
    doku = doku if doku is not None else doku_lesen()
    heute = time.strftime("%Y-%m-%d")
    namen = doku["moderation"].get(heute) if doku["eigene"] != "aus" and heute in doku["termine"] else None
    if namen:
        mail = {e["name"]: e["email"] for e in liste if e["name"]}
        return {"moderatoren": [{"name": n, "email": mail.get(n, "")} for n in namen], "termin": heute}
    return {"moderatoren": [{"name": e["name"], "email": e["email"]} for e in liste if e["aktiv"] and e["name"]]}


def mod_veroeffentlichen():
    """Nur die veroeffentlichte Fassung neu schreiben, wenn sie sich geaendert hat (Termin-Wechsel um Mitternacht)."""
    if not os.path.isdir(WEBROOT):
        return False
    ziel = os.path.join(WEBROOT, "moderation.json")
    text = json.dumps(mod_oeffentlich(mod_lesen()), ensure_ascii=False, indent=1) + "\n"
    try:
        if open(ziel, encoding="utf-8").read() == text:
            return True
    except OSError:
        pass
    with open(ziel + ".neu", "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    os.chmod(ziel + ".neu", 0o644)
    os.replace(ziel + ".neu", ziel)
    return True


def mod_schreiben(liste):
    """Gepflegte Datei (alle Zeilen) und veroeffentlichte Fassung (nur aktive) schreiben."""
    dateien = [(MOD_DATEI, {"moderatoren": liste})]
    if os.path.isdir(WEBROOT):
        dateien.append((os.path.join(WEBROOT, "moderation.json"), mod_oeffentlich(liste)))   # Termin von heute hat Vorrang
    for ziel, inhalt in dateien:
        tmp = ziel + ".neu"
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps(inhalt, ensure_ascii=False, indent=1) + "\n")
        os.chmod(tmp, 0o644)
        os.replace(tmp, ziel)
    return len(dateien) > 1


# ---------------------------------------------------------------- Aktionen (feste Liste)
# bestaetigung: None = keine, "ja" = Rueckfrage, "LOESCHEN" = Wort eintippen
# tn: ob Teilnehmernummern noetig sind
AKTIONEN = {
    "tn_start":        {"titel": "Starten",            "cmd": ["teilnehmer-steuern.sh", "start"],    "tn": True},
    "tn_stop":         {"titel": "Stoppen",            "cmd": ["teilnehmer-steuern.sh", "stop"],     "tn": True},
    "tn_neustart":     {"titel": "Neu starten",        "cmd": ["teilnehmer-steuern.sh", "neustart"], "tn": True},
    "tn_log":          {"titel": "SVWS-Protokoll",     "cmd": ["teilnehmer-steuern.sh", "log"],      "tn": True},
    "tn_anlegen":      {"titel": "Anlegen",            "cmd": ["teilnehmer-erstellen.sh"],           "tn": True},
    "tn_zuruecksetzen": {"titel": "Zuruecksetzen",     "cmd": ["zuruecksetzen.sh"], "nach": ["-y"],  "tn": True, "bestaetigung": "ja"},
    "tn_loeschen":     {"titel": "Loeschen",           "cmd": ["teilnehmer-steuern.sh", "loeschen"], "nach": ["-y"], "tn": True, "bestaetigung": "ja"},
    "status":          {"titel": "Status (status.sh)", "cmd": ["status.sh"]},
    "pruefen":         {"titel": "Pruefung (pruefen.sh)", "cmd": ["pruefen.sh"]},
    "netz":            {"titel": "Netz pruefen/einrichten", "cmd": ["netz-einrichten.sh"], "bestaetigung": "ja"},
    "web":             {"titel": "Startseite neu erzeugen", "cmd": ["schild3-web.sh"], "bestaetigung": "ja"},
    "vorlage_erstellen": {"titel": "Vorlage bauen",    "cmd": ["vorlage-erstellen.sh"], "bestaetigung": "ja"},
    "backups_importieren": {"titel": "sqlite-Backups importieren", "cmd": ["backups-importieren.sh"], "bestaetigung": "ja"},
    "vorlage_abschliessen": {"titel": "Vorlage abschliessen", "cmd": ["vorlage-abschliessen.sh"], "bestaetigung": "ja"},
    "verbindungsdateien": {"titel": "Verbindungsdateien erstellen", "cmd": ["verbindungsdateien-erstellen.sh"]},
    "version_pruefen": {"titel": "Version pruefen",     "cmd": ["svws-version-pruefen.sh"], "param": "version"},
    "vorlage_aktualisieren": {"titel": "Vorlage aktualisieren", "cmd": ["vorlage-aktualisieren.sh"], "param": "version", "nach": ["-y"], "bestaetigung": "UPDATE"},
    "vorlage_sichern": {"titel": "Vorlage sichern",     "cmd": ["vorlage-sichern.sh"]},
    "vorlage_wiederherstellen": {"titel": "Vorlage wiederherstellen", "cmd": ["vorlage-wiederherstellen.sh"], "param": "sicherung", "bestaetigung": "ja"},
    "sicherung_loeschen": {"titel": "Sicherung loeschen", "cmd": ["vorlage-sicherung-loeschen.sh"], "param": "sicherung", "bestaetigung": "ja"},
    "module_konferenz": {"titel": "Konferenzuebersicht fuer die Vorlage", "cmd": ["module-einstellen.sh", "konferenz"], "param": "version"},
    "module_konferenz_aus": {"titel": "Konferenzuebersicht abwaehlen", "cmd": ["module-einstellen.sh", "konferenz", "aus"], "bestaetigung": "ja"},
    "module_wenom_ja": {"titel": "WeNoM mitinstallieren", "cmd": ["module-einstellen.sh", "wenom", "ja"]},
    "module_wenom_nein": {"titel": "WeNoM abwaehlen", "cmd": ["module-einstellen.sh", "wenom", "nein"], "bestaetigung": "ja"},
    "konferenz_pruefen": {"titel": "Konferenz-Version pruefen", "cmd": ["konferenz-aktualisieren.sh", "pruefen"], "param": "version"},
    "tn_konferenz":    {"titel": "Konferenzuebersicht einspielen", "cmd": ["konferenz-aktualisieren.sh"], "tn": True, "bestaetigung": "ja"},
    "tn_wenom":        {"titel": "WeNoM einspielen", "cmd": ["wenom-aktualisieren.sh"], "tn": True, "bestaetigung": "ja"},
    "client_pruefen":  {"titel": "SchILD3-Client pruefen", "cmd": ["schild3-client.sh", "pruefen"], "param": "version"},
    "client_laden":    {"titel": "SchILD3-Client auf den Server laden", "cmd": ["schild3-client.sh", "laden"], "param": "version"},
    "client_waehlen":  {"titel": "SchILD3-Client zur Installation auswaehlen", "cmd": ["schild3-client.sh", "waehlen"], "param": "client"},
    "client_loeschen": {"titel": "SchILD3-Client vom Server loeschen", "cmd": ["schild3-client.sh", "loeschen"], "param": "client", "bestaetigung": "ja"},
    "lbp_pruefen":     {"titel": "SVWS-Laufbahnplanung pruefen", "cmd": ["laufbahnplanung.sh", "pruefen"], "param": "version"},
    "lbp_installieren": {"titel": "SVWS-Laufbahnplanung installieren", "cmd": ["laufbahnplanung.sh", "installieren"], "param": "version"},
    "lbp_entfernen":   {"titel": "SVWS-Laufbahnplanung entfernen", "cmd": ["laufbahnplanung.sh", "entfernen"], "bestaetigung": "ja"},
    "vpn_einrichten":  {"titel": "VPN einrichten/aktualisieren", "cmd": ["vpn.sh", "einrichten"], "bestaetigung": "ja"},
    "vpn_status":      {"titel": "VPN-Status", "cmd": ["vpn.sh", "status"]},
    "vpn_gueltig":     {"titel": "Teilnehmer-Zugang gueltig bis", "cmd": ["vpn.sh", "gueltig"], "param": "datum"},
    "vpn_neu":         {"titel": "Neuer VPN-Schluessel fuer", "cmd": ["vpn.sh", "neu"], "param": "zugang", "bestaetigung": "ja"},
    "vpn_neu_tln":     {"titel": "Neue VPN-Schluessel fuer alle Teilnehmer", "cmd": ["vpn.sh", "neu", "alle-tln"], "bestaetigung": "ja"},
    "pc_anwenden":     {"titel": "PC-Zuordnung anwenden", "cmd": ["pc-zuordnung.sh", "anwenden"]},
    "alles_loeschen":  {"titel": "Alles loeschen",     "cmd": ["alles-loeschen.sh"], "stdin": "LOESCHEN\n", "bestaetigung": "LOESCHEN"},
}


class Auftraege:
    def __init__(self):
        self.lock = threading.Lock()
        self.liste = []          # neueste zuletzt
        self.laufend = None
        os.makedirs(LOG_DIR, exist_ok=True)
        idx = os.path.join(LOG_DIR, "auftraege.json")
        if os.path.exists(idx):
            try:
                self.liste = json.load(open(idx, encoding="utf-8"))[-100:]
                for a in self.liste:
                    if a.get("ende") is None:
                        a["ende"], a["rc"] = a["start"], -1
            except Exception:
                self.liste = []

    def laufend_id(self):
        return self.laufend["id"] if self.laufend else None

    def speichern(self):
        with open(os.path.join(LOG_DIR, "auftraege.json"), "w", encoding="utf-8") as f:
            json.dump(self.liste[-100:], f, ensure_ascii=False)

    def starten(self, aktion, tn, benutzer, param=None):
        a = AKTIONEN[aktion]
        args = list(a["cmd"]) + [str(n) for n in tn] + ([param] if param else []) + a.get("nach", [])
        with self.lock:
            if self.laufend:
                return None, f"Es laeuft schon ein Auftrag ({self.laufend['titel']}). Bitte warten."
            aid = time.strftime("%Y%m%d-%H%M%S") + "-" + secrets.token_hex(2)
            eintrag = {"id": aid, "aktion": aktion, "titel": a["titel"] + (f" {param}" if param and a.get("param") in ("version", "client", "datum", "zugang") else ""), "tn": tn, "benutzer": benutzer,
                       "start": time.time(), "ende": None, "rc": None, "befehl": " ".join(args)}
            self.liste.append(eintrag)
            self.laufend = eintrag
            self.speichern()
        audit(f"START {aid} {benutzer} {eintrag['befehl']}")
        threading.Thread(target=self._lauf, args=(eintrag, args, a.get("stdin")), daemon=True).start()
        return eintrag, None

    def _lauf(self, eintrag, args, stdin_text):
        pfad = os.path.join(LOG_DIR, eintrag["id"] + ".log")
        rc = -1
        try:
            with open(pfad, "w", encoding="utf-8") as log:
                log.write(f"$ {eintrag['befehl']}\n")
                log.flush()
                umg = dict(os.environ, LANG="C.UTF-8", LC_ALL="C.UTF-8", TERM="dumb")
                p = subprocess.Popen(["bash", os.path.join(SKRIPT_DIR, args[0])] + args[1:], cwd=SKRIPT_DIR,
                                     stdin=subprocess.PIPE if stdin_text else subprocess.DEVNULL,
                                     stdout=log, stderr=subprocess.STDOUT, env=umg, start_new_session=True)
                if stdin_text:
                    p.stdin.write(stdin_text.encode())
                    p.stdin.close()
                rc = p.wait()
                log.write(f"\n--- beendet mit Code {rc} ---\n")
        except Exception as e:
            with open(pfad, "a", encoding="utf-8") as log:
                log.write(f"\nFEHLER beim Start: {e}\n")
        with self.lock:
            eintrag["ende"], eintrag["rc"] = time.time(), rc
            self.laufend = None
            self.speichern()
        audit(f"ENDE  {eintrag['id']} rc={rc}")

    def ausgabe(self, aid, ab):
        if not re.fullmatch(r"\d{8}-\d{6}-[0-9a-f]{4}", aid or ""):
            return None
        pfad = os.path.join(LOG_DIR, aid + ".log")
        if not os.path.exists(pfad):
            return None
        with open(pfad, "rb") as f:
            f.seek(max(0, ab))
            daten = f.read(512 * 1024)
        eintrag = next((a for a in self.liste if a["id"] == aid), {})
        return {"text": daten.decode("utf-8", "replace"), "pos": max(0, ab) + len(daten),
                "fertig": eintrag.get("ende") is not None, "rc": eintrag.get("rc")}


def audit(text):
    with open(os.path.join(LOG_DIR, "audit.log"), "a", encoding="utf-8") as f:
        f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + text + "\n")


# ---------------------------------------------------------------- Anmeldung
SITZUNGEN = {}       # token -> {benutzer, csrf, zuletzt}
FEHLVERSUCHE = {}    # ip -> [zeitpunkte]
SLOCK = threading.Lock()


def proxmox_login(benutzer, passwort):
    if TESTMODUS:
        return passwort == "test"
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    daten = urllib.parse.urlencode({"username": benutzer, "password": passwort}).encode()
    try:
        with urllib.request.urlopen(urllib.request.Request(PVE_API + "/access/ticket", data=daten),
                                    timeout=15, context=ctx) as r:
            antwort = json.load(r).get("data") or {}
        if antwort.get("NeedTFA"):
            return False
        return bool(antwort.get("ticket")) and antwort.get("username") == benutzer
    except Exception:
        return False


def zu_viele_versuche(ip):
    jetzt = time.time()
    with SLOCK:
        v = [t for t in FEHLVERSUCHE.get(ip, []) if jetzt - t < 300]
        FEHLVERSUCHE[ip] = v
        return len(v) >= 5


# ---------------------------------------------------------------- HTTP
class Handler(BaseHTTPRequestHandler):
    server_version = "svws-admin"
    sys_version = ""

    def log_message(self, fmt, *args):
        pass

    def client_ip(self):
        return self.headers.get("X-Real-IP") or self.client_address[0]

    def senden(self, code, daten, typ="application/json; charset=utf-8", extra=None):
        roh = daten if isinstance(daten, bytes) else json.dumps(daten, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", typ)
        self.send_header("Content-Length", str(len(roh)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self'; frame-ancestors 'none'")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(roh)

    def sitzung(self):
        m = re.search(r"(?:^|;\s*)svwsadmin=([A-Za-z0-9_-]{20,})", self.headers.get("Cookie", ""))
        if not m:
            return None
        with SLOCK:
            s = SITZUNGEN.get(m.group(1))
            if not s:
                return None
            if time.time() - s["zuletzt"] > SITZUNG_MIN * 60:
                del SITZUNGEN[m.group(1)]
                return None
            s["zuletzt"] = time.time()
            s["token"] = m.group(1)
            return s

    def json_body(self):
        laenge = int(self.headers.get("Content-Length") or 0)
        if laenge > (2 * KONF_MAX + 1000 if self.path == "/api/konfig" else 100000):   # Terminliste: bis 1000 Tage
            raise ValueError("zu gross")
        return json.loads(self.rfile.read(laenge) or b"{}")

    def do_GET(self):
        pfad = urllib.parse.urlparse(self.path)
        if pfad.path in ("/", "/index.html"):
            return self.senden(200, open(os.path.join(HIER, "index.html"), "rb").read(), "text/html; charset=utf-8")
        if pfad.path in ("/app.js", "/app.css"):
            typ = "application/javascript; charset=utf-8" if pfad.path.endswith(".js") else "text/css; charset=utf-8"
            return self.senden(200, open(os.path.join(HIER, pfad.path[1:]), "rb").read(), typ)
        if pfad.path == "/api/version":
            b = build_info()
            return self.senden(200, {k: b.get(k, "") for k in ("version", "nr", "sha", "datum", "variante", "installiert")})
        s = self.sitzung()
        if pfad.path == "/api/ich":
            if not s:
                return self.senden(401, {"fehler": "nicht angemeldet"})
            return self.senden(200, {"benutzer": s["benutzer"], "csrf": s["csrf"], "build": build_info(),
                                     "aktionen": {k: {"titel": v["titel"], "tn": v.get("tn", False),
                                                      "bestaetigung": v.get("bestaetigung"), "param": v.get("param")} for k, v in AKTIONEN.items()}})
        if not s:
            return self.senden(401, {"fehler": "nicht angemeldet"})
        if pfad.path == "/api/status":
            return self.senden(200, status_gesamt())
        if pfad.path == "/api/auftraege":
            return self.senden(200, {"liste": list(reversed(AUFTRAEGE.liste[-50:])), "laufend": AUFTRAEGE.laufend_id()})
        if pfad.path == "/api/ausgabe":
            q = urllib.parse.parse_qs(pfad.query)
            try:
                ab = int(q.get("ab", ["0"])[0])
            except ValueError:
                ab = 0
            r = AUFTRAEGE.ausgabe(q.get("id", [""])[0], ab)
            return self.senden(200, r) if r else self.senden(404, {"fehler": "unbekannter Auftrag"})
        if pfad.path == "/api/pc-zuordnung":
            return self.senden(200, dict(pc_zuordnung_lesen(), ich_ip=self.client_ip(), anzahl=conf()["anzahl"]))
        if pfad.path == "/api/konfig":
            name = urllib.parse.parse_qs(pfad.query).get("sicherung", [""])[0]
            if name:
                if name not in konf_sicherungen():
                    return self.senden(404, {"fehler": "unbekannte Sicherung"})
                return self.senden(200, {"text": open(os.path.join(KONF_SICHERUNG, name), encoding="utf-8").read(), "sicherung": name})
            st = os.stat(KONF_DATEI)
            return self.senden(200, {"text": open(KONF_DATEI, encoding="utf-8").read(), "sicherungen": konf_sicherungen(),
                                     "stand": time.strftime("%d.%m.%Y %H:%M:%S", time.localtime(st.st_mtime)), "mtime": st.st_mtime})
        if pfad.path == "/api/termine":
            d = doku_lesen()
            return self.senden(200, dict(d, heute=time.strftime("%Y-%m-%d"), heute_art=doku_heute(d),
                                         veroeffentlicht=os.path.exists(os.path.join(WEBROOT, "doku.json"))))
        if pfad.path == "/api/moderation":
            m = mod_lesen()
            return self.senden(200, {"moderatoren": m, "max": MOD_ANZAHL, "heute": mod_oeffentlich(m),
                                     "veroeffentlicht": os.path.exists(os.path.join(WEBROOT, "moderation.json"))})
        if pfad.path == "/api/vpn":
            name = urllib.parse.parse_qs(pfad.query).get("name", [""])[0]
            if not re.fullmatch(r"admin|alle|tln(0[1-9]|1[0-9]|20)", name):
                return self.senden(400, {"fehler": "ungueltiger Zugang"})
            daten = vpn_paket(name)
            if not daten:
                return self.senden(404, {"fehler": "Noch keine VPN-Zugaenge. Erst 'VPN einrichten' ausfuehren."})
            datei = {"admin": "SVWS-Schulung_admin.conf", "alle": "Fernzugang_alle_Teilnehmer.zip"}.get(name, f"Fernzugang_Tln{name[3:]}.zip")
            audit(f"VPN-DOWNLOAD {s['benutzer']} {datei}")
            return self.senden(200, daten, "application/octet-stream", {"Content-Disposition": f'attachment; filename="{datei}"'})
        if pfad.path == "/api/download":
            q = urllib.parse.parse_qs(pfad.query)
            roh = q.get("tn", [""])[0]
            tn = None
            if roh:
                if not roh.isdigit() or not 1 <= int(roh) <= conf()["anzahl"]:
                    return self.senden(400, {"fehler": "ungueltige Teilnehmernummer"})
                tn = int(roh)
            daten = vd_zip(tn)
            if daten is None:
                return self.senden(404, {"fehler": "Noch keine Verbindungsdateien. Erst 'Verbindungsdateien erstellen' ausfuehren."})
            name = "verbindungsdateien.zip" if tn is None else f"verbindungsdateien_Tln_{tn:02d}.zip"
            audit(f"DOWNLOAD {s['benutzer']} {name}")
            return self.senden(200, daten, "application/zip", {"Content-Disposition": f'attachment; filename="{name}"'})
        self.senden(404, {"fehler": "nicht gefunden"})

    def backup_hochladen(self):
        """Rohe Datei im Body (nginx erlaubt dafuer grosse Anfragen). Name als ?name=..., ?ersetzen=1 ueberschreibt."""
        s = self.sitzung()
        if not s:
            return self.senden(401, {"fehler": "nicht angemeldet"})
        if not secrets.compare_digest(self.headers.get("X-CSRF", ""), s["csrf"]):
            return self.senden(403, {"fehler": "Sicherheitspruefung fehlgeschlagen. Seite neu laden."})
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        name = q.get("name", [""])[0]
        ersetzen = q.get("ersetzen", [""])[0] == "1"
        try:
            laenge = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            laenge = 0
        self.close_connection = True   # Body wird bei Fehlern nicht gelesen
        if not BACKUP_NAME_RE.fullmatch(name):
            return self.senden(400, {"fehler": "Dateiname: nur Buchstaben, Ziffern, . _ - und Endung .sqlite (keine Umlaute/Leerzeichen)."})
        if not 100 <= laenge <= BACKUP_MAX:
            return self.senden(400, {"fehler": f"Datei leer oder zu gross (hoechstens {BACKUP_MAX // 1048576} MB)."})
        ziel = os.path.join(BACKUP_DIR, name)
        if os.path.exists(ziel) and not ersetzen:
            return self.senden(409, {"fehler": f"{name} gibt es schon.", "vorhanden": True})
        if AUFTRAEGE.laufend:
            return self.senden(409, {"fehler": f"Es laeuft schon ein Auftrag ({AUFTRAEGE.laufend['titel']}). Bitte warten."})
        os.makedirs(BACKUP_DIR, exist_ok=True)
        frei = shutil.disk_usage(BACKUP_DIR).free
        if frei < laenge + 2 * 1024 ** 3:
            return self.senden(507, {"fehler": "Zu wenig freier Platz auf dem Server (mindestens 2 GB muessen frei bleiben)."})
        tmp = os.path.join(BACKUP_DIR, f".hochladen-{secrets.token_hex(4)}.tmp")
        try:
            rest, kopf = laenge, b""
            with open(tmp, "wb") as f:
                while rest > 0:
                    stueck = self.rfile.read(min(rest, 1048576))
                    if not stueck:
                        raise OSError("Verbindung abgebrochen")
                    if len(kopf) < 16:
                        kopf += stueck[:16 - len(kopf)]
                    f.write(stueck)
                    rest -= len(stueck)
            if kopf != b"SQLite format 3\x00":
                os.remove(tmp)
                return self.senden(400, {"fehler": "Das ist keine SQLite-Datei (SVWS-Backup *.sqlite)."})
            os.chmod(tmp, 0o644)
            os.replace(tmp, ziel)
            backup_vergessen(name)
        except OSError as e:
            try:
                os.remove(tmp)
            except OSError:
                pass
            return self.senden(500, {"fehler": f"Hochladen fehlgeschlagen: {e}"})
        audit(f"BACKUP-HOCHGELADEN {s['benutzer']} {name} {laenge} Bytes{' (ersetzt)' if ersetzen else ''}")
        return self.senden(200, {"backups": backups_stand(), "datei": name})

    def do_POST(self):
        pfad = urllib.parse.urlparse(self.path).path
        if pfad == "/api/backup-hochladen":
            return self.backup_hochladen()
        try:
            body = self.json_body()
        except Exception:
            return self.senden(400, {"fehler": "ungueltige Anfrage"})
        if pfad == "/api/login":
            ip = self.client_ip()
            if zu_viele_versuche(ip):
                return self.senden(429, {"fehler": "Zu viele Fehlversuche. Bitte 5 Minuten warten."})
            benutzer = str(body.get("benutzer", "")).strip()
            if benutzer and "@" not in benutzer:
                benutzer += "@pam"
            if benutzer in BENUTZER and proxmox_login(benutzer, str(body.get("passwort", ""))):
                token, csrf = secrets.token_urlsafe(32), secrets.token_urlsafe(24)
                with SLOCK:
                    SITZUNGEN[token] = {"benutzer": benutzer, "csrf": csrf, "zuletzt": time.time()}
                audit(f"LOGIN {benutzer} von {ip}")
                return self.senden(200, {"ok": True}, extra={
                    "Set-Cookie": f"svwsadmin={token}; Path=/; HttpOnly; Secure; SameSite=Strict"})
            with SLOCK:
                FEHLVERSUCHE.setdefault(ip, []).append(time.time())
            audit(f"LOGIN-FEHLER {benutzer!r} von {ip}")
            time.sleep(1)
            return self.senden(403, {"fehler": "Anmeldung fehlgeschlagen. Benutzer oder Passwort falsch."})

        s = self.sitzung()
        if not s:
            return self.senden(401, {"fehler": "nicht angemeldet"})
        if not secrets.compare_digest(self.headers.get("X-CSRF", ""), s["csrf"]):
            return self.senden(403, {"fehler": "Sicherheitspruefung fehlgeschlagen. Seite neu laden."})
        if pfad == "/api/logout":
            with SLOCK:
                SITZUNGEN.pop(s["token"], None)
            return self.senden(200, {"ok": True}, extra={"Set-Cookie": "svwsadmin=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Strict"})
        if pfad == "/api/pc-zuordnung":
            roh = body.get("eintraege")
            if not isinstance(roh, list) or len(roh) > 60 or not isinstance(body.get("umleiten"), bool):
                return self.senden(400, {"fehler": "ungueltige Anfrage"})
            eintraege, gesehen = [], set()
            for e in roh:
                ip = str((e or {}).get("ip", "")).strip() if isinstance(e, dict) else ""
                n = e.get("tn") if isinstance(e, dict) else None
                if not ip_ok(ip):
                    return self.senden(400, {"fehler": f"Ungueltige IP-Adresse: {ip or '(leer)'}"})
                if not isinstance(n, int) or isinstance(n, bool) or not 1 <= n <= 20:
                    return self.senden(400, {"fehler": f"Ungueltige Teilnehmernummer bei {ip} (1..20)."})
                if ip in gesehen:
                    return self.senden(400, {"fehler": f"{ip} steht doppelt in der Liste."})
                gesehen.add(ip)
                eintraege.append({"ip": ip, "tn": n})
            eintraege.sort(key=lambda e: (e["tn"], [int(x) for x in e["ip"].split(".")]))
            if AUFTRAEGE.laufend:
                return self.senden(409, {"fehler": f"Es laeuft schon ein Auftrag ({AUFTRAEGE.laufend['titel']}). Bitte warten."})
            pc_zuordnung_schreiben(body["umleiten"], eintraege)
            audit(f"PC-ZUORDNUNG {s['benutzer']} {len(eintraege)} Eintraege, Startseite umleiten={body['umleiten']}")
            eintrag, fehler = AUFTRAEGE.starten("pc_anwenden", [], s["benutzer"])
            if fehler:
                return self.senden(409, {"fehler": "Gespeichert, aber nicht angewendet: " + fehler})
            return self.senden(200, {"auftrag": eintrag})
        if pfad == "/api/backups":
            gewaehlt = body.get("import")
            vorhanden = {x["datei"] for x in backups_stand()}
            if not isinstance(gewaehlt, list) or not all(isinstance(d, str) for d in gewaehlt):
                return self.senden(400, {"fehler": "ungueltige Anfrage"})
            unbekannt = [d for d in gewaehlt if d not in vorhanden]
            if unbekannt:
                return self.senden(400, {"fehler": f"Datei nicht (mehr) vorhanden: {unbekannt[0]}. Seite neu laden."})
            if not gewaehlt:
                return self.senden(400, {"fehler": "Bitte mindestens ein Backup auswaehlen, sonst hat die Vorlage keine Datenbank."})
            if AUFTRAEGE.laufend:
                return self.senden(409, {"fehler": f"Es laeuft schon ein Auftrag ({AUFTRAEGE.laufend['titel']}). Bitte warten."})
            try:
                n, aus = backups_auswahl_schreiben(set(gewaehlt))
            except OSError as e:
                return self.senden(500, {"fehler": f"Konnte nicht speichern: {e}"})
            audit(f"BACKUP-AUSWAHL {s['benutzer']} {n} ausgewaehlt, abgewaehlt: {', '.join(aus) or '-'}")
            return self.senden(200, {"backups": backups_stand()})
        if pfad == "/api/konfig":
            text = body.get("text")
            if not isinstance(text, str):
                return self.senden(400, {"fehler": "ungueltige Anfrage"})
            text = text.replace("\r\n", "\n").replace("\r", "\n")
            if not text.endswith("\n"):
                text += "\n"
            if body.get("mtime") is not None and abs(float(body.get("mtime")) - os.stat(KONF_DATEI).st_mtime) > 0.001:
                return self.senden(409, {"fehler": "schulung.conf wurde inzwischen auf dem Server geaendert (z. B. von einem Skript). Neu laden und Aenderung wiederholen."})
            fehler = konf_pruefen(text)
            if fehler:
                return self.senden(400, {"fehler": fehler})
            if AUFTRAEGE.laufend:
                return self.senden(409, {"fehler": f"Es laeuft schon ein Auftrag ({AUFTRAEGE.laufend['titel']}). Bitte warten."})
            try:
                geaendert = konf_schreiben(text)
            except OSError as e:
                return self.senden(500, {"fehler": f"Konnte nicht speichern: {e}"})
            audit(f"KONFIG {s['benutzer']} schulung.conf gespeichert, geaendert: {', '.join(geaendert) or '-'}")
            st = os.stat(KONF_DATEI)
            return self.senden(200, {"geaendert": geaendert, "sicherungen": konf_sicherungen(), "mtime": st.st_mtime,
                                     "stand": time.strftime("%d.%m.%Y %H:%M:%S", time.localtime(st.st_mtime))})
        if pfad == "/api/backup-loeschen":
            name = body.get("datei")
            if name not in {x["datei"] for x in backups_stand()}:
                return self.senden(400, {"fehler": "Datei nicht (mehr) vorhanden. Seite neu laden."})
            if AUFTRAEGE.laufend:
                return self.senden(409, {"fehler": f"Es laeuft schon ein Auftrag ({AUFTRAEGE.laufend['titel']}). Bitte warten."})
            try:
                backup_loeschen(name)
            except OSError as e:
                return self.senden(500, {"fehler": f"Konnte nicht loeschen: {e}"})
            audit(f"BACKUP-GELOESCHT {s['benutzer']} {name}")
            return self.senden(200, {"backups": backups_stand()})
        if pfad == "/api/termine":
            termine = body.get("termine")
            if (not isinstance(body.get("offiziell"), bool) or body.get("eigene") not in DOKU_MODI
                    or not isinstance(termine, dict) or len(termine) > 1000):
                return self.senden(400, {"fehler": "ungueltige Anfrage"})
            for k, v in termine.items():
                if not datum_ok(k):
                    return self.senden(400, {"fehler": f"Ungueltiges Datum: {k}"})
                if v not in DOKU_ARTEN:
                    return self.senden(400, {"fehler": f"Ungueltige Fortbildung am {k}: {v} (s1, r1, r2)"})
            moderation = body.get("moderation", {})
            if not isinstance(moderation, dict):
                return self.senden(400, {"fehler": "ungueltige Anfrage"})
            mod_namen = {e["name"] for e in mod_lesen() if e["name"]}
            mod_namen |= {n for v in doku_lesen()["moderation"].values() for n in v}   # schon gespeicherte (evtl. umbenannt) bleiben erlaubt
            for k, v in moderation.items():
                if k not in termine or not isinstance(v, list) or len(v) > MOD_ANZAHL:
                    return self.senden(400, {"fehler": f"Moderation fuer {k}: kein Termin an diesem Tag."})
                for n in v:
                    if n not in mod_namen:
                        return self.senden(400, {"fehler": f"{n} steht nicht in der Moderatorenliste (Reiter Moderation)."})
            d = {"offiziell": body["offiziell"], "offiziell_url": DOKU_STANDARD["offiziell_url"],
                 "eigene": body["eigene"], "termine": dict(sorted(termine.items())),
                 "moderation": {k: list(dict.fromkeys(v)) for k, v in sorted(moderation.items()) if v}}
            try:
                live = doku_schreiben(d)
                mod_veroeffentlichen()
            except OSError as e:
                return self.senden(500, {"fehler": f"Konnte nicht speichern: {e}"})
            audit(f"TERMINE {s['benutzer']} offiziell={d['offiziell']} eigene={d['eigene']} {len(termine)} Termine, {len(d['moderation'])} mit Moderation, heute={doku_heute(d)}")
            return self.senden(200, dict(d, heute=time.strftime("%Y-%m-%d"), heute_art=doku_heute(d), veroeffentlicht=live))
        if pfad == "/api/moderation":
            roh = body.get("moderatoren")
            if not isinstance(roh, list) or len(roh) > MOD_ANZAHL:
                return self.senden(400, {"fehler": "ungueltige Anfrage"})
            liste = []
            for i, e in enumerate(roh, 1):
                if not isinstance(e, dict) or not isinstance(e.get("aktiv"), bool):
                    return self.senden(400, {"fehler": "ungueltige Anfrage"})
                name, email = str(e.get("name", "")).strip(), str(e.get("email", "")).strip()
                if len(name) > 80 or len(email) > 120 or any(c in name + email for c in "<>\r\n\t"):
                    return self.senden(400, {"fehler": f"Zeile {i}: Name hoechstens 80, E-Mail hoechstens 120 Zeichen, ohne < >."})
                if email and not MAIL_RE.fullmatch(email):
                    return self.senden(400, {"fehler": f"Zeile {i}: Ungueltige E-Mail-Adresse: {email}"})
                if email and not name:
                    return self.senden(400, {"fehler": f"Zeile {i}: Bitte auch einen Namen eintragen."})
                if e["aktiv"] and not name:
                    return self.senden(400, {"fehler": f"Zeile {i}: Ohne Namen kann niemand aktiv sein."})
                liste.append({"name": name, "email": email, "aktiv": e["aktiv"]})
            liste = mod_auffuellen(liste)
            try:
                live = mod_schreiben(liste)
            except OSError as e:
                return self.senden(500, {"fehler": f"Konnte nicht speichern: {e}"})
            aktiv = [e["name"] for e in liste if e["aktiv"]]
            audit(f"MODERATION {s['benutzer']} {sum(1 for e in liste if e['name'])} eingetragen, aktiv: {', '.join(aktiv) or '-'}")
            return self.senden(200, {"moderatoren": liste, "max": MOD_ANZAHL, "heute": mod_oeffentlich(liste), "veroeffentlicht": live})
        if pfad == "/api/aktion":
            name = body.get("aktion")
            if name not in AKTIONEN:
                return self.senden(400, {"fehler": "unbekannte Aktion"})
            a = AKTIONEN[name]
            tn = []
            if a.get("tn"):
                anzahl = conf()["anzahl"]
                roh = body.get("tn")
                if not isinstance(roh, list) or not roh or len(roh) > anzahl:
                    return self.senden(400, {"fehler": "Bitte mindestens einen Teilnehmer auswaehlen."})
                for n in roh:
                    if not isinstance(n, int) or isinstance(n, bool) or not 1 <= n <= anzahl:
                        return self.senden(400, {"fehler": f"Ungueltige Teilnehmernummer (1..{anzahl})."})
                tn = sorted(set(roh))
            param = None
            if a.get("param") == "version":
                param = str(body.get("param", ""))
                if not re.fullmatch(r"\d{1,3}\.\d{1,3}\.\d{1,4}", param):
                    return self.senden(400, {"fehler": "Version bitte im Format 1.2.3 angeben."})
            elif a.get("param") == "client":
                param = str(body.get("param", ""))
                if param not in [x.get("version") for x in client_stand()["versionen"]]:
                    return self.senden(400, {"fehler": "Diese SchILD3-Version ist nicht auf dem Server gespeichert."})
            elif a.get("param") == "zugang":
                param = str(body.get("param", ""))
                if not re.fullmatch(r"tln\d\d", param) or not 1 <= int(param[3:]) <= conf()["vpn_anzahl"]:
                    return self.senden(400, {"fehler": "Unbekannter Teilnehmer-Zugang."})
            elif a.get("param") == "datum":
                param = str(body.get("param", ""))
                if param != "aus":
                    try:
                        datetime.date.fromisoformat(param)
                    except ValueError:
                        return self.senden(400, {"fehler": "Datum bitte als JJJJ-MM-TT angeben."})
            elif a.get("param") == "sicherung":
                param = str(body.get("param", ""))
                if param not in [x["datei"] for x in sicherungen(conf()["vorlage_id"])]:
                    return self.senden(400, {"fehler": "Unbekannte Sicherung."})
            if a.get("bestaetigung") and body.get("bestaetigung") != a["bestaetigung"]:
                return self.senden(400, {"fehler": "Bestaetigung fehlt."})
            eintrag, fehler = AUFTRAEGE.starten(name, tn, s["benutzer"], param)
            if fehler:
                return self.senden(409, {"fehler": fehler})
            return self.senden(200, {"auftrag": eintrag})
        self.senden(404, {"fehler": "nicht gefunden"})


AUFTRAEGE = Auftraege()


# ---------------------------------------------------------------- Teilnehmerliste fuer die Startseiten
# Alle 20 s: welche Teilnehmer-Container (Schulungs-Vermerk, nicht geschuetzt, kein Template) gibt es?
# -> WEBROOT/teilnehmer.json {"tn": [1, 2, ...]}; die Startseite zeigt je Nummer eine Kachel, /tln/ die Auswahl.
def tn_vorhanden():
    if TESTMODUS:
        return [int(x) for x in os.environ.get("SVWS_ADMIN_TEST_TN", "1 2 3").split()]
    c, liste = conf(), []
    for n in range(1, max(c["anzahl"], 20) + 1):
        ctid = c["erste_id"] + n - 1
        pfad = ct_conf_pfad(ctid)
        if (pfad and str(ctid) not in c["geschuetzt"] and ctid != c["vorlage_id"] and hat_vermerk(pfad, c["marker"])
                and conf_werte(pfad).get("template") != "1"):
            liste.append(n)
    return liste


def tn_liste_pflegen():
    ziel, alt = os.path.join(WEBROOT, "teilnehmer.json"), None
    while True:
        try:
            if os.path.isdir(WEBROOT):
                text = json.dumps({"tn": tn_vorhanden()}) + "\n"
                if alt is None and os.path.exists(ziel):
                    alt = open(ziel, encoding="utf-8").read()
                if text != alt:
                    with open(ziel + ".neu", "w", encoding="utf-8", newline="\n") as f:
                        f.write(text)
                    os.chmod(ziel + ".neu", 0o644)
                    os.replace(ziel + ".neu", ziel)
                    alt = text
        except Exception as e:
            print(f"teilnehmer.json: {e}", flush=True)
        try:
            mod_veroeffentlichen()
        except Exception as e:
            print(f"moderation.json: {e}", flush=True)
        time.sleep(20)


if __name__ == "__main__":
    print(f"svws-admin: 127.0.0.1:{PORT}, Skripte in {SKRIPT_DIR}, Protokolle in {LOG_DIR}", flush=True)
    threading.Thread(target=tn_liste_pflegen, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
