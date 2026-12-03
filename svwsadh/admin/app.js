"use strict";
// Admin-Oberflaeche SVWS-Schulung: nur Anzeige und Aufruf fester Aktionen ueber /api/aktion.
const $ = (s) => document.querySelector(s);
let ICH = null, STATUS = null, auswahl = new Set();
// Versionsnummer links in der Kopfleiste (auch vor der Anmeldung); schreibt install.sh bei jeder Aktualisierung
fetch("/api/version").then((r) => (r.ok ? r.json() : {})).then((b) => {
  const v = document.getElementById("version");
  v.textContent = b.version && b.version !== "?" ? `Version ${b.version}` : "";
  v.title = b.nr ? `Build ${b.nr} (Stand ${b.sha || "?"} vom ${(b.datum || "?").split("-").reverse().join(".")}), Variante ${b.variante || "?"}, installiert ${b.installiert || "?"}` : "";
}).catch(() => {});
let logId = null, logPos = 0, logTimer = null, statusTimer = null;

const ZUSTAND = { running: ["läuft", "gruen"], stopped: ["gestoppt", "grau"], fehlt: ["fehlt", "leer"],
  fremd: ["FREMD", "rot"], unbekannt: ["?", "grau"] };
const AKTIONS_TEXT = {
  tn_zuruecksetzen: "Die Container werden gelöscht und frisch aus der Vorlage geklont. Alle Änderungen der Teilnehmer gehen verloren.",
  tn_loeschen: "Die Container werden gelöscht. Alle Änderungen gehen verloren.",
  netz: "Prüft das Netz. Im Modus direkt (schulung.conf NETZ_MODUS=direkt) wird nichts verändert; sonst wird bei NETZ_VORHANDEN=nein die Bridge neu angelegt.",
  web: "Erzeugt die Startseite und die Infoseiten unter http://<Server>/ neu (nginx wird neu gestartet).",
  vorlage_erstellen: "Legt den Vorlage-Container neu an und installiert MariaDB, SVWS und die gewählten Module (Konferenzübersicht, WeNoM) (ca. 5 Minuten). Geht nur, wenn es noch keine Vorlage gibt.",
  module_konferenz_aus: "Die Konferenzübersicht wird beim nächsten Bau der Vorlage und bei neuen Teilnehmern nicht mehr installiert. Vorhandene Container behalten sie.",
  module_wenom_nein: "WeNoM wird beim nächsten Bau der Vorlage und bei neuen Teilnehmern nicht mehr installiert. Vorhandene Container behalten es.",
  tn_konferenz: "Installiert bzw. aktualisiert die Konferenzübersicht (Version aus den Modul-Einstellungen) in den ausgewählten laufenden Containern und setzt die Portweiterleitung 8500+n. SVWS und Datenbanken bleiben unverändert.",
  tn_wenom: "Installiert bzw. aktualisiert WeNoM (gleiche Version wie SVWS) in den ausgewählten laufenden Containern und setzt die Portweiterleitung 8600+n. Eine vorhandene WeNoM-Datenbank bleibt erhalten; SVWS wird kurz neu gestartet, wenn das Zertifikat neu eingetragen wird.",
  backups_importieren: "Importiert die angehakten Backups (Tabelle „Datenbanken für die Vorlage“) in die Vorlage (ca. 1–2 Minuten je Backup).",
  vorlage_abschliessen: "Macht die Vorlage zum Template. Danach sind die Datenbanken eingefroren.",
  vorlage_aktualisieren: "Ablauf: Version prüfen → alte Vorlage sichern → ALLE Teilnehmer-Container und die Vorlage löschen (Daten der Teilnehmer gehen verloren) → Vorlage mit SVWS {param} und den gewählten Modulen bauen → die angehakten sqlite-Backups importieren → Teilnehmer neu anlegen. Dauer ca. 15 Minuten.",
  vorlage_wiederherstellen: "Ersetzt die Vorlage durch die Sicherung {param}. Geht nur, wenn keine Teilnehmer-Container existieren (vorher „Alles löschen“). Danach alle Teilnehmer anhaken → Anlegen.",
  sicherung_loeschen: "Die Sicherungsdatei {param} wird endgültig gelöscht.",
  lbp_installieren: "Lädt SVWS-Laufbahnplanung-{param}.zip von GitHub (SVWS-Server-Release) und legt sie einmal auf dem Server ab. Eine vorher installierte Version wird ersetzt.",
  lbp_entfernen: "Die SVWS-Laufbahnplanung wird vom Server entfernt.",
  vpn_einrichten: "Richtet den VPN-Container ein bzw. aktualisiert Zugänge und Firewall. Bestehende Schlüssel bleiben gültig.",
  vpn_neu: "{param} bekommt einen neuen VPN-Schlüssel. Die bisherige Datei funktioniert sofort nicht mehr (z. B. bei Weitergabe). Danach das neue Paket herunterladen und dem Teilnehmer schicken.",
  vpn_neu_tln: "Alle Teilnehmer bekommen neue VPN-Schlüssel. Die bisher verschickten Teilnehmer-Dateien funktionieren danach nicht mehr – für den nächsten Kurs die neuen Pakete herunterladen und verschicken. Der Admin-Zugang bleibt.",
  alles_loeschen: "Löscht ALLE Teilnehmer-Container und die Vorlage (nur Container mit dem Schulungs-Vermerk).",
};

async function api(pfad, daten) {
  const opt = { credentials: "same-origin", headers: {} };
  if (daten !== undefined) {
    opt.method = "POST";
    opt.headers["Content-Type"] = "application/json";
    if (ICH) opt.headers["X-CSRF"] = ICH.csrf;
    opt.body = JSON.stringify(daten);
  }
  const r = await fetch(pfad, opt);
  let j = {};
  try { j = await r.json(); } catch (e) { /* leer */ }
  if (r.status === 401 && pfad !== "/api/ich") { zeigeLogin(); throw new Error("Bitte neu anmelden."); }
  if (!r.ok) throw new Error(j.fehler || ("Fehler " + r.status));
  return j;
}

function meldung(text, fehler) {
  const m = $("#meldung");
  m.textContent = text; m.className = fehler ? "fehler" : ""; m.hidden = false;
  clearTimeout(meldung.t); meldung.t = setTimeout(() => (m.hidden = true), fehler ? 7000 : 3500);
}

function el(tag, attrs, ...kinder) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (k === "text") e.textContent = v; else if (k === "class") e.className = v;
    else if (k.startsWith("data-")) e.setAttribute(k, v); else e[k] = v;
  }
  for (const k of kinder) if (k != null) e.append(k);
  return e;
}

// ---------------------------------------------------------------- Karteireiter (Container, Vorlage, Server, Startseiten)
const REITER = ["container", "vorlage", "server", "startseiten", "termine", "moderation", "vpn", "konfig"];
function zeigeReiter(name) {
  if (!REITER.includes(name)) name = "container";
  document.querySelectorAll("[data-reiter]").forEach((b) => b.setAttribute("aria-selected", String(b.dataset.reiter === name)));
  document.querySelectorAll("[data-inhalt]").forEach((d) => (d.hidden = d.dataset.inhalt !== name));
  if (location.hash !== "#" + name) history.replaceState(null, "", "#" + name);
}
document.querySelectorAll("[data-reiter]").forEach((b) => b.addEventListener("click", () => zeigeReiter(b.dataset.reiter)));
window.addEventListener("hashchange", () => zeigeReiter(location.hash.slice(1)));
zeigeReiter(location.hash.slice(1));
$("#link-haupt").href = `http://${location.hostname}/index.html`;
$("#link-tln").href = `http://${location.hostname}/tln/`;

// ---------------------------------------------------------------- Anmeldung
function zeigeLogin() {
  ICH = null; clearInterval(statusTimer); clearTimeout(logTimer);
  $("#app").hidden = true; $("#kopf-rechts").hidden = true; $("#login").hidden = false;
  $("#l-passwort").value = ""; $("#l-passwort").focus();
}

async function start() {
  try { ICH = await api("/api/ich"); } catch (e) { return zeigeLogin(); }
  $("#login").hidden = true; $("#app").hidden = false; $("#kopf-rechts").hidden = false;
  $("#benutzer").textContent = ICH.benutzer;
  await ladeStatus();
  await ladePc();
  await ladeTermine();
  await ladeModeration();
  await ladeKonfig();
  await ladeAuftraege(true);
  clearInterval(statusTimer);
  statusTimer = setInterval(ladeStatus, 15000);
}

$("#login-form").addEventListener("submit", async (ev) => {
  ev.preventDefault();
  const f = $("#login-fehler"); f.hidden = true;
  const knopf = ev.target.querySelector("button"); knopf.disabled = true;
  try {
    await api("/api/login", { benutzer: $("#l-benutzer").value, passwort: $("#l-passwort").value });
    await start();
  } catch (e) { f.textContent = e.message; f.hidden = false; }
  knopf.disabled = false;
});

$("#abmelden").addEventListener("click", async () => {
  try { await api("/api/logout", {}); } catch (e) { /* egal */ }
  zeigeLogin();
});

// ---------------------------------------------------------------- Status
async function ladeStatus() {
  try { STATUS = await api("/api/status"); } catch (e) { return; }
  zeichneTabelle();
  const h = STATUS.host || {};
  $("#host-info").textContent = h.ram_gesamt ?
    `RAM frei ${(h.ram_frei / 1024).toFixed(1)} von ${(h.ram_gesamt / 1024).toFixed(1)} GB · Last ${h.last} · / frei ${h.root_frei_gb} GB` : "";
  const v = STATUS.vorlage;
  const vt = v.zustand === "fehlt" ? "fehlt" : v.zustand === "fremd" ? "FREMDER Gast auf dieser ID!" :
    (v.template ? "abgeschlossen (Template)" : (ZUSTAND[v.zustand] || ZUSTAND.unbekannt)[0] + ", noch nicht abgeschlossen");
  $("#vorlage-kopf").textContent = `SVWS ${STATUS.svws_version} · Container ${v.id} (${v.ip}): ${vt}`;
  zeigeModule();
  zeichneSicherungen();
  zeichneBackups();
  $("#schutz-info").textContent = `Löschsperre: nur Container mit Vermerk „SVWS-Schulung“. Nie angefasst: ${STATUS.geschuetzt.join(", ") || "–"}.`;
  $("#netz-knopf").textContent = (STATUS.netz_vorhanden === "ja" || STATUS.netz_modus === "direkt") ? "Netz prüfen" : "Netz einrichten";
  $("#stand").textContent = "Stand " + STATUS.zeit;
  $("#vd-link").hidden = !STATUS.verbindungsdateien;
  $("#vd-stand").textContent = STATUS.verbindungsdateien ? `Zuletzt erstellt: ${STATUS.verbindungsdateien}. Einzeln je Teilnehmer: Link „.con“ in der Tabelle.` : "Noch nicht erstellt.";
  zeichneClient();
  zeichneVpn();
  zeichneLbp();
  sperreKnoepfe();
}

function zeigeModule() {
  const m = STATUS.module || {}, v = STATUS.vorlage || {};
  const kv = m.konferenz_version, wj = m.wenom === "ja";
  $("#modul-konf-wert").textContent = kv || "–";
  $("#modul-wenom-wert").textContent = wj ? STATUS.svws_version : "–";
  $("#konf-aus").hidden = !kv; $("#wenom-ja").hidden = wj; $("#wenom-nein").hidden = !wj;
  for (const [id, an] of [["konf", !!kv], ["wenom", wj]]) {
    const mk = $("#marke-" + id);
    mk.className = "marke " + (an ? "an" : "aus");
    mk.title = an ? "wird installiert" : "wird nicht installiert";
    mk.parentElement.title = mk.title;
  }
  if (!$("#konf-version").value && kv) $("#konf-version").placeholder = kv;
  // Beschreibung der Vorlage, z. B. "SVWS-Schulung Vorlage (SVWS 1.5.1, Konferenz 1.0.1, WeNoM ja)"
  const b = v.beschreibung || "", svws = (b.match(/SVWS\s+(\d+\.\d+\.\d+)/) || [])[1] || STATUS.svws_version;
  const kVorlage = (b.match(/Konferenz\s+(\d+(?:\.\d+)+)/) || [])[1];
  const wVorlage = /WeNoM\s+(ja|\d)/.test(b);
  $("#modul-konf-vorlage").textContent = v.zustand === "fehlt" ? "–" : (kVorlage || "–");
  $("#modul-wenom-vorlage").textContent = v.zustand === "fehlt" ? "–" : (wVorlage ? svws : "–");
}

function modulZelle(z, art) {
  const host = z.adresse || STATUS.server_ip || location.hostname;
  if (z.zustand !== "running") return el("span", { class: "mono leise-text", text: ":" + (art === "konf" ? z.konf_port : z.wenom_port) });
  const m = z.module || {};
  const da = art === "konf" ? m.konferenz : m.wenom;
  if (!da) return el("span", { class: "leise-text", text: "–", title: "nicht installiert" });
  const port = art === "konf" ? z.konf_port : z.wenom_port;
  return el("a", { href: `https://${host}:${port}`, target: "_blank", rel: "noopener", class: "mono",
    text: ":" + port, title: art === "konf" ? "Konferenzübersicht " + m.konferenz : "WeNoM" });
}

function zeichneTabelle() {
  const tb = $("#tabelle tbody"); tb.replaceChildren();
  let laeuft = 0, bereit = 0, da = 0;
  for (const z of STATUS.teilnehmer) {
    if (z.zustand === "running") laeuft++;
    if (z.svws) bereit++;
    if (z.schulung) da++;
    const [ztext, zfarbe] = ZUSTAND[z.zustand] || ZUSTAND.unbekannt;
    const haken = el("input", { type: "checkbox", checked: auswahl.has(z.n), disabled: z.zustand === "fremd" });
    haken.setAttribute("aria-label", "Teilnehmer " + z.n);
    haken.addEventListener("change", () => { haken.checked ? auswahl.add(z.n) : auswahl.delete(z.n); zeigeAuswahl(); });
    const host = z.adresse || STATUS.server_ip || location.hostname;
    const url = `https://${host}:${z.svws_port}`;
    const svws = z.zustand !== "running" ? "–" : (z.svws ? el("span", { class: "punkt gruen", text: "bereit" }) : el("span", { class: "punkt gelb", text: "startet…" }));
    const ram = z.ram != null ? `${z.ram} MB` : "–";
    const aktionen = el("td", { class: "aktionen" });
    const knopf = (a, text, cls) => {
      const b = el("button", { text, class: cls || "klein" }); b.dataset.einzel = a;
      b.addEventListener("click", () => ausfuehren(a, [z.n])); aktionen.append(b);
    };
    if (z.zustand === "fehlt") knopf("tn_anlegen", "Anlegen");
    else if (z.schulung) {
      if (z.zustand === "running") { knopf("tn_stop", "Stopp"); knopf("tn_neustart", "Neustart"); knopf("tn_log", "Log"); }
      else knopf("tn_start", "Start");
      knopf("tn_zuruecksetzen", "Zurücksetzen", "klein warn");
      knopf("tn_loeschen", "Löschen", "klein gefahr");
    } else aktionen.append(el("span", { class: "hinweis", text: "gesperrt" }));
    if (STATUS.verbindungsdateien) aktionen.append(el("a", { href: `/api/download?tn=${z.n}`, text: ".con", class: "klein-link", title: "SchILD3-Verbindungsdateien dieses Teilnehmers (ZIP)" }));
    aktionen.append(el("a", { href: `http://${location.hostname}/tln/${z.n}`, target: "_blank", rel: "noopener", text: "Info", class: "klein-link" }));
    tb.append(el("tr", { class: z.zustand === "fremd" ? "fremd" : "" },
      el("td", {}, haken),
      el("td", { text: z.n }),
      el("td", { text: `${z.id} ${z.name}` }),
      el("td", {}, el("span", { class: "punkt " + zfarbe, text: ztext })),
      el("td", {}, svws),
      el("td", { text: z.ip, class: "mono" }),
      el("td", {}, z.zustand === "running" ? el("a", { href: url, target: "_blank", rel: "noopener", text: url.replace("https://", ""), class: "mono" }) : el("span", { class: "mono leise-text", text: `:${z.svws_port}` })),
      el("td", { text: z.db_port, class: "mono" }),
      el("td", {}, modulZelle(z, "konf")),
      el("td", {}, modulZelle(z, "wenom")),
      el("td", { text: ram, class: "zahl" }),
      aktionen));
  }
  $("#zusammenfassung").textContent = `${da} angelegt · ${laeuft} laufen · ${bereit} SVWS bereit`;
  zeigeAuswahl();
}

function zeigeAuswahl() {
  $("#anz-auswahl").textContent = auswahl.size;
  const n = STATUS ? STATUS.teilnehmer.filter((z) => z.zustand !== "fremd").length : 0;
  $("#alle-haken").checked = n > 0 && auswahl.size === n;
  sperreKnoepfe();
}

function sperreKnoepfe() {
  const laeuft = !!(STATUS && STATUS.auftrag) || !!laufenderAuftrag;
  document.querySelectorAll("[data-sammel]").forEach((b) => (b.disabled = laeuft || auswahl.size === 0));
  document.querySelectorAll("[data-aktion],[data-einzel],[data-param],[data-modul],[data-client],[data-lbp],#pc-speichern,#backup-speichern,#backup-datei,#vpn-bis-speichern,#vpn-bis-aus,#vpn-neu").forEach((b) => (b.disabled = laeuft));
}

function waehle(alle) {
  auswahl.clear();
  if (alle) STATUS.teilnehmer.forEach((z) => z.zustand !== "fremd" && auswahl.add(z.n));
  zeichneTabelle();
}
document.querySelectorAll("[data-auswahl]").forEach((b) => b.addEventListener("click", () => waehle(b.dataset.auswahl === "alle")));
$("#alle-haken").addEventListener("change", (e) => waehle(e.target.checked));
document.querySelectorAll("[data-sammel]").forEach((b) => b.addEventListener("click", () => ausfuehren(b.dataset.sammel, [...auswahl].sort((a, b) => a - b))));
document.querySelectorAll("[data-modul]").forEach((b) => b.addEventListener("click", () => {
  const v = $("#konf-version").value.trim() || (STATUS && STATUS.module && STATUS.module.konferenz_version) || "";
  if (!/^\d{1,3}\.\d{1,3}\.\d{1,4}$/.test(v)) return meldung("Bitte eine Version der Konferenzübersicht im Format 1.2.3 eintragen.", true);
  ausfuehren(b.dataset.modul, [], v);
}));
document.querySelectorAll("[data-client]").forEach((b) => b.addEventListener("click", () => {
  const v = $("#client-version").value.trim();
  if (!/^\d{1,3}\.\d{1,3}\.\d{1,4}$/.test(v)) return meldung("Bitte eine SchILD3-Version im Format 1.2.3 eintragen (siehe github.com/SVWS-NRW/Schild-NRW-3/releases).", true);
  ausfuehren(b.dataset.client, [], v);
}));
$("#vpn-bis-speichern").addEventListener("click", () => {
  const v = $("#vpn-bis").value;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(v)) return meldung("Bitte ein Datum wählen.", true);
  ausfuehren("vpn_gueltig", [], v);
});
$("#vpn-neu").addEventListener("click", () => {
  const v = $("#vpn-neu-wer").value;
  if (!v) return meldung("Noch keine Teilnehmer-Zugänge vorhanden.", true);
  ausfuehren("vpn_neu", [], v);
});
$("#vpn-bis-aus").addEventListener("click", () => ausfuehren("vpn_gueltig", [], "aus"));
document.querySelectorAll("[data-param]").forEach((b) => b.addEventListener("click", () => {
  const v = $("#version").value.trim();
  if (!/^\d{1,3}\.\d{1,3}\.\d{1,4}$/.test(v)) return meldung("Bitte eine Version im Format 1.2.3 eintragen.", true);
  ausfuehren(b.dataset.param, [], v);
}));
function zeichneVpn() {
  const v = STATUS.vpn, box = $("#vpn-karte");
  box.hidden = !v;
  $("#vpn-fehlt").hidden = !!v;
  if (!v) return;
  $("#vpn-info").textContent = `Container ${v.id} (${v.ip}), öffentlich ${v.endpoint}:${v.port}/udp. Im IServ/Router der Schule nötig: UDP ${v.port} → ${v.ip}:${v.port}.`;
  $("#vpn-stand").textContent = v.stand ? `Zugänge erzeugt: ${v.stand} (${v.zugaenge.length} Dateien).` : "Noch nicht eingerichtet.";
  const heute = new Date().toLocaleDateString("sv-SE"), bis = v.gueltig_bis;
  const de = (d) => d.split("-").reverse().join(".");
  const g = $("#vpn-gueltig-stand");
  g.textContent = !bis ? "Teilnehmer-Zugänge: ohne Ablaufdatum." : bis < heute ? `Teilnehmer-Zugänge ABGELAUFEN (gültig bis ${de(bis)}). Admin-Zugang funktioniert weiter.` : `Teilnehmer-Zugänge gültig bis einschließlich ${de(bis)}, danach gesperrt. Admin-Zugang ohne Ablauf.`;
  g.classList.toggle("fehler", !!bis && bis < heute);
  if (document.activeElement !== $("#vpn-bis")) $("#vpn-bis").value = bis || "";
  const w = $("#vpn-neu-wer"), alt = w.value;
  w.replaceChildren(...v.zugaenge.filter((x) => x !== "admin").map((x) => el("option", { value: x, text: x.replace("tln", "Teilnehmer ") })));
  if (alt) w.value = alt;
  const z = $("#vpn-links"); z.replaceChildren();
  if (!v.zugaenge.length) return;
  z.append(el("a", { href: "/api/vpn?name=admin", text: "Admin-Zugang", class: "knopf-link" }),
    el("a", { href: "/api/vpn?name=alle", text: "Alle Teilnehmer (ZIP)", class: "knopf-link" }));
  const t = el("div", { class: "vpn-tn" });
  for (const name of v.zugaenge.filter((x) => x !== "admin"))
    t.append(el("a", { href: `/api/vpn?name=${name}`, text: name.replace("tln", "Tln "), class: "klein-link", title: "VPN-Datei, Verbindungsdateien und Anleitung für diesen Teilnehmer" }));
  z.append(t);
}
function zeichneLbp() {
  const l = STATUS.laufbahnplanung, z = $("#lbp-stand");
  z.replaceChildren();
  if (!l) { z.textContent = "Nicht installiert."; return; }
  const url = `http://${location.hostname}/laufbahnplanung/`;
  z.append(`Installiert: Version ${l.version} (${l.stand}) – für alle Teilnehmer unter `, el("a", { href: url, text: url, target: "_blank", rel: "noopener" }));
  if (!$("#lbp-version").value) $("#lbp-version").placeholder = `z. B. ${l.version}`;
}
document.querySelectorAll("[data-lbp]").forEach((b) => b.addEventListener("click", () => {
  const v = $("#lbp-version").value.trim() || (STATUS && STATUS.svws_version) || "";
  if (!/^\d{1,3}\.\d{1,3}\.\d{1,4}$/.test(v)) return meldung("Bitte eine Version im Format 1.2.3 eintragen (wie beim SVWS-Server).", true);
  ausfuehren(b.dataset.lbp, [], v);
}));
function zeichneClient() {
  const sc = STATUS.schild3_client || { versionen: [], ausgewaehlt: null };
  const tb = $("#client-versionen tbody"); tb.replaceChildren();
  $("#client-stand").textContent = sc.ausgewaehlt
    ? `Zur Installation ausgewählt: SchILD3 ${sc.ausgewaehlt}. Diese Version kopiert „SchILD3-Client verteilen.cmd“ auf die PCs.`
    : "Noch keine Version gespeichert. Version eintragen und „Auf den Server laden“.";
  if (!sc.versionen.length) return;
  for (const x of sc.versionen) {
    const aktiv = x.version === sc.ausgewaehlt;
    const knoepfe = el("td", { class: "aktionen" });
    if (!aktiv) {
      for (const [a, text, cls] of [["client_waehlen", "Zur Installation auswählen", "klein"], ["client_loeschen", "Löschen", "klein gefahr"]]) {
        const b = el("button", { text, class: cls }); b.dataset.einzel = a;
        b.addEventListener("click", () => ausfuehren(a, [], x.version)); knoepfe.append(b);
      }
    }
    tb.append(el("tr", {}, el("td", { text: `SchILD3 ${x.version}`, class: "mono" }),
      el("td", { text: `${Math.round(x.groesse / 1e6)} MB`, class: "zahl" }),
      el("td", { text: `geladen ${x.stand}` }),
      el("td", { text: aktiv ? "✔ zur Installation ausgewählt" : "" }), knoepfe));
  }
  sperreKnoepfe();
}
function zeichneSicherungen() {
  const tb = $("#sicherungen tbody"); tb.replaceChildren();
  if (!STATUS.sicherungen.length) { tb.append(el("tr", {}, el("td", { class: "hinweis", text: "Noch keine Sicherung vorhanden." }))); return; }
  for (const x of STATUS.sicherungen) {
    const knoepfe = el("td", { class: "aktionen" });
    for (const [a, text, cls] of [["vorlage_wiederherstellen", "Wiederherstellen", "klein warn"], ["sicherung_loeschen", "Löschen", "klein gefahr"]]) {
      const b = el("button", { text, class: cls }); b.dataset.einzel = a;
      b.addEventListener("click", () => ausfuehren(a, [], x.datei)); knoepfe.append(b);
    }
    tb.append(el("tr", {}, el("td", { text: x.datum }), el("td", { text: `${x.mb} MB`, class: "zahl" }),
      el("td", { text: x.notiz.replace(/^SVWS-Schulung Vorlage, /, "").replace(/, gesichert.*$/, "") || x.datei }), knoepfe));
  }
  sperreKnoepfe();
}
// ---------------------------------------------------------------- Datenbanken (sqlite-Backups) fuer die Vorlage
let backupGeaendert = false;
function backupHaken() { return [...document.querySelectorAll("#backup-tabelle tbody input[type=checkbox]")]; }
function zeigeBackupStand() {
  const h = backupHaken(), an = h.filter((c) => c.checked);
  $("#backup-alle").checked = h.length > 0 && an.length === h.length;
  $("#backup-alle").indeterminate = an.length > 0 && an.length < h.length;
  // gleicher Schema-Name zweimal angehakt: das spaetere Backup ersetzt das fruehere
  const zahl = {};
  an.forEach((c) => (zahl[c.dataset.schema] = (zahl[c.dataset.schema] || 0) + 1));
  h.forEach((c) => c.closest("tr").querySelector(".schema").classList.toggle("fehler-text", c.checked && zahl[c.dataset.schema] > 1));
  const doppelt = Object.keys(zahl).filter((k) => zahl[k] > 1);
  $("#backup-stand").textContent = (backupGeaendert ? "Nicht gespeichert. " : "") +
    `${an.length} von ${h.length} Backups werden beim nächsten Bau der Vorlage importiert.` +
    (doppelt.length ? ` Achtung: Schema ${doppelt.join(", ")} ist mehrfach angehakt – das letzte überschreibt die anderen.` : "");
}
function zeichneBackups() {
  if (backupGeaendert) return;          // ungespeicherte Haken nicht beim Neuladen ueberschreiben
  const liste = STATUS.backups || [], tb = $("#backup-tabelle tbody"); tb.replaceChildren();
  if (!liste.length) {
    tb.append(el("tr", {}, el("td", { colSpan: 6, class: "hinweis", text: "Keine .sqlite-Dateien im Ordner backups." })));
  }
  for (const x of liste) {
    const cb = el("input", { type: "checkbox", checked: x.import, "data-schema": x.schema });
    cb.setAttribute("aria-label", x.datei);
    cb.addEventListener("change", () => { backupGeaendert = true; zeigeBackupStand(); });
    const weg = el("button", { text: "Löschen", class: "klein gefahr", type: "button" }); weg.dataset.einzel = "backup_loeschen";
    weg.addEventListener("click", () => loescheBackup(x.datei));
    const zeile = el("tr", {}, el("td", {}, cb), el("td", { text: x.datei, class: "mono" }),
      el("td", { text: x.schema, class: "mono schema" }), el("td", { text: `${x.mb} MB`, class: "zahl" }), el("td", { text: x.datum }),
      el("td", { class: "aktionen" }, weg));
    zeile.querySelector("td:nth-child(2)").addEventListener("click", () => { cb.checked = !cb.checked; cb.dispatchEvent(new Event("change")); });
    tb.append(zeile);
  }
  zeigeBackupStand();
  sperreKnoepfe();
}
async function loescheBackup(datei) {
  if (!await frage(`Backup ${datei} löschen?`, "Die Datei wird vom Server gelöscht und beim nächsten Bau der Vorlage nicht mehr importiert. Die vorhandene Vorlage und die Teilnehmer-Container behalten ihre Datenbanken. Eine Aktualisierung mit install.sh holt die Datei nicht zurück.")) return;
  try {
    const r = await api("/api/backup-loeschen", { datei });
    backupGeaendert = false; STATUS.backups = r.backups; zeichneBackups();
    meldung(`${datei} gelöscht.`);
  } catch (e) { meldung(e.message, true); }
}
// Hochladen: rohe Datei per XMLHttpRequest (mit Fortschritt), eine nach der anderen
function ladeHoch(datei, ersetzen) {
  return new Promise((ok, fehler) => {
    const x = new XMLHttpRequest();
    x.open("POST", `/api/backup-hochladen?name=${encodeURIComponent(datei.name)}${ersetzen ? "&ersetzen=1" : ""}`);
    x.setRequestHeader("X-CSRF", ICH.csrf);
    x.setRequestHeader("Content-Type", "application/octet-stream");
    x.upload.onprogress = (e) => { if (e.lengthComputable) $("#backup-fortschritt").value = Math.round(e.loaded / e.total * 100); };
    x.onload = () => {
      let j = {}; try { j = JSON.parse(x.responseText); } catch (e) { /* leer */ }
      if (x.status === 413) j.fehler = "Datei zu groß für den Webserver (nginx). Auf dem Server einmal install.sh --nur-dateien ausführen.";
      if (x.status >= 200 && x.status < 300) ok(j); else fehler(Object.assign(new Error(j.fehler || "Fehler " + x.status), { status: x.status, vorhanden: j.vorhanden }));
    };
    x.onerror = () => fehler(new Error("Verbindung abgebrochen."));
    x.send(datei);
  });
}
async function hochladen(dateien) {
  dateien = [...dateien];
  if (!dateien.length) return;
  const st = $("#backup-hochladen-stand"), bar = $("#backup-fortschritt");
  $("#backup-datei").disabled = true; bar.hidden = false;
  let n = 0;
  for (const d of dateien) {
    if (!/\.sqlite$/i.test(d.name)) { meldung(`${d.name}: nur .sqlite-Dateien.`, true); continue; }
    st.textContent = `Lade ${d.name} hoch (${(d.size / 1048576).toFixed(1)} MB) …`; bar.value = 0;
    try {
      let r;
      try { r = await ladeHoch(d, false); } catch (e) {
        if (!e.vorhanden) throw e;
        if (!await frage(`${d.name} ersetzen?`, "Eine Datei mit diesem Namen liegt schon auf dem Server. Soll sie durch die neue ersetzt werden?")) continue;
        r = await ladeHoch(d, true);
      }
      STATUS.backups = r.backups; n++;
    } catch (e) { meldung(`${d.name}: ${e.message}`, true); }
  }
  bar.hidden = true; $("#backup-datei").disabled = false; $("#backup-datei").value = "";
  st.textContent = n ? `${n} Datei${n === 1 ? "" : "en"} hochgeladen (automatisch angehakt).` : "";
  backupGeaendert = false; zeichneBackups();
}
$("#backup-datei").addEventListener("change", (e) => hochladen(e.target.files));
const ablage = $("#backup-ablage");
ablage.addEventListener("dragover", (e) => { e.preventDefault(); ablage.classList.add("drueber"); });
ablage.addEventListener("dragleave", () => ablage.classList.remove("drueber"));
ablage.addEventListener("drop", (e) => { e.preventDefault(); ablage.classList.remove("drueber"); hochladen(e.dataTransfer.files); });
$("#backup-alle").addEventListener("change", (e) => {
  backupHaken().forEach((c) => (c.checked = e.target.checked)); backupGeaendert = true; zeigeBackupStand();
});
$("#backup-speichern").addEventListener("click", async () => {
  const gewaehlt = backupHaken().filter((c) => c.checked).map((c) => c.getAttribute("aria-label"));
  if (!gewaehlt.length) return meldung("Bitte mindestens ein Backup anhaken, sonst hat die Vorlage keine Datenbank.", true);
  try {
    const r = await api("/api/backups", { import: gewaehlt });
    backupGeaendert = false; STATUS.backups = r.backups; zeichneBackups();
    meldung("Auswahl gespeichert. Sie gilt beim nächsten „Vorlage aktualisieren“ bzw. „sqlite-Backups importieren“.");
  } catch (e) { meldung(e.message, true); }
});

document.querySelectorAll("[data-aktion]").forEach((b) => b.addEventListener("click", () => ausfuehren(b.dataset.aktion, [])));

// ---------------------------------------------------------------- Persoenliche Startseite je PC
let PC = { anzahl: 20, ich_ip: "", umleiten: true, eintraege: [] }, pcGeaendert = false;
const IP_RE = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;

async function ladePc() {
  try { PC = await api("/api/pc-zuordnung"); } catch (e) { return; }
  pcGeaendert = false;
  const host = location.hostname;
  $("#pc-start-url").textContent = `http://${host}/start`;
  $("#pc-root-url").textContent = `http://${host}/`;
  $("#pc-umleiten").checked = PC.umleiten;
  zeichnePc();
}

function pcZeile(ip, tn) {
  const eingabe = el("input", { value: ip || "", placeholder: "10.10.207.x", class: "mono", spellcheck: false });
  eingabe.setAttribute("aria-label", "IP-Adresse des PCs");
  const wahl = el("select", {});
  wahl.setAttribute("aria-label", "Teilnehmer");
  for (let n = 1; n <= 20; n++) wahl.append(el("option", { value: n, text: `Tln ${n} (svws${String(n).padStart(2, "0")})`, selected: n === tn }));
  const weg = el("button", { text: "Entfernen", class: "klein gefahr" });
  const tr = el("tr", {}, el("td", {}, eingabe), el("td", {}, wahl), el("td", { class: "aktionen" }, weg));
  const markiere = () => { pcGeaendert = true; eingabe.style.borderColor = eingabe.value && !IP_RE.test(eingabe.value.trim()) ? "var(--rot)" : ""; zeigePcStand(); };
  eingabe.addEventListener("input", markiere); wahl.addEventListener("change", markiere);
  weg.addEventListener("click", () => { tr.remove(); pcGeaendert = true; zeigePcStand(); });
  return tr;
}

function zeichnePc() {
  const tb = $("#pc-tabelle tbody"); tb.replaceChildren();
  for (const e of PC.eintraege) tb.append(pcZeile(e.ip, e.tn));
  zeigePcStand();
}

function pcListe() {
  return [...document.querySelectorAll("#pc-tabelle tbody tr")]
    .map((tr) => ({ ip: tr.querySelector("input").value.trim(), tn: Number(tr.querySelector("select").value) }))
    .filter((e) => e.ip);
}

function zeigePcStand() {
  const n = pcListe().length;
  const ich = PC.ich_ip ? ` Dieser PC: ${PC.ich_ip}.` : "";
  $("#pc-stand").textContent = (pcGeaendert ? "Nicht gespeichert. " : "") + `${n} PC${n === 1 ? "" : "s"} eingetragen.` + ich;
}

$("#pc-neu").addEventListener("click", () => {
  const belegt = new Set(pcListe().map((e) => e.tn));
  let frei = 1; while (belegt.has(frei) && frei < 20) frei++;
  $("#pc-tabelle tbody").append(pcZeile("", frei)); pcGeaendert = true; zeigePcStand();
  $("#pc-tabelle tbody tr:last-child input").focus();
});
$("#pc-ich").addEventListener("click", () => {
  if (!PC.ich_ip) return meldung("Die IP dieses PCs ist nicht bekannt.", true);
  if (pcListe().some((e) => e.ip === PC.ich_ip)) return meldung(`${PC.ich_ip} steht schon in der Liste.`, true);
  $("#pc-tabelle tbody").append(pcZeile(PC.ich_ip, 1)); pcGeaendert = true; zeigePcStand();
});
$("#pc-umleiten").addEventListener("change", () => { pcGeaendert = true; zeigePcStand(); });
$("#pc-schema").addEventListener("click", () => {
  const ip = $("#pc-schema-ip").value.trim();
  if (!IP_RE.test(ip)) return meldung("Bitte die IP des PCs von Teilnehmer 1 eintragen, z. B. 10.10.207.2.", true);
  const teile = ip.split("."), letzte = Number(teile.pop()), anz = PC.anzahl || 20;
  if (letzte + anz - 1 > 254) return meldung(`Mit ${anz} PCs ab ${ip} ginge die letzte Stelle über 254.`, true);
  const tb = $("#pc-tabelle tbody"); tb.replaceChildren();
  for (let n = 1; n <= anz; n++) tb.append(pcZeile(`${teile.join(".")}.${letzte + n - 1}`, n));
  pcGeaendert = true; zeigePcStand();
  meldung(`Liste gefüllt: ${ip} = Tln 1 … ${teile.join(".")}.${letzte + anz - 1} = Tln ${anz}. Noch speichern.`);
});
$("#pc-speichern").addEventListener("click", async () => {
  const liste = pcListe();
  const falsch = liste.find((e) => !IP_RE.test(e.ip));
  if (falsch) return meldung(`Ungültige IP-Adresse: ${falsch.ip}`, true);
  const ips = liste.map((e) => e.ip), doppelt = ips.find((ip, i) => ips.indexOf(ip) !== i);
  if (doppelt) return meldung(`${doppelt} steht doppelt in der Liste.`, true);
  try {
    const r = await api("/api/pc-zuordnung", { umleiten: $("#pc-umleiten").checked, eintraege: liste });
    laufenderAuftrag = r.auftrag.id; sperreKnoepfe();
    meldung("Zuordnung gespeichert, wird angewendet.");
    await ladePc();
    await ladeAuftraege(false);
    zeigeAuftrag(r.auftrag.id);
  } catch (e) { meldung(e.message, true); }
});

// ---------------------------------------------------------------- Termine: Dokumentations-Knoepfe auf den Teilnehmerseiten
const ART_NAME = { s1: "S1", r1: "R1", r2: "R2" };
const MONATE = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November", "Dezember"];
const WTAGE = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"];
let DOKU = { offiziell: true, eigene: "kalender", termine: {}, heute: "" }, dokuGeaendert = false;
let pinsel = "s1", kalMonat = null, ziehen = null;   // ziehen = Wert, der beim Ziehen gesetzt wird (null = nicht am Ziehen)

const iso = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const ausIso = (s) => { const [j, m, t] = s.split("-").map(Number); return new Date(j, m - 1, t); };
const kurzDatum = (s) => { const d = ausIso(s); return `${WTAGE[(d.getDay() + 6) % 7]} ${String(d.getDate()).padStart(2, "0")}.${String(d.getMonth() + 1).padStart(2, "0")}.${d.getFullYear()}`; };

async function ladeTermine() {
  try { DOKU = await api("/api/termine"); } catch (e) { return; }
  dokuGeaendert = false;
  if (!kalMonat) { const h = DOKU.heute ? ausIso(DOKU.heute) : new Date(); kalMonat = new Date(h.getFullYear(), h.getMonth(), 1); }
  $("#doku-offiziell").checked = DOKU.offiziell;
  document.querySelectorAll("input[name=doku-eigene]").forEach((r) => (r.checked = r.value === DOKU.eigene));
  zeichneTermine();
}

function dokuEinstellung() {
  const r = document.querySelector("input[name=doku-eigene]:checked");
  const moderation = {};   // nur fuer Tage, an denen noch ein Termin steht
  for (const [t, namen] of Object.entries(DOKU.moderation || {})) if (DOKU.termine[t] && namen.length) moderation[t] = namen;
  return { offiziell: $("#doku-offiziell").checked, eigene: r ? r.value : "kalender", termine: DOKU.termine, moderation };
}

function zeigeDokuStand() {
  const e = dokuEinstellung();
  const art = ART_NAME[e.eigene] || (e.eigene === "kalender" ? ART_NAME[e.termine[DOKU.heute]] : null);
  const teile = [];
  if (e.offiziell) teile.push("„Offizielle Dokumentation“");
  if (art) teile.push(`„Unsere Dokumentation ${art}“`);
  $("#doku-heute").replaceChildren(el("b", { text: `Heute (${DOKU.heute ? kurzDatum(DOKU.heute) : "?"}) sehen die Teilnehmer: ` }),
    teile.length ? teile.join(" und ") : "keinen Dokumentations-Knopf",
    ...(e.eigene === "kalender" && !art ? [el("span", { class: "hinweis", text: " (heute kein Termin eingetragen)" })] : []));
  const text = dokuGeaendert ? "Nicht gespeichert." : (DOKU.veroeffentlicht === false ? "Die Teilnehmerseiten haben noch keine Einstellung (/doku.json fehlt): bitte speichern." : "");
  document.querySelectorAll(".doku-stand").forEach((s) => { s.textContent = text; s.classList.toggle("fehler-text", dokuGeaendert); });
}

function setzeTag(tag, wert) {
  if (wert) DOKU.termine[tag] = wert; else delete DOKU.termine[tag];
  dokuGeaendert = true;
}

function zeichneMonat(tabelle, erster) {
  tabelle.replaceChildren();
  tabelle.append(el("caption", { text: `${MONATE[erster.getMonth()]} ${erster.getFullYear()}` }));
  tabelle.append(el("tr", {}, ...WTAGE.map((w, i) => el("th", { text: w, class: i > 4 ? "we" : "" }))));
  const d = new Date(erster); d.setDate(1 - ((erster.getDay() + 6) % 7));   // Montag der ersten Woche
  for (let w = 0; w < 6; w++) {
    const tr = el("tr", {});
    for (let i = 0; i < 7; i++) {
      const tag = iso(d), art = DOKU.termine[tag], imMonat = d.getMonth() === erster.getMonth();
      const td = el("td", { class: ["tag", imMonat ? "" : "fremd-monat", i > 4 ? "we" : "", tag === DOKU.heute ? "heute" : "", art ? "art " + art : ""].join(" ").trim() },
        el("span", { class: "nr", text: d.getDate() }), art ? el("span", { class: "kz", text: ART_NAME[art] }) : null);
      td.dataset.tag = tag;
      td.title = kurzDatum(tag) + (art ? ": " + ART_NAME[art] : "");
      tr.append(td); d.setDate(d.getDate() + 1);
    }
    tabelle.append(tr);
  }
}

function zeichneTermine() {
  const m2 = new Date(kalMonat.getFullYear(), kalMonat.getMonth() + 1, 1);
  zeichneMonat($("#kal-1"), kalMonat); zeichneMonat($("#kal-2"), m2);
  $("#kal-monat").textContent = `${MONATE[kalMonat.getMonth()]} – ${MONATE[m2.getMonth()]} ${m2.getFullYear()}`;
  document.querySelectorAll("[data-pinsel]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.pinsel === pinsel)));
  // Naechste Termine: zusammenhaengende Tage gleicher Art als Block (Wochenenden dazwischen zaehlen nicht als Luecke)
  const liste = $("#kal-liste"); liste.replaceChildren();
  const tage = Object.keys(DOKU.termine).filter((t) => t >= (DOKU.heute || "")).sort();
  const bloecke = [];
  const nurWochenendeDazwischen = (von, bis) => {
    const z = ausIso(von); z.setDate(z.getDate() + 1);
    for (; iso(z) < bis; z.setDate(z.getDate() + 1)) if ((z.getDay() + 6) % 7 < 5) return false;
    return true;
  };
  for (const t of tage) {
    const b = bloecke[bloecke.length - 1], art = DOKU.termine[t];
    const mods = ((DOKU.moderation || {})[t] || []).join("|");
    if (b && b.art === art && b.mods === mods && nurWochenendeDazwischen(b.bis, t)) { b.bis = t; b.n++; b.tage.push(t); }
    else bloecke.push({ art, von: t, bis: t, n: 1, mods, tage: [t] });
  }
  if (!bloecke.length) liste.append(el("p", { class: "hinweis", text: "Keine kommenden Termine eingetragen." }));
  for (const b of bloecke.slice(0, 12)) {
    const z = el("div", { class: "kal-block" },
      el("span", { class: "art " + b.art, text: ART_NAME[b.art] }),
      el("span", { text: b.von === b.bis ? kurzDatum(b.von) : `${kurzDatum(b.von)} – ${kurzDatum(b.bis)}` }),
      el("span", { class: "hinweis", text: `${b.n} Tag${b.n === 1 ? "" : "e"}` }),
      el("span", { class: "mod-namen", text: b.mods ? "Moderation: " + b.mods.split("|").join(", ") : "" }));
    const bearbeiten = el("button", { class: "klein", type: "button", text: "Bearbeiten" });
    bearbeiten.addEventListener("click", (ev) => { ev.stopPropagation(); oeffneTermin(b); });
    z.append(bearbeiten);
    z.addEventListener("click", () => { const d = ausIso(b.von); kalMonat = new Date(d.getFullYear(), d.getMonth(), 1); zeichneTermine(); });
    liste.append(z);
  }
  zeigeDokuStand();
}

// Termin bearbeiten: Fortbildung, Zeitraum (ohne Sa/So, wenn gewuenscht) und Moderation aus der Liste im Reiter Moderation
async function oeffneTermin(b) {
  if (!MOD.length) { try { MOD = (await api("/api/moderation")).moderatoren; } catch (e) { /* leer */ } }
  const neu = !b, ed = $("#termin-editor");
  const art = el("select", {}, ...Object.keys(ART_NAME).map((a) => el("option", { value: a, text: ART_NAME[a], selected: b && b.art === a })));
  const von = el("input", { type: "date", value: b ? b.von : (DOKU.heute || iso(new Date())) });
  const bis = el("input", { type: "date", value: b ? b.bis : (DOKU.heute || iso(new Date())) });
  const ohneWe = el("input", { type: "checkbox", checked: true });
  const gewaehlt = new Set(b && b.mods ? b.mods.split("|") : []);
  const namen = MOD.filter((m) => m.name).map((m) => m.name);
  for (const n of gewaehlt) if (!namen.includes(n)) namen.push(n);   // Name nicht mehr in der Liste: trotzdem zeigen
  const mods = el("div", { class: "mods" }, ...(namen.length ? namen.map((n) => {
    const c = el("input", { type: "checkbox", value: n, checked: gewaehlt.has(n) });
    return el("label", {}, c, " " + n);
  }) : [el("span", { class: "hinweis", text: "Noch keine Moderatoren – im Reiter „Moderation“ eintragen." })]));
  const ok = el("button", { class: "haupt", type: "button", text: "Übernehmen und speichern" });
  const loeschen = el("button", { class: "gefahr", type: "button", text: "Termin löschen", hidden: neu });
  const abbrechen = el("button", { class: "leise", type: "button", text: "Abbrechen" });
  ed.replaceChildren(
    el("b", { text: neu ? "Neuer Termin" : `Termin ${ART_NAME[b.art]} ${kurzDatum(b.von)}${b.von === b.bis ? "" : " – " + kurzDatum(b.bis)} bearbeiten` }),
    el("div", { class: "zeile" }, el("label", {}, "Fortbildung ", art), el("label", {}, "von ", von), el("label", {}, "bis ", bis),
      el("label", {}, ohneWe, " ohne Samstag/Sonntag")),
    el("div", { class: "zeile" }, el("span", { text: "Moderation an diesen Tagen:" }), mods),
    el("p", { class: "hinweis", text: "Ohne Haken zeigen die Startseiten die im Reiter „Moderation“ aktiven Personen." }),
    el("div", { class: "knoepfe" }, ok, loeschen, abbrechen));
  ed.hidden = false; ed.scrollIntoView({ block: "nearest" });
  abbrechen.addEventListener("click", () => (ed.hidden = true));
  const alteTage = b ? b.tage : [];
  const entferne = () => { for (const t of alteTage) { delete DOKU.termine[t]; if (DOKU.moderation) delete DOKU.moderation[t]; } };
  loeschen.addEventListener("click", async () => {
    if (!await frage("Termin löschen?", `${ART_NAME[b.art]} ${kurzDatum(b.von)}${b.von === b.bis ? "" : " – " + kurzDatum(b.bis)} (${b.n} Tag${b.n === 1 ? "" : "e"}) wird aus dem Kalender entfernt.`)) return;
    entferne(); ed.hidden = true; await speichereTermine();
  });
  ok.addEventListener("click", async () => {
    if (!von.value || !bis.value || bis.value < von.value) return meldung("Bitte einen gültigen Zeitraum wählen (bis nicht vor von).", true);
    const tage = [];
    for (const d = ausIso(von.value); iso(d) <= bis.value; d.setDate(d.getDate() + 1)) {
      if (ohneWe.checked && (d.getDay() + 6) % 7 > 4) continue;
      tage.push(iso(d));
      if (tage.length > 400) return meldung("Zeitraum zu lang.", true);
    }
    if (!tage.length) return meldung("Im Zeitraum liegt kein Tag (nur Wochenende?).", true);
    const fremd = tage.filter((t) => DOKU.termine[t] && !alteTage.includes(t));
    if (fremd.length && !await frage("Andere Termine überschreiben?", `An ${fremd.length} Tag(en) steht schon ein anderer Termin (z. B. ${kurzDatum(fremd[0])}). Diese Tage werden mit dem neuen Termin überschrieben.`)) return;
    const namenNeu = [...mods.querySelectorAll("input:checked")].map((c) => c.value);
    entferne();
    DOKU.moderation = DOKU.moderation || {};
    for (const t of tage) { DOKU.termine[t] = art.value; if (namenNeu.length) DOKU.moderation[t] = namenNeu; else delete DOKU.moderation[t]; }
    ed.hidden = true;
    const d = ausIso(tage[0]); kalMonat = new Date(d.getFullYear(), d.getMonth(), 1);
    await speichereTermine();
  });
}
$("#termin-neu").addEventListener("click", () => oeffneTermin(null));

// Klick bzw. Ziehen ueber die Tage
document.querySelectorAll(".kal").forEach((t) => {
  t.addEventListener("pointerdown", (ev) => {
    const td = ev.target.closest("td.tag"); if (!td) return;
    ev.preventDefault();
    ziehen = DOKU.termine[td.dataset.tag] === pinsel ? "" : pinsel;   // gleiche Farbe nochmal = leeren
    setzeTag(td.dataset.tag, ziehen); zeichneTermine();
  });
  t.addEventListener("pointerover", (ev) => {
    if (ziehen === null) return;
    const td = ev.target.closest("td.tag"); if (!td) return;
    if ((DOKU.termine[td.dataset.tag] || "") !== ziehen) { setzeTag(td.dataset.tag, ziehen); zeichneTermine(); }
  });
});
window.addEventListener("pointerup", () => (ziehen = null));
document.querySelectorAll("[data-pinsel]").forEach((b) => b.addEventListener("click", () => { pinsel = b.dataset.pinsel; zeichneTermine(); }));
const blaettern = (n) => { kalMonat = new Date(kalMonat.getFullYear(), kalMonat.getMonth() + n, 1); zeichneTermine(); };
$("#kal-zurueck").addEventListener("click", () => blaettern(-1));
$("#kal-vor").addEventListener("click", () => blaettern(1));
$("#kal-heute").addEventListener("click", () => { const h = DOKU.heute ? ausIso(DOKU.heute) : new Date(); kalMonat = new Date(h.getFullYear(), h.getMonth(), 1); zeichneTermine(); });
$("#doku-offiziell").addEventListener("change", () => { dokuGeaendert = true; zeigeDokuStand(); });
document.querySelectorAll("input[name=doku-eigene]").forEach((r) => r.addEventListener("change", () => { dokuGeaendert = true; zeigeDokuStand(); }));
async function speichereTermine() {
  try {
    DOKU = await api("/api/termine", dokuEinstellung());
    dokuGeaendert = false; zeichneTermine();
    meldung(DOKU.veroeffentlicht ? "Gespeichert. Die Teilnehmerseiten zeigen es nach spätestens 30 Sekunden." : "Gespeichert, aber nicht veröffentlicht: Webordner fehlt (Startseite neu erzeugen).", !DOKU.veroeffentlicht);
    ladeModeration();
  } catch (e) { dokuGeaendert = true; zeichneTermine(); meldung(e.message, true); }
}
document.querySelectorAll(".doku-speichern").forEach((b) => b.addEventListener("click", speichereTermine));
window.addEventListener("beforeunload", (ev) => { if (dokuGeaendert || modGeaendert || konfGeaendert) { ev.preventDefault(); ev.returnValue = ""; } });

// ---------------------------------------------------------------- Moderation: Namen und E-Mail auf den Startseiten
let MOD = [], modGeaendert = false;
const MAIL_OK = /^[^@\s<>"'()]{1,64}@[A-Za-z0-9.-]{1,190}\.[A-Za-z]{2,24}$/;

async function ladeModeration() {
  try { const d = await api("/api/moderation"); MOD = d.moderatoren; modVeroeffentlicht = d.veroeffentlicht; modHeute = d.heute; } catch (e) { return; }
  modGeaendert = false; zeichneModeration();
}
let modVeroeffentlicht = true, modHeute = null;

function modAusFeldern() {
  document.querySelectorAll("#mod-tabelle tbody tr").forEach((tr, i) => {
    MOD[i].name = tr.querySelector(".mod-name").value.trim();
    MOD[i].email = tr.querySelector(".mod-mail").value.trim();
  });
}

function zeichneModeration() {
  const tb = $("#mod-tabelle tbody");
  tb.replaceChildren(...MOD.map((m, i) => {
    const name = el("input", { class: "mod-name", value: m.name, maxLength: 80, placeholder: "Vorname Nachname" });
    const mail = el("input", { class: "mod-mail", value: m.email, maxLength: 120, placeholder: "name@beispiel.de", type: "email" });
    name.setAttribute("aria-label", `Name Zeile ${i + 1}`); mail.setAttribute("aria-label", `E-Mail Zeile ${i + 1}`);
    const schalter = el("button", { class: "schalter" + (m.aktiv ? " an" : ""), type: "button", text: m.aktiv ? "aktiv" : "inaktiv",
      title: m.aktiv ? "Klick: nicht mehr anzeigen" : "Klick: auf den Startseiten anzeigen" });
    schalter.setAttribute("role", "switch"); schalter.setAttribute("aria-checked", String(m.aktiv));
    schalter.addEventListener("click", () => {
      modAusFeldern();
      if (!MOD[i].name) { meldung(`Zeile ${i + 1}: Bitte zuerst einen Namen eintragen.`, true); return; }
      MOD[i].aktiv = !MOD[i].aktiv; speichereModeration(true);
    });
    const hoch = el("button", { class: "leise pfeil", type: "button", text: "▲", title: "nach oben (speichert sofort)", disabled: i === 0 });
    const runter = el("button", { class: "leise pfeil", type: "button", text: "▼", title: "nach unten (speichert sofort)", disabled: i === MOD.length - 1 });
    hoch.setAttribute("aria-label", `Zeile ${i + 1} nach oben`); runter.setAttribute("aria-label", `Zeile ${i + 1} nach unten`);
    const tausche = (j) => { modAusFeldern(); [MOD[i], MOD[j]] = [MOD[j], MOD[i]]; speichereModeration(true); };
    hoch.addEventListener("click", () => tausche(i - 1));
    runter.addEventListener("click", () => tausche(i + 1));
    const leeren = el("button", { class: "leise", type: "button", text: "leeren", title: "Zeile leeren" });
    leeren.addEventListener("click", () => { MOD[i] = { name: "", email: "", aktiv: false }; modGeaendert = true; zeichneModeration(); });
    for (const f of [name, mail]) f.addEventListener("input", () => { modGeaendert = true; zeigeModStand(); });
    return el("tr", { class: m.aktiv ? "aktiv" : "" }, el("td", { text: String(i + 1) }), el("td", {}, name), el("td", {}, mail),
      el("td", {}, schalter), el("td", { class: "pfeile" }, hoch, runter), el("td", {}, leeren));
  }));
  zeigeModStand();
}

function zeigeModStand() {
  const aktiv = MOD.filter((m) => m.aktiv && m.name);
  const termin = modHeute && modHeute.termin ? modHeute.moderatoren : null;
  $("#mod-vorschau").replaceChildren(el("b", { text: termin ? "Heute laut Termin (Reiter „Termine“) auf den Startseiten: " : "Auf den Startseiten: " }),
    termin ? termin.map((m) => m.name + (m.email ? ` (${m.email})` : "")).join(", ") :
    (aktiv.length ? aktiv.map((m) => m.name + (m.email ? ` (${m.email})` : "")).join(", ") : "niemand (Bereich „Moderation“ wird ausgeblendet)"));
  const s = $("#mod-stand");
  s.textContent = modGeaendert ? "Nicht gespeichert." : (modVeroeffentlicht === false ? "Die Startseiten haben noch keine Liste (/moderation.json fehlt): bitte speichern." : "");
  s.classList.toggle("fehler-text", modGeaendert);
}

async function speichereModeration(felderSchonGelesen) {
  if (felderSchonGelesen !== true) modAusFeldern();
  for (const [i, m] of MOD.entries()) {
    if (m.email && !MAIL_OK.test(m.email)) { zeichneModeration(); return meldung(`Zeile ${i + 1}: Ungültige E-Mail-Adresse.`, true); }
    if (m.email && !m.name) { zeichneModeration(); return meldung(`Zeile ${i + 1}: Bitte auch einen Namen eintragen.`, true); }
    if (!m.name) m.aktiv = false;
  }
  try {
    const d = await api("/api/moderation", { moderatoren: MOD });
    MOD = d.moderatoren; modVeroeffentlicht = d.veroeffentlicht; modHeute = d.heute; modGeaendert = false; zeichneModeration();
    meldung(d.veroeffentlicht ? "Gespeichert. Die Startseiten zeigen es nach spätestens 30 Sekunden." : "Gespeichert, aber nicht veröffentlicht: Webordner fehlt (Startseite neu erzeugen).", !d.veroeffentlicht);
  } catch (e) { meldung(e.message, true); await ladeModeration(); }
}
$("#mod-speichern").addEventListener("click", () => speichereModeration());

// ---------------------------------------------------------------- schulung.conf bearbeiten
let KONF = null, konfGeaendert = false;
function zeigeKonfStand(text, fehler) {
  const s = $("#konf-stand");
  s.textContent = text || (konfGeaendert ? "Nicht gespeichert." : (KONF ? `Stand auf dem Server: ${KONF.stand}` : ""));
  s.classList.toggle("fehler-text", !!fehler || (!text && konfGeaendert));
}
async function ladeKonfig(frisch) {
  if (konfGeaendert && !frisch) return;
  try { KONF = await api("/api/konfig"); } catch (e) { return zeigeKonfStand(e.message, true); }
  $("#konf-text").value = KONF.text; konfGeaendert = false;
  const s = $("#konf-sicherung");
  s.replaceChildren(el("option", { value: "", text: KONF.sicherungen.length ? "Frühere Fassung laden …" : "Noch keine früheren Fassungen" }),
    ...KONF.sicherungen.map((n) => { const m = n.match(/(\d{4})(\d\d)(\d\d)-(\d\d)(\d\d)(\d\d)$/);
      return el("option", { value: n, text: m ? `vor dem Speichern am ${m[3]}.${m[2]}.${m[1]} ${m[4]}:${m[5]}:${m[6]}` : n }); }));
  zeigeKonfStand();
}
$("#konf-text").addEventListener("input", () => { konfGeaendert = true; zeigeKonfStand(); });
$("#konf-neu").addEventListener("click", async () => {
  if (konfGeaendert && !await frage("Änderungen verwerfen?", "Die nicht gespeicherten Änderungen gehen verloren; die Datei wird vom Server neu geladen.")) return;
  await ladeKonfig(true);
});
$("#konf-sicherung").addEventListener("change", async (e) => {
  const n = e.target.value; if (!n) return;
  e.target.value = "";
  if (konfGeaendert && !await frage("Änderungen verwerfen?", "Die nicht gespeicherten Änderungen gehen verloren.")) return;
  try {
    const r = await api(`/api/konfig?sicherung=${encodeURIComponent(n)}`);
    $("#konf-text").value = r.text; konfGeaendert = true;
    zeigeKonfStand("Frühere Fassung geladen – zum Übernehmen „Prüfen und speichern“.", false);
  } catch (err) { meldung(err.message, true); }
});
$("#konf-speichern").addEventListener("click", async () => {
  if (!KONF) return;
  if (!await frage("schulung.conf speichern?", "Die Datei wird geprüft und gespeichert; die bisherige Fassung wird gesichert. Die Skripte verwenden ab sofort die neuen Werte.")) return;
  try {
    const r = await api("/api/konfig", { text: $("#konf-text").value, mtime: KONF.mtime });
    KONF.mtime = r.mtime; konfGeaendert = false;
    await ladeKonfig(true);
    meldung(r.geaendert.length ? `Gespeichert. Geändert: ${r.geaendert.join(", ")}` : "Gespeichert (keine Werte geändert).");
    ladeStatus();
  } catch (e) { zeigeKonfStand(e.message, true); meldung(e.message, true); }
});

// ---------------------------------------------------------------- Aktionen
function frage(titel, text, wort) {
  return new Promise((ok) => {
    const d = $("#dlg");
    $("#dlg-titel").textContent = titel; $("#dlg-text").textContent = text;
    $("#dlg-wort-label").hidden = !wort; $("#dlg-wort").value = ""; $("#dlg-wort-text").textContent = wort || "";
    const okKnopf = $("#dlg-ok");
    const pruefe = () => (okKnopf.disabled = !!wort && $("#dlg-wort").value !== wort);
    $("#dlg-wort").oninput = pruefe; pruefe();
    d.onclose = () => ok(d.returnValue === "ja" ? (wort ? $("#dlg-wort").value : "ja") : null);
    d.returnValue = ""; d.showModal();
    if (wort) $("#dlg-wort").focus(); else okKnopf.focus();
  });
}

let laufenderAuftrag = null;
async function ausfuehren(aktion, tn, param) {
  const a = ICH.aktionen[aktion];
  const wer = a.tn ? (tn.length === STATUS.anzahl ? "alle Teilnehmer" : "Teilnehmer " + tn.join(", ")) : "";
  let bestaetigung;
  if (a.bestaetigung) {
    const titel = `${a.titel}${wer ? ": " + wer : ""}${param && a.param === "version" && !aktion.startsWith("lbp_") ? " auf SVWS " + param : ""}${param && (a.param === "client" || a.param === "zugang" || aktion.startsWith("lbp_")) ? " " + param : ""}?`;
    bestaetigung = await frage(titel, (AKTIONS_TEXT[aktion] || "").replace("{param}", param || ""), a.bestaetigung !== "ja" ? a.bestaetigung : null);
    if (!bestaetigung) return;
  }
  try {
    const r = await api("/api/aktion", { aktion, tn, bestaetigung, param });
    laufenderAuftrag = r.auftrag.id; sperreKnoepfe();
    meldung(`Gestartet: ${a.titel}${wer ? " (" + wer + ")" : ""}`);
    await ladeAuftraege(false);
    zeigeAuftrag(r.auftrag.id);
  } catch (e) { meldung(e.message, true); }
}

async function ladeAuftraege(neuesten) {
  let r; try { r = await api("/api/auftraege"); } catch (e) { return; }
  const s = $("#auftrag-wahl"); s.replaceChildren(el("option", { value: "", text: "Frühere Aufträge …" }));
  for (const a of r.liste) {
    const zeit = new Date(a.start * 1000).toLocaleString("de-DE", { day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
    const erg = a.ende == null ? "läuft" : (a.rc === 0 ? "ok" : "Fehler " + a.rc);
    s.append(el("option", { value: a.id, text: `${zeit}  ${a.titel}${a.tn && a.tn.length ? " " + a.tn.join(",") : ""}  (${erg})` }));
  }
  if (logId) s.value = logId;
  if (neuesten && r.laufend) zeigeAuftrag(r.laufend);
}
$("#auftrag-wahl").addEventListener("change", (e) => e.target.value && zeigeAuftrag(e.target.value));

function zeigeAuftrag(id) {
  clearTimeout(logTimer);
  logId = id; logPos = 0;
  $("#ausgabe").textContent = ""; $("#auftrag-wahl").value = id;
  holeAusgabe();
}

async function holeAusgabe() {
  const id = logId;
  let r;
  try { r = await api(`/api/ausgabe?id=${encodeURIComponent(id)}&ab=${logPos}`); } catch (e) { return; }
  if (id !== logId) return;
  const pre = $("#ausgabe");
  const unten = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 30;
  pre.append(r.text); logPos = r.pos;
  if (unten) pre.scrollTop = pre.scrollHeight;
  $("#log-titel").textContent = r.fertig ? (r.rc === 0 ? "– fertig" : `– beendet mit Fehler (Code ${r.rc})`) : "– läuft …";
  $("#log-titel").className = "hinweis " + (r.fertig ? (r.rc === 0 ? "ok-text" : "fehler-text") : "");
  if (!r.fertig) logTimer = setTimeout(holeAusgabe, 1000);
  else if (laufenderAuftrag === id || (STATUS && STATUS.auftrag === id)) {
    if (STATUS) STATUS.auftrag = null;
    laufenderAuftrag = null;
    meldung(r.rc === 0 ? "Auftrag fertig." : "Auftrag mit Fehler beendet, siehe Protokoll.", r.rc !== 0);
    ladeAuftraege(false); ladeStatus();
  }
}

start();
