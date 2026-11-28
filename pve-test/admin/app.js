"use strict";
// Admin-Oberflaeche SVWS-Schulung: nur Anzeige und Aufruf fester Aktionen ueber /api/aktion.
const $ = (s) => document.querySelector(s);
let ICH = null, STATUS = null, auswahl = new Set();
let logId = null, logPos = 0, logTimer = null, statusTimer = null;

const ZUSTAND = { running: ["läuft", "gruen"], stopped: ["gestoppt", "grau"], fehlt: ["fehlt", "leer"],
  fremd: ["FREMD", "rot"], unbekannt: ["?", "grau"] };
const AKTIONS_TEXT = {
  tn_zuruecksetzen: "Die Container werden gelöscht und frisch aus der Vorlage geklont. Alle Änderungen der Teilnehmer gehen verloren.",
  tn_loeschen: "Die Container werden gelöscht. Alle Änderungen gehen verloren.",
  netz: "Prüft das interne Netz. Steht in schulung.conf NETZ_VORHANDEN=nein, wird die Bridge neu angelegt.",
  web: "Erzeugt die Startseite und die Infoseiten unter http://<Server>/ neu (nginx wird neu gestartet).",
  vorlage_erstellen: "Legt den Vorlage-Container neu an und installiert MariaDB, SVWS und die gewählten Module (Konferenzübersicht, WeNoM) (ca. 5 Minuten). Geht nur, wenn es noch keine Vorlage gibt.",
  module_konferenz_aus: "Die Konferenzübersicht wird beim nächsten Bau der Vorlage und bei neuen Teilnehmern nicht mehr installiert. Vorhandene Container behalten sie.",
  module_wenom_nein: "WeNoM wird beim nächsten Bau der Vorlage und bei neuen Teilnehmern nicht mehr installiert. Vorhandene Container behalten es.",
  tn_konferenz: "Installiert bzw. aktualisiert die Konferenzübersicht (Version aus den Modul-Einstellungen) in den ausgewählten laufenden Containern und setzt die Portweiterleitung 8500+n. SVWS und Datenbanken bleiben unverändert.",
  tn_wenom: "Installiert bzw. aktualisiert WeNoM (gleiche Version wie SVWS) in den ausgewählten laufenden Containern und setzt die Portweiterleitung 8600+n. Eine vorhandene WeNoM-Datenbank bleibt erhalten; SVWS wird kurz neu gestartet, wenn das Zertifikat neu eingetragen wird.",
  backups_importieren: "Importiert alle Backups aus dem Ordner backups in die Vorlage (ca. 7 Minuten).",
  vorlage_abschliessen: "Macht die Vorlage zum Template. Danach sind die Datenbanken eingefroren.",
  vorlage_aktualisieren: "Ablauf: Version prüfen → alte Vorlage sichern → ALLE Teilnehmer-Container und die Vorlage löschen (Daten der Teilnehmer gehen verloren) → Vorlage mit SVWS {param} und den gewählten Modulen bauen → sqlite-Backups importieren → Teilnehmer neu anlegen. Dauer ca. 15 Minuten.",
  vorlage_wiederherstellen: "Ersetzt die Vorlage durch die Sicherung {param}. Geht nur, wenn keine Teilnehmer-Container existieren (vorher „Alles löschen“). Danach alle Teilnehmer anhaken → Anlegen.",
  sicherung_loeschen: "Die Sicherungsdatei {param} wird endgültig gelöscht.",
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
const REITER = ["container", "vorlage", "server", "startseiten"];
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
  $("#schutz-info").textContent = `Löschsperre: nur Container mit Vermerk „SVWS-Schulung“. Nie angefasst: ${STATUS.geschuetzt.join(", ") || "–"}.`;
  $("#netz-knopf").textContent = STATUS.netz_vorhanden === "ja" ? "Netz prüfen" : "Netz einrichten";
  $("#stand").textContent = "Stand " + STATUS.zeit;
  $("#vd-link").hidden = !STATUS.verbindungsdateien;
  $("#vd-stand").textContent = STATUS.verbindungsdateien ? `Zuletzt erstellt: ${STATUS.verbindungsdateien}. Einzeln je Teilnehmer: Link „.con“ in der Tabelle.` : "Noch nicht erstellt.";
  sperreKnoepfe();
}

function zeigeModule() {
  const m = STATUS.module || {}, v = STATUS.vorlage || {};
  const kv = m.konferenz_version, wj = m.wenom === "ja";
  $("#modul-konf-wert").textContent = kv ? "Version " + kv : "abgewählt";
  $("#modul-wenom-wert").textContent = wj ? "ja (Version " + STATUS.svws_version + ", wie SVWS)" : "abgewählt";
  $("#konf-aus").hidden = !kv; $("#wenom-ja").hidden = wj; $("#wenom-nein").hidden = !wj;
  if (!$("#konf-version").value && kv) $("#konf-version").placeholder = kv;
  const b = v.beschreibung || "";
  let inhalt;
  if (v.zustand === "fehlt") inhalt = "Noch keine Vorlage.";
  else if (/Konferenz|WeNoM/.test(b)) inhalt = "Aktuelle Vorlage enthält: " + (b.match(/\(([^)]*)\)/) || ["", b])[1];
  else inhalt = "Die aktuelle Vorlage enthält noch keine Module (gebaut vor deren Einführung).";
  const soll = `Nächster Bau: Konferenzübersicht ${kv || "–"}, WeNoM ${wj ? "ja" : "nein"}.`;
  $("#module-stand").textContent = inhalt + " " + soll;
}

function modulZelle(z, art) {
  const host = STATUS.server_ip || location.hostname;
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
    const host = STATUS.server_ip || location.hostname;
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
  document.querySelectorAll("[data-aktion],[data-einzel],[data-param],[data-modul],#pc-speichern").forEach((b) => (b.disabled = laeuft));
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
document.querySelectorAll("[data-param]").forEach((b) => b.addEventListener("click", () => {
  const v = $("#version").value.trim();
  if (!/^\d{1,3}\.\d{1,3}\.\d{1,4}$/.test(v)) return meldung("Bitte eine Version im Format 1.2.3 eintragen.", true);
  ausfuehren(b.dataset.param, [], v);
}));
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
  const eingabe = el("input", { value: ip || "", placeholder: "192.168.178.x", class: "mono", spellcheck: false });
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
  if (!IP_RE.test(ip)) return meldung("Bitte die IP des PCs von Teilnehmer 1 eintragen, z. B. 192.168.178.101.", true);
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
    const titel = `${a.titel}${wer ? ": " + wer : ""}${param && a.param === "version" ? " auf SVWS " + param : ""}?`;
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
