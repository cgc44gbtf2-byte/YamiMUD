// YamiMUD Studio: a browser front end for the world-building API.
// No frameworks and no third-party code. Everything shown from the server is
// inserted as text (never as HTML), so builder-written names and descriptions
// cannot inject markup. Every request carries the session cookie and, for
// changes, the CSRF token. Shared components (tables, sections, structured
// field editors, dialogs, menus, shortcuts) are in studio-ui.js (1.0.0).
"use strict";

const S = { csrf: null, me: null, area: null, room: null, tab: "map", terrains: {}, sel: new Set(), z: 0,
            view: { x: 0, y: 0, scale: 40 }, mapData: null, tool: "select", poll: null, crumb: null };

// ---------------------------------------------------------------- helpers
const $ = (id) => document.getElementById(id);
const el = UI.el;
const clear = UI.clear;
function toast(msg, isError) { UI.notify(msg, isError ? "error" : "info"); }
function modal(...content) {
  UI.openModal([...content, el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Close"))]);
}
function closeModal() { UI.closeModal(); }
// Colours from the server (preview CSS) go through the CSSOM: the CSP allows
// no inline style attributes.
function styled(node, css) { if (node.style) node.style.cssText = css; return node; }
const q = (o) => Object.entries(o).filter(([, v]) => v !== undefined && v !== null && v !== "").map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join("&");

async function api(path, body, opts = {}) {
  const init = { credentials: "same-origin", headers: {} };
  if (body !== undefined) {
    init.method = "POST"; init.body = JSON.stringify(body);
    init.headers["Content-Type"] = "application/json"; init.headers["X-CSRF-Token"] = S.csrf || "";
  }
  let res;
  try { res = await fetch(path, init); }
  catch (e) { UI.notify(`The server could not be reached (${path}).`, "error"); throw e; }
  let data = {};
  try { data = await res.json(); } catch (e) { data = {}; }
  if (res.status === 401 && !opts.quiet) { showLogin(); throw new Error("not logged in"); }
  if (res.status === 409) {
    toast(`Conflict: ${data.error}. Reloaded the current version.`, true);
    const err = new Error(data.error); err.conflict = data; throw err;
  }
  if (res.status === 202) { toast(data.message || "Working in the background..."); data.accepted = true; return data; }
  if (!res.ok) { if (!opts.quiet) toast(data.error || res.statusText, true); const err = new Error(data.error || res.statusText); err.status = res.status; throw err; }
  if (body !== undefined && !opts.quiet) activity("save", path.replace("/api/", ""), "ok");
  return data;
}
const get = (path, params) => api(params ? `${path}?${q(params)}` : path);
// Failed requests already show a toast; don't let them surface as page errors.
window.addEventListener("unhandledrejection", (ev) => ev.preventDefault());
// The entity picker searches through the server's own search API.
globalThis.studioSearch = async (text, kind) => {
  const k = kind === "proto" || kind === "npc" || kind === "item" ? "proto" : kind === "area" ? "area" : "room";
  const r = await get("/api/search", { q: text, kind: k, limit: 20 });
  return r.results.map((x) => ({ id: x.id || x.key, name: x.name || x.key }));
};

// ---------------------------------------------------------------- login
function showLogin() { $("app").classList.add("hidden"); $("login").classList.remove("hidden"); }
$("login-form").addEventListener("submit", async (ev) => {
  ev.preventDefault();
  const btn = $("login-submit");
  if (btn && btn.disabled) return; // (one sign-in at a time)
  if (btn) { btn.disabled = true; btn.textContent = "Signing in…"; }
  $("login-error").textContent = "";
  try {
    const me = await api("/api/login", { account: $("login-account").value, password: $("login-password").value }, { quiet: true });
    $("login-password").value = ""; start(me);
  } catch (e) {
    $("login-error").textContent = e.message;
    $("login-password").value = "";
    if ($("login-password").focus) $("login-password").focus();
  } finally { if (btn) { btn.disabled = false; btn.textContent = "Sign in"; } }
});
// The saved theme applies from the first paint, sign-in screen included.
function applyTheme() {
  const t = UI.prefs.get("theme") || "yamimud";
  const root = document.documentElement;
  if (root && root.setAttribute) root.setAttribute("data-theme", t === "system" ? (prefersLight() ? "light" : "yamimud") : t);
}
async function boot() {
  applyTheme();
  try { start(await api("/api/session", undefined, { quiet: true })); } catch (e) { showLogin(); }
}
async function start(me) {
  S.me = me; S.csrf = me.csrf;
  $("login").classList.add("hidden"); $("app").classList.remove("hidden");
  $("who").textContent = `${me.account} (${me.role})`;
  $("version").textContent = ` ${me.version}`;
  applyLayout();
  S.terrains = await get("/api/terrains");
  renderTabs(); buildActivity(); installSplitters(); loadTree();
  const last = UI.prefs.get("lastTab");
  showTab(VIEWS[last] ? last : "map");
}
$("btn-logout").addEventListener("click", async () => {
  if (UI.dirty.size && !(await UI.confirm("Sign out?", `${UI.dirty.size} field(s) have changes that are not saved.`, { danger: true, confirm: "Sign out" }))) return;
  await api("/api/logout", {}); location.reload();
});

// ---------------------------------------------------------------- workspace layout
// Panels, their sizes and the theme are remembered in this browser.
function applyLayout() {
  const p = UI.prefs.all();
  const root = document.documentElement;
  if (root && root.setAttribute) root.setAttribute("data-theme", p.theme === "system" ? (prefersLight() ? "light" : "yamimud") : p.theme);
  UI.setVar("--ui-scale", String(p.scale || 1));
  UI.setVar("--nav-w", `${p.navW}px`); UI.setVar("--explorer-w", `${p.explorerW}px`);
  UI.setVar("--inspector-w", `${p.inspectorW}px`); UI.setVar("--activity-h", `${p.activityH}px`);
  const app = $("app");
  // (narrow screens show the navigation as icons, without changing the preference)
  UI.setClass(app, "nav-collapsed", p.nav === "collapsed" || ((window.innerWidth || 1400) <= 900 && (window.innerWidth || 1400) > 760));
  UI.setClass(app, "explorer-hidden", !p.explorer);
  UI.setClass(app, "inspector-hidden", !p.inspector);
  $("btn-explorer").setAttribute("aria-pressed", String(!!p.explorer));
  $("btn-inspector").setAttribute("aria-pressed", String(!!p.inspector));
  $("btn-activity").setAttribute("aria-pressed", String(!!p.activity));
  if ($("activity")) { UI.setClass($("activity"), "closed", !p.activity); UI.setClass(app, "activity-open", !!p.activity); }
  placeSplitters();
  if ($("mapsvg") && S.mapData) renderMap();
}
function prefersLight() { return typeof window.matchMedia === "function" && window.matchMedia("(prefers-color-scheme: light)").matches; }
const narrow = () => (window.innerWidth || 1400) <= 1100;
// On narrow screens the explorer and inspector are drawers over the work area.
function togglePanel(name) {
  const app = $("app");
  if (narrow()) {
    const cls = `${name}-open`;
    const open = !UI.hasClass(app, cls);
    for (const n of ["explorer", "inspector", "nav"]) UI.setClass(app, `${n}-open`, false);
    UI.setClass(app, cls, open);
    return;
  }
  if (name === "nav") { UI.prefs.set("nav", UI.prefs.get("nav") === "collapsed" ? "open" : "collapsed"); }
  else UI.prefs.set(name, !UI.prefs.get(name));
  applyLayout();
}
function showInspectorPanel() {
  if (narrow()) { UI.setClass($("app"), "inspector-open", true); return; }
  if (!UI.prefs.get("inspector")) { UI.prefs.set("inspector", true); applyLayout(); }
}
$("btn-explorer").addEventListener("click", () => togglePanel("explorer"));
$("btn-inspector").addEventListener("click", () => togglePanel("inspector"));
$("btn-activity").addEventListener("click", () => togglePanel("activity"));
$("btn-nav").addEventListener("click", () => togglePanel("nav"));
$("btn-settings").addEventListener("click", settingsDialog);
window.addEventListener("resize", () => { if (S.me) applyLayout(); });
window.addEventListener("beforeunload", (ev) => { if (UI.dirty.size) { ev.preventDefault(); ev.returnValue = ""; } });
globalThis.studioDirtyChanged = (n) => { document.title = n ? `• YamiMUD Studio (${n} unsaved)` : "YamiMUD Studio"; };

// Splitters between the panels (drag, or focus and use the arrow keys).
const SPLITS = {};
function installSplitters() {
  if (SPLITS.done) return;
  SPLITS.done = true;
  const p = () => UI.prefs.all();
  const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  SPLITS.nav = UI.splitter("v", () => p().navW, (x) => { p().navW = clamp(x, 160, 360); UI.setVar("--nav-w", `${p().navW}px`); placeSplitters(); }, () => UI.prefs.set("navW", p().navW));
  SPLITS.explorer = UI.splitter("v", () => p().navW + p().explorerW, (x) => { p().explorerW = clamp(x - p().navW, 160, 520); UI.setVar("--explorer-w", `${p().explorerW}px`); placeSplitters(); }, () => UI.prefs.set("explorerW", p().explorerW));
  SPLITS.inspector = UI.splitter("v", () => (window.innerWidth || 1400) - p().inspectorW, (x) => { p().inspectorW = clamp((window.innerWidth || 1400) - x, 260, 720); UI.setVar("--inspector-w", `${p().inspectorW}px`); placeSplitters(); }, () => UI.prefs.set("inspectorW", p().inspectorW));
  SPLITS.activity = UI.splitter("h", () => (window.innerHeight || 900) - p().activityH, (y) => { p().activityH = clamp((window.innerHeight || 900) - y, 90, 520); UI.setVar("--activity-h", `${p().activityH}px`); placeSplitters(); }, () => UI.prefs.set("activityH", p().activityH));
  SPLITS.nav.setAttribute("aria-label", "Resize the navigation");
  SPLITS.explorer.setAttribute("aria-label", "Resize the world explorer");
  SPLITS.inspector.setAttribute("aria-label", "Resize the inspector");
  SPLITS.activity.setAttribute("aria-label", "Resize the activity panel");
  for (const k of ["nav", "explorer", "inspector", "activity"]) $("app").append(SPLITS[k]);
  placeSplitters();
}
function placeSplitters() {
  if (!SPLITS.done) return;
  const p = UI.prefs.all();
  const navW = p.nav === "collapsed" ? 44 : p.navW;
  const pos = (s, side, px) => { if (s && s.style) { s.style.left = side === "left" ? `${px - 3}px` : ""; s.style.right = side === "right" ? `${px - 3}px` : ""; } };
  pos(SPLITS.nav, "left", navW);
  pos(SPLITS.explorer, "left", navW + p.explorerW);
  pos(SPLITS.inspector, "right", p.inspectorW);
  UI.setClass(SPLITS.nav, "hidden", p.nav === "collapsed" || narrow());
  UI.setClass(SPLITS.explorer, "hidden", !p.explorer || narrow());
  UI.setClass(SPLITS.inspector, "hidden", !p.inspector || narrow());
  if (SPLITS.activity && SPLITS.activity.style) { SPLITS.activity.style.top = `${(window.innerHeight || 900) - p.activityH - 3}px`; SPLITS.activity.style.left = `${navW}px`; }
  UI.setClass(SPLITS.activity, "hidden", !p.activity);
}

function settingsDialog() {
  const p = UI.prefs.all();
  const theme = el("select", { id: "set-theme" }, ...[["yamimud", "YamiMUD"], ["dark", "Slate"], ["light", "Light"], ["contrast", "High contrast"], ["system", "Follow the system"]].map(([v, l]) => el("option", { value: v, selected: p.theme === v ? true : null }, l)));
  const scale = el("select", { id: "set-scale" }, ...[[0.9, "Small"], [1, "Normal"], [1.15, "Large"], [1.3, "Larger"]].map(([v, l]) => el("option", { value: String(v), selected: Number(p.scale) === v ? true : null }, l)));
  UI.openModal([el("h2", {}, "Studio settings"), el("p", { class: "muted" }, "Kept in this browser only."),
    el("div", { class: "fields" }, el("label", { for: "set-theme" }, "Theme"), theme, el("label", { for: "set-scale" }, "Text size"), scale),
    el("div", { class: "actions" },
      el("button", { onclick: () => { UI.prefs.reset(); applyLayout(); renderTabs(); UI.closeModal(); toast("Layout and preferences reset"); } }, "Reset layout"),
      el("button", { onclick: () => { UI.closeModal(); UI.shortcutHelp(); } }, "Keyboard shortcuts"),
      el("button", { onclick: () => $("btn-logout").click() }, "Sign out"),
      el("button", { class: "primary", onclick: () => { UI.prefs.set("theme", theme.value); UI.prefs.set("scale", Number(scale.value)); applyLayout(); UI.closeModal(); } }, "Apply"))],
  { narrow: true, label: "Studio settings" });
}

// ---------------------------------------------------------------- activity and validation
// What this session did (saves, publishes, errors), and the open draft's
// validation on demand: the server's own reports, nothing judged here.
function activity(kind, msg, level) { ACT.push({ at: new Date(), kind, msg, level: level || "info" }); while (ACT.length > 300) ACT.shift(); drawActivity(); }
const ACT = [];
UI.onLog((e) => { ACT.push({ at: e.at, kind: e.level === "error" ? "error" : "note", msg: e.msg, level: e.level }); while (ACT.length > 300) ACT.shift(); drawActivity(); });
function buildActivity() {
  const box = clear($("activity"));
  S.actView = S.actView || "log";
  const tab = (id, label) => el("button", { class: `ghost${S.actView === id ? " active" : ""}`, onclick: () => { S.actView = id; buildActivity(); } }, label);
  box.append(el("div", { class: "act-h" }, el("span", { class: "kind" }, "Panel"), tab("log", "Activity"), tab("validation", "Validation"),
    el("span", { class: "spacer" }), S.actView === "validation" ? el("button", { class: "ghost", onclick: runValidation }, "Validate again") : el("button", { class: "ghost", onclick: () => { ACT.length = 0; drawActivity(); } }, "Clear"),
    el("button", { class: "ghost icon", "aria-label": "Close the panel", onclick: () => togglePanel("activity") }, "×")),
  el("div", { class: "act-body", id: "act-body", role: "log", "aria-live": "polite" }));
  S.actView === "validation" ? runValidation() : drawActivity();
}
function drawActivity() {
  const body = $("act-body"); if (!body || S.actView !== "log") return;
  clear(body);
  if (!ACT.length) { body.append(el("div", { class: "muted" }, "Nothing yet this session.")); return; }
  for (const a of ACT.slice().reverse().slice(0, 150)) {
    body.append(el("div", { class: "entry" }, el("span", { class: "t" }, a.at.toTimeString().slice(0, 8)), el("span", {}, UI.status(a.kind, a.level === "error" ? "err" : a.level === "ok" ? "ok" : a.level === "warn" ? "warn" : "")), el("span", {}, a.msg)));
  }
}
async function runValidation() {
  const body = $("act-body"); if (!body) return;
  clear(body);
  if (!S.area) { body.append(el("div", { class: "muted" }, "Open an area to validate its draft.")); return; }
  body.append(UI.spinner("Validating…"));
  let v;
  try { v = await get("/api/draft/validate", { area: S.area }); } catch (e) { clear(body).append(el("div", { class: "muted" }, e.status === 404 ? `${S.area} has no draft: nothing to validate.` : e.message)); return; }
  if (v.pending || v.accepted) { setTimeout(runValidation, 1500); return; }
  clear(body);
  const errs = v.errors || [], warns = v.warnings || [];
  body.append(el("div", { class: errs.length ? "error" : "ok" }, errs.length ? `${errs.length} error(s), ${warns.length} warning(s) in ${S.area}` : `No errors in ${S.area}${warns.length ? ` · ${warns.length} warning(s)` : ""}.`));
  for (const e of errs) body.append(el("div", { class: "entry" }, el("span", {}, ""), UI.status("error", "err"), el("span", {}, e)));
  for (const w of warns) body.append(el("div", { class: "entry" }, el("span", {}, ""), UI.status("warning", "warn"), el("span", {}, w)));
  for (const i of v.infos || []) body.append(el("div", { class: "entry" }, el("span", {}, ""), UI.status("note", "info"), el("span", {}, i)));
  // (1.0.11) names several content packs define: players get each pack's own in its areas, and are asked elsewhere
  const n = await get("/api/content/names");
  for (const c of n.names) body.append(el("div", { class: "entry" }, el("span", {}, ""), UI.status(c.severity === "warning" ? "warning" : "name", c.severity === "warning" ? "warn" : ""), el("span", {}, c.message)));
}

// ---------------------------------------------------------------- explorer
async function loadTree() {
  const root = clear($("tree"));
  root.append(UI.spinner());
  const lvl = await treeLevel("");
  clear(root).append(lvl);
}
async function treeLevel(parent) {
  const data = await get("/api/tree", { parent });
  const ul = el("ul", { role: "group" });
  for (const z of data.zones) {
    const li = el("li", { role: "treeitem", "aria-expanded": "false" });
    let open = false, kids = null;
    const toggle = async () => {
      open = !open; li.setAttribute("aria-expanded", String(open));
      if (open) { kids = await treeLevel(z.key); li.append(kids); } else if (kids) kids.remove();
      showZone(z.key);
    };
    li.append(el("span", { class: "zone", title: z.owners.join(", "), tabindex: "0", onclick: toggle, onkeydown: (ev) => { if (ev.key === "Enter" || ev.key === " ") { ev.preventDefault(); toggle(); } } },
      `▸ ${z.name} `, el("span", { class: "muted" }, `${z.level}${z.draft ? " (draft)" : ""}`)));
    ul.append(li);
  }
  for (const a of data.areas.items) {
    const open = () => { openArea(a.key); if (narrow()) UI.setClass($("app"), "explorer-open", false); };
    ul.append(el("li", { role: "treeitem" }, el("span", { class: `${a.draft ? "area draft" : "area"}${S.area === a.key ? " current" : ""}`, tabindex: "0", "data-area": a.key, onclick: open, onkeydown: (ev) => { if (ev.key === "Enter") open(); },
      oncontextmenu: (ev) => { ev.preventDefault(); UI.menu([{ label: "Open", run: open }, { label: "Review draft", run: () => { S.area = a.key; showTab("drafts"); reviewDraft(a.key); } },
        { label: "Clone area…", run: () => formModal("Clone area into a new draft", [["key", `${a.key}_copy`]], (v) => api("/api/clone", { kind: "area", source: a.key, key: v.key }).then(() => loadTree())) }], ev.clientX, ev.clientY); } },
      `▪ ${a.name} `, el("span", { class: "muted" }, `${a.key} · ${a.rooms} rooms${a.draft ? " · draft" : ""}${a.publishing ? " · publishing" : ""}`))));
  }
  if (data.areas.total > data.areas.items.length) ul.append(el("li", { class: "muted" }, `… ${data.areas.total - data.areas.items.length} more (use search)`));
  return ul;
}
let searchTimer = null;
$("search").addEventListener("input", () => {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(async () => {
    const box = clear($("search-results")), text = $("search").value.trim();
    if (text.length < 2) return;
    const r = await get("/api/search", { q: text, kind: $("search-kind").value, limit: 50 });
    for (const x of r.results) {
      box.append(el("div", { role: "option", tabindex: "0", onclick: () => openHit(r.kind, x), onkeydown: (ev) => { if (ev.key === "Enter") openHit(r.kind, x); } },
        `${x.name || x.key} `, el("span", { class: "muted" }, x.id || x.key)));
    }
    if (!r.results.length) box.append(el("div", { class: "muted" }, "No matches."));
    if (r.truncated) box.append(el("div", { class: "muted" }, "(search stopped early: narrow it down)"));
  }, 250);
});
function openHit(kind, x) {
  if (kind === "room") { openArea(x.area).then(() => { showTab("map"); selectRoom(x.id).then(() => zoomTo([x.id])); }); }
  else if (kind === "area") openArea(x.key);
  else { openArea(x.id.split(":")[0]).then(() => { showTab(x.kind === "npc" ? "npcs" : "objects"); editProto(x.id); }); }
}
$("btn-new-zone").addEventListener("click", () => formModal("New zone", [["level", "region"], ["key", ""], ["parent", ""], ["name", ""]],
  async (v) => { await api("/api/zone/create", v); toast("Zone created in the geography draft"); loadTree(); }));
$("btn-new-area").addEventListener("click", () => formModal("New area (starts as a draft)", [["key", ""], ["name", ""], ["zone", ""]],
  async (v) => { await api("/api/area/create", v); toast("Area draft created"); loadTree(); openArea(v.key); }));
$("btn-generate").addEventListener("click", generateDialog);

// A small creation form; Enter submits, errors stay in the dialog.
function formModal(title, fields, submit, opts = {}) {
  const inputs = fields.map(([name, def]) => [name, el("input", { value: def, id: `fm-${name}`, "aria-label": name })]);
  const err = el("p", { class: "error", role: "alert" });
  const go = async () => {
    const v = Object.fromEntries(inputs.map(([n, i]) => [n, i.value.trim()]));
    try { await submit(v); closeModal(); } catch (e) { err.textContent = e.message || String(e); }
  };
  for (const [, i] of inputs) i.addEventListener("keydown", (ev) => { if (ev.key === "Enter") { ev.preventDefault(); go(); } });
  UI.openModal([el("h2", {}, title), opts.help ? el("p", { class: "muted" }, opts.help) : "",
    el("div", { class: "fields" }, inputs.flatMap(([n, i]) => [el("label", { for: `fm-${n}` }, n), i])), err,
    el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Cancel"), el("button", { class: "primary", onclick: go }, opts.submit || "Create"))],
  { narrow: true, label: title });
}

// ---------------------------------------------------------------- inspector
// One inspector for whatever is selected: a header naming its kind, where it
// is and whether it is live or a draft; then its own sections. Each editor
// asks for it with the kind it shows.
const KINDS = { room: "Room", area: "Area", zone: "Zone", npc: "NPC", item: "Object", proto: "Prototype", equipment: "Equipment",
  quest: "Quest", dialogue: "Dialogue", shop: "Shop", mechanism: "Mechanism", record: "Record", territory: "Territory", property: "Property",
  faction: "Faction", vehicle: "Vehicle", companion: "Companion", deposit: "Resource deposit", objective: "Warfare objective", ladder: "Rank ladder", live: "Live entity" };
// Record types shown under a familiar name in the inspector.
const RECORD_KINDS = [[/^territor|^holding|^claim/, "territory"], [/^propert|^estate|^lease/, "property"], [/^faction|^standing|^reputation/, "faction"],
  [/^vehicle|^mount|^hull/, "vehicle"], [/^companion/, "companion"], [/deposit/, "deposit"], [/objective|^siege|^warfare|^capture/, "objective"],
  [/^quest/, "quest"], [/^dialogue/, "dialogue"], [/^shop/, "shop"], [/^gear|^item_|^equipment|^weapon|^armor|^set$|^enhancement/, "equipment"]];
function recordKind(type) { for (const [re, k] of RECORD_KINDS) if (re.test(type)) return k; return "record"; }
function inspector(kind, title, meta) {
  const box = clear($("inspector"));
  const badges = [];
  if (meta && meta.state) badges.push(el("span", { class: `badge ${meta.state}` }, meta.state === "draft" ? "Draft" : meta.state === "live" ? "Live" : meta.state));
  box.append(el("div", { class: "insp-h" },
    el("div", { class: "row" }, el("span", { class: "kind" }, KINDS[kind] || kind), el("span", { class: "spacer" }),
      el("button", { class: "ghost icon", title: "Close the inspector (Ctrl+I)", "aria-label": "Close the inspector", onclick: () => togglePanel("inspector") }, "×")),
    el("div", { class: "title", id: "insp-title" }, title),
    el("div", { class: "meta" }, ...badges, meta && meta.sub ? el("span", { class: "muted" }, meta.sub) : "", meta && meta.actions ? el("span", { class: "spacer" }) : "", ...(meta && meta.actions ? meta.actions : []))));
  const body = el("div", { class: "insp-b", "data-kind": kind });
  box.append(body);
  S.inspecting = { kind, title };
  if (S.crumb && kind !== "area" && kind !== "zone") setCrumbs(title);
  return body;
}
// Older editors build their own title (h2) and parts (h3): the title moves
// into the header and the parts become collapsible sections once built.
function inspectorLegacy(kind, meta) {
  const body = inspector(kind, "", meta);
  Promise.resolve().then(() => tidyInspector(body, kind));
  return body;
}
function tidyInspector(body, kind) {
  const first = (body.children || []).find((c) => c.tagName && c.tagName.toLowerCase() === "h2");
  if (first) { const t = $("insp-title"); if (t) t.textContent = first.textContent; first.remove(); if (S.crumb !== undefined) setCrumbs(first.textContent); }
  UI.sectionize(body, kind);
}
function inspectorEmpty() {
  const box = clear($("inspector"));
  box.append(el("div", { class: "insp-empty" }, el("div", {}, "Nothing selected."), el("div", { class: "muted" }, "Select a room, prototype or record to inspect it here.")));
}

async function showZone(key) {
  const z = await get("/api/zone", { key });
  const box = inspector("zone", z.fields.find((f) => f.name === "name")?.value || key, { state: "draft", sub: `zone ${key} · edits go to the geography draft` });
  box.append(fieldsForm(z.fields, (field, value) => api("/api/zone/set", { key, field, value }).then(() => showZone(key)), { scope: "zone" }));
}

// ---------------------------------------------------------------- navigation
// Every system, grouped; searchable, with favourites and recently opened
// editors. TABS keeps the order and labels every older caller knows.
const TABS = [["map", "Map"], ["objects", "Objects"], ["npcs", "NPCs"], ["dialogue", "Dialogue"], ["quests", "Quests"],
  ["mechanisms", "Mechanisms"], ["triggers", "Triggers & Timers"], ["environment", "Environment"], ["statistics", "Statistics"], ["skills", "Skills"],
  ["resources", "Resources"], ["equipment", "Equipment"], ["combat", "Combat"], ["vehicles", "Vehicles & Mounts"], ["environs", "Water, Air & Space"], ["economy", "Economy"],
  ["appearance", "Appearance"], ["companions", "Companions"], ["parties", "Parties"], ["notes", "Notes & Boards"], ["extraction", "Extraction"], ["territory", "Territory"], ["property", "Property"], ["warfare", "Faction Warfare"], ["construction", "Construction"], ["achievements", "Achievements & Rankings"], ["presentation", "Presentation"], ["drafts", "Drafts"], ["deployment", "Updates & Deployment"], ["files", "Import & Export"], ["diagnostics", "Diagnostics"]];
const VIEWS = { map: () => viewMap(), objects: () => viewObjects(), npcs: () => viewNpcs(), dialogue: () => viewDialogue(), quests: () => viewQuests(),
  mechanisms: () => viewMechanisms(), triggers: () => viewTriggers(), diagnostics: () => viewDiagnostics(), files: () => viewFiles(), environment: () => viewEnvironment(), statistics: () => viewStatistics(), skills: () => viewSkills(), resources: () => viewResources(),
  equipment: () => viewEquipment(), combat: () => viewCombat(), vehicles: () => viewVehicles(), environs: () => viewEnvirons(), economy: () => viewEconomy(),
  appearance: () => viewAppearance(), companions: () => viewCompanions(), parties: () => viewParties(), notes: () => viewNotes(), extraction: () => viewExtraction(), territory: () => viewTerritory(), property: () => viewProperty(), warfare: () => viewWarfare(), construction: () => viewConstruction(), achievements: () => viewAchievements(), presentation: () => viewPresentation(), drafts: () => viewDrafts(), deployment: () => viewDeployment() };
const NAV = [
  ["World building", [["map", "◫", "Rooms, exits and placements on the map"], ["environment", "☁", "Terrains, climates, calendars"], ["mechanisms", "⚙", "Doors, levers, traps and machines"], ["triggers", "⚡", "Things that happen by themselves: triggers, timers, conditions"]]],
  ["Content creation", [["objects", "◇", "Object prototypes"], ["npcs", "☺", "NPC prototypes and live NPCs"], ["dialogue", "❝", "Conversation trees"], ["quests", "✦", "Quest definitions"], ["notes", "✎", "Notes, boards and moderation"]]],
  ["Character systems", [["statistics", "Σ", "Statistics, ranks and modifiers"], ["skills", "⚔", "Skills, techniques, trainers and progression"], ["appearance", "☻", "Appearance, effects and scenes"], ["companions", "♞", "Companions, bonds and growth"], ["parties", "⚇", "Parties and shared rewards"], ["achievements", "★", "Achievements, titles, records, leaderboards and seasons"]]],
  ["Combat and gameplay", [["combat", "⚔", "Attacks, defences and simulation"], ["equipment", "⛨", "Equipment, sets, upgrades and loot"], ["vehicles", "⛵", "Vehicles and mounts"], ["environs", "≈", "What places do to people; hulls, air, gravity and older areas"]]],
  ["Economy and resources", [["economy", "¤", "Currencies, shops and markets"], ["resources", "♦", "Resources and pools"], ["extraction", "⛏", "Deposits, gathering and yields"]]],
  ["Organizations and warfare", [["territory", "⚑", "Territories, claims and objectives"], ["property", "⌂", "Properties, estates and permissions"], ["warfare", "⚔", "Factions, diplomacy, wars, objectives and supplies"], ["construction", "⌂", "Blueprints, projects, structures and their owners"]]],
  ["Presentation", [["presentation", "▣", "Themes, messages, help, prompts and previews"]]],
  ["Administration", [["drafts", "⇪", "Drafts, review, publishing and history"], ["deployment", "↻", "GitHub live updates, staged validation, copyover and rollback"], ["files", "⇄", "Export and import world content"], ["diagnostics", "◍", "Memory, entities, timers, saving and connections"]]]
];
const TAB_LABEL = Object.fromEntries(TABS);
// A symbol as a letter: iPhones, iPads and Macs draw some of them as colored
// pictures unless this invisible mark follows.
const plain = (symbol) => (/^[^\x00-\u02ff]$/u.test(symbol) ? `${symbol}\ufe0e` : symbol);
const TAB_INFO = Object.fromEntries(NAV.flatMap(([cat, items]) => items.map(([id, icon, desc]) => [id, { cat, icon, desc }])));
function renderTabs() { renderNav(); }
function renderNav() {
  const nav = clear($("nav"));
  const filter = el("input", { type: "search", placeholder: "Find a system (Ctrl+K)", "aria-label": "Find a system", id: "nav-filter", value: S.navQ || "" });
  filter.addEventListener("input", () => { S.navQ = filter.value; drawNavBody(body); });
  filter.addEventListener("keydown", (ev) => {
    if (ev.key === "Enter") { const first = navMatches()[0]; if (first) showTab(first); }
    if (ev.key === "Escape") { filter.value = ""; S.navQ = ""; drawNavBody(body); }
  });
  const body = el("div", { class: "nav-body" });
  nav.append(el("div", { class: "nav-search" }, filter), body,
    el("div", { class: "nav-foot" }, el("button", { class: "ghost icon", title: "Collapse the navigation", "aria-label": "Collapse or expand the navigation", onclick: () => togglePanel("nav") }, "⇤"),
      el("button", { class: "ghost icon", title: "Keyboard shortcuts (?)", "aria-label": "Keyboard shortcuts", onclick: UI.shortcutHelp }, "?")));
  drawNavBody(body);
}
function navMatches() {
  const t = (S.navQ || "").trim().toLowerCase();
  return TABS.map(([id]) => id).filter((id) => !t || TAB_LABEL[id].toLowerCase().includes(t) || (TAB_INFO[id] && (TAB_INFO[id].desc.toLowerCase().includes(t) || TAB_INFO[id].cat.toLowerCase().includes(t))));
}
function navItem(id) {
  const info = TAB_INFO[id] || { icon: "•", desc: "" };
  const favs = UI.prefs.get("favorites");
  const fav = favs.includes(id);
  return el("button", { class: `nav-item${S.tab === id ? " active" : ""}`, "data-tab": id, title: `${TAB_LABEL[id]} — ${info.desc}`, "aria-current": S.tab === id ? "page" : null,
    onclick: () => showTab(id), onkeydown: navKeys },
  el("span", { class: "ico", "aria-hidden": "true" }, plain(info.icon)), el("span", { class: "lbl" }, TAB_LABEL[id]),
  el("span", { class: `fav${fav ? " on" : ""}`, role: "button", tabindex: "-1", title: fav ? "Remove from favourites" : "Add to favourites", "aria-label": fav ? `Remove ${TAB_LABEL[id]} from favourites` : `Add ${TAB_LABEL[id]} to favourites`,
    onclick: (ev) => { ev.stopPropagation(); toggleFavorite(id); } }, fav ? "★" : "☆"));
}
function navKeys(ev) {
  if (ev.key !== "ArrowDown" && ev.key !== "ArrowUp") return;
  ev.preventDefault();
  const items = []; const walk = (n) => { if (n.getAttribute && n.getAttribute("data-tab")) items.push(n); for (const c of n.children || []) walk(c); };
  walk($("nav"));
  const i = items.indexOf(ev.target) + (ev.key === "ArrowDown" ? 1 : -1);
  if (items[i] && items[i].focus) items[i].focus();
}
function toggleFavorite(id) {
  const favs = UI.prefs.get("favorites").slice();
  const i = favs.indexOf(id);
  i >= 0 ? favs.splice(i, 1) : favs.push(id);
  UI.prefs.set("favorites", favs);
  renderNav();
}
function drawNavBody(body) {
  clear(body);
  const t = (S.navQ || "").trim();
  if (t) {
    const hits = navMatches();
    body.append(...hits.map(navItem));
    if (!hits.length) body.append(el("div", { class: "empty" }, "No system matches."));
    return;
  }
  const groups = UI.prefs.get("groups");
  const group = (name, ids) => {
    const d = el("details", { class: "nav-group", open: groups[name] === false ? null : true });
    d.addEventListener("toggle", () => { const g2 = UI.prefs.get("groups"); g2[name] = !!d.open; UI.prefs.set("groups", g2); });
    d.append(el("summary", {}, name), ...ids.filter((id) => VIEWS[id]).map(navItem));
    return d;
  };
  const favs = UI.prefs.get("favorites").filter((id) => VIEWS[id]);
  const recent = UI.prefs.get("recent").filter((id) => VIEWS[id] && !favs.includes(id) && id !== S.tab).slice(0, 4);
  if (favs.length) body.append(group("Favourites", favs));
  if (recent.length) body.append(group("Recent", recent));
  for (const [cat, items] of NAV) body.append(group(cat, items.map(([id]) => id)));
}
function showTab(id) {
  if (!VIEWS[id]) id = "map";
  S.tab = id; clearInterval(S.poll); S.poll = null;
  UI.prefs.set("lastTab", id);
  const recent = [id, ...UI.prefs.get("recent").filter((x) => x !== id)].slice(0, 8);
  UI.prefs.set("recent", recent);
  renderNav();
  $("work-title").textContent = TAB_LABEL[id];
  $("work-desc").textContent = TAB_INFO[id] ? TAB_INFO[id].desc : "";
  clear($("work-actions"));
  S.crumb = null; setCrumbs();
  if (narrow()) UI.setClass($("app"), "nav-open", false);
  VIEWS[id]();
}
// Systems that work on the open area (the others are global).
const AREA_TABS = new Set(["map", "objects", "npcs", "mechanisms", "drafts"]);
// Breadcrumbs: category › system › area › what the inspector shows.
function setCrumbs(leaf) {
  S.crumb = leaf || null;
  const c = clear($("crumbs"));
  const info = TAB_INFO[S.tab];
  const parts = [];
  if (info && info.cat !== TAB_LABEL[S.tab]) parts.push(el("span", {}, info.cat));
  parts.push(el("button", { onclick: () => showTab(S.tab) }, TAB_LABEL[S.tab] || S.tab));
  if (S.area && AREA_TABS.has(S.tab)) parts.push(el("button", { onclick: () => openArea(S.area), title: "Open the area" }, S.area));
  if (leaf) parts.push(el("span", { class: "cur" }, leaf));
  parts.forEach((p, i) => { if (i) c.append(el("span", { class: "sep", "aria-hidden": "true" }, "›")); c.append(p); });
}

// The command palette: systems, recent editors and areas, from the keyboard.
async function palette() {
  const input = el("input", { placeholder: "Go to a system or an area…", "aria-label": "Go to a system or an area" });
  const hits = el("div", { class: "hits", role: "listbox" });
  let items = [], on = 0;
  const draw = () => { clear(hits); items.forEach((it, i) => hits.append(el("button", { class: i === on ? "on" : "", role: "option", onclick: () => { UI.closeModal(); it.run(); } }, el("span", { class: "kind" }, it.kind), it.label))); };
  const update = async () => {
    const t = input.value.trim().toLowerCase();
    items = TABS.filter(([id, l]) => !t || l.toLowerCase().includes(t) || (TAB_INFO[id] && TAB_INFO[id].desc.toLowerCase().includes(t)))
      .map(([id, l]) => ({ kind: "system", label: l, run: () => showTab(id) }));
    if (t.length >= 2) {
      try {
        const r = await get("/api/search", { q: t, kind: "area", limit: 8 });
        items.push(...r.results.map((x) => ({ kind: "area", label: `${x.name || x.key} (${x.key})`, run: () => openArea(x.key) })));
        const rooms = await get("/api/search", { q: t, kind: "room", limit: 8 });
        items.push(...rooms.results.map((x) => ({ kind: "room", label: `${x.name} (${x.id})`, run: () => openHit("room", x) })));
      } catch (e) { /* search is optional here */ }
    }
    on = 0; draw();
  };
  input.addEventListener("input", update);
  input.addEventListener("keydown", (ev) => {
    if (ev.key === "ArrowDown") { ev.preventDefault(); on = Math.min(items.length - 1, on + 1); draw(); }
    else if (ev.key === "ArrowUp") { ev.preventDefault(); on = Math.max(0, on - 1); draw(); }
    else if (ev.key === "Enter" && items[on]) { ev.preventDefault(); UI.closeModal(); items[on].run(); }
  });
  UI.openModal([input, hits], { cls: "palette", label: "Go to" });
  if (input.focus) input.focus();
  update();
}

async function openArea(key) {
  S.area = key; S.sel.clear(); S.room = null; S.z = 0; S.view = { x: 0, y: 0, scale: 40 }; S.mapData = null; S.fitted = false;
  await refreshBadge();
  showTab(S.tab === "drafts" ? "map" : S.tab);
  const info = await get("/api/area", { area: key });
  const state = info.area.draft || info.draft ? "draft" : "live";
  const box = inspector("area", info.area.name || key, { state, sub: `area ${key}` });
  box.append(el("div", { class: "summary-cards" },
    ...[[info.area.rooms, "rooms"], [info.prototypes, "prototypes"], [info.resets, "placements"], [info.revisions, "revisions"]].map(([n, l]) => el("div", { class: "scard" }, el("div", { class: "n" }, String(n)), el("div", { class: "l" }, l)))),
  info.stale ? el("div", { class: "notice warn" }, "The live area changed since this draft began.") : "",
  fieldsForm(info.fields, (field, value) => api("/api/area/set", { area: key, field, value }).then(() => openArea(key)), { scope: "area" }),
  UI.section("Actions", el("div", { class: "row" },
    el("button", { onclick: () => { showTab("drafts"); reviewDraft(key); } }, "Review draft"),
    el("button", { onclick: () => formModal("Clone area into a new draft", [["key", `${key}_copy`]], (v) => api("/api/clone", { kind: "area", source: key, key: v.key }).then(() => loadTree())) }, "Clone area")), { id: "area:actions" }));
  for (const n of document.querySelectorAll ? [...document.querySelectorAll(".tree .area")] : []) UI.setClass(n, "current", n.getAttribute("data-area") === key);
}
async function refreshBadge() {
  const b = $("draft-badge");
  if (!S.area) { b.classList.add("hidden"); return; }
  const st = await get("/api/draft", { area: S.area });
  b.classList.remove("hidden");
  const draft = st.exists || st.preparing || st.publishing;
  b.setAttribute("class", `badge mode ${draft ? "draft" : "live"}`);
  b.setAttribute("title", draft ? "Changes go to this draft; players see them only once it is published." : "You are looking at the live area; your first change starts a draft.");
  b.textContent = st.preparing ? `${S.area}: preparing draft…` : st.publishing ? `${S.area}: publishing…` :
    st.exists ? `DRAFT · ${S.area}${st.editors ? " · " + st.editors.join(", ") : ""}${st.stale ? " · live changed!" : ""}` : `LIVE · ${S.area} (edits start a draft)`;
  S.draft = !!st.exists;
  const svg = $("mapsvg"); if (svg && svg.setAttribute) UI.setClass(svg, "draft", !!st.exists);
  $("btn-undo").disabled = !(st.history && st.history.undo.length);
  $("btn-redo").disabled = !(st.history && st.history.redo.length);
  $("btn-undo").title = st.history && st.history.undo[0] ? `Undo: ${st.history.undo[0].label} (Ctrl+Z)` : "Nothing to undo";
  $("btn-redo").title = st.history && st.history.redo[0] ? `Redo: ${st.history.redo[0].label} (Ctrl+Y)` : "Nothing to redo";
  if (st.preparing || st.publishing) setTimeout(refreshBadge, 1500);
}
async function history(dir, force) {
  if (!S.area) return;
  try { const r = await api(`/api/draft/${dir}`, { area: S.area, force: !!force }); toast(`${dir}: ${r[dir]}`); }
  catch (e) { if (e.conflict && confirm(`${e.message}\n\n${dir} anyway?`)) return history(dir, true); }
  await refreshBadge(); showTab(S.tab);
  // The selected room may be gone (an undone creation): reload it quietly.
  if (S.room) selectRoom(S.room, true).catch(() => { S.room = null; inspectorEmpty(); });
}
$("btn-undo").addEventListener("click", () => history("undo"));
$("btn-redo").addEventListener("click", () => history("redo"));
$("btn-preview").addEventListener("click", () => { showTab("drafts"); if (S.area) reviewDraft(S.area); });

// Keyboard shortcuts (shown with "?").
UI.shortcut("Ctrl+k", "Go to a system, area or room", palette);
UI.shortcut("Ctrl+z", "Undo (in the open area's draft)", () => history("undo"));
UI.shortcut("Ctrl+y", "Redo", () => history("redo"));
UI.shortcut("Ctrl+shift+z", "Redo", () => history("redo"));
UI.shortcut("Ctrl+s", "Save the field being edited", () => { const a = document.activeElement; if (a && a.blur) { a.blur(); toast("Saved what was being edited"); } });
UI.shortcut("Ctrl+e", "Show or hide the world explorer", () => togglePanel("explorer"));
UI.shortcut("Ctrl+i", "Show or hide the inspector", () => togglePanel("inspector"));
UI.shortcut("Ctrl+j", "Show or hide activity and validation", () => togglePanel("activity"));
UI.shortcut("Ctrl+b", "Collapse or expand the navigation", () => togglePanel("nav"));
UI.shortcut("Ctrl+shift+p", "Review and publish the open area", () => { showTab("drafts"); if (S.area) reviewDraft(S.area); });
UI.shortcut("/", "Search the world", () => { if (narrow()) togglePanel("explorer"); const s = $("search"); if (s.focus) s.focus(); });
UI.shortcut("?", "Keyboard shortcuts", UI.shortcutHelp);
UI.shortcut("Escape", "Close dialogs and drawers", () => { UI.closeModal(); UI.closeMenu(); for (const n of ["explorer", "inspector", "nav"]) UI.setClass($("app"), `${n}-open`, false); });
UI.shortcut("f", "Map: fit the area", () => { if (S.tab === "map") fitMap(); });
UI.shortcut("z", "Map: zoom to the selection", () => { if (S.tab === "map") zoomTo([...S.sel]); });
UI.shortcut("Delete", "Map: delete the selected rooms", () => { if (S.tab === "map") deleteSelected(); });
UI.shortcut("Ctrl+a", "Map: select every room shown", () => { if (S.tab === "map" && S.mapData) { S.mapData.rooms.forEach((r) => S.sel.add(r.id)); drawMap(); } });
document.addEventListener("keydown", (ev) => UI.onKey(ev));

// A form of editor fields (as the server describes them): structured
// controls by field kind, grouped into sections; each saves on Enter, on a
// choice or when leaving the field, and shows the server's own message when
// a value is refused.
function fieldsForm(fields, save, opts = {}) {
  const saving = (field, value) => Promise.resolve(save(field, value)).then((r) => { toast(`${field} saved`); refreshBadge(); return r; });
  const grouped = fields.some((f) => f.group);
  return UI.form(fields, saving, Object.assign({ flat: !grouped, showEmpty: !grouped || fields.length <= 8 }, opts));
}

// ---------------------------------------------------------------- map editor
// Rooms keep their room-based world: coordinates here are only where the
// builder sees them on the map, never a way of moving. The map shows the
// visible window (the server sends at most 3,000 rooms a request), pans and
// zooms smoothly from what it already has, and asks for more when it stops.
const COLORS = { red: "#d05050", green: "#4caf50", yellow: "#d8c040", blue: "#4a78d0", magenta: "#b060b0", cyan: "#40b0c0", white: "#d8d8d8",
  black: "#555", bred: "#ff7070", bgreen: "#80e080", byellow: "#ffe070", bblue: "#80a8ff", bmagenta: "#e090e0", bcyan: "#80e0f0", bwhite: "#ffffff", dim: "#888" };
const DIRS = { "0,1": "north", "0,-1": "south", "1,0": "east", "-1,0": "west", "1,1": "northeast", "-1,1": "northwest", "1,-1": "southeast", "-1,-1": "southwest" };
const OVERLAY_COLORS = ["#e06c75", "#61afef", "#98c379", "#c678dd", "#e5c07b", "#56b6c2", "#d19a66", "#be5046"];
const hashColor = (s) => { let h = 0; for (const ch of String(s)) h = (h * 31 + ch.charCodeAt(0)) >>> 0; return OVERLAY_COLORS[h % OVERLAY_COLORS.length]; };
const terrColor = (r) => COLORS[r.color] || "#9aa";
function mapOpts() { return UI.prefs.get("map"); }
function setMapOpt(k, v) { const m = Object.assign({}, mapOpts(), { [k]: v }); UI.prefs.set("map", m); }

async function viewMap() {
  const v = clear($("view"));
  if (!S.area) {
    v.append(UI.empty("Open an area from the world explorer to see its map.", { label: "Show the world explorer", run: () => { if (!UI.prefs.get("explorer")) togglePanel("explorer"); else if (narrow()) togglePanel("explorer"); const s = $("search"); if (s.focus) s.focus(); } }));
    return;
  }
  const o = mapOpts();
  const tools = [["select", "Select / move", "V"], ["room", "Add room", "R"], ["link", "Link exit", "L"], ["paint", "Paint", "P"], ["marker", "Marker", "M"]];
  if (S.mapInfo && S.mapInfo.area !== S.area) { S.mapInfo = null; S.space = null; }
  const floor = el("select", { id: "floor", "aria-label": "Floor", onchange: () => { S.z = Number(floor.value); S.fitted = false; S.mapData = null; drawMap(true); } }, el("option", { value: String(S.z) }, `Floor ${S.z}`));
  const space = el("select", { id: "map-space", "aria-label": "Map space", class: "hidden", onchange: () => { S.space = space.value; S.z = 0; S.fitted = false; S.mapData = null; drawMap(true); } });
  const tint = el("select", { id: "map-tint", "aria-label": "Colors show", title: "What the rooms' colors show", onchange: () => { setMapOpt("tint", tint.value); renderMap(); } }, ...[["terrain", "Colors: terrain"], ["layer", "Colors: layers"]].map(([v2, t]) => el("option", { value: v2, selected: (o.tint || "terrain") === v2 ? true : null }, t)));
  const search = el("input", { type: "search", id: "map-search", placeholder: "Find rooms on the map", "aria-label": "Find rooms on the map", value: S.mapSearch || "" });
  search.addEventListener("input", () => { S.mapSearch = search.value.trim(); renderMap(); });
  search.addEventListener("keydown", (ev) => {
    if (ev.key === "Enter") { const hits = mapHits(); if (hits.length) { S.sel = new Set(hits.map((r) => r.id)); zoomTo([...S.sel]); if (hits.length === 1) selectRoom(hits[0].id); } }
  });
  const toggle = (k, label, title) => el("button", { class: `ghost${o[k] ? " active" : ""}`, "aria-pressed": String(!!o[k]), title, onclick: () => { setMapOpt(k, !mapOpts()[k]); k === "overlays" ? drawMap() : viewMap(); } }, label);
  const bar = el("div", { class: "toolbar", role: "toolbar", "aria-label": "Map tools" },
    ...tools.map(([id, label, key]) => el("button", { class: "tool" + (S.tool === id ? " active" : ""), "aria-pressed": String(S.tool === id), title: `${label} (${key})`, onclick: () => { S.tool = id; viewMap(); } }, label)),
    floor, space,
    el("button", { class: "icon", title: "Zoom out (-)", "aria-label": "Zoom out", onclick: () => zoomBy(0.8) }, "−"),
    el("button", { class: "icon", title: "Zoom in (+)", "aria-label": "Zoom in", onclick: () => zoomBy(1.25) }, "+"),
    el("button", { title: "Fit the area (F)", onclick: fitMap }, "Fit"),
    el("button", { title: "Zoom to the selection (Z)", onclick: () => zoomTo([...S.sel]) }, "Zoom to selection"),
    search, el("span", { id: "map-hits", class: "muted" }),
    toggle("labels", "Labels", "Room names when zoomed in"), toggle("overlays", "Overlays", "Territories, properties and deposits"),
    toggle("grid", "Grid", "The grid rooms snap to"), toggle("legend", "Legend", "What the colors and lines mean"), tint,
    el("button", { id: "map-more", title: "Moving, copying and checking the whole map", onclick: (ev) => mapMenu(ev) }, "Map…"));
  const selBar = el("div", { class: "toolbar", id: "map-selbar" });
  const svg = el("svg:svg", { class: `map${S.draft ? " draft" : ""}`, id: "mapsvg", tabindex: "0", role: "application", "aria-label": `Map of ${S.area}, floor ${S.z}. Arrow keys pan, plus and minus zoom.` });
  const wrap = el("div", { class: "map-wrap" }, svg, el("div", { id: "map-legend", class: `legend${o.legend ? "" : " hidden"}` }));
  v.append(bar, selBar, wrap, el("div", { id: "map-info", class: "muted", role: "status" }));
  installMapInput(svg);
  await loadMapInfo();
  await drawMap(true);
}
// The map spaces, layers and markers of the area, and rooms on one place.
async function loadMapInfo() {
  if (!S.area) return;
  const area = S.area;
  try { const d = await api(`/api/map/info?${q({ area })}`, undefined, { quiet: true }); if (S.area === area) S.mapInfo = d; } catch (e) { S.mapInfo = null; }
  const box = $("map-space"), i = S.mapInfo;
  if (!box || !i) return;
  if (!i.spaces.some((s) => s.id === S.space)) S.space = i.spaces.length ? i.spaces[0].id : null;
  clear(box).append(...i.spaces.map((s) => el("option", { value: s.id, selected: s.id === S.space ? true : null }, `${s.name} (${s.rooms})`)));
  box.setAttribute("class", i.spaces.length > 1 ? "" : "hidden");
}
function floorLabel(z) {
  const s = S.mapInfo && S.mapInfo.spaces.find((x) => x.id === S.space), f = s && s.floors.find((x) => x.z === z);
  return f && !/^(Floor|Ground)/.test(f.name) ? `Floor ${z}: ${f.name}` : `Floor ${z}`;
}
function mapHits() {
  const t = (S.mapSearch || "").toLowerCase();
  if (!t || !S.mapData) return [];
  return S.mapData.rooms.filter((r) => r.name.toLowerCase().includes(t) || r.id.toLowerCase().includes(t));
}
function svgSize() { const svg = $("mapsvg"); return { w: (svg && svg.clientWidth) || 800, h: (svg && svg.clientHeight) || 600 }; }

// Fetches the window around the view (with a margin, so panning has rooms
// to show at once), then draws.
let mapFetch = 0;
// The map takes what is left of the window under its tools.
function fitMapHeight() {
  const svg = $("mapsvg"), foot = $("activity"); if (!svg || !svg.style || !svg.getBoundingClientRect || narrow()) return;
  const open = foot && !UI.hasClass(foot, "closed") && foot.getBoundingClientRect().height > 0;
  const below = open ? foot.getBoundingClientRect().top : window.innerHeight;
  svg.style.height = `${Math.max(280, Math.round(below - svg.getBoundingClientRect().top - 10))}px`;
}
async function drawMap(center) {
  const svg = $("mapsvg"); if (!svg) return;
  const { w, h } = svgSize(), s = S.view.scale;
  const mx = w / s * 0.75, my = h / s * 0.75;
  const win = { x0: Math.floor(S.view.x - w / s / 2 - mx), x1: Math.ceil(S.view.x + w / s / 2 + mx), y0: Math.floor(S.view.y - h / s / 2 - my), y1: Math.ceil(S.view.y + h / s / 2 + my) };
  const ticket = ++mapFetch;
  const data = await get("/api/map", { area: S.area, z: S.z, ...win, space: S.space || null, overlays: mapOpts().overlays ? 1 : null });
  if (ticket !== mapFetch) return; // a newer request is on its way
  // The server leaves out empty lists and false flags.
  for (const r of data.rooms) {
    r.placed = r.placed || []; r.flags = r.flags || [];
    for (const ex of r.exits) { ex.flags = ex.flags || []; ex.requires = ex.requires || []; }
  }
  S.mapData = data;
  const floor = $("floor");
  if (floor && floor.tagName && floor.tagName.toLowerCase() === "select") {
    clear(floor).append(...[...new Set([...(data.floors || []), S.z])].sort((a, b) => a - b).map((z) => el("option", { value: String(z), selected: z === S.z ? true : null }, floorLabel(z))));
  }
  if (center && !S.fitted && data.bounds) { S.fitted = true; return fitMap(); }
  renderMap();
}
let mapRefetch = null;
function refetchSoon() { clearTimeout(mapRefetch); mapRefetch = setTimeout(() => drawMap(), 160); }
function fitMap() {
  const d = S.mapData;
  if (!d || !d.bounds) { renderMap(); return; }
  const [x0, y0, x1, y1] = d.bounds;
  const { w, h } = svgSize();
  S.view.scale = Math.max(4, Math.min(80, Math.min(w / (x1 - x0 + 2), h / (y1 - y0 + 2))));
  S.view.x = (x0 + x1) / 2; S.view.y = (y0 + y1) / 2;
  renderMap(); refetchSoon();
}
// Centres and zooms on rooms (by id): from the map, or from rooms the
// inspector has shown.
function zoomTo(ids) {
  const pts = ids.map((id) => (S.mapData && S.mapData.rooms.find((r) => r.id === id)) || (S.coords && S.coords[id])).filter(Boolean);
  if (!pts.length) { if (ids.length) toast("The selection is not on this floor or window", true); return; }
  const xs = pts.map((p) => p.x), ys = pts.map((p) => p.y);
  const { w, h } = svgSize();
  S.view.x = (Math.min(...xs) + Math.max(...xs)) / 2; S.view.y = (Math.min(...ys) + Math.max(...ys)) / 2;
  S.view.scale = Math.max(8, Math.min(64, Math.min(w / (Math.max(...xs) - Math.min(...xs) + 4), h / (Math.max(...ys) - Math.min(...ys) + 4))));
  if (pts[0].z !== undefined && pts[0].z !== S.z) { S.z = pts[0].z; S.mapData = null; drawMap(); return; }
  renderMap(); refetchSoon();
}
function zoomBy(f, cx, cy) {
  const { w, h } = svgSize(), s0 = S.view.scale;
  const s1 = Math.min(80, Math.max(4, s0 * f));
  if (cx !== undefined) {
    // keep the point under the cursor where it is
    const wx = (cx - w / 2) / s0 + S.view.x, wy = -((cy - h / 2) / s0) + S.view.y;
    S.view.x = wx - (cx - w / 2) / s1; S.view.y = wy + (cy - h / 2) / s1;
  }
  S.view.scale = s1;
  renderMap(); refetchSoon();
}

// Draws what is in S.mapData at the current view. Detail follows the zoom:
// far out, plain coloured cells; closer, symbols, arrows and badges; close,
// room names.
function renderMap() {
  const svg = $("mapsvg"), data = S.mapData; if (!svg || !data) return;
  fitMapHeight();
  const { w, h } = svgSize(), s = S.view.scale, o = mapOpts();
  const px = (x) => (x - S.view.x) * s + w / 2, py = (y) => h / 2 - (y - S.view.y) * s;
  clear(svg);
  const defs = el("svg:defs", {},
    el("svg:marker", { id: "arrow", viewBox: "0 0 10 10", refX: "9", refY: "5", markerWidth: "6", markerHeight: "6", orient: "auto-start-reverse" }, el("svg:path", { d: "M 0 0 L 10 5 L 0 10 z", fill: "#c49a5a" })));
  svg.append(defs);
  const g = el("svg:g", { id: "map-g" });
  if (o.grid && s >= 14) {
    const gx0 = Math.floor(S.view.x - w / s / 2) - 1, gx1 = Math.ceil(S.view.x + w / s / 2) + 1, gy0 = Math.floor(S.view.y - h / s / 2) - 1, gy1 = Math.ceil(S.view.y + h / s / 2) + 1;
    for (let x = gx0; x <= gx1; x++) g.append(el("svg:line", { class: "gridline", x1: px(x + 0.5), y1: 0, x2: px(x + 0.5), y2: h }));
    for (let y = gy0; y <= gy1; y++) g.append(el("svg:line", { class: "gridline", x1: 0, y1: py(y + 0.5), x2: w, y2: py(y + 0.5) }));
  }
  const byId = Object.fromEntries(data.rooms.map((r) => [r.id, r]));
  const hits = new Set(mapHits().map((r) => r.id));
  const searching = !!S.mapSearch;
  const half = Math.max(4, s * 0.3);
  const drawn = new Set();
  const info = S.mapInfo || { layers: [], markers: [], kinds: [], clashes: [] };
  const layerColor = Object.fromEntries(info.layers.map((l) => [l.id, COLORS[l.color] || "#9aa"])), byLayer = o.tint === "layer";
  const marks = {}; for (const m of info.markers) (marks[m.room] = marks[m.room] || []).push(m);
  const kindOf = Object.fromEntries(info.kinds.map((k) => [k.id, k]));
  const clash = new Set((info.clashes || []).flat());
  for (const r of data.rooms) {
    for (const ex of r.exits) {
      const t = byId[ex.to];
      const back = t && t.exits.some((b) => b.to === r.id) && !ex.flags.includes("one_way");
      const oneway = t && !back;
      const cls = ["exit", oneway ? "oneway" : "", ex.flags.includes("secret") ? "secret" : "", ex.flags.includes("hidden") ? "hidden" : "", ex.requires.length ? "cond" : "", ex.flags.includes("door") ? "door" : "", ex.other_area ? "cross" : ""].join(" ");
      const title = el("svg:title", {}, `${r.id} ${ex.dir} → ${ex.to}${oneway ? " (one way)" : ""}${ex.requires.length ? " requires " + ex.requires.join(", ") : ""}${ex.flags.length ? " [" + ex.flags.join(" ") + "]" : ""}`);
      if (t) {
        const key = [r.id, t.id].sort().join("|");
        if (back && drawn.has(key)) continue;
        drawn.add(key);
        let x1 = px(r.x), y1 = py(r.y), x2 = px(t.x), y2 = py(t.y);
        if (oneway && s >= 10) { const dx = x2 - x1, dy = y2 - y1, len = Math.hypot(dx, dy) || 1; x2 -= dx / len * (half + 2); y2 -= dy / len * (half + 2); }
        g.append(el("svg:line", { class: cls, x1, y1, x2, y2, "marker-end": oneway && s >= 10 ? "url(#arrow)" : null }, title));
      } else if (ex.dir !== "up" && ex.dir !== "down" && s >= 8) {
        const d = Object.entries(DIRS).find(([, n]) => n === ex.dir);
        const [dx, dy] = d ? d[0].split(",").map(Number) : [0.4, 0.4];
        g.append(el("svg:line", { class: cls, x1: px(r.x), y1: py(r.y), x2: px(r.x + dx * 0.45), y2: py(r.y + dy * 0.45) },
          el("svg:title", {}, `${ex.dir} → ${ex.to}${ex.other_area ? " (another area)" : " (another floor or off-window)"}`)));
        if (ex.other_area && s >= 24) g.append(el("svg:text", { class: "away", x: px(r.x + dx * 0.5) + (d ? 0 : 4), y: py(r.y + dy * 0.5) + (!d ? 3 : dy > 0 ? -3 : dy < 0 ? 10 : 3), "text-anchor": dx > 0 ? "start" : dx < 0 ? "end" : "middle" }, ex.to.split(":")[0]));
      }
    }
  }
  for (const r of data.rooms) {
    const size = Math.max(4, s * 0.6);
    const cls = `room${S.sel.has(r.id) ? " sel" : ""}${r.auto ? " auto" : ""}${clash.has(r.id) ? " clash" : ""}${r.moved ? " moved" : ""}${S.painted && S.painted.has(r.id) ? " painted" : ""}${hits.has(r.id) ? " hit" : ""}${searching && !hits.has(r.id) ? " dim" : ""}`;
    const grp = el("svg:g", { class: cls, "data-id": r.id, transform: `translate(${px(r.x) - size / 2},${py(r.y) - size / 2})` },
      el("svg:rect", { class: "body", width: size, height: size, fill: byLayer ? layerColor[r.layer] || "#9aa" : terrColor(r) }),
      el("svg:title", {}, `${r.name}\n${r.id} · ${r.terrain} · ${r.layer || "surface"}${r.auto ? " (position from exits; drag to give it coordinates)" : ""}${r.moved ? "\nits place was taken: shown beside it" : ""}${clash.has(r.id) ? "\nshares its coordinates with another room" : ""}${(marks[r.id] || []).map((m) => `\nmarker: ${m.name} (${m.kind})`).join("")}${r.placed.length ? "\nplaced: " + r.placed.map((p) => p.proto).join(", ") : ""}${r.overlay ? overlayText(r.overlay) : ""}`));
    if (s >= 24) grp.append(el("svg:text", { class: "sym", x: size / 2 - 4, y: size / 2 + 4 }, r.symbol || "."));
    if (r.overlay && o.overlays) {
      if (r.overlay.territory) grp.append(el("svg:rect", { class: "terr", x: -3, y: -3, width: size + 6, height: size + 6, stroke: hashColor(r.overlay.territory[r.overlay.territory.length - 1].id) }));
      if (r.overlay.property) grp.append(el("svg:rect", { class: "prop", x: -1.5, y: -1.5, width: size + 3, height: size + 3 }));
      if (r.overlay.deposits && s >= 16) grp.append(el("svg:text", { class: "badge-t", x: -2, y: size + 1, fill: "#56b6c2" }, "◆"));
      if (r.overlay.structure) grp.append(el("svg:rect", { class: `built${r.overlay.structure.state === "standing" ? "" : " worn"}`, x: 1.5, y: 1.5, width: size - 3, height: size - 3 }));
      if ((r.overlay.built || r.overlay.projects) && s >= 16) grp.append(el("svg:text", { class: "badge-t", x: size - 7, y: size + 1, fill: r.overlay.built ? "#98c379" : "#e5c07b" }, r.overlay.built ? "▣" : "▢"));
    }
    if (s >= 20) {
      const ups = r.exits.filter((e) => e.dir === "up" || e.dir === "down").map((e) => (e.dir === "up" ? "▲" : "▼")).join("");
      if (ups) grp.append(el("svg:text", { class: "vert", x: size + 1, y: 9 }, ups));
      const npcs = r.placed.filter((p) => /mob|npc/.test(p.type)).length, objs = r.placed.length - npcs;
      if (npcs) grp.append(el("svg:circle", { class: "badge-dot", cx: size - 3, cy: 3, r: 3, fill: "#ffd24a" }));
      if (objs) grp.append(el("svg:circle", { class: "badge-dot", cx: size - 3, cy: size - 3, r: 3, fill: "#9cc3ff" }));
    }
    if (marks[r.id] && s >= 14) { const k = kindOf[marks[r.id][0].kind] || { icon: "•" }; grp.append(el("svg:text", { class: "mark-t", x: -3, y: 6, fill: COLORS[k.color] || "#ffe070" }, plain(k.icon))); }
    if (o.labels && s >= 44) {
      const max = Math.max(4, Math.floor(s * 0.95 / 6));
      grp.append(el("svg:text", { class: "label", x: size / 2, y: size + 12, "text-anchor": "middle" }, r.name.length > max ? `${r.name.slice(0, max - 1)}…` : r.name));
    }
    g.append(grp);
  }
  if (S.box) g.append(el("svg:rect", { class: "boxsel", x: Math.min(S.box.x0, S.box.x1), y: Math.min(S.box.y0, S.box.y1), width: Math.abs(S.box.x1 - S.box.x0), height: Math.abs(S.box.y1 - S.box.y0) }));
  svg.append(g);
  const hitBox = $("map-hits"); if (hitBox) hitBox.textContent = searching ? `${hits.size} found` : "";
  $("map-info").textContent = `${data.rooms.length} rooms shown${data.truncated ? " (window limited)" : ""} · floor ${S.z} of ${(data.floors || []).join(", ") || "0"}${data.unplaced ? ` · ${data.unplaced} not placeable` : ""} · zoom ${Math.round(s)}${data.draft ? " · editing the draft" : " · live (an edit starts a draft)"}${S.sel.size ? ` · ${S.sel.size} selected` : ""}`;
  drawLegend(data);
  drawSelBar();
}
function overlayText(o) {
  const parts = [];
  if (o.territory) parts.push(`territory: ${o.territory.map((t) => t.name).join(" › ")}`);
  if (o.property) parts.push(`property: ${o.property.name}${o.property.entrance ? " (entrance)" : ""}`);
  if (o.deposits) parts.push(`${o.deposits} resource deposit(s)`);
  if (o.structure) parts.push(`built by players: ${o.structure.name} (${o.structure.state})`);
  if (o.built) parts.push(`stands here: ${o.built.map((b) => `${b.name} (${b.kind}${b.state === "standing" ? "" : ", " + b.state})`).join(", ")}`);
  if (o.projects) parts.push(`being built: ${o.projects.map((b) => `${b.name} (${b.status})`).join(", ")}`);
  return parts.length ? `\n${parts.join("\n")}` : "";
}
function drawLegend(data) {
  const box = $("map-legend"); if (!box) return;
  clear(box);
  if (!mapOpts().legend) return;
  const terrains = [...new Map(data.rooms.map((r) => [r.terrain, r])).values()].slice(0, 14);
  if (mapOpts().tint === "layer") {
    const used = new Set(data.rooms.map((r) => r.layer)), l = ((S.mapInfo || {}).layers || []).filter((x) => used.has(x.id));
    box.append(el("div", { class: "kind" }, "Layers"), ...l.map((x) => el("div", { class: "li" }, el("span", { class: "sw", style: `background:${COLORS[x.color] || "#9aa"}` }), x.name)));
  }
  // (swatches coloured through the CSSOM: no inline style attributes)
  else box.append(el("div", { class: "kind" }, "Terrain"), ...terrains.map((r) => el("div", { class: "li" }, el("span", { class: "sw", style: `background:${terrColor(r)}` }), (S.terrains[r.terrain] && S.terrains[r.terrain].name) || r.terrain)));
  box.append(el("div", { class: "kind" }, "Exits"),
    ...[["", "two-way"], ["oneway", "one way (arrow)"], ["secret", "hidden or secret"], ["cond", "has requirements"], ["cross", "to another area"]].map(([c, l]) => el("div", { class: "li" }, el("span", { class: `ln ${c}` }), l)),
    el("div", { class: "li" }, el("span", { class: "vert" }, "▲▼"), "up and down"),
    ...((S.mapInfo || {}).clashes || []).length ? [el("div", { class: "li" }, el("span", { class: "sw clash" }), "two rooms on one place")] : [],
    ...data.rooms.some((r) => r.moved) ? [el("div", { class: "li" }, el("span", { class: "sw moved" }), "drawn beside its place")] : [],
    el("div", { class: "kind" }, "Placed"), el("div", { class: "li" }, "● yellow: NPCs · ● blue: objects"));
  if (mapOpts().overlays) box.append(el("div", { class: "kind" }, "Overlays"), el("div", { class: "li" }, "colored outline: territory"), el("div", { class: "li" }, "dashed outline: property"), el("div", { class: "li" }, "◆ resource deposit"), el("div", { class: "li" }, "inner outline: a room players built"), el("div", { class: "li" }, "▣ a structure stands here · ▢ one is being built"));
}
function drawSelBar() {
  const bar = $("map-selbar"); if (!bar) return;
  clear(bar);
  if (S.tool === "paint") { bar.append(...paintBar()); return; }
  if (S.tool === "marker") { bar.append(el("span", { class: "muted" }, "Click a room to put a marker on players' maps there, or to take one away.")); return; }
  if (S.tool === "room") { bar.append(el("span", { class: "muted" }, "Click an empty place to add a room."), el("label", {}, el("input", { type: "checkbox", checked: mapOpts().autolink !== false ? true : null, onchange: (ev) => setMapOpt("autolink", ev.target.checked) }), " link it, both ways, to the selected room beside it")); return; }
  if (S.tool === "link") { bar.append(el("span", { class: "muted" }, "Drag from one room to another to join them both ways. Drag to an empty place to make a new room there.")); return; }
  if (!S.sel.size) { bar.append(el("span", { class: "muted" }, "Click a room to inspect it · Shift-click or Shift-drag to select several · Right-click for actions")); return; }
  bar.append(el("strong", {}, `${S.sel.size} selected`),
    el("button", { onclick: bulkDialog }, "Bulk edit…"),
    el("button", { title: "By so many places, or to another floor", onclick: moveDialog }, "Move by…"),
    el("button", { onclick: () => zoomTo([...S.sel]) }, "Zoom to"),
    S.sel.size === 1 ? el("button", { onclick: () => cloneRoom([...S.sel][0]) }, "Duplicate") : "",
    el("button", { class: "danger", onclick: deleteSelected }, "Delete…"),
    el("button", { class: "ghost", onclick: () => { S.sel.clear(); renderMap(); } }, "Clear selection"));
}

function installMapInput(svg) {
  let drag = null, frame = false;
  const local = (ev) => { const r = svg.getBoundingClientRect(); return [ev.clientX - r.left, ev.clientY - r.top]; };
  const toCell = (ev) => {
    const [lx, ly] = local(ev), { w, h } = svgSize(), s = S.view.scale;
    return [Math.round((lx - w / 2) / s + S.view.x), Math.round(-((ly - h / 2) / s) + S.view.y)];
  };
  const redraw = () => { if (frame) return; frame = true; requestAnimationFrame(() => { frame = false; renderMap(); }); };
  svg.addEventListener("wheel", (ev) => { ev.preventDefault(); const [lx, ly] = local(ev); zoomBy(ev.deltaY < 0 ? 1.15 : 0.87, lx, ly); }, { passive: false });
  svg.addEventListener("pointerdown", (ev) => {
    if (ev.button === 2) return;
    const g = ev.target.closest && ev.target.closest("g.room"), id = g && g.getAttribute("data-id");
    if (S.tool === "room" && !id) {
      const [x, y] = toCell(ev);
      newRoomAt(x, y, mapOpts().autolink !== false && S.sel.size === 1 ? [...S.sel][0] : null);
      return;
    }
    if (S.tool === "marker") { if (id) markerDialog(id); return; }
    if (S.tool === "paint") {
      S.painted = new Set(id ? [id] : []); drag = { paint: true, start: [ev.clientX, ev.clientY] };
      if (svg.setPointerCapture) svg.setPointerCapture(ev.pointerId);
      redraw(); return;
    }
    if (svg.setPointerCapture) svg.setPointerCapture(ev.pointerId);
    const [lx, ly] = local(ev);
    drag = { id, start: [ev.clientX, ev.clientY], view: { ...S.view }, cell: toCell(ev), moved: false, box: !id && ev.shiftKey, local: [lx, ly], node: g };
  });
  svg.addEventListener("pointermove", (ev) => {
    if (!drag) return;
    if (drag.paint) { const c = toCell(ev), hit = S.mapData && S.mapData.rooms.find((r) => r.x === c[0] && r.y === c[1]); if (hit && !S.painted.has(hit.id)) { S.painted.add(hit.id); redraw(); } return; }
    const dx = ev.clientX - drag.start[0], dy = ev.clientY - drag.start[1];
    if (Math.abs(dx) + Math.abs(dy) > 4) drag.moved = true;
    if (drag.box) { const [lx, ly] = local(ev); S.box = { x0: drag.local[0], y0: drag.local[1], x1: lx, y1: ly }; redraw(); return; }
    if (!drag.id) { S.view.x = drag.view.x - dx / S.view.scale; S.view.y = drag.view.y + dy / S.view.scale; redraw(); return; }
    if (S.tool === "select" && drag.moved && drag.node) {
      // (a room of the selection takes the others along)
      if (!drag.nodes) {
        const all = S.sel.has(drag.id) && S.sel.size > 1 ? [...svg.querySelectorAll("g.room.sel")] : [drag.node];
        drag.nodes = all.map((n) => { const t = n.getAttribute("transform").match(/translate\(([-\d.]+),([-\d.]+)\)/); return t && [n, Number(t[1]), Number(t[2])]; }).filter(Boolean);
      }
      for (const [n, x0, y0] of drag.nodes) n.setAttribute("transform", `translate(${x0 + dx},${y0 + dy})`);
    }
  });
  svg.addEventListener("pointerup", async (ev) => {
    if (!drag) return;
    const d = drag; drag = null;
    if (d.paint) {
      const ids = [...(S.painted || [])]; S.painted = null;
      if (ids.length) { const [field, value] = paintWith(); try { await api("/api/bulk", { area: S.area, ids, field, value }); refreshBadge(); } catch (e) { /* toast */ } loadMapInfo(); drawMap(); } else renderMap();
      return;
    }
    if (d.box) {
      const b = S.box; S.box = null;
      if (b && S.mapData) {
        const { w, h } = svgSize(), s = S.view.scale;
        const px = (x) => (x - S.view.x) * s + w / 2, py = (y) => h / 2 - (y - S.view.y) * s;
        const [xa, xb] = [Math.min(b.x0, b.x1), Math.max(b.x0, b.x1)], [ya, yb] = [Math.min(b.y0, b.y1), Math.max(b.y0, b.y1)];
        for (const r of S.mapData.rooms) if (px(r.x) >= xa && px(r.x) <= xb && py(r.y) >= ya && py(r.y) <= yb) S.sel.add(r.id);
      }
      renderMap(); return;
    }
    if (!d.id) { if (!d.moved) { S.sel.clear(); renderMap(); } else refetchSoon(); return; }
    const to = toCell(ev), target = ev.target.closest && ev.target.closest("g.room"), under = S.mapData && S.mapData.rooms.find((r) => r.x === to[0] && r.y === to[1]);
    // (the map holds the pointer while it is down, so the event itself often names no room)
    const tid = (target && target.getAttribute("data-id")) || (under && under.id) || null;
    if (S.tool === "link" && tid && tid !== d.id) {
      const a = S.mapData.rooms.find((r) => r.id === d.id), b = S.mapData.rooms.find((r) => r.id === tid);
      const key = `${Math.sign(b.x - a.x)},${Math.sign(b.y - a.y)}`;
      let dir = DIRS[key];
      if (!dir || Math.abs(b.x - a.x) > 1 || Math.abs(b.y - a.y) > 1) dir = prompt("Exit name (a direction or any word):", dir || "path");
      if (dir) { await api("/api/exit/create", { room: d.id, dir, to: tid }); refreshBadge(); drawMap(); selectRoom(d.id); }
      return;
    }
    if (S.tool === "link" && !tid && d.moved) { newRoomAt(to[0], to[1], d.id, true); return; }
    if (S.tool === "select" && d.moved && (to[0] !== d.cell[0] || to[1] !== d.cell[1])) {
      // grid snapping: rooms land on whole cells
      const ids = S.sel.has(d.id) && S.sel.size > 1 ? [...S.sel] : [d.id];
      await moveRooms(ids, to[0] - d.cell[0], to[1] - d.cell[1], 0); return;
    }
    if (ev.shiftKey || ev.ctrlKey || ev.metaKey) { S.sel.has(d.id) ? S.sel.delete(d.id) : S.sel.add(d.id); } else { S.sel.clear(); S.sel.add(d.id); }
    renderMap(); selectRoom(d.id);
  });
  svg.addEventListener("dblclick", (ev) => { const g = ev.target.closest && ev.target.closest("g.room"); if (g) zoomTo([g.getAttribute("data-id")]); });
  svg.addEventListener("contextmenu", (ev) => {
    ev.preventDefault();
    const g = ev.target.closest && ev.target.closest("g.room"), id = g && g.getAttribute("data-id");
    if (!id) {
      const [x, y] = toCell(ev);
      UI.menu([{ label: `Add a room at ${x}, ${y}`, run: () => api("/api/room/create", { area: S.area, name: "A new room", x, y, z: S.z }).then((r) => { refreshBadge(); drawMap(); selectRoom(r.id); }) },
        { label: "Fit the area", run: fitMap }], ev.clientX, ev.clientY);
      return;
    }
    UI.menu([{ label: "Inspect", run: () => { S.sel.clear(); S.sel.add(id); renderMap(); selectRoom(id); } },
      { label: S.sel.has(id) ? "Remove from selection" : "Add to selection", run: () => { S.sel.has(id) ? S.sel.delete(id) : S.sel.add(id); renderMap(); } },
      { label: "Zoom to", run: () => zoomTo([id]) },
      { label: "Duplicate…", run: () => cloneRoom(id) }, "-",
      { label: "Delete…", danger: true, run: () => { S.sel.clear(); S.sel.add(id); deleteSelected(); } }], ev.clientX, ev.clientY);
  });
  svg.addEventListener("keydown", (ev) => {
    const step = 60 / S.view.scale;
    const pan = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, step], ArrowDown: [0, -step] }[ev.key];
    if (pan) { ev.preventDefault(); S.view.x += pan[0]; S.view.y += pan[1]; renderMap(); refetchSoon(); }
    else if (ev.key === "+" || ev.key === "=") { ev.preventDefault(); zoomBy(1.25); }
    else if (ev.key === "-") { ev.preventDefault(); zoomBy(0.8); }
    else if ("vrlpm".includes(ev.key) && ev.key.length === 1 && !ev.ctrlKey && !ev.metaKey) { S.tool = { v: "select", r: "room", l: "link", p: "paint", m: "marker" }[ev.key]; viewMap(); }
  });
}
function drawMapThrottled() { refetchSoon(); }

// ---- tools of the map: new rooms, moving, painting, markers, spaces, floors, links, checks
// A new room at a place; `from`: joined both ways to that room, by the
// direction it lies in (or a word, when it is not beside it).
async function newRoomAt(x, y, from, ask) {
  const a = from && S.mapData && S.mapData.rooms.find((r) => r.id === from);
  const body = { area: S.area, name: "A new room", x, y, z: S.z };
  if (a) {
    const dx = x - a.x, dy = y - a.y, near = Math.abs(dx) <= 1 && Math.abs(dy) <= 1;
    let dir = near ? DIRS[`${dx},${dy}`] : null;
    if (!dir && ask) dir = (dx === 0 || dy === 0 || Math.abs(dx) === Math.abs(dy)) ? DIRS[`${Math.sign(dx)},${Math.sign(dy)}`] : prompt("Exit name (a direction or any word):", "path");
    if (dir && !a.exits.some((e) => e.dir === dir)) { body.from = from; body.dir = dir; } else if (ask && dir) { toast(`${a.name} has a way ${dir} already`, true); return; }
  }
  try { const r = await api("/api/room/create", body); refreshBadge(); S.sel.clear(); S.sel.add(r.id); loadMapInfo(); drawMap(); selectRoom(r.id); } catch (e) { /* toast */ }
}
// Moves rooms by whole places. Says first when that would put two on one.
async function moveRooms(ids, dx, dy, dz) {
  const body = { area: S.area, ids, dx, dy, dz };
  try {
    const c = await api("/api/map/move", { ...body, check: true });
    if (c.clashes.length && !(await UI.confirm(`Put ${c.clashes.length} room${c.clashes.length === 1 ? "" : "s"} where another one is?`, "Two rooms with the same coordinates are drawn beside each other on players' maps. Nothing is lost; undo takes it back.", { confirm: "Move anyway", details: el("pre", {}, c.clashes.slice(0, 15).map(([a, b]) => `${a} onto ${b}`).join("\n")) }))) { drawMap(); return; }
    await api("/api/map/move", body); refreshBadge();
  } catch (e) { /* toast */ }
  S.coords = {}; loadMapInfo(); drawMap();
}
function moveDialog(all) {
  const whole = all === true;
  if (!whole && !S.sel.size) return toast("Select rooms first (Shift-click adds)", true);
  formModal(whole ? "Move the whole area" : `Move ${S.sel.size} room${S.sel.size === 1 ? "" : "s"}`, [["east", "0"], ["north", "0"], ["up", "0"]], async (v) => {
    const n = [v.east, v.north, v.up].map((x) => Number(x || 0)); if (n.some((x) => !Number.isInteger(x))) throw new Error("Whole numbers, please");
    if (n.every((x) => x === 0)) throw new Error("Nothing to do: every number is 0");
    if (whole) { await api("/api/map/move", { area: S.area, all: true, dx: n[0], dy: n[1], dz: n[2] }); refreshBadge(); S.fitted = false; loadMapInfo(); drawMap(true); } else await moveRooms([...S.sel], ...n);
  }, { help: "How many places to the east, north and up. Negative numbers go west, south and down. Exits stay as they are.", submit: "Move" });
}
// What painting sets: a terrain or a layer.
function paintWith() { const o = mapOpts(); return o.paint === "layer" ? ["map_layer", o.paintLayer || "surface"] : ["terrain", o.paintTerrain || Object.keys(S.terrains || {})[0] || "default"]; }
function paintBar() {
  const o = mapOpts(), layers = ((S.mapInfo || {}).layers || []);
  const what = el("select", { id: "paint-what", "aria-label": "Paint what", onchange: () => { setMapOpt("paint", what.value); if (what.value === "layer") setMapOpt("tint", "layer"); viewMap(); } }, ...[["terrain", "Terrain"], ["layer", "Layer"]].map(([v, t]) => el("option", { value: v, selected: (o.paint || "terrain") === v ? true : null }, t)));
  const layer = o.paint === "layer", key = layer ? "paintLayer" : "paintTerrain";
  const list = layer ? layers.map((l) => [l.id, l.name]) : Object.entries(S.terrains || {}).map(([id, t]) => [id, t.name || id]);
  const pick = el("select", { id: "paint-value", "aria-label": "Color of the brush", onchange: () => setMapOpt(key, pick.value) }, ...list.map(([v, t]) => el("option", { value: v, selected: o[key] === v ? true : null }, t)));
  if (!o[key] && list.length) setMapOpt(key, list[0][0]);
  return [el("span", {}, "Paint"), what, pick, el("span", { class: "muted" }, "Drag over the rooms. One stroke is one step to undo.")];
}
async function markerDialog(id) {
  const info = S.mapInfo || { markers: [], kinds: [] }, here = info.markers.filter((m) => m.room === id);
  const kind = el("select", { id: "mk-kind", "aria-label": "Kind" }, ...info.kinds.map((k) => el("option", { value: k.id, selected: k.id === "place" ? true : null }, `${k.icon} ${k.name}`)));
  const name = el("input", { id: "mk-name", "aria-label": "Name", value: ((S.mapData.rooms.find((r) => r.id === id) || {}).name || "") });
  const shown = el("select", { id: "mk-shown", "aria-label": "Who sees it" }, el("option", { value: "visited" }, "those who have been here"), el("option", { value: "everyone" }, "everyone, as a place they have heard of"));
  const err = el("p", { class: "error", role: "alert" });
  const done = async () => { closeModal(); refreshBadge(); await loadMapInfo(); renderMap(); };
  UI.openModal([el("h2", {}, "Marker on players' maps"), el("p", { class: "muted" }, id),
    ...here.map((m) => el("div", { class: "row" }, el("span", {}, `${m.name} (${m.kind})${m.flag ? `, from the room flag ${m.flag}` : ""}`), el("span", { class: "spacer" }), m.record ? el("button", { class: "danger", onclick: async () => { try { await api("/api/record/delete", { where: S.area, type: "map_marker", id: m.id }); await done(); } catch (e) { err.textContent = e.message; } } }, "Remove") : "")),
    el("div", { class: "fields" }, el("label", { for: "mk-kind" }, "kind"), kind, el("label", { for: "mk-name" }, "name"), name, el("label", { for: "mk-shown" }, "shown to"), shown), err,
    el("p", { class: "muted" }, "A marker of a lair says where it is, not whether anyone is home. 'Everyone' makes the room known to every player; use it for places all the world knows."),
    el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Cancel"), el("button", { class: "primary", onclick: async () => {
      const base = id.split(":").pop().slice(0, 24); let rid = base, n = 2; const used = new Set(info.markers.map((m) => m.id)); while (used.has(rid)) rid = `${base}_${n++}`;
      try { await api("/api/record/create", { where: S.area, type: "map_marker", id: rid, data: { name: name.value.trim() || base, kind: kind.value, room: id, shown: shown.value } }); await done(); } catch (e) { err.textContent = e.message; }
    } }, "Add marker"))], { narrow: true, label: "Marker" });
}
function mapMenu(ev) {
  const box = ev.currentTarget.getBoundingClientRect();
  UI.menu([{ label: "Move the whole area…", run: () => moveDialog(true) },
    { label: "Give coordinates to all rooms…", run: settleDialog }, { label: "Copy this floor…", run: floorDialog }, "-",
    { label: "Map spaces…", run: spacesDialog }, { label: "Ways into other areas…", run: linksDialog }, "-", { label: "Check the map", run: checkDialog }], box.left, box.bottom + 4);
}
async function settleDialog() {
  const n = (S.mapInfo || {}).auto || 0;
  if (!n) return toast("Every room has coordinates already");
  if (!(await UI.confirm(`Give ${n} room${n === 1 ? "" : "s"} coordinates?`, "They keep the places the map shows them at now, whatever is linked to them later. Undo takes it back.", { confirm: "Give coordinates" }))) return;
  try { const r = await api("/api/map/settle", { area: S.area }); toast(`${r.settled} rooms have coordinates now`); refreshBadge(); } catch (e) { /* toast */ }
  loadMapInfo(); drawMap();
}
function floorDialog() {
  formModal(`Copy floor ${S.z}`, [["to floor", String(S.z + 1)], ["join by stairs (yes or no)", "yes"]], async (v) => {
    const to = Number(v["to floor"]); if (!Number.isInteger(to)) throw new Error("The floor is a whole number");
    const r = await api("/api/map/floor", { area: S.area, space: S.space, z: S.z, to, link: /^y/i.test(v["join by stairs (yes or no)"]), ids: S.sel.size > 1 ? [...S.sel] : undefined });
    toast(`${r.created.length} rooms copied to floor ${to}`); refreshBadge(); S.z = to; S.sel.clear(); S.fitted = false; S.mapData = null; await loadMapInfo(); drawMap(true);
  }, { help: `${S.sel.size > 1 ? "The selected rooms" : "Every room of this floor"} with ${S.sel.size > 1 ? "their" : "its"} descriptions, flags and the ways between them. Ways to other floors and areas, and what is placed in the rooms, are not copied.`, submit: "Copy" });
}
// The map spaces rooms can be in, and putting the selected ones into one.
function spacesDialog() {
  const i = S.mapInfo || { spaces: [], all_spaces: [] }, sel = S.sel.size;
  const pick = el("select", { "aria-label": "Map space" }, el("option", { value: "" }, "(that of the area)"), ...i.all_spaces.map((s) => el("option", { value: s }, s)));
  const err = el("p", { class: "error", role: "alert" });
  UI.openModal([el("h2", {}, "Map spaces"), el("p", { class: "muted" }, "A map space is a map of its own: the same coordinates in two spaces are two places. Use one for tunnels under a town, the inside of a tower, or another world. Zones and areas can set map_space for all their rooms."),
    el("table", { class: "grid" }, el("tr", {}, ...["Space", "Rooms", "Floors", "Bounds"].map((h) => el("th", {}, h))), ...i.spaces.map((s) => el("tr", {}, el("td", {}, `${s.name} `, el("span", { class: "muted" }, s.id)), el("td", {}, String(s.rooms)), el("td", {}, s.floors.map((f) => f.z).join(", ")), el("td", {}, s.bounds ? Object.entries(s.bounds).map(([k, v]) => `${k} ${v[0]}–${v[1]}`).join(", ") : "none")))),
    el("p", {}, sel ? `Put the ${sel} selected room${sel === 1 ? "" : "s"} into` : "Select rooms on the map to put them into a space."), sel ? pick : "", err,
    el("div", { class: "actions" }, el("button", { onclick: () => { closeModal(); newSpaceDialog(); } }, "New map space…"), el("button", { onclick: closeModal }, "Close"), sel ? el("button", { class: "primary", onclick: async () => {
      try { const r = await api("/api/bulk", { area: S.area, ids: [...S.sel], field: "map_space", value: pick.value }); toast(`${r.changed} rooms changed`); closeModal(); refreshBadge(); S.space = pick.value || null; S.fitted = false; await loadMapInfo(); drawMap(true); } catch (e) { err.textContent = e.message; }
    } }, "Put them there") : "")], { label: "Map spaces" });
}
function newSpaceDialog() {
  formModal("New map space", [["id", ""], ["name", ""], ["layer", "subterranean"], ["scale", ""]], async (v) => {
    await api("/api/record/create", { where: S.area, type: "map_space", id: v.id, data: { name: v.name || v.id, layer: v.layer || undefined, scale: v.scale || undefined } });
    refreshBadge(); await loadMapInfo(); if (S.mapInfo && !S.mapInfo.all_spaces.includes(v.id)) S.mapInfo.all_spaces.push(v.id); toast(`Map space ${v.id} is in the draft: it counts once the draft is published`);
  }, { help: "A record of this area (type map_space). Bounds and names for floors can be added to it under Records.", submit: "Make it" });
}
async function linksDialog() {
  const d = await get("/api/map/links", { area: S.area });
  const line = (l, inward) => el("tr", {}, el("td", {}, `${l.from}${l.name ? ` (${l.name})` : ""}`), el("td", {}, l.dir), el("td", {}, `${l.to}${l.to_name ? ` (${l.to_name})` : ""}`), el("td", {}, l.missing ? UI.status("missing", "err") : l.back === false ? UI.status("one way", "warn") : ""),
    el("td", {}, el("button", { class: "ghost", onclick: () => { const id = inward ? l.to : l.from; closeModal(); S.sel.clear(); S.sel.add(id); selectRoom(id).then(() => zoomTo([id])); } }, "Show")));
  const table = (rows, inward) => (rows.length ? el("table", { class: "grid" }, ...rows.map((l) => line(l, inward))) : el("p", { class: "muted" }, "None."));
  UI.openModal([el("h2", {}, "Ways into other areas"), el("h3", {}, `Out of ${S.area}`), table(d.out, false), el("h3", {}, `Into ${S.area}`), table(d.in, true), el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Close"))], { label: "Ways into other areas" });
}
async function checkDialog() {
  const d = await get("/api/map/check", { area: S.area });
  const kind = { error: "err", warning: "warn", note: "info" };
  UI.openModal([el("h2", {}, `The map of ${S.area}`), d.findings.length ? el("div", {}, ...d.findings.map((f) => el("div", { class: "row" }, UI.status(f.severity, kind[f.severity]), el("span", {}, f.message), el("span", { class: "spacer" }),
    f.rooms.length ? el("button", { class: "ghost", onclick: () => { closeModal(); S.sel = new Set(f.rooms); selectRoom(f.rooms[0]).then(() => zoomTo(f.rooms)); } }, "Show") : ""))) : el("p", {}, "Nothing to say about it."),
    el("p", { class: "muted" }, "Errors stop publishing. Notes are unusual but fine: crooked ways, portals, parts that hang together with nothing."), el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Close"))], { label: "Map check" });
}

async function deleteSelected() {
  if (!S.sel.size) return toast("Select rooms first (Shift-click adds)", true);
  const ids = [...S.sel];
  const ok = await UI.confirm(`Delete ${ids.length} room${ids.length === 1 ? "" : "s"}?`, "They are removed from the draft (with their exits). Players see the change only when the draft is published; undo brings them back.",
    { danger: true, confirm: "Delete", details: el("pre", {}, ids.slice(0, 20).join("\n") + (ids.length > 20 ? `\n… and ${ids.length - 20} more` : "")) });
  if (!ok) return;
  for (const id of ids) { try { await api("/api/room/delete", { id }); } catch (e) { break; } }
  S.sel.clear(); refreshBadge(); drawMap(); inspectorEmpty();
}
function bulkDialog() {
  if (!S.sel.size) return toast("Select rooms first (Shift-click adds)", true);
  const terr = Object.keys(S.terrains || {});
  const field = el("select", { id: "bulk-field", "aria-label": "Field" }, ...["terrain", "map_layer", "map_space", "flags", "climate", "lighting", "indoors", "elevation", "water_depth", "hazards", "description", "keywords"].map((f) => el("option", {}, f)));
  const value = el("input", { id: "bulk-value", "aria-label": "Value", list: "bulk-terrains" });
  const err = el("p", { class: "error", role: "alert" });
  UI.openModal([el("h2", {}, `Bulk edit ${S.sel.size} rooms`),
    el("p", { class: "muted" }, "One field, the same value for every selected room. Lists take the usual forms: '+dark -safe' adds and removes."),
    el("div", { class: "fields" }, el("label", { for: "bulk-field" }, "field"), field, el("label", { for: "bulk-value" }, "value"), value),
    el("datalist", { id: "bulk-terrains" }, ...terr.map((t) => el("option", { value: t }))), err,
    el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Cancel"), el("button", { class: "primary", onclick: async () => {
      try { const r = await api("/api/bulk", { area: S.area, ids: [...S.sel], field: field.value, value: value.value }); toast(`${r.changed} rooms changed`); refreshBadge(); drawMap(); closeModal(); }
      catch (e) { err.textContent = e.message; }
    } }, "Apply"))], { narrow: true, label: "Bulk edit" });
}
function cloneRoom(id) {
  formModal("Duplicate room", [["key", `${id.split(":").pop()}_copy`]], (v) => api("/api/clone", { kind: "room", source: id, key: v.key, area: S.area, exits: false }).then(() => { refreshBadge(); drawMap(); }),
    { help: "A copy in the same area, without exits (link it where it belongs).", submit: "Duplicate" });
}

// Room inspector: fields by section, exits (with their direction and
// whether they lead back), placements, live contents, deposits,
// territories and property.
async function selectRoom(id, quiet) {
  S.room = id;
  const r = await api(`/api/room?${q({ id })}`, undefined, { quiet: !!quiet });
  const name = (r.fields.find((f) => f.name === "name") || {}).value || id;
  const coords = ((r.fields.find((f) => f.name === "coords") || {}).value || "").split(/\s+/).map(Number);
  S.coords = S.coords || {};
  if (coords.length >= 2 && !coords.some(isNaN)) S.coords[id] = { x: coords[0], y: coords[1], z: coords[2] || 0 };
  showInspectorPanel();
  const box = inspector("room", name, { state: r.draft ? "draft" : "live", sub: id,
    actions: [el("button", { class: "ghost", title: "Duplicate", onclick: () => cloneRoom(id) }, "Duplicate"),
      el("button", { class: "ghost", title: "Show on the map", onclick: () => { if (S.tab !== "map") showTab("map"); zoomTo([id]); } }, "Locate")] });
  const save = (field, value) => api("/api/room/set", { id, field, value, etag: r.etag }).catch((e) => { if (e.conflict) selectRoom(id); throw e; }).then(() => { selectRoom(id); drawMap(); });
  if (!r.draft) box.append(el("div", { class: "notice info" }, "Showing the live room: your first change starts a draft of the area."));
  box.append(fieldsForm(r.fields, save, { scope: "room" }));
  const others = new Set((S.mapData ? S.mapData.rooms : []).map((x) => x.id));
  const exits = el("div");
  for (const ex of r.exits) {
    const there = S.mapData && S.mapData.rooms.find((x) => x.id === ex.to);
    const back = there ? there.exits.some((b) => b.to === id) : null;
    const det = el("details", { class: "exit-edit" }, el("summary", {}, el("strong", {}, ex.dir), ` → ${ex.to} `,
      back === false ? UI.status("one way", "warn") : "", others.has(ex.to) ? "" : UI.status("elsewhere", "info")),
    fieldsForm(ex.fields, (field, value) => api("/api/exit/set", { room: id, dir: ex.dir, field, value }).then(() => { selectRoom(id); drawMap(); }), { scope: "exit" }),
    el("div", { class: "row" }, el("button", { class: "ghost", onclick: () => { S.sel.clear(); S.sel.add(ex.to); selectRoom(ex.to).then(() => zoomTo([ex.to])); } }, "Go there"),
      el("button", { class: "danger", onclick: async () => { if (await UI.confirm(`Delete the exit ${ex.dir}?`, `From ${id} to ${ex.to} (the way back, if any, stays).`, { danger: true, confirm: "Delete exit" })) api("/api/exit/delete", { room: id, dir: ex.dir }).then(() => { selectRoom(id); drawMap(); }); } }, "Delete exit")));
    exits.append(det);
  }
  if (!r.exits.length) exits.append(el("p", { class: "muted" }, "No exits."));
  exits.append(el("div", { class: "row" }, el("button", { onclick: () => newExitDialog(id) }, "+ Exit (any name, any area)")));
  box.append(UI.section("Exits", exits, { id: "room:Exits", count: r.exits.length }));
  const placed = el("div");
  for (const p of r.placed) placed.append(el("div", { class: "row" }, el("span", {}, `${p.proto} ×${p.limit} `), UI.status(p.type), el("span", { class: "spacer" }),
    el("button", { class: "ghost", onclick: () => api("/api/reset/delete", { area: S.area, id: p.id }).then(() => selectRoom(id)) }, "Remove")));
  if (!r.placed.length) placed.append(el("p", { class: "muted" }, "Nothing placed here."));
  placed.append(el("div", { class: "row" }, el("button", { onclick: () => placeDialog(id) }, "+ Place NPC or object")));
  box.append(UI.section("NPCs and objects placed here", placed, { id: "room:Placed", count: r.placed.length }));
  if (r.live_contents.length) box.append(UI.section("Live contents", el("div", {}, r.live_contents.map((c) => el("span", { class: "chip" }, `${c.name} (${c.kind})`))), { id: "room:Live", count: r.live_contents.length }));
  // the systems' own room panels, each as a section once loaded
  for (const fill of [roomDeposits, roomTerritories, roomProperty]) {
    const holder = el("div"); box.append(holder);
    Promise.resolve(fill(holder, id)).then(() => UI.sectionize(holder, "room")).catch(() => {});
  }
}
function newExitDialog(id) {
  const dir = el("input", { value: "north", id: "nx-dir", "aria-label": "direction" });
  let to = "";
  const pick = UI.picker("room", "", (v) => { to = v; }, { label: "destination room" });
  const back = el("input", { type: "checkbox", id: "nx-back" }); back.checked = true;
  const err = el("p", { class: "error", role: "alert" });
  UI.openModal([el("h2", {}, "New exit"), el("div", { class: "fields" }, el("label", { for: "nx-dir" }, "direction"), dir, el("label", {}, "to"), pick,
    el("label", { for: "nx-back" }, "way back"), el("label", { class: "toggle" }, back, el("span", { class: "muted" }, "also make the return exit"))), err,
  el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Cancel"), el("button", { class: "primary", onclick: async () => {
    try { await api("/api/exit/create", { room: id, dir: dir.value.trim(), to: to || pick.input.value.trim(), back: back.checked }); closeModal(); selectRoom(id); drawMap(); }
    catch (e) { err.textContent = e.message; }
  } }, "Create"))], { narrow: true, label: "New exit" });
}
function placeDialog(id) {
  let proto = "";
  const pick = UI.picker("proto", `${S.area}:`, (v) => { proto = v; }, { label: "prototype" });
  const limit = el("input", { type: "number", min: 1, value: "1", id: "pl-limit" });
  const err = el("p", { class: "error", role: "alert" });
  UI.openModal([el("h2", {}, "Place an NPC or object"), el("div", { class: "fields" }, el("label", {}, "prototype"), pick, el("label", { for: "pl-limit" }, "how many"), limit), err,
    el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Cancel"), el("button", { class: "primary", onclick: async () => {
      try { await api("/api/reset/add", { area: S.area, room: id, proto: proto || pick.input.value.trim(), limit: Number(limit.value) }); closeModal(); selectRoom(id); drawMap(); }
      catch (e) { err.textContent = e.message; }
    } }, "Place"))], { narrow: true, label: "Place" });
}

async function generateDialog() {
  const type = el("select", {}, ...["forest", "wilderness", "mountain", "ocean", "road", "city", "dungeon", "cave", "building"].map((t) => el("option", {}, t)));
  const params = el("input", { value: "width=10 height=10" }), seed = el("input", { value: "1" });
  const svg = el("svg:svg", { class: "map" });
  const parse = () => Object.fromEntries(params.value.split(/\s+/).filter((x) => x.includes("=")).map((x) => x.split("=")));
  const preview = async () => {
    const r = await api("/api/generate/preview", { type: type.value, params: parse(), seed: Number(seed.value) });
    clear(svg);
    const xs = r.rooms.map((x) => x.x), ys = r.rooms.map((x) => x.y);
    const minx = Math.min(...xs), maxy = Math.max(...ys), s = Math.max(4, Math.min(24, 560 / (Math.max(...xs) - minx + 2)));
    for (const room of r.rooms.filter((x) => x.z === 0)) svg.append(el("svg:rect", { x: (room.x - minx) * s + 10, y: (maxy - room.y) * s + 10, width: s * 0.8, height: s * 0.8, fill: COLORS[room.color] || "#9aa" }, el("svg:title", {}, room.name)));
    toast(`${r.count} rooms (seed ${r.seed}); only floor 0 drawn`);
  };
  const key = el("input", { value: "" }), zone = el("input", { value: "" });
  modal(el("h2", {}, "Procedural generation"), el("div", { class: "fields" }, el("label", {}, "type"), type, el("label", {}, "params"), params,
    el("label", {}, "seed"), seed, el("label", {}, "new area key"), key, el("label", {}, "zone"), zone),
  el("div", { class: "row" }, el("button", { onclick: preview }, "Preview"),
    el("button", { class: "primary", onclick: () => api("/api/generate/create", { type: type.value, params: parse(), seed: Number(seed.value), area: key.value, zone: zone.value }).then(() => { closeModal(); loadTree(); openArea(key.value); }) }, "Create as draft")), svg);
}

// ---------------------------------------------------------------- objects and NPC prototypes
async function protoList(kind, onPick) {
  const v = clear($("view"));
  if (!S.area) { v.append(UI.empty(`Open an area to see its ${kind === "npc" ? "NPC" : "object"} prototypes.`)); return null; }
  v.append(UI.spinner());
  const list = await get("/api/protos", { area: S.area, kind, limit: 500 });
  clear(v);
  const make = () => newProtoDialog(kind, list.items, onPick);
  const t = UI.table([
    { key: "id", label: "Id" }, { key: "name", label: "Name" },
    { key: "features", label: "Features", sort: (p) => [p.mind && "mind", p.mechanism && "mechanism", p.resource && "resource"].filter(Boolean).join(" "),
      render: (p) => [p.mind && "mind", p.mechanism && "mechanism", p.resource && "resource"].filter(Boolean).map((f) => UI.status(f, "info")) }
  ], { id: `protos-${kind}`, rows: list.items, onOpen: (p) => onPick(p.id), empty: `No ${kind} prototypes in ${S.area} yet.`, emptyAction: { label: `New ${kind}`, run: make },
    actions: (p) => [{ label: "Open", run: () => onPick(p.id) }, { label: "Duplicate", run: () => formModal(`Duplicate ${p.id}`, [["key", `${p.id.split(":").pop()}_copy`]], (val) => api("/api/clone", { kind: "proto", source: p.id, key: val.key, area: S.area }).then(() => protoList(kind, onPick)), { submit: "Duplicate" }) }],
    bulk: [{ label: "Delete…", danger: true, run: async (rows) => {
      if (!(await UI.confirm(`Delete ${rows.length} prototype(s)?`, "They are removed from the draft; placements of them stay until you remove those too.", { danger: true, confirm: "Delete", details: el("pre", {}, rows.map((r) => r.id).join("\n")) }))) return;
      for (const r of rows) { try { await api("/api/proto/delete", { id: r.id }); } catch (e) { break; } }
      refreshBadge(); protoList(kind, onPick);
    } }],
    searchPlaceholder: `Search ${kind} prototypes` });
  $("work-actions").append(el("button", { class: "primary", onclick: make }, `+ New ${kind}`));
  v.append(el("p", { class: "muted" }, `${list.total} ${kind} prototypes in ${S.area}${list.total > list.items.length ? ` (first ${list.items.length})` : ""}`), t);
  return v;
}
// New prototype: blank, or starting from one that exists (a template).
function newProtoDialog(kind, existing, onPick) {
  const key = el("input", { id: "np-key", "aria-label": "key" }), name = el("input", { id: "np-name", "aria-label": "name" });
  const from = el("select", { id: "np-from", "aria-label": "start from" }, el("option", { value: "" }, "Blank"), ...existing.map((p) => el("option", { value: p.id }, `${p.name} (${p.id})`)));
  const err = el("p", { class: "error", role: "alert" });
  UI.openModal([el("h2", {}, `New ${kind}`), el("p", { class: "muted" }, "Start blank, or from an existing prototype as a template (every field is copied)."),
    el("div", { class: "fields" }, el("label", { for: "np-key" }, "key"), key, el("label", { for: "np-name" }, "name"), name, el("label", { for: "np-from" }, "start from"), from), err,
    el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Cancel"), el("button", { class: "primary", onclick: async () => {
      try {
        let id;
        if (from.value) { await api("/api/clone", { kind: "proto", source: from.value, key: key.value.trim(), area: S.area }); id = `${S.area}:${key.value.trim()}`; if (name.value.trim()) await api("/api/proto/set", { id, field: "name", value: name.value.trim() }); }
        else id = (await api("/api/proto/create", { area: S.area, kind, key: key.value.trim(), name: name.value.trim() })).id;
        closeModal(); refreshBadge(); await protoList(kind, onPick); onPick(id);
      } catch (e) { err.textContent = e.message; }
    } }, "Create"))], { narrow: true, label: `New ${kind}` });
}
function viewObjects() { protoList("item", editProto); }
async function editProto(id) {
  const p = await get("/api/proto", { id });
  const box = inspectorLegacy("proto");
  const save = (field, value) => api("/api/proto/set", { id, field, value, etag: p.etag }).then(() => editProto(id));
  box.append(el("h2", {}, id), el("p", { class: "muted" }, `${p.kind} · placed ${p.placed}× · ${p.live} live`), fieldsForm(p.fields, save),
    el("div", { class: "row" }, el("button", { class: "danger", onclick: () => confirm(`Delete ${id}?`) && api("/api/proto/delete", { id }).then(() => showTab(S.tab)) }, "Delete"),
      el("button", { onclick: () => formModal("Clone prototype", [["key", ""]], (v) => api("/api/clone", { kind: "proto", source: id, key: v.key, area: S.area }).then(() => showTab(S.tab))) }, "Clone")));
  if (p.kind === "npc") box.append(mindDesigner(id, p.data.mind || {}, p.etag));
}

// The NPC designer: a structured editor for the "mind" field.
function mindDesigner(id, mind, etag) {
  const traits = ["sociability", "diligence", "curiosity", "courage", "greed", "caution"];
  const acts = ["sleep", "eat", "work", "travel", "trade", "socialize", "investigate", "gather", "flee", "wander"];
  const text = (k, ph) => el("input", { value: mind[k] ?? "", placeholder: ph || "", "data-k": k });
  const box = el("div", {}, el("h3", {}, "Autonomy (mind)"));
  const inputs = { personality: text("personality", "content personality id"), occupation: text("occupation"), home: text("home", "area:room"),
    work: text("work", "area:room"), market: text("market", "area:room"), work_hours: text("work_hours", "8-17"), wage: text("wage"),
    detail: text("detail", "auto | full | low"), memory: text("memory", "20") };
  const lists = { food: el("input", { value: (mind.food || []).join(" ") }), gather: el("input", { value: (mind.gather || []).join(" ") }), sells: el("input", { value: (mind.sells || []).join(" ") }) };
  const sliders = Object.fromEntries(traits.map((t) => [t, el("input", { type: "range", min: 0, max: 1, step: 0.05, value: (mind.traits || {})[t] ?? 0.5 })]));
  const checks = Object.fromEntries(acts.map((a) => [a, el("input", { type: "checkbox", checked: !mind.activities || mind.activities.includes(a) })]));
  const schedule = el("textarea", {}); schedule.value = JSON.stringify(mind.schedule || [], null, 0);
  const needs = el("textarea", {}); needs.value = JSON.stringify(mind.needs || {}, null, 0);
  box.append(el("div", { class: "fields" }, ...Object.entries(inputs).flatMap(([k, i]) => [el("label", {}, k), i]),
    ...Object.entries(lists).flatMap(([k, i]) => [el("label", {}, `${k} (ids)`), i]),
    ...traits.flatMap((t) => [el("label", {}, t), sliders[t]]),
    el("label", {}, "activities"), el("div", {}, ...acts.map((a) => el("label", { class: "chip" }, checks[a], ` ${a}`))),
    el("label", {}, "schedule"), schedule, el("label", {}, "needs"), needs));
  box.append(el("div", { class: "row" }, el("button", { class: "primary", onclick: async () => {
    const out = {};
    for (const [k, i] of Object.entries(inputs)) if (i.value.trim()) out[k] = ["wage", "memory"].includes(k) ? Number(i.value) : i.value.trim();
    for (const [k, i] of Object.entries(lists)) if (i.value.trim()) out[k] = i.value.trim().split(/\s+/);
    out.traits = Object.fromEntries(traits.map((t) => [t, Number(sliders[t].value)]));
    const on = acts.filter((a) => checks[a].checked); if (on.length !== acts.length) out.activities = on;
    try { const sc = JSON.parse(schedule.value || "[]"); if (sc.length) out.schedule = sc; const nd = JSON.parse(needs.value || "{}"); if (Object.keys(nd).length) out.needs = nd; }
    catch (e) { return toast("schedule/needs: invalid JSON", true); }
    await api("/api/proto/set", { id, field: "mind", value: JSON.stringify(out), etag }); toast("mind saved"); editProto(id);
  } }, "Save mind"), el("button", { onclick: () => api("/api/proto/set", { id, field: "mind", value: "none" }).then(() => editProto(id)) }, "Remove mind (simple NPC)")));
  return box;
}

async function viewNpcs() {
  const v = await protoList("npc", editProto);
  if (!v) return;
  v.append(el("h3", {}, "Live NPCs in this area"));
  const holder = el("div"); v.append(holder);
  const live = await get("/api/npcs", { area: S.area, limit: 200 }).catch(() => ({ items: [], total: 0 }));
  const t = el("table", {}, el("tr", {}, el("th", {}, "npc"), el("th", {}, "room"), el("th", {}, "activity")));
  for (const n of live.items) t.append(el("tr", {}, el("td", {}, el("a", { href: "#", onclick: (ev) => { ev.preventDefault(); inspectNpc(n.id); } }, `${n.name} (${n.id})`)), el("td", {}, n.room), el("td", {}, n.mind ? n.activity || "deciding" : "simple")));
  holder.append(el("p", { class: "muted" }, `${live.total} NPCs live (showing ${live.items.length})`), t);
}
async function inspectNpc(id) {
  const n = await get("/api/npc", { id });
  const box = inspectorLegacy("npc");
  box.append(el("h2", {}, `${n.name}`), el("p", { class: "muted" }, `${n.id} · ${n.proto} · in ${n.room}`),
    el("div", { class: "row" }, el("button", { onclick: () => { S.statsView = "inspector"; S.statsEntity = id; showTab("statistics"); } }, "Statistics…"),
      el("button", { onclick: () => { S.resView = "inspector"; S.resEntity = id; showTab("resources"); } }, "Resources…"),
      el("button", { onclick: () => { S.gearView = "inspector"; S.gearEntity = id; showTab("equipment"); } }, "Equipment…")));
  if (!n.mind) { box.append(el("p", {}, "A simple NPC (routines only)."), el("pre", {}, JSON.stringify(n.routine_state || {}, null, 1))); return; }
  const x = n.explain;
  box.append(el("p", {}, `Doing: ${x.activity && x.activity.id ? `${x.activity.id} (${x.activity.phase})` : "deciding"} · next decision in ${x.due_in ?? "?"}s${x.low_detail ? " · low detail" : ""}`));
  box.append(el("h3", {}, "Needs"));
  for (const [k, val] of Object.entries(x.needs)) { const bar = el("div", { class: "bar" }, el("div")); bar.firstChild.style.width = `${val}%`; box.append(el("div", {}, `${k} ${val}`), bar); }
  box.append(el("h3", {}, "Options now"), el("table", {}, ...Object.entries(x.scores).map(([k, s]) => el("tr", {}, el("td", {}, k), el("td", {}, String(s))))));
  box.append(el("h3", {}, "Traits"), el("div", {}, ...Object.entries(n.traits).map(([k, s]) => el("span", { class: "chip" }, `${k} ${s}`))));
  box.append(el("h3", {}, "Memory"), el("table", {}, ...n.memory.slice(0, 30).map((m) => el("tr", {}, el("td", {}, m.k), el("td", {}, m.s || ""), el("td", {}, m.r || ""), el("td", {}, String(m.v))))));
  box.append(el("h3", {}, "Relationships"), el("table", {}, ...Object.entries(n.relations).map(([k, r]) => el("tr", {}, el("td", {}, k), el("td", {}, `affinity ${r.a}`), el("td", {}, `familiarity ${r.f}`)))));
  box.append(el("h3", {}, "Knowledge"), el("div", {}, ...Object.entries(n.knowledge).map(([k, e]) => el("span", { class: "chip", title: e.r || "" }, k))));
  box.append(el("h3", {}, "Inventory & money"), el("div", {}, ...n.inventory.map((i) => el("span", { class: "chip" }, i.name)), el("span", { class: "chip" }, JSON.stringify(n.wallet))));
  box.append(el("div", { class: "row" }, el("button", { onclick: () => api("/api/npc/think", { id }).then(() => setTimeout(() => inspectNpc(id), 600)) }, "Decide now"),
    el("button", { onclick: () => inspectNpc(id) }, "Refresh")));
  clearInterval(S.poll); S.poll = setInterval(() => { if (S.tab === "npcs") inspectNpc(id); }, 4000);
}

// ---------------------------------------------------------------- records (shared)
async function recordPicker(type, onPick, where) {
  const list = await get("/api/records", { type, limit: 500 });
  const places = [...new Set(list.items.map((r) => r.where))].sort();
  const make = () => newRecordDialog(type, list.items, onPick, where);
  const t = UI.table([{ key: "id", label: "Id" }, { key: "name", label: "Name" }, { key: "where", label: "Where" }],
    { id: `records-${type}`, rows: list.items, rowKey: (r) => `${r.where}/${r.id}`, onOpen: (r) => onPick(r.id, r.where),
      filters: places.length > 1 ? [{ key: "where", label: "Where", options: places.map((p) => [p, p]) }] : [],
      empty: `No ${type} records yet.`, emptyAction: { label: `New ${type}`, run: make },
      actions: (r) => [{ label: "Open", run: () => onPick(r.id, r.where) }],
      bulk: [{ label: "Delete…", danger: true, run: async (rows) => {
        if (!(await UI.confirm(`Delete ${rows.length} ${type} record(s)?`, "They are removed from their drafts; players see the change once those are published.", { danger: true, confirm: "Delete", details: el("pre", {}, rows.map((r) => `${r.where}: ${r.id}`).join("\n")) }))) return;
        for (const r of rows) { try { await api("/api/record/delete", { type, id: r.id, where: r.where }); } catch (e) { break; } }
        refreshBadge(); showTab(S.tab);
      } }], searchPlaceholder: `Search ${type} records` });
  return el("div", {}, el("div", { class: "toolbar" }, el("button", { class: "primary", onclick: make }, `+ New ${type}`), el("span", { class: "muted" }, `${list.total} records`)), t);
}
// New record: blank, or starting from an existing record of the type.
function newRecordDialog(type, existing, onPick, where) {
  const id = el("input", { id: "nr-id", "aria-label": "id" }), place = el("input", { id: "nr-where", value: where || S.area || "global", "aria-label": "where" });
  const from = el("select", { id: "nr-from", "aria-label": "start from" }, el("option", { value: "" }, "Blank"), ...existing.map((r, i) => el("option", { value: String(i) }, `${r.name || r.id} (${r.where})`)));
  const err = el("p", { class: "error", role: "alert" });
  UI.openModal([el("h2", {}, `New ${type}`), el("p", { class: "muted" }, "Where: global, zone:<key> or an area key. Start blank or from an existing record as a template."),
    el("div", { class: "fields" }, el("label", { for: "nr-id" }, "id"), id, el("label", { for: "nr-where" }, "where"), place, el("label", { for: "nr-from" }, "start from"), from), err,
    el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Cancel"), el("button", { class: "primary", onclick: async () => {
      try {
        let data;
        if (from.value !== "") { const src = existing[Number(from.value)]; data = (await get("/api/record", { type, id: src.id, where: src.where })).data; }
        await api("/api/record/create", { type, id: id.value.trim(), where: place.value.trim(), data });
        closeModal(); refreshBadge(); onPick(id.value.trim(), place.value.trim());
      } catch (e) { err.textContent = e.message; }
    } }, "Create"))], { narrow: true, label: `New ${type}` });
}

// ---------------------------------------------------------------- dialogue designer
async function viewDialogue() {
  const v = clear($("view"));
  v.append(await recordPicker("dialogue", editDialogue, "global"));
}
async function editDialogue(id, where) {
  const rec = await get("/api/record", { type: "dialogue", id, where });
  const data = JSON.parse(JSON.stringify(rec.data));
  data.nodes = data.nodes || {}; data.layout = data.layout || {};
  let selected = data.start || Object.keys(data.nodes)[0];
  const v = clear($("view"));
  const svg = el("svg:svg", { class: "map" }); const problems = el("div"); const previewBox = el("div");
  const save = async () => {
    try { await api("/api/record/set", { type: "dialogue", id, where, data }); toast("dialogue saved"); refreshBadge(); check(); } catch (e) { /* toast */ }
  };
  const check = async () => {
    const c = await get("/api/dialogue/check", { id, where });
    clear(problems).append(c.problems.length ? el("ul", {}, ...c.problems.map((p) => el("li", { class: "warn" }, `${p.node || ""}: ${p.problem}`))) : el("p", { class: "ok" }, "No problems."));
  };
  const draw = () => {
    clear(svg);
    const names = Object.keys(data.nodes);
    names.forEach((n, i) => { if (!data.layout[n]) data.layout[n] = { x: 40 + (i % 5) * 190, y: 40 + Math.floor(i / 5) * 120 }; });
    const pos = (n) => data.layout[n] || { x: 10, y: 10 };
    for (const n of names) {
      const node = data.nodes[n];
      const out = [...(node.choices || []).map((c) => [c.to || "end", "choice", c.text]), ...(node.redirect || []).map((r) => [r.to, "redirect", (r.if || []).join(", ")]), ...(node.next ? [[node.next, "next", "next"]] : [])];
      for (const [to, kind, label] of out) {
        if (!data.nodes[to]) continue;
        const a = pos(n), b = pos(to);
        svg.append(el("svg:path", { class: `edge ${kind}`, d: `M${a.x + 80},${a.y + 40} C${a.x + 80},${a.y + 90} ${b.x + 80},${b.y - 50} ${b.x + 80},${b.y}` }),
          el("svg:text", { class: "edgelabel", x: (a.x + b.x) / 2 + 80, y: (a.y + b.y) / 2 + 20 }, String(label).slice(0, 30)));
      }
    }
    for (const n of names) {
      const p = pos(n);
      const g = el("svg:g", { class: `node${n === data.start ? " start" : ""}${n === selected ? " sel" : ""}`, transform: `translate(${p.x},${p.y})`, "data-n": n },
        el("svg:rect", { width: 160, height: 40 }), el("svg:text", { x: 6, y: 16 }, n), el("svg:text", { x: 6, y: 32 }, String(data.nodes[n].text || "").slice(0, 24)));
      svg.append(g);
    }
  };
  let drag = null;
  svg.addEventListener("mousedown", (ev) => { const g = ev.target.closest("g.node"); if (g) { drag = { n: g.getAttribute("data-n"), x: ev.clientX, y: ev.clientY, o: { ...data.layout[g.getAttribute("data-n")] } }; } });
  svg.addEventListener("mousemove", (ev) => { if (!drag) return; data.layout[drag.n] = { x: drag.o.x + ev.clientX - drag.x, y: drag.o.y + ev.clientY - drag.y }; draw(); });
  svg.addEventListener("mouseup", () => { if (drag) { selected = drag.n; drag = null; draw(); nodeEditor(); } });
  const nodeEditor = () => {
    const box = inspectorLegacy("dialogue"); const n = data.nodes[selected];
    if (!n) { box.append(el("p", { class: "muted" }, "Select a node.")); return; }
    const txt = el("textarea", {}); txt.value = n.text || "";
    const json = (k) => { const t = el("textarea", {}); t.value = JSON.stringify(n[k] || [], null, 1); return t; };
    const choices = json("choices"), redirect = json("redirect"), effects = json("do");
    const next = el("input", { value: n.next || "" }), endBox = el("input", { type: "checkbox", checked: !!n.end });
    box.append(el("h2", {}, `Node ${selected}`), el("div", { class: "fields" }, el("label", {}, "text"), txt, el("label", {}, "choices"), choices,
      el("label", {}, "redirect"), redirect, el("label", {}, "do"), effects, el("label", {}, "next"), next, el("label", {}, "end"), endBox),
    el("p", { class: "muted" }, 'choices: [{"text":"…","to":"node","if":["flag:x","!quest:q","faction:g>=10","affinity>=5"],"do":["accept:q","charge:5"],"once":true}]'),
    el("div", { class: "row" }, el("button", { class: "primary", onclick: () => {
      try {
        n.text = txt.value; n.choices = JSON.parse(choices.value); n.redirect = JSON.parse(redirect.value); n.do = JSON.parse(effects.value);
        ["choices", "redirect", "do"].forEach((k) => { if (!n[k].length) delete n[k]; });
        n.next = next.value.trim() || undefined; if (!n.next) delete n.next; n.end = endBox.checked || undefined; if (!n.end) delete n.end;
      } catch (e) { return toast("invalid JSON in this node", true); }
      draw(); save();
    } }, "Apply & save"), el("button", { onclick: () => { data.start = selected; draw(); save(); } }, "Make start"),
    el("button", { class: "danger", onclick: () => { delete data.nodes[selected]; delete data.layout[selected]; selected = data.start; draw(); save(); } }, "Delete node")));
  };
  const state = el("textarea", {}); state.value = '{"flags": [], "quests_done": [], "quests_active": [], "money": 10, "affinity": 0, "items": [], "factions": {}}';
  let path = [];
  const preview = async () => {
    let st; try { st = JSON.parse(state.value); } catch (e) { return toast("state: invalid JSON", true); }
    const r = await api("/api/dialogue/preview", { id, where, state: st, path });
    clear(previewBox).append(el("pre", {}, r.transcript.join("\n")));
    if (r.choices) for (const [i, c] of r.choices.entries()) {
      const idx = r.choices.filter((x, j) => x.available && j < i).length + 1;
      previewBox.append(c.available ? el("button", { onclick: () => { path.push(idx); preview(); } }, c.text) : el("div", { class: "muted" }, `(hidden: ${c.text} — needs ${c.hidden_because.join(", ")})`));
    }
  };
  v.append(el("div", { class: "toolbar" }, el("strong", {}, `Dialogue ${id} (${where})`),
    el("button", { onclick: () => { const name = prompt("New node name:"); if (name) { data.nodes[name] = { text: "" }; selected = name; draw(); nodeEditor(); save(); } } }, "+ Node"),
    el("button", { onclick: save }, "Save layout"), el("button", { onclick: check }, "Check")), svg,
  el("div", { class: "cols" }, el("div", {}, el("h3", {}, "Problems"), problems),
    el("div", {}, el("h3", {}, "Preview (no effect on the world)"), el("label", {}, "Pretend player state", state),
      el("div", { class: "row" }, el("button", { onclick: () => { path = []; preview(); } }, "Start preview")), previewBox)));
  draw(); nodeEditor(); check();
}

// ---------------------------------------------------------------- quest designer
async function viewQuests() {
  const v = clear($("view"));
  v.append(await recordPicker("quest", editQuest));
  const c = await get("/api/quests/check");
  const svg = el("svg:svg", { class: "map" });
  const depth = {}; const byKey = Object.fromEntries(c.quests.map((x) => [x.key, x]));
  const incoming = {}; c.edges.forEach((e) => (incoming[e.to] = incoming[e.to] || []).push(e.from));
  const dep = (k, seen = new Set()) => { if (depth[k] !== undefined) return depth[k]; if (seen.has(k)) return 0; seen.add(k); depth[k] = Math.max(0, ...(incoming[k] || []).map((f) => dep(f, seen) + 1)); return depth[k]; };
  c.quests.forEach((x) => dep(x.key));
  const cols = {}; const pos = {};
  for (const x of c.quests) { const d = depth[x.key]; cols[d] = (cols[d] || 0) + 1; pos[x.key] = { x: 20 + d * 200, y: 20 + (cols[d] - 1) * 60 }; }
  for (const e of c.edges) { const a = pos[e.from], b = pos[e.to]; if (a && b) svg.append(el("svg:path", { class: "edge", d: `M${a.x + 160},${a.y + 18} L${b.x},${b.y + 18}` })); }
  const bad = new Set(c.problems.filter((p) => p.severity === "error").map((p) => p.quest));
  for (const x of c.quests) { const p = pos[x.key]; svg.append(el("svg:g", { class: `node${bad.has(x.key) ? " sel" : ""}`, transform: `translate(${p.x},${p.y})` }, el("svg:rect", { width: 160, height: 36 }), el("svg:text", { x: 6, y: 15 }, x.name.slice(0, 22)), el("svg:text", { x: 6, y: 30 }, `${x.key}${x.repeatable ? " ↻" : ""}`))); }
  v.append(el("h3", {}, "Quest chains (prerequisites → quests)"), svg, el("h3", {}, "Problems"),
    c.problems.length ? el("table", {}, ...c.problems.map((p) => el("tr", {}, el("td", { class: p.severity === "error" ? "error" : "warn" }, p.severity), el("td", {}, p.quest), el("td", {}, p.problem)))) : el("p", { class: "ok" }, "No problems found."));
}
async function editQuest(id, where) {
  const rec = await get("/api/record", { type: "quest", id, where });
  const box = inspectorLegacy("quest");
  const d = rec.data;
  const f = (k, v) => { const t = el("textarea", {}); t.value = v; t.setAttribute("data-k", k); return t; };
  const name = el("input", { value: d.name || "" }), giver = el("input", { value: d.giver || "" }), summary = f("summary", d.summary || "");
  const objectives = f("objectives", (d.objectives || []).join("\n")), requires = f("requires", (d.requires || []).join("\n"));
  const steps = f("steps", (d.steps || []).join("\n")), rewards = f("rewards", JSON.stringify(d.rewards || {}, null, 1));
  const repeat = el("input", { type: "checkbox", checked: !!d.repeatable });
  box.append(el("h2", {}, `Quest ${id}`), el("p", { class: "muted" }, where),
    el("div", { class: "fields" }, el("label", {}, "name"), name, el("label", {}, "giver"), giver, el("label", {}, "summary"), summary, el("label", {}, "steps (one per line)"), steps,
      el("label", {}, "objectives (one per line)"), objectives, el("label", {}, "requires (one per line)"), requires, el("label", {}, "rewards"), rewards, el("label", {}, "repeatable"), repeat),
    el("p", { class: "muted" }, "objectives: visit:area:room · talk:area:npc · collect:area:item:3 · deliver:area:item:1 · flag:name — requires: quest:id · flag:name · faction:id>=50"),
    el("div", { class: "row" }, el("button", { class: "primary", onclick: async () => {
      let rw; try { rw = JSON.parse(rewards.value || "{}"); } catch (e) { return toast("rewards: invalid JSON", true); }
      const lines = (t) => t.value.split("\n").map((s) => s.trim()).filter(Boolean);
      const data = { ...d, name: name.value, giver: giver.value || undefined, summary: summary.value || undefined, steps: lines(steps), objectives: lines(objectives), requires: lines(requires), rewards: rw, repeatable: repeat.checked };
      for (const k of Object.keys(data)) if (data[k] === undefined || (Array.isArray(data[k]) && !data[k].length)) delete data[k];
      await api("/api/record/set", { type: "quest", id, where, data, etag: rec.etag }); toast("quest saved"); refreshBadge(); viewQuests();
    } }, "Save"), el("button", { class: "danger", onclick: () => confirm(`Delete quest ${id}?`) && api("/api/record/delete", { type: "quest", id, where }).then(viewQuests) }, "Delete")));
}

// ---------------------------------------------------------------- economy: shops (the Economy tab's "Shops" view)
async function ecoShops(v) {
  const e = await get("/api/economy", { limit: 200 });
  v.append(el("div", { class: "toolbar" }, el("strong", {}, "Economy"), el("span", { class: "muted" }, `currencies: ${e.currencies.join(", ")} · ${e.total} shops`)));
  const t = el("table", {}, el("tr", {}, ...["shop", "where", "stock / price", "wallet", "spent / budget", "restock", ""].map((h) => el("th", {}, h))));
  for (const s of e.items) {
    t.append(el("tr", {}, el("td", {}, el("a", { href: "#", onclick: (ev) => { ev.preventDefault(); editShop(s); } }, s.name)), el("td", {}, s.where),
      el("td", {}, ...s.items.map((i) => el("div", {}, `${i.name || i.proto}: ${i.stock ?? "∞"}${i.max ? "/" + i.max : ""} @ ${i.price ?? "?"}${s.dynamic ? ` (×${i.supply})` : ""}`))),
      el("td", {}, s.own_money ? String(s.wallet) : "∞"), el("td", {}, s.budget ? `${s.spent}/${s.budget}` : "-"), el("td", {}, s.restock_every ? `every ${s.restock_every}s` : "-"),
      el("td", {}, s.limited || s.own_money ? el("button", { onclick: () => api("/api/economy/restock", { shop: s.key }).then(() => showTab("economy")) }, "Restock now") : "")));
  }
  v.append(t, el("h3", {}, "Resource nodes"), el("table", {}, el("tr", {}, ...["area", "yields", "nodes", "quantity / max", "empty"].map((h) => el("th", {}, h))),
    ...e.resources.map((r) => el("tr", {}, el("td", {}, r.area), el("td", {}, r.yields), el("td", {}, String(r.nodes)), el("td", {}, `${r.quantity}/${r.max}`), el("td", {}, String(r.empty))))));
  const feed = el("table"); v.append(el("h3", {}, "Live activity"), feed);
  const refresh = async () => {
    const a = await get("/api/economy/activity", { limit: 50 });
    clear(feed).append(...a.events.map((x) => el("tr", {}, el("td", { class: "muted" }, x.at.slice(11, 19)), el("td", {}, x.event), el("td", {}, x.who || ""), el("td", {}, x.shop || x.item || ""), el("td", {}, x.total != null ? `${x.total} ${x.currency || ""}` : ""))));
  };
  refresh(); clearInterval(S.poll); S.poll = setInterval(() => { if (S.tab === "economy" && S.ecoView === "shops") refresh(); }, 3000);
}
async function editShop(s) {
  const rec = await get("/api/record", { type: "shop", id: s.key.split(":").pop(), where: s.where });
  const box = inspectorLegacy("shop");
  box.append(el("h2", {}, s.name), el("p", { class: "muted" }, "Economy fields: stock {\"area:item\": n}, max_stock, restock_every (s), restock_amount, wallet, budget, dynamic, elasticity, unlimited"),
    fieldsForm(rec.fields, (field, value) => api("/api/record/set", { type: "shop", id: rec.id, where: s.where, field, value }).then(() => { refreshBadge(); })));
}

// ---------------------------------------------------------------- mechanism designer
async function viewMechanisms() {
  const v = clear($("view"));
  const m = await get("/api/mechanisms", S.area ? { area: S.area } : {});
  const svg = el("svg:svg", { class: "map" });
  const pos = {}; m.mechanisms.forEach((x, i) => (pos[x.id] = { x: 30 + (i % 6) * 170, y: 30 + Math.floor(i / 6) * 90 }));
  for (const l of m.links) {
    const a = pos[l.from]; if (!a) continue;
    if (l.to && pos[l.to]) { const b = pos[l.to]; svg.append(el("svg:path", { class: "edge next", d: `M${a.x + 70},${a.y + 30} L${b.x + 70},${b.y}` }), el("svg:text", { class: "edgelabel", x: (a.x + b.x) / 2 + 70, y: (a.y + b.y) / 2 + 15 }, `${l.state}: ${l.signal}=${l.value}`)); }
    else if (l.exit) svg.append(el("svg:text", { class: "edgelabel", x: a.x, y: a.y + 52 }, `${l.state}: ${l.do} ${l.exit}`));
    else if (l.condition) svg.append(el("svg:text", { class: "edgelabel", x: a.x, y: a.y + 64 }, `${l.state}: ${l.set ? "set" : "clear"} ${l.condition}`));
  }
  for (const x of m.mechanisms) { const p = pos[x.id]; svg.append(el("svg:g", { class: "node", transform: `translate(${p.x},${p.y})` }, el("svg:rect", { width: 140, height: 36 }), el("svg:text", { x: 6, y: 15 }, x.name.slice(0, 20)), el("svg:text", { x: 6, y: 30 }, `${x.states.join("/")}${x.channel ? " ⟵" + x.channel : ""}`))); }
  const t = el("table", {}, el("tr", {}, el("th", {}, "mechanism"), el("th", {}, "states"), el("th", {}, "actions"), el("th", {}, "")));
  for (const x of m.mechanisms) t.append(el("tr", {}, el("td", {}, x.id), el("td", {}, x.states.join(", ")), el("td", {}, (x.actions || []).join(", ")),
    el("td", {}, el("button", { onclick: () => editMechanism(x) }, "Edit / preview"))));
  v.append(el("p", { class: "muted" }, "Linked mechanisms: an effect {\"signal\": \"ch\", \"value\": \"open\"} reaches every mechanism with channel \"ch\". Create mechanisms as object prototypes (Objects tab), then design them here."), svg, t);
}
function editMechanism(x) {
  const box = inspectorLegacy("mechanism");
  const spec = el("textarea", {}); spec.value = JSON.stringify(x.spec, null, 1); spec.style.minHeight = "18em";
  const state = el("input", { value: x.spec.initial }), verb = el("input", { value: (x.actions || [])[0] || "" }); const out = el("pre");
  box.append(el("h2", {}, x.id), el("p", { class: "muted" }, "states, initial, actions {verb: {from, to, message, requires}}, effects {state: [...]}, channel, listen, durability, repair {items}, debris, furniture"),
    spec, el("div", { class: "row" }, el("button", { class: "primary", onclick: () => api("/api/proto/set", { id: x.id, field: "mechanism", value: spec.value }).then(() => { toast("mechanism saved"); refreshBadge(); viewMechanisms(); }) }, "Save")),
    el("h3", {}, "Preview"), el("div", { class: "fields" }, el("label", {}, "from state"), state, el("label", {}, "action"), verb),
    el("button", { onclick: async () => {
      let sp; try { sp = JSON.parse(spec.value); } catch (e) { return toast("invalid JSON", true); }
      const r = await api("/api/mechanism/preview", { id: x.id, spec: sp, state: state.value, verb: verb.value });
      out.textContent = `${r.result}\n` + r.steps.map((s) => s.effect ? `${"  ".repeat(s.depth + 1)}effect ${JSON.stringify(s.effect)}` : `${"  ".repeat(s.depth || 0)}${s.object}: ${s.from ? s.from + " → " : "→ "}${s.to}${s.via ? " (signal " + s.via + ")" : ""}`).join("\n");
    } }, "Preview"), out);
}

// ---------------------------------------------------------------- environment manager
async function viewEnvironment() {
  const v = clear($("view"));
  const e = await get("/api/environment", { limit: 200 });
  v.append(el("h3", {}, "Calendars"), el("table", {}, ...e.calendars.map((c) => el("tr", {}, el("td", {}, c.id), el("td", {}, `${c.time} · ${c.date} · ${c.season || ""} · ${c.phase}`), el("td", {}, `×${c.time_scale}`),
    el("td", {}, S.me.admin ? el("button", { onclick: () => formModal(`Set time (${c.id})`, [["hour", ""], ["day", ""], ["month", ""]], (val) => api("/api/environment/time", { calendar: c.id, hour: val.hour || undefined, day: val.day || undefined, month: val.month || undefined }).then(viewEnvironment)) }, "Set time") : "")))));
  v.append(el("h3", {}, "Weather regions"), el("table", {}, ...e.weather.map((w) => el("tr", {}, el("td", {}, w.region), el("td", {}, w.state), el("td", {}, w.climate || ""),
    el("td", {}, S.me.admin ? el("select", { onchange: (ev) => api("/api/environment/weather", { region: w.region, state: ev.target.value }).then(viewEnvironment) }, el("option", {}, "change…"), ...e.weather_states.map((s) => el("option", {}, s))) : "")))));
  v.append(el("h3", {}, "Conditions"), el("div", { class: "toolbar" }, el("button", { onclick: () => formModal("Set condition", [["scope", S.area ? `area:${S.area}` : "room:"], ["name", ""], ["intensity", "50"], ["seconds", ""]],
    (val) => api("/api/environment/condition", { ...val, seconds: val.seconds || undefined }).then(viewEnvironment)) }, "+ Condition"), el("span", { class: "muted" }, `${e.conditions.total} active · simulation ${JSON.stringify(e.dynamics)} · ${e.regenerating} resource nodes regrowing`)),
  el("table", {}, ...e.conditions.items.map((c) => el("tr", {}, el("td", {}, c.scope), el("td", {}, c.name), el("td", {}, String(c.value)), el("td", {}, c.simulated ? "simulated" : ""),
    el("td", {}, el("button", { onclick: () => api("/api/environment/condition", { scope: c.scope, name: c.name, clear: true }).then(viewEnvironment) }, "clear"))))));
  v.append(el("h3", {}, "Condition types (simulation)"), el("div", {}, await recordPicker("condition_type", (id, where) => editRecord("condition_type", id, where), "global")),
    el("pre", {}, JSON.stringify(e.condition_types, null, 1)));
  v.append(el("h3", {}, "World events"), el("div", {}, await recordPicker("event", (id, where) => editRecord("event", id, where), "global")),
    el("table", {}, ...e.events.map((x) => el("tr", {}, el("td", {}, x.id), el("td", {}, x.schedule || ""), el("td", {}, x.action || ""), el("td", {}, `fired ${x.fired}`),
      el("td", {}, S.me.admin ? el("button", { onclick: () => api("/api/environment/event", { id: x.id }).then(() => toast("fired")) }, "Fire now") : "")))));
}
async function editRecord(type, id, where) {
  const rec = await get("/api/record", { type, id, where });
  const kind = recordKind(type);
  const name = rec.data && (rec.data.name || rec.data.title);
  showInspectorPanel();
  const box = inspector(kind, name || id, { state: where === "global" || where.startsWith("zone:") ? "draft" : (S.draft ? "draft" : "live"), sub: `${type} ${id} · ${where}`,
    actions: [el("button", { class: "ghost", title: "Duplicate this record", onclick: () => duplicateRecord(type, id, where, rec.data) }, "Duplicate")] });
  box.append(fieldsForm(rec.fields, (field, value) => api("/api/record/set", { type, id, where, field, value }).then(() => refreshBadge()), { scope: `record:${type}` }),
    UI.section("Actions", el("div", { class: "row" },
      el("button", { onclick: () => duplicateRecord(type, id, where, rec.data) }, "Duplicate…"),
      el("button", { class: "danger", onclick: async () => {
        if (!(await UI.confirm(`Delete ${type} ${id}?`, `It is removed from ${where === "global" || where.startsWith("zone:") ? "the geography draft" : `the draft of ${where}`}; nothing changes for players until that draft is published.`, { danger: true, confirm: "Delete" }))) return;
        await api("/api/record/delete", { type, id, where }); inspectorEmpty(); showTab(S.tab);
      } }, "Delete…")), { id: "record:actions", open: false }));
}
// A copy under a new id, in the same place; the server checks it like any new record.
function duplicateRecord(type, id, where, data) {
  formModal(`Duplicate ${type} ${id}`, [["id", `${id}_copy`], ["where", where]], async (v) => {
    await api("/api/record/create", { type, id: v.id, where: v.where, data });
    toast(`${type} ${v.id} created`); refreshBadge(); editRecord(type, v.id, v.where);
  }, { submit: "Duplicate", help: "Every field is copied; change what differs afterwards." });
}

// ---------------------------------------------------------------- triggers, timers and conditions
// Definitions are records (drafts, publishing and permissions as for any
// other); here one sees them at work, tries them out and switches them.
const ago = (t) => { if (!t) return "never"; const s = Math.max(0, Math.round(Date.now() / 1000 - t)); return s < 60 ? `${s} s ago` : s < 3600 ? `${Math.round(s / 60)} min ago` : s < 86400 ? `${Math.round(s / 3600)} h ago` : `${Math.round(s / 86400)} d ago`; };
const inTime = (s) => (s === undefined || s === null ? "" : s < 60 ? `in ${s} s` : s < 3600 ? `in ${Math.round(s / 60)} min` : `in ${Math.round(s / 360) / 10} h`);
async function viewTriggers() {
  const v = clear($("view"));
  const [list, timers, watch] = await Promise.all([get("/api/triggers", { limit: 500 }), get("/api/timers", { limit: 500 }), get("/api/trigger/trace")]);
  const open = (r) => (r.record ? editRecord("trigger", r.record.id, r.record.where) : inspectTrigger(r));
  v.append(el("p", { class: "muted" }, "When something happens on or near a thing, and a condition holds, these do what they are told. Content packs bring their own; yours are records in an area, a zone or the whole world."),
    el("div", { class: "toolbar" },
      el("button", { class: "primary", onclick: () => newRecordDialog("trigger", [], (id, where) => editRecord("trigger", id, where)) }, "+ New trigger"),
      el("button", { onclick: () => newRecordDialog("timer", [], (id, where) => editRecord("timer", id, where)) }, "+ New timer"),
      el("button", { onclick: () => newRecordDialog("condition", [], (id, where) => editRecord("condition", id, where)) }, "+ New named condition"),
      el("button", { onclick: conditionDialog }, "Try a condition"), el("button", { onclick: wordsDialog }, "Events, actions and conditions")),
    UI.section("Triggers", UI.table([{ key: "id", label: "Id" }, { key: "on", label: "When" }, { key: "target", label: "On" }, { key: "order", label: "Order" },
      { key: "state", label: "State", render: (r) => el("span", { class: r.state === "on" ? "good" : "error", title: r.error || r.off_by || "" }, r.state) },
      { key: "ran", label: "Ran" }, { key: "refused", label: "Refused" }, { key: "errors", label: "Errors" }, { key: "last", label: "Last", render: (r) => ago(r.last) }],
    { id: "triggers", rows: list.items, onOpen: inspectTrigger, searchPlaceholder: "Search triggers", empty: "No triggers in your areas yet.",
      filters: [{ key: "state", label: "State", options: [["on", "on"], ["off", "off"], ["broken", "broken"]] }],
      actions: (r) => [{ label: "See it at work", run: () => inspectTrigger(r) }, ...(r.record ? [{ label: "Edit", run: () => open(r) }] : []),
        { label: r.state === "on" ? "Switch off" : "Switch on", run: () => api("/api/trigger/switch", { id: r.id, on: r.state !== "on" }).then(viewTriggers) }] }), { id: "triggers:list" }),
    UI.section("Timers", UI.table([{ key: "id", label: "Id" }, { key: "target", label: "On" }, { key: "every", label: "When", sort: (r) => r.seconds, render: (r) => `${r.repeats ? "every" : "once after"} ${r.seconds} s` },
      { key: "count", label: "Running on", render: (r) => String(r.on.length ? `${r.count} (${r.on.filter((e) => e.held !== undefined).length} held)` : r.error ? "broken" : "nothing") },
      { key: "next", label: "Next", sort: (r) => Math.min(...r.on.map((e) => (e.in === undefined ? 1e12 : e.in))), render: (r) => { const t = r.on.map((e) => e.in).filter((x) => x !== undefined); return t.length ? inTime(Math.min(...t)) : ""; } },
      { key: "downtime", label: "After downtime" }],
    { id: "timers", rows: timers.items, onOpen: inspectTimer, searchPlaceholder: "Search timers", empty: "No timers in your areas yet." }), { id: "triggers:timers" }),
    UI.section("Watching", watchBox(watch), { id: "triggers:watch", open: watch.watching }));
}
function inspectTrigger(r) {
  showInspectorPanel();
  const box = inspector("record", r.name || r.id, { state: r.state, sub: `${r.on} · ${r.target} · ${r.where}` });
  const out = el("pre", { class: "preview" });
  const who = el("input", { placeholder: "a player in the game (admins)", "aria-label": "As whom" });
  box.append(r.error ? el("p", { class: "error" }, r.error) : el("p", { class: "muted" }, `Ran ${r.ran}, refused ${r.refused}, skipped ${r.skipped}, errors ${r.errors}; last ${ago(r.last)}${r.last ? `, ${r.ms} ms (most ${r.most_ms})` : ""}. Owner: ${r.owner}.`),
    r.last_error ? el("p", { class: "error" }, `${r.last_error.text} (incident ${r.last_error.incident})`) : "",
    el("div", { class: "row" }, r.record ? el("button", { class: "primary", onclick: () => editRecord("trigger", r.record.id, r.record.where) }, "Edit") : el("span", { class: "muted" }, "From a content pack; a record of the same id replaces it."),
      el("button", { onclick: () => api("/api/trigger/switch", { id: r.id, on: r.state !== "on" }).then((x) => { toast(`${r.id} is ${x.state}`); viewTriggers(); inspectTrigger(x); }) }, r.state === "on" ? "Switch off" : "Switch on"),
      el("button", { onclick: () => api("/api/trigger/trace", { trigger: r.id }).then(() => { toast(`Watching ${r.id} for 10 minutes`); viewTriggers(); }) }, "Watch"),
      el("button", { class: "ghost", onclick: async () => { if (await UI.confirm(`Forget how often ${r.id} has run?`, "Limits and cooldowns begin anew, for everyone.", { confirm: "Forget" })) { const x = await api("/api/trigger/reset", { id: r.id }); toast(`${x.forgotten} forgotten`); } } }, "Reset limits")),
    UI.section("What would happen", el("div", {}, el("div", { class: "row" }, who, el("button", { onclick: async () => { const x = await api("/api/trigger/preview", { id: r.id, player: who.value.trim() || undefined }); out.textContent = x.lines.join("\n"); } }, "Preview")), el("p", { class: "muted" }, "Nothing is changed, and nobody is told."), out), { id: "trigger:preview" }));
}
function inspectTimer(r) {
  showInspectorPanel();
  const box = inspector("record", r.name || r.id, { state: r.error ? "broken" : "live", sub: `${r.target || "whatever starts it"} · ${r.where}` });
  const act = (verb, owner) => api("/api/timer/run", { id: r.id, verb, owner }).then((x) => { toast(x.done ? `${r.id}: ${verb}` : `${r.id} is not running there`); viewTriggers(); });
  box.append(r.error ? el("p", { class: "error" }, r.error) : "", el("div", { class: "row" }, r.record ? el("button", { class: "primary", onclick: () => editRecord("timer", r.record.id, r.record.where) }, "Edit") : el("span", { class: "muted" }, "From a content pack."),
    r.target ? el("button", { onclick: () => act("start") }, "Start now") : ""),
  el("table", {}, el("tr", {}, ...["on", "next", "ran", ""].map((h) => el("th", {}, h))), ...r.on.map((e) => el("tr", {}, el("td", {}, e.owner), el("td", {}, e.ended ? "ended" : e.held !== undefined ? `held, ${e.held} s left` : inTime(e.in)), el("td", {}, String(e.ran)),
    el("td", {}, e.ended ? "" : el("button", { onclick: () => act(e.held !== undefined ? "resume" : "pause", e.owner) }, e.held !== undefined ? "Go on" : "Hold"), e.ended ? "" : el("button", { class: "danger", onclick: () => act("stop", e.owner) }, "End"))))));
}
function watchBox(w) {
  const what = el("select", { "aria-label": "What to watch" }, ...[["event", "an event"], ["room", "a room"], ...(S.me.admin ? [["player", "a player"], ["all", "everything"]] : [])].map(([k, l]) => el("option", { value: k }, l)));
  const which = el("input", { placeholder: "after_enter, town:gate, ...", "aria-label": "Which" });
  return el("div", {}, el("p", { class: "muted" }, w.watching ? `Watching ${w.what} for another ${Math.ceil(w.left / 60)} min.${w.dropped ? ` ${w.dropped} older lines are gone.` : ""}` : "Nobody's words are ever shown: only which trigger looked at what, and why it did or did not run. It ends by itself."),
    el("div", { class: "row" }, what, which, el("button", { onclick: () => api("/api/trigger/trace", { [what.value]: what.value === "all" ? true : which.value.trim() }).then(viewTriggers) }, "Watch for 10 minutes"),
      w.watching ? el("button", { onclick: viewTriggers }, "Refresh") : "", w.watching ? el("button", { onclick: () => api("/api/trigger/trace", { stop: true }).then(viewTriggers) }, "Stop") : ""),
    el("pre", {}, w.lines.slice(-100).map((l) => `${new Date(l.at * 1000).toLocaleTimeString()} ${l.text}`).join("\n")));
}
function conditionDialog() {
  const text = el("textarea", { "aria-label": "Condition", placeholder: "item:town:card and skill:hacking>=40 or faction:guild>=200" });
  const who = el("input", { placeholder: "a player in the game (admins)", "aria-label": "For whom" }); const out = el("pre", { class: "preview" });
  const draw = (n, d = 0) => [`${"  ".repeat(d)}${n.error ? "error" : n.met ? "yes" : "no "} ${n.op === "and" ? "all of these:" : n.op === "or" ? "any of these:" : n.op === "not" ? "not:" : n.text + (n.need || n.error ? ` (${n.error || n.need})` : "")}`, ...(n.parts || []).flatMap((x) => draw(x, d + 1))];
  UI.openModal([el("h2", {}, "Try a condition"), el("p", { class: "muted" }, "and, or, not and brackets; 'and' binds before 'or'."), text, who, out,
    el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Close"), el("button", { class: "primary", onclick: async () => {
      try { const r = await api("/api/condition/preview", { when: text.value, player: who.value.trim() || undefined }); out.textContent = [r.text, ...(r.parts ? draw(r.parts) : ["It reads well. Name a player to see whether it holds."]), ...(r.told ? [`A player would read: ${r.told}`] : [])].join("\n"); } catch (e) { out.textContent = e.message; }
    } }, "Try"))], { label: "Try a condition" });
}
async function wordsDialog() {
  const w = await get("/api/trigger/words");
  const rows = (l) => el("table", {}, ...l.map(([a, b]) => el("tr", {}, el("td", {}, a), el("td", {}, b))));
  UI.openModal([el("h2", {}, "Events, actions and conditions"), UI.section("Events", rows(w.events.map((e) => [e.id, `${e.help}${e.match.length ? ` (match: ${e.match.join(", ")})` : ""}${e.before ? "; may still be refused" : ""}`])), { id: "words:events" }),
    UI.section("Actions", rows(w.actions.map((a) => [a.usage, a.help])), { id: "words:actions" }), UI.section("Conditions", rows(w.conditions.map((c) => [c.usage, `${c.help}${c.quiet ? " (players are not told)" : ""}`])), { id: "words:conditions" }),
    el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Close"))], { label: "Events, actions and conditions" });
}

// ---------------------------------------------------------------- diagnostics, and content as a file (administrators)
async function viewDiagnostics() {
  const v = clear($("view"));
  if (!S.me || !S.me.admin) { v.append(el("p", { class: "muted" }, "Diagnostics are for administrators.")); return; }
  const [d, conns] = await Promise.all([get("/api/diagnostics"), get("/api/diagnostics/connections", { limit: 200 })]);
  const show = (x) => (x && typeof x === "object" ? (Array.isArray(x) ? x.join(", ") || "none" : Object.entries(x).slice(0, 14).map(([k, y]) => `${k} ${y && typeof y === "object" ? Object.keys(y).length : y}`).join(", ")) : String(x));
  const facts = (h) => el("table", {}, ...Object.entries(h).map(([k, x]) => el("tr", {}, el("td", {}, k.replace(/_/g, " ")), el("td", {}, show(x)))));
  const out = el("div", { "aria-live": "polite" });
  const from = el("select", { "aria-label": "Since" }, ...d.snapshots.map((s) => el("option", { value: s.name }, `${s.name} (${ago(s.at)})`)));
  v.append(el("div", { class: "toolbar" }, el("button", { onclick: () => api("/api/diagnostics/snapshot", {}).then((r) => { toast(`Kept as ${r.name}`); viewDiagnostics(); }) }, "Keep these numbers"),
    d.snapshots.length ? from : "", d.snapshots.length ? el("button", { onclick: async () => { const r = await get("/api/diagnostics/compare", { from: from.value }); clear(out).append(el("h3", {}, `Since ${from.value} (${r.seconds} s)`), r.rows.length ? el("table", {}, el("tr", {}, ...["what", "before", "now", "change"].map((h) => el("th", {}, h))), ...r.rows.slice(0, 60).map((x) => el("tr", {}, ...x.map((c, i) => el("td", {}, i === 3 && c > 0 ? `+${c}` : String(c)))))) : el("p", {}, "Nothing has changed.")); } }, "What has changed since") : "",
    el("button", { class: "danger", onclick: async () => {
      if (!(await UI.confirm("Look for what should be gone?", "This looks at every object in memory and holds the game up for a moment, for everyone.", { confirm: "Look" }))) return;
      const r = await api("/api/diagnostics/leaks", {}); clear(out).append(el("h3", {}, `Still in memory (${r.took_ms} ms)`), r.found.length ? el("table", {}, ...r.found.map((f) => el("tr", {}, el("td", {}, String(f.count)), el("td", {}, f.what), el("td", {}, f.names.join(", ")), el("td", {}, f.note || "")))) : el("p", {}, "Nothing that should be gone."), facts(r.objects));
    } }, "Look for leaks")), out);
  for (const [k, label] of [["memory", "Memory"], ["garbage", "Garbage collection"], ["entities", "Entities"], ["activity", "Going on"], ["tasks", "Waiting tasks"], ["listeners", "Event listeners"], ["packs", "Content packs"], ["saving", "Saving"], ["network", "Network"]]) v.append(UI.section(label, facts(d[k]), { id: `diag:${k}`, open: ["memory", "entities", "network"].includes(k) }));
  v.append(UI.section("Longest lists the engine keeps", facts(Object.fromEntries(d.tables)), { id: "diag:tables", open: false }),
    UI.section("Connections", UI.table([{ key: "id", label: "Id" }, { key: "who", label: "Who" }, { key: "client", label: "Client" }, { key: "transport", label: "Over" }, { key: "state", label: "State" }, { key: "size", label: "Size" }, { key: "gmcp", label: "GMCP", render: (r) => (r.gmcp ? String(r.gmcp_packages) : "no") },
      { key: "waiting", label: "Waiting", sort: (r) => r.traffic.waiting, render: (r) => `${r.traffic.waiting} B` }, { key: "trouble", label: "Trouble", sort: (r) => Object.values(r.trouble).reduce((a, b) => a + b, 0), render: (r) => show(r.trouble) }],
    { id: "connections", rows: conns.items, empty: "Nobody is connected.", onOpen: (r) => { showInspectorPanel(); inspector("record", `Connection ${r.id}`, { state: r.state, sub: r.who || "" }).append(facts(r)); } }), { id: "diag:connections", open: false }));
}
async function viewFiles() {
  const v = clear($("view"));
  if (!S.me || !S.me.admin) { v.append(el("p", { class: "muted" }, "Exporting and importing content is for administrators.")); return; }
  const what = el("input", { value: S.area ? `area:${S.area}` : "", placeholder: "area:town zone:hills records:faction", "aria-label": "What to export", style: "width:22em" });
  const parts = el("input", { placeholder: "everything, or: rooms, npcs, items, quest, trigger...", "aria-label": "Only these parts", style: "width:22em" });
  const format = el("select", { "aria-label": "Format" }, el("option", { value: "json" }, "JSON"), el("option", { value: "yaml" }, "YAML"));
  const save = (name, text) => { const a = el("a", { download: name, href: URL.createObjectURL(new Blob([text], { type: "text/plain" })) }); document.body.append(a); a.click(); a.remove(); };
  const text = el("textarea", { "aria-label": "Content file", placeholder: "Paste an exported file here, or choose one" }); if (text.style) text.style.minHeight = "12em";
  const file = el("input", { type: "file", accept: ".json,.yml,.yaml", "aria-label": "Choose a file", onchange: async () => { if (file.files[0]) text.value = await file.files[0].text(); } });
  const mode = el("select", { "aria-label": "What differs" }, el("option", { value: "new" }, "refuse if anything differs"), el("option", { value: "skip" }, "leave what differs as it is"), el("option", { value: "replace" }, "take the file's version"));
  const as = el("input", { placeholder: "area key: keep", "aria-label": "Bring it in under another area key" });
  const out = el("div", { "aria-live": "polite" });
  const asked = () => { const names = {}; if (as.value.trim()) { const m = text.value.match(/"?key"?:\s*"?([a-z0-9_]+)/); if (m) names[m[1]] = as.value.trim(); } return { text: text.value, mode: mode.value, rename: names }; };
  const look = async () => {
    const p = await api("/api/import/plan", asked());
    clear(out).append(el("p", {}, `${p.new} new, ${p.same} the same, ${p.differs} different.`), ...p.errors.slice(0, 20).map((e) => el("p", { class: "error" }, e)), ...p.warnings.slice(0, 20).map((w) => el("p", { class: "muted" }, w)),
      el("table", {}, ...p.changes.slice(0, 200).map((c) => el("tr", {}, el("td", {}, c.state === "new" ? "+" : "~"), el("td", {}, `${c.what} ${c.id}`), el("td", {}, c.detail || "")))),
      p.ok ? el("button", { class: "primary", onclick: async () => {
        if (!(await UI.confirm("Bring this into the game?", "All of it or nothing. Each area keeps a revision of how it was.", { confirm: "Import" }))) return;
        const r = await api("/api/import/apply", asked()); toast(`In the game: ${r.new} new, ${r.replaced} replaced`); clear(out); loadTree();
      } }, "Import") : el("p", { class: "muted" }, p.errors.length ? "It cannot be brought in as it is." : "Choose what to do with what differs."));
  };
  v.append(UI.section("Export", el("div", {}, el("p", { class: "muted" }, "Areas, zones and records as one file. Accounts, characters, who builds or owns what and what players built are never in it."), el("div", { class: "row" }, what, parts, format, el("button", { class: "primary", onclick: async () => { const r = await get("/api/export", { what: what.value, parts: parts.value, format: format.value }); save(r.name, r.text); toast(`${r.name} written`); } }, "Export"))), { id: "files:export" }),
    UI.section("Import", el("div", {}, file, text, el("div", { class: "row" }, el("label", {}, "If something differs", mode), el("label", {}, "As", as), el("button", { class: "primary", onclick: () => look().catch((e) => { clear(out).append(el("p", { class: "error" }, e.message)); }) }, "See what it would change")), out), { id: "files:import" }));
}

// ---------------------------------------------------------------- statistics designer
// Definitions are global records (statistic, stat_category, rank_ladder, stat_modifier,
// stacking_policy, stat_policy): edits go to the geography draft and are reviewed,
// published and rolled back with it (Drafts → Geography draft).
const STAT_RECORD = { statistic: "statistics", stat_category: "categories", rank_ladder: "ladders",
  stat_modifier: "modifiers", stacking_policy: "stacking" };
async function viewStatistics() {
  const v = clear($("view"));
  S.statsView = S.statsView || "definitions";
  v.append(el("div", { class: "toolbar" }, ...[["definitions", "Definitions"], ["preview", "Calculation preview"], ["inspector", "Live inspector"]].map(([id, label]) =>
    el("button", { class: "tool" + (S.statsView === id ? " active" : ""), onclick: () => { S.statsView = id; showTab("statistics"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/stats/defs");
  S.statDefs = d;
  if (!d.pack_enabled) body.append(el("p", { class: "warn" }, "No content pack enables the statistics library (add \"rpg\", or a pack of your own, to game.content_packs). Records made here have no effect until one does."));
  ({ definitions: statDefinitions, preview: statPreview, inspector: statInspector })[S.statsView](body, d);
}
// Opens (creating if needed) the record that overrides or adds a definition, in the geography draft.
async function statRecord(type, id, data) {
  try { await api(`/api/record?${q({ type, id, where: "global" })}`, undefined, { quiet: true }); }
  catch (e) { if (e.status !== 404) return; await api("/api/record/create", data ? { type, id, where: "global", data } : { type, id, where: "global" }); }
  type === "rank_ladder" ? editLadder(id) : editRecord(type, id, "global");
  refreshBadge();
}
function statDefinitions(body, d) {
  const defs = d.draft || d.live;
  const origin = (o) => el("span", { class: "chip", title: "where this definition comes from" }, o || "?");
  body.append(el("p", { class: "muted" }, `${d.enabled ? "Enabled" : "Not enabled"} · definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  const add = (type, label) => d.can_edit ? el("button", { onclick: () => formModal(`New ${label}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, `+ ${label}`) : "";
  const edit = (type, id) => d.can_edit ? el("button", { onclick: () => statRecord(type, id) }, "Edit") : "";
  const cats = Object.fromEntries(defs.categories.map((c) => [c.id, c.name]));
  body.append(el("h3", {}, "Statistics"), el("div", { class: "toolbar" }, add("statistic", "statistic")),
    el("table", {}, el("tr", {}, ...["", "name", "category", "start", "range", "ranks", "decimals", "origin", ""].map((h) => el("th", {}, h))),
      ...defs.statistics.filter((st) => st.scope !== "skill").map((st) => el("tr", { title: st.description }, el("td", {}, st.abbrev), el("td", {}, `${st.name} `, el("span", { class: "muted" }, st.id)),
        el("td", {}, cats[st.category] || st.category || "-"), el("td", {}, String(st.start)), el("td", {}, `${st.min}..${st.max}`),
        el("td", {}, st.ranks || "-"), el("td", {}, st.decimals == null ? "policy" : String(st.decimals)), el("td", {}, origin(st.origin)), el("td", {}, edit("statistic", st.id))))));
  body.append(el("h3", {}, "Categories"), el("div", { class: "toolbar" }, add("stat_category", "category")),
    el("table", {}, ...defs.categories.map((c) => el("tr", { title: c.description }, el("td", {}, c.name), el("td", { class: "muted" }, c.id),
      el("td", {}, defs.statistics.filter((st) => st.category === c.id).map((st) => st.abbrev).join(" ")), el("td", {}, origin(c.origin)), el("td", {}, edit("stat_category", c.id))))));
  body.append(el("h3", {}, "Rank ladders"), el("div", { class: "toolbar" }, add("rank_ladder", "rank ladder")));
  for (const l of defs.ladders) {
    const steps = l.kind === "levels" ? `${l.label.replace("%d", "1")} at ${l.start}, one every ${l.step}, up to ${l.label.replace("%d", l.max_level)}` : "";
    body.append(el("div", { class: "row" }, el("strong", {}, `${l.name} `), el("span", { class: "muted" }, l.id), origin(l.origin), edit("rank_ladder", l.id)),
      l.kind === "levels" ? el("p", {}, steps) : el("div", { class: "ladder" }, ...l.ranks.map(([n, t]) => el("span", { class: "chip", title: `from ${t}` }, `${n} ≥${t}`))));
  }
  body.append(el("h3", {}, "Modifier definitions"), el("div", { class: "toolbar" }, add("stat_modifier", "modifier definition")),
    defs.modifiers.length ? el("table", {}, el("tr", {}, ...["id", "statistic", "operation", "category", "stacking", "duration", "persistence", ""].map((h) => el("th", {}, h))),
      ...defs.modifiers.map((m) => el("tr", { title: m.description }, el("td", {}, m.id), el("td", {}, m.stat), el("td", {}, `${m.op} ${m.value}`),
        el("td", {}, m.category), el("td", {}, m.stacking), el("td", {}, m.duration == null ? "permanent" : `${m.duration}s`), el("td", {}, m.persistence), el("td", {}, edit("stat_modifier", m.id))))) : el("p", { class: "muted" }, "None."));
  body.append(el("h3", {}, "Stacking policies"), el("div", { class: "toolbar" }, add("stacking_policy", "stacking policy")),
    el("table", {}, ...defs.stacking.map((sp) => el("tr", {}, el("td", {}, sp.id), el("td", {}, `${sp.mode}${sp.max_stacks ? ` (max ${sp.max_stacks})` : ""}`), el("td", {}, `per ${sp.group_by}`), el("td", {}, origin(sp.origin)),
      el("td", {}, sp.origin === "engine" ? "" : edit("stacking_policy", sp.id))))));
  const pol = defs.policy;
  body.append(el("h3", {}, "Calculation"), el("p", {}, `natural = base + progression → ${pol.order.join(" → ")} (percent: ${pol.percent_mode}) → clamp → ${pol.rounding} to ${pol.decimals} decimals`),
    d.can_edit ? el("button", { onclick: () => statRecord("stat_policy", "default") }, "Edit calculation policy") : "");
}
// Skills (1.0.0, docs/SKILLS.md#studio): statistic records with a "skill"
// field, and skill_technique, skill_trainer and skill_policy records, all in
// the geography draft like every statistics record (validated, cycles
// included, then published by admins). Shown as a tree, with a progression
// preview for one skill.
async function viewSkills() {
  const v = clear($("view"));
  const d = await get("/api/skills/defs");
  S.skillDefs = d;
  const defs = d.draft || d.live;
  v.append(el("p", { class: "muted" }, `${d.enabled ? "Enabled" : "No skills in force"} · ${defs.skills.length} skills, ${defs.techniques.length} techniques, ${defs.trainers.length} trainers` +
    (d.draft ? " · showing the geography draft" : " · live (edits start a geography draft)") + (d.can_edit ? "" : " · read-only (admins edit)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) v.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  const add = (type, label, data) => d.can_edit ? el("button", { onclick: () => formModal(`New ${label}`, [["id", ""]], (val) => statRecord(type, val.id.trim(), data)) }, `+ ${label}`) : "";
  const edit = (type, id) => d.can_edit ? el("button", { onclick: () => statRecord(type, id) }, "Edit") : "";
  v.append(el("div", { class: "toolbar" }, add("statistic", "skill", { scope: "skill", skill: {} }), add("stat_category", "skill category", { skill: true }),
    add("skill_technique", "technique"), add("skill_trainer", "trainer"), d.can_edit ? el("button", { onclick: () => statRecord("skill_policy", "default") }, "Skill policy") : ""));
  const by = Object.fromEntries(defs.skills.map((s) => [s.id, s]));
  let tree = null;
  const line = (s, depth) => {
    const k = s.skill || {};
    tree.append(el("div", { class: "row", style: `padding-left:${depth * 1.2}em` },
      el("a", { href: "#", onclick: (e) => { e.preventDefault(); skillPreview(s.id); } }, s.name), " ",
      el("span", { class: "muted" }, s.id), k.specialization ? el("span", { class: "chip" }, "specialization") : "",
      Object.keys(k.prereqs || {}).length ? el("span", { class: "muted" }, ` needs ${Object.entries(k.prereqs).map(([a, b]) => `${a} ${b}`).join(", ")}`) : "",
      edit("statistic", s.id)));
    (s.children || []).forEach((c) => by[c] && line(by[c], depth + 1));
  };
  for (const c of defs.categories) {
    tree = el("div", { class: "skill-tree" });
    defs.roots.filter((r) => by[r] && by[r].category === c.id).forEach((r) => line(by[r], 0));
    v.append(el("h3", {}, c.name), tree);
  }
  v.append(el("h3", {}, "Techniques"), el("table", {}, el("tr", {}, ...["name", "kind", "needs", "mode", "action", ""].map((h) => el("th", {}, h))),
    ...defs.techniques.map((t) => el("tr", {}, el("td", {}, t.name), el("td", {}, t.kind),
      el("td", {}, [Object.entries(t.skills || {}).map(([a, b]) => `${a} ${b}`).join(" + "), (t.any_skills || []).map((alt) => Object.entries(alt).map(([a, b]) => `${a} ${b}`).join(" + ")).join(" or ")].filter(Boolean).join("; ")),
      el("td", {}, t.mode), el("td", {}, t.action || "-"), el("td", {}, edit("skill_technique", t.id))))));
  v.append(el("h3", {}, "Trainers"), el("table", {}, el("tr", {}, ...["name", "NPCs", "teaches", ""].map((h) => el("th", {}, h))),
    ...defs.trainers.map((t) => el("tr", {}, el("td", {}, t.name), el("td", {}, (t.npcs || []).join(", ")),
      el("td", {}, [...Object.entries(t.skills || {}).map(([s, x]) => `${s}${x.max ? ` to ${x.max}` : ""}`), ...(t.techniques || [])].join(", ")), el("td", {}, edit("skill_trainer", t.id))))));
  v.append(el("div", { id: "skill-preview" }));
}
async function skillPreview(id) {
  const box = $("skill-preview");
  const p = await api("/api/skills/preview", { skill: id, draft: !!(S.skillDefs && S.skillDefs.draft) }, { quiet: true });
  clear(box).append(el("h3", {}, `${p.skill.name}: progression`),
    el("p", { class: "muted" }, `${p.ancestors.length ? `branch of ${p.ancestors.join(" ← ")} · ` : ""}cap ${p.cap} · experience ×${p.experience_factor} (no statistics)` +
      ` · learned through ${(p.needs.methods || []).join(", ")}`),
    el("table", {}, el("tr", {}, ...["rank", "at", "experience", "opens"].map((h) => el("th", {}, h))),
      ...p.steps.map((s) => el("tr", {}, el("td", {}, `${s.index} ${s.rank}`), el("td", {}, String(s.at)), el("td", {}, s.experience == null ? "-" : String(s.experience)),
        el("td", {}, [...s.techniques.map((t) => `${t.name} (${t.mode}${t.combination ? ", combination" : ""})`), ...s.passives.map((x) => x.name || "passive"),
          ...s.milestones.map((x) => x.name || "milestone"), ...s.specializations.map((x) => `specialization ${x}`)].join(", ") || "-")))),
    p.trainers.length ? el("p", {}, `Taught by: ${p.trainers.map((t) => t.name).join(", ")}`) : "");
}
async function editLadder(id) {
  const rec = await get("/api/record", { type: "rank_ladder", id, where: "global" });
  const box = inspectorLegacy("ladder");
  const live = (S.statDefs.draft || S.statDefs.live).ladders.find((l) => l.id === id);
  let rows = Object.entries(rec.data.thresholds || {});
  if (!rows.length && live && live.ranks) rows = live.ranks.map(([n, t]) => [n, t]);
  const table = el("table");
  const draw = () => {
    clear(table).append(el("tr", {}, el("th", {}, "rank"), el("th", {}, "from value"), el("th", {})));
    rows.forEach((r, i) => {
      const name = el("input", { value: r[0] }), at = el("input", { value: String(r[1]) });
      name.addEventListener("change", () => { r[0] = name.value.trim(); });
      at.addEventListener("change", () => { r[1] = Number(at.value); });
      table.append(el("tr", {}, el("td", {}, name), el("td", {}, at), el("td", {}, el("button", { onclick: () => { rows.splice(i, 1); draw(); } }, "remove"))));
    });
  };
  draw();
  box.append(el("h2", {}, `Rank ladder ${id}`), el("p", { class: "muted" }, "Ranks name ranges of values; the numbers stay authoritative. Kind \"levels\" uses start/step/max_level/label instead."),
    fieldsForm(rec.fields.filter((f) => f.name !== "thresholds"), (field, value) => api("/api/record/set", { type: "rank_ladder", id, where: "global", field, value }).then(() => refreshBadge())),
    el("h3", {}, "Thresholds"), table,
    el("div", { class: "row" }, el("button", { onclick: () => { rows.push(["", rows.length ? rows[rows.length - 1][1] + 10 : 0]); draw(); } }, "+ rank"),
      el("button", { class: "primary", onclick: async () => {
        const thresholds = Object.fromEntries(rows.filter((r) => r[0]).sort((a, b) => a[1] - b[1]));
        await api("/api/record/set", { type: "rank_ladder", id, where: "global", field: "thresholds", value: JSON.stringify(thresholds) });
        toast("ladder saved to the geography draft"); refreshBadge(); showTab("statistics");
      } }, "Save thresholds")),
    el("button", { class: "danger", onclick: () => confirm(`Delete the record for ${id}? (a content pack's ladder of that id stays)`) && api("/api/record/delete", { type: "rank_ladder", id, where: "global" }).then(() => showTab("statistics")) }, "Delete record"));
}
function statPreview(body, d) {
  const defs = d.draft || d.live;
  const stat = el("select", {}, ...defs.statistics.map((st) => el("option", { value: st.id }, `${st.abbrev} ${st.name}`)));
  const natural = el("input", { value: "" , placeholder: "natural (base) value" }), progression = el("input", { value: "0" });
  const entity = el("input", { value: S.statsEntity || "", placeholder: "or an NPC id / player name" });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft });
  const mods = [{ op: "add", value: 10, priority: 0, stacking: "stack", category: "temporary", source: "preview" }];
  const table = el("table"), out = el("div");
  const draw = () => {
    clear(table).append(el("tr", {}, ...["operation", "value", "priority", "stacking", "category", "source", ""].map((h) => el("th", {}, h))));
    mods.forEach((m, i) => {
      const op = el("select", {}, ...d.ops.map((o) => el("option", { value: o }, o))); op.value = m.op;
      const st = el("select", {}, ...defs.stacking.map((x) => el("option", { value: x.id }, x.id))); st.value = m.stacking;
      const cat = el("input", { value: m.category }), src = el("input", { value: m.source });
      const val = el("input", { value: String(m.value) }), pri = el("input", { value: String(m.priority) });
      op.addEventListener("change", () => { m.op = op.value; }); st.addEventListener("change", () => { m.stacking = st.value; });
      val.addEventListener("change", () => { m.value = val.value; }); pri.addEventListener("change", () => { m.priority = pri.value; });
      cat.addEventListener("change", () => { m.category = cat.value; }); src.addEventListener("change", () => { m.source = src.value; });
      table.append(el("tr", {}, el("td", {}, op), el("td", {}, val), el("td", {}, pri), el("td", {}, st), el("td", {}, cat), el("td", {}, src),
        el("td", {}, el("button", { onclick: () => { mods.splice(i, 1); draw(); } }, "remove"))));
    });
  };
  const run = async () => {
    const req = { stat: stat.value, modifiers: mods.map((m, i) => ({ ...m, id: `preview${i + 1}` })), draft: useDraft.checked };
    if (natural.value.trim() !== "") { req.natural = natural.value; req.progression = progression.value; }
    if (entity.value.trim()) req.entity = entity.value.trim();
    const r = await api("/api/stats/preview", req);
    clear(out).append(el("p", {}, el("strong", {}, `natural ${r.natural}${r.natural_rank ? ` (${r.natural_rank})` : ""} → effective ${r.effective}${r.effective_rank ? ` (${r.effective_rank})` : ""}`)),
      el("table", {}, ...r.trace.map((t) => el("tr", {}, el("td", {}, t.step), el("td", {}, t.modifiers ? t.modifiers.join(", ") : (t.ignored ? `not counted: ${t.ignored.join(", ")}` : "")),
        el("td", {}, t.to !== undefined ? `${t.from} → ${t.to}` : String(t.value ?? ""))))));
  };
  draw();
  body.append(el("p", { class: "muted" }, "Nothing here changes the world. Modifiers are combined by their stacking policies, then applied operation by operation in the policy's order."),
    el("div", { class: "fields" }, el("label", {}, "statistic"), stat, el("label", {}, "natural"), natural, el("label", {}, "progression"), progression,
      el("label", {}, "entity"), entity, el("label", {}, "draft definitions"), useDraft),
    el("h3", {}, "Modifiers"), table, el("div", { class: "row" }, el("button", { onclick: () => { mods.push({ op: "percent", value: 10, priority: 0, stacking: "stack", category: "temporary", source: "preview" }); draw(); } }, "+ modifier"),
      el("button", { class: "primary", onclick: run }, "Calculate")), out);
}
function statInspector(body, d) {
  const who = el("input", { value: S.statsEntity || "", placeholder: "NPC id (n-…) or online player name" });
  const out = el("div");
  const load = async () => {
    S.statsEntity = who.value.trim();
    if (!S.statsEntity) return;
    const r = await get("/api/stats/entity", { id: S.statsEntity });
    clear(out).append(el("h3", {}, `${r.name} `, el("span", { class: "muted" }, `${r.kind} ${r.id}${r.proto ? ` · ${r.proto}` : ""}`)));
    const change = (changes) => api("/api/stats/entity", { id: S.statsEntity, changes }).then(load);
    if (!r.has_stats) {
      out.append(el("p", {}, "No statistics."), el("button", { onclick: () => change([{ op: "reset", what: "base" }]) }, "Give statistics (defaults)"));
      return;
    }
    const t = el("table", {}, el("tr", {}, ...["", "base", "progression", "natural", "modifiers", "effective", ""].map((h) => el("th", {}, h))));
    for (const st of r.stats) {
      const base = el("input", { value: String(st.base), title: st.base_overridden ? "set on this entity" : "from the prototype or the definition" });
      base.addEventListener("change", () => change([{ op: "base", stat: st.id, value: base.value }]));
      const prog = el("input", { value: String(st.progression) });
      prog.addEventListener("change", () => change([{ op: "set_progression", stat: st.id, value: prog.value }]));
      const mods = el("div", {}, ...st.modifiers.map((m) => el("div", { class: "chip", title: `${m.id} · ${m.category} · ${m.stacking}${m.priority ? ` · priority ${m.priority}` : ""}` },
        `${m.op} ${m.value} from ${m.source}${m.expires_in != null ? ` (${Math.round(m.expires_in)}s)` : ""} `,
        el("button", { onclick: () => change([{ op: "remove", modifier_id: m.id }]) }, "×"))));
      const trace = el("details", {}, el("summary", {}, "calculation"), el("pre", {}, st.trace.map((x) => `${x.step}: ${x.modifiers ? x.modifiers.join(", ") + " " : ""}${x.to !== undefined ? `${x.from} → ${x.to}` : (x.value ?? (x.ignored || []).join(", "))}`).join("\n")));
      t.append(el("tr", {}, el("td", { title: st.name }, st.abbrev), el("td", {}, base), el("td", {}, prog),
        el("td", {}, `${st.natural}${st.natural_rank ? ` ${st.natural_rank}` : ""}`), el("td", {}, mods),
        el("td", {}, el("strong", {}, `${st.effective}${st.effective_rank ? ` ${st.effective_rank}` : ""}`)), el("td", {}, trace)));
    }
    out.append(t);
    const defs = d.live;
    const ms = el("select", {}, ...defs.statistics.filter((x) => r.stats.some((y) => y.id === x.id)).map((x) => el("option", { value: x.id }, x.abbrev)));
    const op = el("select", {}, ...d.ops.map((o) => el("option", { value: o }, o)));
    const val = el("input", { value: "10" }), dur = el("input", { value: "", placeholder: "seconds (empty = permanent)" });
    const def = el("select", {}, el("option", { value: "" }, "(no definition)"), ...defs.modifiers.map((m) => el("option", { value: m.id }, m.id)));
    out.append(el("h3", {}, "Apply a modifier"), el("div", { class: "row" }, ms, op, val, dur, def,
      el("button", { onclick: () => {
        const m = def.value ? { definition: def.value } : { stat: ms.value, op: op.value, value: val.value };
        if (dur.value.trim()) m.duration = Number(dur.value);
        change([{ op: "apply", modifier: m }]);
      } }, "Apply")),
    el("div", { class: "row" }, el("button", { onclick: () => confirm("Remove all modifiers?") && change([{ op: "reset", what: "modifiers" }]) }, "Clear modifiers"),
      el("button", { onclick: () => confirm("Reset progression?") && change([{ op: "reset", what: "progression" }]) }, "Reset progression")),
    el("p", { class: "muted" }, "Every change is one audited transaction on the live entity (not a draft)."));
  };
  body.append(el("div", { class: "row" }, who, el("button", { class: "primary", onclick: load }, "Inspect")), out);
  if (S.statsEntity) load();
  clearInterval(S.poll); S.poll = setInterval(() => { if (S.tab === "statistics" && S.statsView === "inspector" && S.statsEntity && !document.activeElement.closest("#view input, #view select")) load(); }, 3000);
}

// ---------------------------------------------------------------- resource designer
// Definitions are global records (rpg_resource, regen_policy) in the geography draft; NPC prototype
// resources are the prototype field "resources" (area drafts). The inspector changes live entities
// (and, for admins, players who are not in the game: their save file, under a lock).
async function viewResources() {
  const v = clear($("view"));
  S.resView = S.resView || "definitions";
  v.append(el("div", { class: "toolbar" }, ...[["definitions", "Definitions"], ["simulate", "Simulation"], ["inspector", "Live inspector"]].map(([id, label]) =>
    el("button", { class: "tool" + (S.resView === id ? " active" : ""), onclick: () => { S.resView = id; showTab("resources"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/resources/defs");
  S.resDefs = d;
  if (!d.pack_enabled) body.append(el("p", { class: "warn" }, "No content pack enables the RPG library (add \"resources\", or a pack of your own, to game.content_packs). Records made here have no effect until one does."));
  ({ definitions: resDefinitions, simulate: resSimulate, inspector: resInspector })[S.resView](body, d);
}
function resDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  const add = (type, label) => d.can_edit ? el("button", { onclick: () => formModal(`New ${label}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, `+ ${label}`) : "";
  const edit = (type, id) => d.can_edit ? el("button", { onclick: () => statRecord(type, id) }, "Edit") : "";
  const origin = (o) => el("span", { class: "chip" }, o || "?");
  body.append(el("h3", {}, "Resources"), el("div", { class: "toolbar" }, add("rpg_resource", "resource")),
    el("table", {}, el("tr", {}, ...["", "name", "max", "start", "limit", "capacity policy", "recovery", "thresholds", "costs", "who", "origin", ""].map((h) => el("th", {}, h))),
      ...defs.resources.map((r) => el("tr", { title: r.description },
        el("td", {}, el("span", { class: "chip", style: `border-color:${r.color}` }, r.abbrev)), el("td", {}, `${r.name} `, el("span", { class: "muted" }, r.id)),
        el("td", {}, String(r.max)), el("td", {}, r.start), el("td", {}, `${r.min}..${r.limit}`), el("td", {}, r.capacity_policy),
        el("td", {}, r.regen || "none"), el("td", {}, (r.thresholds || []).map((t) => `${t.id} ${t.below ? "<" : ">"} ${t.at}${t.percent ? "%" : ""}${t.restrict.length ? ` (no ${t.restrict.join(", ")})` : ""}`).join("; ")),
        el("td", {}, Object.entries(r.costs || {}).map(([a, c]) => `${a} ${c}`).join(", ")),
        el("td", {}, [r.players ? "players" : "", r.npcs ? "all NPCs" : ""].filter(Boolean).join(", ") || "given"),
        el("td", {}, origin(r.origin)), el("td", {}, edit("rpg_resource", r.id))))));
  body.append(el("h3", {}, "Recovery policies"), el("div", { class: "toolbar" }, add("regen_policy", "recovery policy")),
    el("table", {}, el("tr", {}, ...["id", "recovery", "delay", "rest", "environment", "requires", "decay", "offline", ""].map((h) => el("th", {}, h))),
      ...defs.regen_policies.map((g) => el("tr", {}, el("td", {}, g.id),
        el("td", {}, g.interval ? `${g.amount} every ${g.interval}s` : `${g.rate}/s`), el("td", {}, g.delay ? `${g.delay}s` : "-"),
        el("td", {}, Object.entries(g.rest || {}).map(([k, f]) => `${k}×${f}`).join(" ")), el("td", {}, Object.entries(g.environment || {}).map(([k, f]) => `${k}×${f}`).join(" ")),
        el("td", {}, (g.requires || []).join(", ")), el("td", {}, g.decay ? `${g.decay}/s` : "-"),
        el("td", {}, g.offline ? `yes ×${g.offline_factor}` : "online only"), el("td", {}, edit("regen_policy", g.id))))));
  body.append(el("p", { class: "muted" }, "Thresholds and costs are objects: thresholds {\"exhausted\": {\"below\": \"5%\", \"restrict\": [\"move\"], \"flags\": [\"exhausted\"], \"message\": \"...\"}}, costs {\"move\": 1}. " +
    "NPC prototypes list theirs in the field \"resources\": {\"health\": {\"max\": 200, \"start\": \"full\"}, \"energy\": null}."));
}
function resSimulate(body, d) {
  const defs = d.draft || d.live;
  if (!defs.resources.length) { body.append(el("p", {}, "No resources.")); return; }
  const res = el("select", {}, ...defs.resources.map((r) => el("option", { value: r.id }, `${r.abbrev} ${r.name}`)));
  const start = el("input", { placeholder: "start value (empty: its start)" }), secs = el("input", { value: "120" });
  const pos = el("select", {}, ...["", "sit", "rest", "sleep"].map((x) => el("option", { value: x }, x || "standing")));
  const env = el("input", { value: "1" }), used = el("input", { type: "checkbox" }), useDraft = el("input", { type: "checkbox", checked: !!d.draft });
  const mods = []; const table = el("table"), out = el("div");
  const draw = () => {
    clear(table).append(el("tr", {}, ...["target", "operation", "value", "seconds", ""].map((h) => el("th", {}, h))));
    mods.forEach((m, i) => {
      const tg = el("select", {}, ...d.modifier_targets.map((x) => el("option", { value: x }, x))); tg.value = m.target;
      const op = el("select", {}, ...d.ops.map((x) => el("option", { value: x }, x))); op.value = m.op;
      const val = el("input", { value: String(m.value) }), dur = el("input", { value: m.duration || "" });
      tg.addEventListener("change", () => { m.target = tg.value; }); op.addEventListener("change", () => { m.op = op.value; });
      val.addEventListener("change", () => { m.value = val.value; }); dur.addEventListener("change", () => { m.duration = dur.value; });
      table.append(el("tr", {}, el("td", {}, tg), el("td", {}, op), el("td", {}, val), el("td", {}, dur), el("td", {}, el("button", { onclick: () => { mods.splice(i, 1); draw(); } }, "remove"))));
    });
  };
  const run = async () => {
    const req = { resource: res.value, seconds: secs.value, position: pos.value, environment_factor: env.value, just_used: used.checked, draft: useDraft.checked,
      modifiers: mods.map((m) => ({ target: m.target, op: m.op, value: m.value, source: "simulation", ...(m.duration ? { duration: Number(m.duration) } : {}) })) };
    if (start.value.trim()) req.start = start.value;
    const r = await api("/api/resources/simulate", req);
    const W = 560, H = 140, max = r.max || 1, last = r.samples[r.samples.length - 1];
    const pts = r.samples.map((s) => `${(s.t / last.t) * W},${H - (s.value / max) * H}`).join(" ");
    // (1.0.0: as nodes, like everything else; never HTML)
    const chart = el("div", {}, el("svg:svg", { width: W, height: H + 4, viewBox: `0 -2 ${W} ${H + 4}`, role: "img", "aria-label": "value over time" },
      el("svg:rect", { width: W, height: H, fill: "none", stroke: "#444" }), el("svg:polyline", { fill: "none", stroke: "currentColor", "stroke-width": "2", points: pts })));
    clear(out).append(el("p", {}, el("strong", {}, `${r.samples[0].value} → ${last.value} of ${r.max} after ${last.t}s`),
      el("span", { class: "muted" }, ` · ${r.rates[0]} ${r.rates[1]}${r.rates[2] ? ` every ${r.rates[2]}s` : "/s"}, decay ${r.rates[3]}/s, delay ${r.rates[4]}s`)), chart);
  };
  draw();
  body.append(el("p", { class: "muted" }, "Nothing here changes the world: the engine's own projection, on a stand-in."),
    el("div", { class: "fields" }, el("label", {}, "resource"), res, el("label", {}, "start"), start, el("label", {}, "seconds"), secs,
      el("label", {}, "position"), pos, el("label", {}, "environment factor"), env, el("label", {}, "just used (delay)"), used, el("label", {}, "draft definitions"), useDraft),
    el("h3", {}, "Modifiers"), table, el("div", { class: "row" }, el("button", { onclick: () => { mods.push({ target: "regen", op: "mult", value: 2 }); draw(); } }, "+ modifier"),
      el("button", { class: "primary", onclick: run }, "Simulate")), out);
}
function resInspector(body, d) {
  const who = el("input", { value: S.resEntity || "", placeholder: "NPC id (n-…) or player name (admins: also offline)" });
  const out = el("div");
  const load = async () => {
    S.resEntity = who.value.trim();
    if (!S.resEntity) return;
    const r = await get("/api/resources/entity", { id: S.resEntity });
    clear(out).append(el("h3", {}, `${r.name} `, el("span", { class: "muted" }, `${r.kind} ${r.id}${r.proto ? ` · ${r.proto}` : ""}${r.offline ? " · not in the game (save file)" : ""}`)));
    const change = (changes) => api("/api/resources/entity", { id: S.resEntity, changes }).then(load);
    if (!r.has_resources) { out.append(el("p", {}, "No resources.")); return; }
    const t = el("table", {}, el("tr", {}, ...["", "value", "maximum", "base max", "recovery", "thresholds", "modifiers", ""].map((h) => el("th", {}, h))));
    for (const x of r.resources) {
      const val = el("input", { value: String(Math.round(x.value * 1000) / 1000) });
      val.addEventListener("change", () => change([{ op: "set", resource: x.id, value: val.value }]));
      const base = el("input", { value: String(x.base_max) });
      base.addEventListener("change", () => change([{ op: "max", resource: x.id, value: base.value.trim() === "" ? null : base.value }]));
      const mods = el("div", {}, ...x.modifiers.map((m) => el("div", { class: "chip", title: m.id }, `${m.target} ${m.op} ${m.value} from ${m.source}${m.expires_in != null ? ` (${Math.round(m.expires_in)}s)` : ""} `,
        el("button", { onclick: () => change([{ op: "remove", modifier_id: m.id }]) }, "×"))));
      t.append(el("tr", {}, el("td", { title: x.name }, x.abbrev), el("td", {}, val), el("td", {}, el("strong", {}, String(x.max))), el("td", {}, base),
        el("td", {}, `${x.regen.per_second >= 0 ? "+" : ""}${x.regen.per_second}/s`), el("td", {}, x.thresholds.join(", ")), el("td", {}, mods),
        el("td", {}, el("button", { onclick: () => confirm(`Reset ${x.name}?`) && change([{ op: "reset", resource: x.id }]) }, "reset"))));
    }
    out.append(t);
    if (r.flags && r.flags.length) out.append(el("p", {}, `flags: ${r.flags.join(", ")}`));
    const rs = el("select", {}, ...r.resources.map((x) => el("option", { value: x.id }, x.abbrev)));
    const tg = el("select", {}, ...d.modifier_targets.map((x) => el("option", { value: x }, x)));
    const op = el("select", {}, ...d.ops.map((o) => el("option", { value: o }, o)));
    const mv = el("input", { value: "10" }), dur = el("input", { placeholder: "seconds (empty = permanent)" });
    const amt = el("input", { value: "10" });
    out.append(el("h3", {}, "Change"), el("div", { class: "row" }, rs, amt,
      el("button", { onclick: () => change([{ op: "consume", resource: rs.value, value: amt.value }]) }, "Consume"),
      el("button", { onclick: () => change([{ op: "restore", resource: rs.value, value: amt.value }]) }, "Restore")),
      el("div", { class: "row" }, tg, op, mv, dur, el("button", { onclick: () => {
        const m = { resource: rs.value, target: tg.value, op: op.value, value: mv.value };
        if (dur.value.trim()) m.duration = Number(dur.value);
        change([{ op: "apply", modifier: m }]);
      } }, "Apply modifier")),
      el("p", { class: "muted" }, "Every change is one audited transaction" + (r.offline ? " written to the save file (refused if the player logs in meanwhile)." : " on the live entity (not a draft).")));
  };
  body.append(el("div", { class: "row" }, who, el("button", { class: "primary", onclick: load }, "Inspect")), out);
  if (S.resEntity) load();
  clearInterval(S.poll); S.poll = setInterval(() => { if (S.tab === "resources" && S.resView === "inspector" && S.resEntity && !document.activeElement.closest("#view input, #view select")) load(); }, 3000);
}

// ---------------------------------------------------------------- equipment, crafting and sets
// Definitions are global records (item_category, equip_slot, ..., loot_table, gear_policy) in the geography
// draft; item prototypes keep theirs in the field "gear". Previews never change the world. The inspector's
// edits are audited transactions on live entities.
async function viewEquipment() {
  const v = clear($("view"));
  S.gearView = S.gearView || "definitions";
  const views = [["definitions", "Definitions"], ["item", "Item preview"], ["sets", "Sets"], ["crafting", "Crafting"],
    ["enhance", "Enhancements"], ["advancement", "Advancement"], ["ascension", "Ascension"], ["resonance", "Resonance"], ["ranks", "Ranks"], ["loot", "Loot"], ["inspector", "Live inspector"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.gearView === id ? " active" : ""), onclick: () => { S.gearView = id; showTab("equipment"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/gear/defs");
  S.gearDefs = d;
  if (!d.pack_enabled) body.append(el("p", { class: "warn" }, "No content pack declares equipment definitions (add \"equipment\", or a pack of your own, to game.content_packs)."));
  ({ definitions: gearDefinitions, item: gearItemPreview, sets: gearSetPreview, crafting: gearCraftPreview, enhance: gearEnhancePreview,
     advancement: gearAdvancePreview, ascension: gearAscensionView, resonance: gearResonancePreview, ranks: gearRankPreview, loot: gearLootPreview, inspector: gearInspector })[S.gearView](body, d);
}
function gearDefsOf(d) { return d.draft || d.live; }
function gearDefinitions(body, d) {
  const defs = gearDefsOf(d);
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("gear_policy", "default") }, "Policy…")));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "gear_policy") continue;
    const list = defs[type] || [];
    const det = el("details", {}, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, gearSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
}
function gearSummary(type, x) {
  switch (type) {
    case "item_category": return [x.parent && `under ${x.parent}`, x.stackable && `stacks of ${x.stack_limit || "?"}`, x.slots && `slots ${x.slots.map((a) => a.join("+")).join(" | ")}`].filter(Boolean).join(", ");
    case "body_layout": return Object.entries(x.resolved || {}).map(([s, n]) => n > 1 ? `${s} x${n}` : s).join(", ");
    case "material": return ["weight", "hardness", "durability", "value"].map((k) => x[k] != null && `${k} ${x[k]}`).filter(Boolean).join(", ");
    case "quality_level": case "rarity_level": return `rank ${x.rank ?? 0}, value x${x.value ?? 1}${x.power ? `, power x${x.power}` : ""}`;
    case "item_set": return `${x.pieces.length} pieces, bonuses at ${Object.keys(x.bonuses).join(", ")} (${x.mode || "cumulative"})`;
    case "recipe": return `${x.discipline || ""} ${x.station ? `at ${x.station}` : ""} ${x.duration ? `${x.duration}s` : ""}`;
    case "loot_table": return `${(x.entries || []).length} entries${x.guaranteed ? `, ${x.guaranteed.length} guaranteed` : ""}`;
    case "weapon_class": return `${x.hands ?? 1}-handed, ${Object.entries(x.profiles || {}).map(([n, p]) => (p && p.noun ? `${n} (${p.noun})` : n)).join(", ")}`;
    case "enhancement": return [x.kind, x.schema && `tiers: ${x.schema}`, x.tiers && `${x.tiers.length} tiers`, `max ${x.max_level || "?"}`,
      x.resources && `costs ${Object.keys(x.resources).join(", ")}`, x.attributes && `${x.attributes.length} attributes`,
      (x.service_required || x.services) && "service", x.transfer && "transferable", x.duration && `${x.duration}s job`,
      x.ascension && `ascension: ${(x.ascension.tiers || []).length} tiers`].filter(Boolean).join(", ");
    case "equipment_specialization": return [x.group && `group ${x.group}`, x.applies && `on ${x.applies.join(", ")}`, `from tier ${x.min_tier ?? 1}`,
      x.max_rank > 1 && `${x.max_rank} ranks`, x.services && `by ${x.services.join(", ")}`].filter(Boolean).join(", ");
    case "advancement_schema": return `${(x.tiers || []).map((t) => t.name || t.key).join(" → ")}${x.levels_per_tier ? `, ${x.levels_per_tier} levels each` : ""}`;
    case "advancement_resource": return [x.capacity != null && `holds ${x.capacity}`, `overflow ${x.overflow || "refuse"}`,
      x.conversions && `converts to ${Object.keys(x.conversions).join(", ")}`, x.experience && `from ${x.experience.resource}`].filter(Boolean).join(", ");
    case "advancement_service": return [`${(x.tracks || []).join(", ")}`, x.npcs && `by ${x.npcs.join(", ")}`, x.stations && `at ${x.stations.join(", ")}`,
      x.performer && "qualified players", x.fee && `fee ${Object.keys(x.fee).join(", ")}`].filter(Boolean).join("; ");
    case "equipment_rank": return `${x.measures || "armor"}: ${(x.ranks || []).map((r) => `${r.name || r.id} ${r.min}`).join(" → ")}` +
      `${x.leaderboard ? ", leaderboard" : ""}${(x.ranks || []).some((r) => (r.effects || []).length) ? ", appearance effects" : ""}`;
    case "resonance_category": return `thresholds ${Object.keys(x.thresholds || {}).join(", ")}${x.progressive ? `, every ${x.progressive.every}` : ""}${x.min_items ? `, ${x.min_items}+ items` : ""}`;
    default: return "";
  }
}
function gearOpts(list, blank) { return [...(blank ? [el("option", { value: "" }, blank)] : []), ...list.map((x) => el("option", { value: x.id }, `${x.name || x.id}`))]; }
function gearItemPreview(body, d) {
  const defs = gearDefsOf(d);
  const proto = el("input", { value: S.gearProto || "", placeholder: "item prototype id (area:key)" });
  const mat = el("select", {}, ...gearOpts(defs.material, "(its own material)"));
  const qual = el("select", {}, ...gearOpts(defs.quality_level, "(its own quality)"));
  const rar = el("select", {}, ...gearOpts(defs.rarity_level, "(its own rarity)"));
  const dur = el("input", { placeholder: "durability (empty: full)" });
  const out = el("div");
  const run = async () => {
    S.gearProto = proto.value.trim();
    const req = { proto: S.gearProto, material: mat.value, quality: qual.value, rarity: rar.value, draft: !!d.draft };
    if (dur.value.trim()) req.durability = dur.value;
    const r = await api("/api/gear/preview/item", req);
    const v = r.view, b = r.base;
    const row = (k, a, c) => el("tr", {}, el("td", {}, k), el("td", {}, String(a ?? "")), el("td", { class: a !== c ? "warn" : "muted" }, String(c ?? "")));
    clear(out).append(el("h3", {}, v.name), el("table", {}, el("tr", {}, el("th", {}, ""), el("th", {}, "previewed"), el("th", {}, "prototype as is")),
      row("quality", v.quality, b.quality), row("rarity", v.rarity, b.rarity), row("material", JSON.stringify(v.materials), JSON.stringify(b.materials)),
      row("weight", v.weight, b.weight), row("value", v.value, b.value), row("durability", v.max_durability && `${v.durability}/${v.max_durability}`, b.max_durability && `${b.durability}/${b.max_durability}`),
      row("condition", v.condition, b.condition), row("functional", v.functional, b.functional), row("power", v.power, b.power),
      row("slots", (v.slots || []).map((a) => a.join("+")).join(" | "), (b.slots || []).map((a) => a.join("+")).join(" | ")),
      row("modifiers", (v.mods || []).map((m) => `${m.stat || m.resource} ${m.op} ${m.value}`).join(", "), (b.mods || []).map((m) => `${m.stat || m.resource} ${m.op} ${m.value}`).join(", ")),
      row("sets", (v.sets || []).join(", "), (b.sets || []).join(", ")),
      row("in combat", Object.entries(r.strike_nouns || {}).map(([n, w]) => (n === w ? n : `${n}: "${w}"`)).join(", "), "")),
      v.weapon ? el("pre", {}, JSON.stringify(v.weapon, null, 1)) : "", v.armor ? el("pre", {}, JSON.stringify(v.armor, null, 1)) : "");
  };
  body.append(el("p", { class: "muted" }, "An item as the game computes it from its prototype, materials, quality, rarity and condition. Nothing is created."),
    el("div", { class: "fields" }, el("label", {}, "prototype"), proto, el("label", {}, "material"), mat, el("label", {}, "quality"), qual,
      el("label", {}, "rarity"), rar, el("label", {}, "durability"), dur), el("button", { class: "primary", onclick: run }, "Preview"), out);
  if (S.gearProto) run();
}
function gearSetPreview(body, d) {
  const defs = gearDefsOf(d);
  if (!defs.item_set.length) { body.append(el("p", {}, "No item sets.")); return; }
  const sel = el("select", {}, ...gearOpts(defs.item_set));
  const out = el("div");
  const run = async () => {
    const r = await api("/api/gear/preview/set", { set: sel.value, draft: !!d.draft });
    clear(out).append(el("p", {}, `${r.set.name || r.set.id}: ${r.set.mode || "cumulative"}, ${r.set.duplicates || "unique"} pieces` +
      (r.set.min_quality ? `, quality ${r.set.min_quality}+` : "") + (r.set.min_condition ? `, condition ${r.set.min_condition}%+` : "")),
      el("ul", {}, ...r.set.pieces.map((p) => el("li", {}, `${p.name || p.key}: ${[...p.protos, ...(p.tags || []).map((t) => `#${t}`)].join(" or ")}${p.slot ? ` (${p.slot})` : ""}`))),
      el("table", {}, el("tr", {}, el("th", {}, "pieces"), el("th", {}, "bonuses"), el("th", {}, "modifiers"), el("th", {}, "unlocks")),
        ...r.rows.map((x) => el("tr", {}, el("td", {}, String(x.pieces)), el("td", {}, x.thresholds.join(", ") || "—"),
          el("td", {}, x.mods.map((m) => `${m.stat || m.resource} ${m.op} ${m.value}`).join(", ")), el("td", {}, x.unlocks.join(", "))))));
  };
  sel.addEventListener("change", run);
  body.append(el("div", { class: "row" }, sel), out); run();
}
function gearCraftPreview(body, d) {
  const defs = gearDefsOf(d);
  const sel = el("select", {}, ...gearOpts(defs.recipe));
  const who = el("input", { placeholder: "entity (NPC id or player) to check requirements for (optional)" });
  const samples = el("input", { value: "2000" }), seed = el("input", { value: "1" });
  const out = el("div");
  const run = async () => {
    const r = await api("/api/gear/preview/recipe", { recipe: sel.value, entity: who.value.trim(), samples: samples.value, seed: seed.value });
    const W = 400;
    const bars = Object.entries(r.odds).map(([t, pct]) => el("div", { class: "row" }, el("span", { style: "width:7em;display:inline-block" }, t),
      el("span", { style: `display:inline-block;height:10px;width:${Math.round(W * pct / 100)}px;background:currentColor` }), ` ${pct}%`));
    clear(out).append(el("p", {}, `needs: ${r.inputs.join(", ") || "nothing"}`),
      r.plan ? el("p", { class: r.plan.problems.length ? "warn" : "" }, r.plan.problems.length ? r.plan.problems.join(" ") : `can be made now${r.plan.station ? ` at ${r.plan.station}` : ""}`) : "",
      el("h3", {}, "Outcomes"), ...bars, r.odds_note ? el("p", { class: "muted" }, r.odds_note) : "",
      el("p", { class: "muted" }, `thresholds: ${Object.entries(r.thresholds).map(([k, v]) => `${k} ${v}`).join(", ")}`));
  };
  body.append(el("div", { class: "fields" }, el("label", {}, "recipe"), sel, el("label", {}, "for"), who, el("label", {}, "samples"), samples, el("label", {}, "seed"), seed),
    el("button", { class: "primary", onclick: run }, "Simulate"), el("p", { class: "muted" }, "Seeded rolls: the same seed gives the same odds. Nothing is made."), out);
}
function gearEnhancePreview(body, d) {
  const defs = gearDefsOf(d);
  if (!defs.enhancement.length) { body.append(el("p", {}, "No enhancements.")); return; }
  const sel = el("select", {}, ...gearOpts(defs.enhancement));
  const out = el("div");
  const run = async () => {
    const r = await api("/api/gear/preview/enhancement", { enhancement: sel.value, draft: !!d.draft });
    clear(out).append(el("p", {}, `${r.enhancement.kind || ""} · on failure: ${r.enhancement.on_failure || "none"} · ${r.enhancement.reversible ? "reversible" : "permanent"}`),
      el("table", {}, el("tr", {}, el("th", {}, "level"), el("th", {}, "chance"), el("th", {}, "total modifiers")),
        ...r.levels.map((l) => el("tr", {}, el("td", {}, String(l.level)), el("td", {}, `${Math.round(l.chance * 100)}%`),
          el("td", {}, l.mods.map((m) => `${m.stat || m.resource} ${m.op} ${m.value}`).join(", "))))));
  };
  sel.addEventListener("change", run);
  body.append(sel, out); run();
}
// Equipment advancement (docs/ADVANCEMENT.md): an item from a prototype
// taken through a track's levels (costs per level, tiers, chance) and the
// item before and after; resonance for items worn together. Nothing is
// created; draft definitions when a geography draft is open.
function gearAdvancePreview(body, d) {
  const defs = gearDefsOf(d);
  if (!defs.enhancement.length) { body.append(el("p", {}, "No advancement tracks (enhancements).")); return; }
  const proto = el("input", { value: S.advProto || "", placeholder: "item prototype id (area:key)" });
  const track = el("select", {}, ...gearOpts(defs.enhancement));
  if (S.advTrack) track.value = S.advTrack;
  const from = el("input", { value: S.advFrom || "0", size: 4 }), to = el("input", { value: S.advTo || "5", size: 4 });
  const qual = el("select", {}, ...gearOpts(defs.quality_level, "(its own quality)"));
  const out = el("div");
  const cost = (m) => Object.entries(m || {}).map(([k, v]) => `${Math.round(v * 100) / 100} ${k}`).join(", ");
  const run = async () => {
    Object.assign(S, { advProto: proto.value.trim(), advTrack: track.value, advFrom: from.value, advTo: to.value });
    const r = await api("/api/gear/preview/advancement", { proto: S.advProto, track: track.value, from: from.value, to: to.value, quality: qual.value, draft: !!d.draft });
    const diff = [];
    const walk = (a, b, pre) => {
      for (const k of new Set([...Object.keys(a || {}), ...Object.keys(b || {})])) {
        const x = (a || {})[k], y = (b || {})[k];
        if (JSON.stringify(x) === JSON.stringify(y) || k === "level") continue;
        if (x && y && typeof x === "object" && !Array.isArray(x)) walk(x, y, `${pre}${k}.`);
        else diff.push(el("tr", {}, el("td", {}, `${pre}${k}`), el("td", {}, JSON.stringify(x ?? "—")), el("td", {}, JSON.stringify(y ?? "—"))));
      }
    };
    walk(r.before, r.after, "");
    clear(out).append(
      r.eligible ? "" : el("p", { class: "warn" }, `Not eligible: ${r.why}`),
      el("p", {}, `${r.track.name || r.track.id}: levels ${r.from} → ${r.to} (most ${r.max})`),
      r.tiers.length ? el("p", { class: "muted" }, `tiers: ${r.tiers.map((t) => `${t.name} ${t.min}-${t.max}${t.scale ? ` ×${t.scale}` : ""}`).join(" · ")}`) : "",
      el("table", {}, el("tr", {}, ...["level", "tier", "chance", "on failure", "materials", "money", "resources", "service"].map((h) => el("th", {}, h))),
        ...r.levels.map((l) => el("tr", {}, el("td", {}, String(l.level)), el("td", {}, l.tier || ""), el("td", {}, `${Math.round(l.chance * 100)}%`),
          el("td", {}, l.on_failure), el("td", {}, l.materials.join(", ")), el("td", {}, cost(l.money)), el("td", {}, cost(l.resources)),
          el("td", {}, (l.service || []).join(" or "))))),
      el("p", {}, `in all: ${[cost(r.totals.money), cost(r.totals.resources)].filter(Boolean).join("; ") || "materials only"}`),
      el("h3", {}, "Before and after"),
      diff.length ? el("table", {}, el("tr", {}, el("th", {}, "attribute"), el("th", {}, `level ${r.from}`), el("th", {}, `level ${r.to}`)), ...diff)
        : el("p", { class: "muted" }, "No attribute changes."));
  };
  body.append(el("div", { class: "fields" }, el("label", {}, "prototype"), proto, el("label", {}, "track"), track,
    el("label", {}, "from level"), from, el("label", {}, "to level"), to, el("label", {}, "quality"), qual),
    el("button", { class: "primary", onclick: run }, "Preview"), out);
  if (S.advProto) run();
}
// (1.0.0) Equipment ascension (docs/ASCENSION.md): ascension tracks (an
// enhancement's "ascension" field: tiers, capacities, reversion) and
// specializations, edited as records in the geography draft; an item from
// a prototype taken from one tier to another (costs, requirements,
// capacities, bonuses, before and after, suitable specializations and what
// reverting gives back). Previews create nothing.
function gearIsAscension(t) { return !!(t.ascension || t.kind === "ascension"); }
function gearAscensionView(body, d) {
  const defs = gearDefsOf(d);
  const tracks = (defs.enhancement || []).filter(gearIsAscension);
  const specs = defs.equipment_specialization || [];
  body.append(el("p", { class: "muted" }, "Ascension tracks are enhancements with an \"ascension\" field (tiers, capacity, reversion); " +
    "specializations are their own records. Changes go to the geography draft and are validated, reviewed and published there."));
  if (!tracks.length) { body.append(el("p", {}, "No ascension tracks (add the \"ascension\" content pack, or give an enhancement an \"ascension\" field).")); return; }
  const tiersOf = (t) => ((t.ascension || {}).tiers || []).map((x, i) => `${x.name || `Tier ${i + 1}`}${x.irreversible ? " (permanent)" : ""}`).join(" → ") || `${t.max_level || "?"} tiers`;
  body.append(el("h3", {}, "Tracks"), el("table", {}, el("tr", {}, ...["id", "tiers", "capacity", "reversion", ""].map((h) => el("th", {}, h))),
    ...tracks.map((t) => {
      const a = t.ascension || {}, r = a.reversion || {};
      return el("tr", {}, el("td", {}, t.id), el("td", {}, tiersOf(t)),
        el("td", { class: "muted" }, Object.entries(a.capacity || {}).map(([k, v]) => `${k} ${v}`).join(", ")),
        el("td", { class: "muted" }, r.allowed ? `back ${r.materials ?? 0}/${r.money ?? 0}/${r.resources ?? 0}${r.fee ? ", fee" : ""}` : "permanent"),
        el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord("enhancement", t.id) }, "Edit") : ""));
    })));
  const sp = el("details", { open: true }, el("summary", {}, `Specializations (${specs.length})`));
  if (d.can_edit) sp.append(el("button", { onclick: () => formModal("New specialization", [["id", ""]], (val) => statRecord("equipment_specialization", val.id.trim())) }, "+ new"));
  sp.append(el("table", {}, ...specs.map((x) => el("tr", { title: x.description || "" }, el("td", {}, x.id), el("td", {}, x.name || ""),
    el("td", { class: "muted" }, gearSummary("equipment_specialization", x)),
    el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord("equipment_specialization", x.id) }, "Edit") : "")))));
  body.append(sp);
  const proto = el("input", { value: S.ascProto || "", placeholder: "item prototype id (area:key)" });
  const track = el("select", {}, ...gearOpts(tracks));
  if (S.ascTrack) track.value = S.ascTrack;
  const from = el("input", { value: S.ascFrom || "0", size: 3 }), to = el("input", { value: S.ascTo || "3", size: 3 });
  const spIn = el("input", { value: S.ascSpecs || "", placeholder: "specializations, e.g. brutality=1" });
  const qual = el("select", {}, ...gearOpts(defs.quality_level || [], "(its own quality)"));
  const out = el("div");
  const cost = (m) => Object.entries(m || {}).map(([k, v]) => `${Math.round(v * 100) / 100} ${k}`).join(", ");
  const run = async () => {
    Object.assign(S, { ascProto: proto.value.trim(), ascTrack: track.value, ascFrom: from.value, ascTo: to.value, ascSpecs: spIn.value });
    const specsIn = Object.fromEntries(spIn.value.split(/[\s,]+/).filter((x) => x).map((x) => { const [k, v] = x.split("="); return [k, Number(v || 1)]; }));
    const r = await api("/api/gear/preview/ascension", { proto: S.ascProto, track: track.value, from: from.value, to: to.value, quality: qual.value,
      specializations: specsIn, draft: !!d.draft });
    const diff = [];
    const walk = (a, b, pre) => {
      for (const k of new Set([...Object.keys(a || {}), ...Object.keys(b || {})])) {
        const x = (a || {})[k], y = (b || {})[k];
        if (JSON.stringify(x) === JSON.stringify(y) || k === "level") continue;
        if (x && y && typeof x === "object" && !Array.isArray(x)) walk(x, y, `${pre}${k}.`);
        else diff.push(el("tr", {}, el("td", {}, `${pre}${k}`), el("td", {}, JSON.stringify(x ?? "—")), el("td", {}, JSON.stringify(y ?? "—"))));
      }
    };
    walk(r.before, r.after, "");
    const name = (i) => (r.tiers[i] || {}).name || `tier ${i}`;
    clear(out).append(
      r.eligible ? "" : el("p", { class: "warn" }, `Not eligible: ${r.why}`),
      el("p", {}, `${r.track.name || r.track.id}: ${name(r.from)} → ${name(r.to)}`),
      el("p", { class: "muted" }, `tiers: ${r.tiers.map((t) => `${t.name}${t.irreversible ? " (permanent)" : ""}`).join(" · ")}`),
      el("table", {}, el("tr", {}, ...["tier", "levels", "chance", "materials", "money", "resources", "requires", "capacity", "bonuses"].map((h) => el("th", {}, h))),
        ...r.rows.map((l) => el("tr", {}, el("td", {}, l.name), el("td", {}, l.levels.join("-")), el("td", {}, `${Math.round(l.chance * 100)}%`),
          el("td", {}, l.materials.join(", ")), el("td", {}, cost(l.money)), el("td", {}, cost(l.resources)),
          el("td", { class: "muted" }, [l.requires && JSON.stringify(l.requires), l.item && `item ${JSON.stringify(l.item)}`].filter(Boolean).join(" ")),
          el("td", {}, Object.entries(l.capacity).map(([k, v]) => `+${v} ${k}`).join(", ")),
          el("td", { class: "muted" }, Object.keys(l.bonuses).join(", "))))),
      el("p", {}, `in all: ${[cost(r.totals.money), cost(r.totals.resources)].filter(Boolean).join("; ") || "materials only"}`),
      el("h3", {}, "Before and after"),
      diff.length ? el("table", {}, el("tr", {}, el("th", {}, "attribute"), el("th", {}, name(r.from)), el("th", {}, name(r.to))), ...diff)
        : el("p", { class: "muted" }, "No attribute changes."),
      el("h3", {}, "Specializations"),
      el("ul", {}, ...r.specializations.map((s) => el("li", { class: s.suits ? "" : "muted" }, `${s.name}: ${s.suits ? "suits it" : s.why}`))),
      el("h3", {}, "Reversion"),
      el("p", {}, r.reversion.allowed ? `${name(r.to)} → ${name(r.from)} gives back ${[cost(r.reversion.refund.money), cost(r.reversion.refund.resources)].filter(Boolean).join("; ") || "nothing"}` +
        `${r.reversion.refund.materials_share ? ` and ${r.reversion.refund.materials_share * 100}% of materials` : ""}` : "Not reversible."),
      r.reversion.irreversible.length ? el("p", { class: "muted" }, `permanent: ${r.reversion.irreversible.join(", ")}`) : "");
  };
  body.append(el("h3", {}, "Preview"), el("div", { class: "fields" }, el("label", {}, "prototype"), proto, el("label", {}, "track"), track,
    el("label", {}, "from tier"), from, el("label", {}, "to tier"), to, el("label", {}, "specializations"), spIn, el("label", {}, "quality"), qual),
    el("button", { class: "primary", onclick: run }, "Preview"), out);
  if (S.ascProto) run();
}
function gearResonancePreview(body, d) {
  const defs = gearDefsOf(d);
  if (!(defs.resonance_category || []).length) { body.append(el("p", {}, "No resonance categories.")); return; }
  const rows = el("div");
  const tracks = defs.enhancement.map((t) => t.id);
  const addRow = (proto = "", levels = "", slots = "") => {
    const p = el("input", { value: proto, placeholder: "prototype (area:key)" });
    const l = el("input", { value: levels, placeholder: `levels, e.g. ${tracks[0] || "track"}=5` });
    const s = el("input", { value: slots, placeholder: "slots (empty: its first)" });
    const row = el("div", { class: "row" }, p, l, s, el("button", { onclick: () => row.remove() }, "×"));
    row.read = () => ({ proto: p.value.trim(), slots: s.value.split(/[\s,]+/).filter(Boolean),
      levels: Object.fromEntries(l.value.split(/[\s,]+/).filter((x) => x.includes("=")).map((x) => { const [k, v] = x.split("="); return [k, Number(v)]; })) });
    rows.append(row);
  };
  (S.resRows || [["", "", ""], ["", "", ""]]).forEach((r) => addRow(...r));
  const out = el("div");
  const run = async () => {
    const items = [...rows.children].map((r) => r.read()).filter((x) => x.proto);
    S.resRows = items.map((x) => [x.proto, Object.entries(x.levels).map(([k, v]) => `${k}=${v}`).join(" "), x.slots.join(" ")]);
    const r = await api("/api/gear/preview/resonance", { items, draft: !!d.draft });
    clear(out).append(...r.categories.map((c) => el("div", {},
      el("h3", {}, `${c.category.name || c.category.id}: ${Math.round(c.points * 100) / 100} points${c.enough ? "" : ` (needs ${c.category.min_items} items)`}`),
      el("table", {}, el("tr", {}, el("th", {}, "item"), el("th", {}, "points"), el("th", {}, "weight"), el("th", {}, "slots")),
        ...c.items.map((i) => el("tr", {}, el("td", { title: i.proto }, i.name), el("td", {}, String(i.points)), el("td", {}, `×${i.weight}`), el("td", {}, i.slots.join("+"))))),
      el("p", {}, `reached: ${c.thresholds.join(", ") || "none"}${c.next ? ` · next at ${c.next}` : ""}${c.steps ? ` · ${c.steps} progressive steps` : ""}`),
      el("ul", {}, ...c.bonuses.map((b) => el("li", {}, `${b.points}: ${b.name || ""} ${(b.mods || []).map((m) => `${m.stat || m.resource} ${m.op || "add"} ${m.value}`).join(", ")}` +
        `${(b.unlocks || []).length ? ` · unlocks ${b.unlocks.join(", ")}` : ""}${b.per_item ? " · per item" : ""}`))),
      c.requires ? el("p", { class: "muted" }, `the wearer must meet: ${JSON.stringify(c.requires)}`) : "")));
  };
  body.append(el("p", { class: "muted" }, "Items worn together, with their track levels: what each adds, and the bonuses the total unlocks."),
    rows, el("div", { class: "row" }, el("button", { onclick: () => addRow() }, "+ item"), el("button", { class: "primary", onclick: run }, "Calculate")), out);
}
// (1.0.0) Equipment ranks: the formula, thresholds and effects of each
// track (edited as equipment_rank records), tried on items worn together
// or on a live character or NPC. Ranks change no numbers unless the gear
// policy's rank_bonuses says so.
function gearRankPreview(body, d) {
  const defs = gearDefsOf(d);
  const list = defs.equipment_rank || [];
  if (!list.length) { body.append(el("p", {}, "No equipment ranks (add the \"ranks\" content pack, or an equipment_rank record).")); return; }
  const tracks = defs.enhancement.map((t) => t.id);
  body.append(el("h3", {}, "Ranks"), el("table", {}, el("tr", {}, ...["id", "measures", "factors", "thresholds", "effects", ""].map((h) => el("th", {}, h))),
    ...list.map((t) => el("tr", {}, el("td", {}, t.name || t.id), el("td", {}, t.measures || "armor"),
      el("td", { class: "muted" }, Object.entries(t.factors || {}).map(([k, v]) => `${k} ${typeof v === "object" ? Object.entries(v).map(([a, b]) => `${a}=${b}`).join(" ") : v}`).join("; ")),
      el("td", {}, (t.ranks || []).map((r) => `${r.name || r.id} ${r.min}`).join(" → ")),
      el("td", { class: "muted" }, (t.ranks || []).flatMap((r) => (r.effects || []).map((e) => `${r.id}: ${e}`)).join(", ") || "none"),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord("equipment_rank", t.id) }, "Edit") : "")))),
    el("p", { class: "muted" }, "Rank effects are appearance effects (Appearance → Designer); a rank's \"effects\" list names them. " +
      "Ranks change no numbers unless the gear policy's rank_bonuses is on."));
  const rows = el("div");
  const addRow = (proto = "", levels = "", slots = "") => {
    const p = el("input", { value: proto, placeholder: "prototype (area:key)" });
    const l = el("input", { value: levels, placeholder: `levels, e.g. ${tracks[0] || "track"}=5` });
    const s = el("input", { value: slots, placeholder: "slots (empty: its first)" });
    const row = el("div", { class: "row" }, p, l, s, el("button", { onclick: () => row.remove() }, "×"));
    row.read = () => ({ proto: p.value.trim(), slots: s.value.split(/[\s,]+/).filter(Boolean),
      levels: Object.fromEntries(l.value.split(/[\s,]+/).filter((x) => x.includes("=")).map((x) => { const [k, v] = x.split("="); return [k, Number(v)]; })) });
    rows.append(row);
  };
  (S.rankRows || [["", "", ""], ["", "", ""]]).forEach((r) => addRow(...r));
  const who = el("input", { value: S.rankWho || "", placeholder: "or a live NPC id / player name" });
  const out = el("div");
  const show = (r) => clear(out).append(...(r.enabled ? [] : [el("p", { class: "warn" }, "Equipment ranks are off (gear policy ranks: false): players see none of this.")]),
    ...(r.who ? [el("p", { class: "muted" }, `${r.who.name} (${r.who.kinds.join(", ")})`)] : []), ...r.tracks.map((t) => el("div", {},
    el("h3", {}, `${t.track.name || t.track.id}: ${t.rank_name} `, el("span", { class: "muted" }, `score ${t.score}${t.next ? ` · ${t.next} at ${t.next_at}` : ""}`)),
    el("table", {}, el("tr", {}, ...(t.track.measures === "weapon" ? ["item", "score", "rank", "slots"] : ["item", "score", "weight", "adds", "slots"]).map((h) => el("th", {}, h))),
      ...t.items.map((i) => el("tr", {}, el("td", { title: i.proto || "" }, i.name), el("td", {}, String(i.score)),
        ...(t.track.measures === "weapon" ? [el("td", {}, i.rank || "unranked")] : [el("td", {}, `×${i.weight}`), el("td", {}, String(i.adds))]),
        el("td", {}, (i.slots || []).join("+"))))),
    t.look ? el("p", {}, el("em", {}, t.look)) : "",
    el("p", { class: "muted" }, `effects: ${t.effects.join(", ") || "none"}${t.bonuses.length ? ` · bonuses: ${t.bonuses.map((m) => `${m.stat || m.resource} ${m.value}`).join(", ")}` : ""}`))));
  const run = async () => {
    const items = [...rows.children].map((r) => r.read()).filter((x) => x.proto);
    S.rankRows = items.map((x) => [x.proto, Object.entries(x.levels).map(([k, v]) => `${k}=${v}`).join(" "), x.slots.join(" ")]);
    show(await api("/api/gear/preview/ranks", { items, draft: !!d.draft }));
  };
  const live = async () => { S.rankWho = who.value.trim(); if (S.rankWho) show(await api("/api/gear/preview/ranks", { id: S.rankWho, draft: !!d.draft })); };
  body.append(el("h3", {}, "Try it"), el("p", { class: "muted" }, "Items worn together, with their track levels: each item's score, the total, and the rank it reaches."),
    rows, el("div", { class: "row" }, el("button", { onclick: () => addRow() }, "+ item"), el("button", { class: "primary", onclick: run }, "Calculate")),
    el("div", { class: "row" }, who, el("button", { onclick: live }, "Live ranks")), out);
}
function gearLootPreview(body, d) {
  const defs = gearDefsOf(d);
  if (!defs.loot_table.length) { body.append(el("p", {}, "No loot tables.")); return; }
  const sel = el("select", {}, ...gearOpts(defs.loot_table));
  const samples = el("input", { value: "5000" }), seed = el("input", { value: "1" });
  const out = el("div");
  const run = async () => {
    const r = await api("/api/gear/preview/loot", { table: sel.value, samples: samples.value, seed: seed.value });
    clear(out).append(el("p", {}, `${r.samples} rolls: nothing at all ${r.nothing}%`),
      el("table", {}, el("tr", {}, el("th", {}, "item"), el("th", {}, "chance"), el("th", {}, "average quantity")),
        ...r.items.map((i) => el("tr", {}, el("td", { title: i.proto }, i.name || i.proto), el("td", {}, `${i.chance}%`), el("td", {}, String(i.average_qty))))),
      el("p", { class: "muted" }, `rarity: ${Object.entries(r.rarity).map(([k, v]) => `${k} ${v}`).join(", ")}`));
  };
  body.append(el("div", { class: "fields" }, el("label", {}, "table"), sel, el("label", {}, "rolls"), samples, el("label", {}, "seed"), seed),
    el("button", { class: "primary", onclick: run }, "Estimate"), out);
}
function gearInspector(body, d) {
  const who = el("input", { value: S.gearEntity || "", placeholder: "NPC id (n-…) or player name" });
  const out = el("div");
  const load = async () => {
    S.gearEntity = who.value.trim();
    if (!S.gearEntity) return;
    const r = await get("/api/gear/entity", { id: S.gearEntity });
    const change = (changes) => api("/api/gear/entity", { id: S.gearEntity, changes }).then(load);
    clear(out).append(el("h3", {}, `${r.name} `, el("span", { class: "muted" }, `${r.kind} ${r.id}`)),
      el("p", {}, `carrying ${r.encumbrance.weight}/${r.encumbrance.capacity} (${r.encumbrance.equipped} worn): ${r.encumbrance.state_name}`),
      el("table", {}, el("tr", {}, ...["slot", "item"].map((h) => el("th", {}, h))),
        ...r.layout.map((s) => el("tr", {}, el("td", {}, s.name), el("td", {}, s.items.map((id) => r.items.find((i) => i.id === id)?.name || id).join(", "))))),
      el("h3", {}, "Items"),
      el("table", {}, el("tr", {}, ...["item", "qty", "state", "condition", "value", ""].map((h) => el("th", {}, h))),
        ...r.items.map((i) => el("tr", { title: i.id }, el("td", {}, i.name), el("td", {}, String(i.qty)),
          el("td", {}, i.worn ? `${i.worn.join("+")}${i.active ? "" : ` (${i.inactive || "inactive"})`}` : i.reserved ? `crafting ${i.reserved}` : ""),
          el("td", {}, i.view && i.view.max_durability ? `${i.view.condition || ""} ${Math.round(i.view.durability)}/${Math.round(i.view.max_durability)}` : ""),
          el("td", {}, i.view ? String(i.view.value) : ""),
          el("td", {}, i.worn ? el("button", { onclick: () => change([{ op: "unequip", item: i.id }]) }, "unequip")
            : el("button", { onclick: () => change([{ op: "equip", item: i.id }]) }, "equip"),
            i.view && i.view.max_durability ? el("button", { onclick: () => change([{ op: "repair", item: i.id }]) }, "repair") : "",
            el("button", { onclick: () => confirm(`Destroy ${i.name}?`) && change([{ op: "destroy", item: i.id }]) }, "destroy"))))),
      el("h3", {}, "Sets"), el("ul", {}, ...Object.entries(r.sets || {}).map(([sid, s]) => el("li", {}, `${sid}: ${s.count}/${s.max} ${s.active ? `bonuses ${s.thresholds.join(", ")}` : "(inactive)"}${s.next ? `, next at ${s.next}` : ""}`))),
      el("h3", {}, "Equipment modifiers"), el("ul", {}, ...r.modifiers.map((m) => el("li", {}, `${m.stat} ${m.op} ${m.value} from ${m.source}`))),
      el("h3", {}, "Crafting"), el("ul", {}, ...r.jobs.map((j) => el("li", {}, `${j.name} ${j.progress}% `, el("button", { onclick: () => change([{ op: "cancel", job: j.id }]) }, "cancel")))));
    const proto = el("input", { placeholder: "item prototype" }), qty = el("input", { value: "1" });
    const loot = el("select", {}, ...gearOpts(gearDefsOf(d).loot_table, "(loot table)"));
    out.append(el("h3", {}, "Change"), el("div", { class: "row" }, proto, qty, el("button", { onclick: () => change([{ op: "give", proto: proto.value.trim(), qty: qty.value }]) }, "Give"),
      loot, el("button", { onclick: () => loot.value && change([{ op: "loot", table: loot.value }]) }, "Generate loot")),
      el("p", { class: "muted" }, "Every change is checked first and audited; changes apply to the live entity (not a draft)."));
  };
  body.append(el("div", { class: "row" }, who, el("button", { class: "primary", onclick: load }, "Inspect")), out);
  if (S.gearEntity) load();
}

// ---------------------------------------------------------------- drafts and publishing
// ---------------------------------------------------------------- drafts and publishing
// Every change goes to a draft; nothing reaches players until a builder
// reviews and publishes it here. The server keeps its own checks (who may
// publish, conflicts with live changes, validation, one transaction,
// revisions and rollback); this page shows them and asks before acting.
async function viewDrafts() {
  const v = clear($("view"));
  v.append(UI.spinner("Loading drafts…"));
  const d = await get("/api/drafts");
  clear(v);
  const rows = d.drafts.map((x) => Object.assign({}, x, { editorsText: (x.editors || []).join(", "), undo: x.history.undo.length }));
  const t = UI.table([
    { key: "key", label: "Draft" }, { key: "editorsText", label: "Editors" },
    { key: "updated_at", label: "Updated", render: (x) => (x.updated_at || "").slice(0, 16).replace("T", " ") },
    { key: "undo", label: "Steps", num: true }
  ], { id: "drafts", rows, rowKey: (x) => x.key, onOpen: (x) => reviewDraft(x.key),
    status: (x) => (x.publishing ? ["publishing…", "info"] : x.stale ? ["live changed since", "warn"] : ["ready to review", "ok"]),
    actions: (x) => [{ label: "Review", run: () => reviewDraft(x.key) }, { label: "Open area", run: () => openArea(x.key) }],
    empty: "No drafts: everything is published. Edits start a draft of their area.", searchPlaceholder: "Search drafts" });
  v.append(el("div", { class: "toolbar" }, el("button", { onclick: () => reviewDraft("geography") }, "Geography draft and revisions"),
    d.preparing.length ? el("span", { class: "muted" }, `Preparing: ${d.preparing.join(", ")}`) : ""), t, el("div", { id: "review" }));
  if (S.area && rows.some((x) => x.key === S.area)) reviewDraft(S.area);
}

// "+ room x (name)", "~ room x: name, exits", "- prototype y", "~ area name: …"
function parseDiffLine(line) {
  const op = "+~-".includes(line[0]) && line[1] === " " ? line[0] : "~";
  const rest = op === line[0] ? line.slice(2) : line;
  const sp = rest.indexOf(" ");
  const kind = sp < 0 ? rest : rest.slice(0, sp);
  const tail = sp < 0 ? "" : rest.slice(sp + 1);
  let id = tail, detail = "";
  const colon = tail.indexOf(": ");
  const named = tail.match(/^(.*?) \((.*)\)$/);
  if (colon >= 0) { id = tail.slice(0, colon); detail = tail.slice(colon + 2); }
  else if (named) { id = named[1]; detail = named[2]; }
  return { op, kind, id: id.trim(), detail, line };
}
const OP = { "+": ["added", "add"], "~": ["changed", "mod"], "-": ["removed", "del"] };

async function reviewDraft(key) {
  if (S.tab !== "drafts") return;
  const box = $("review") || $("view");
  clear(box).append(UI.spinner("Loading the publication preview…"));
  let pv = null;
  try { pv = await get("/api/draft/preview", { area: key }); } catch (e) { pv = null; }
  const revs = await get("/api/revisions", { area: key });
  clear(box).append(el("h2", {}, `Review ${key}`));
  S.review = S.review || "changes";
  if (pv) {
    const val = pv.validation || {};
    const pending = pv.diff.pending || val.pending;
    const entries = (pv.diff.lines || []).map(parseDiffLine);
    const count = (op) => entries.filter((e) => e.op === op).length;
    const errs = val.errors || [], warns = val.warnings || [];
    box.append(
      pv.stale ? el("div", { class: "notice warn" }, "The live version changed since this draft began: publishing would overwrite those changes. Review them, then publish with “overwrite live changes”.") : el("div", { class: "notice ok" }, "No live changes since the draft began."),
      el("div", { class: "summary-cards" },
        el("div", { class: "scard add" }, el("div", { class: "n" }, String(count("+"))), el("div", { class: "l" }, "added")),
        el("div", { class: "scard mod" }, el("div", { class: "n" }, String(count("~"))), el("div", { class: "l" }, "changed")),
        el("div", { class: "scard del" }, el("div", { class: "n" }, String(count("-"))), el("div", { class: "l" }, "removed")),
        el("div", { class: `scard${errs.length ? " del" : ""}` }, el("div", { class: "n" }, val.pending ? "…" : String(errs.length)), el("div", { class: "l" }, "errors")),
        el("div", { class: `scard${warns.length ? " mod" : ""}` }, el("div", { class: "n" }, val.pending ? "…" : String(warns.length)), el("div", { class: "l" }, "warnings"))));
    if (pv.diff.total > entries.length) box.append(el("p", { class: "muted" }, `Showing the first ${entries.length} of ${pv.diff.total} changes.`));
    if (pv.evacuated && pv.evacuated.length) box.append(el("div", { class: "notice warn" }, `${pv.evacuated.length} occupant(s) of removed rooms will be moved to the start room.`));
    const tabs = [["changes", `Changes (${pv.diff.pending ? "…" : pv.diff.total})`], ["validation", `Validation (${val.pending ? "…" : errs.length + warns.length})`], ["history", `History (${revs.revisions.length})`]];
    const body = el("div");
    box.append(el("div", { class: "subtabs", role: "tablist" }, ...tabs.map(([id, label]) => el("button", { role: "tab", "aria-selected": String(S.review === id), class: S.review === id ? "on" : "", onclick: () => { S.review = id; reviewDraft(key); } }, label))), body);
    if (S.review === "changes") {
      if (pv.diff.pending) body.append(el("p", { class: "muted" }, `Changes: ${pv.diff.message} — refreshing shortly`));
      else {
        const kinds = [...new Set(entries.map((e) => e.kind))].sort();
        body.append(UI.table([
          { key: "op", label: "Change", render: (e) => el("span", { class: `op ${OP[e.op][1]}` }, OP[e.op][0]), sort: (e) => OP[e.op][0] },
          { key: "kind", label: "Kind" }, { key: "id", label: "Id" }, { key: "detail", label: "What changed" }
        ], { id: "review-changes", rows: entries, rowKey: (e) => e.line, onOpen: (e) => entityDiff(key, e),
          filters: [{ key: "op", label: "Change", options: [["+", "added"], ["~", "changed"], ["-", "removed"]] }, { key: "kind", label: "Kind", options: kinds.map((k) => [k, k]) }],
          actions: (e) => [{ label: "Compare", run: () => entityDiff(key, e) }, ...(e.op !== "-" && (e.kind === "room" || e.kind === "prototype") && key !== "geography" ? [{ label: "Edit", run: () => openEntity(key, e) }] : [])],
          empty: "No changes in this draft.", searchPlaceholder: "Search changes" }));
      }
    } else if (S.review === "validation") {
      if (val.pending) body.append(el("p", { class: "muted" }, "Validating in the background — this refreshes in a moment."));
      else {
        body.append(el("p", { class: errs.length ? "error" : "ok" }, errs.length ? `${errs.length} error(s) must be fixed before players can use these changes safely.` : "No errors."));
        for (const e of errs) body.append(el("div", { class: "notice err" }, e));
        for (const w of warns) body.append(el("div", { class: "notice warn" }, `warning: ${w}`));
      }
    } else historyTable(body, key, revs);
    const msg = el("input", { placeholder: "What this publication changes (kept in the history)", "aria-label": "revision message", id: "pub-msg" });
    const force = el("input", { type: "checkbox", id: "pub-force" });
    box.append(el("div", { class: "row" }, msg, pv.stale ? el("label", { class: "toggle", for: "pub-force" }, force, "overwrite live changes") : "",
      el("button", { class: "primary", disabled: pv.can_publish === false || pending ? true : null, onclick: () => publishDraft(key, msg.value, force.checked, { added: count("+"), changed: count("~"), removed: count("-"), errs, warns, stale: pv.stale }) },
        pv.can_publish === false ? "Publishing needs a reviewer" : "Publish…"),
      el("button", { class: "danger", onclick: async () => {
        if (await UI.confirm(`Discard the draft of ${key}?`, "Every change in it is lost. The live version is not touched.", { danger: true, confirm: "Discard draft" })) api("/api/draft/discard", { area: key }).then(() => { refreshBadge(); loadTree(); viewDrafts(); });
      } }, "Discard draft…")));
    if (pending) setTimeout(() => reviewDraft(key), 1500);
  } else {
    box.append(el("p", { class: "muted" }, "No draft: the live version is current."));
    const body = el("div"); box.append(el("h3", {}, "History"), body); historyTable(body, key, revs);
  }
  if (revs.rolling_back) { box.append(el("div", { class: "notice warn" }, "A rollback is running in the background…")); setTimeout(() => reviewDraft(key), 1500); }
  if (revs.rollback_error) box.append(el("div", { class: "notice err" }, `The last rollback failed: ${revs.rollback_error}`));
}
async function publishDraft(key, message, force, sum) {
  const details = el("div", {},
    el("div", { class: "summary-cards" }, ...[["add", sum.added, "added"], ["mod", sum.changed, "changed"], ["del", sum.removed, "removed"]].map(([c, n, l]) => el("div", { class: `scard ${c}` }, el("div", { class: "n" }, String(n)), el("div", { class: "l" }, l)))),
    sum.errs.length ? el("div", { class: "notice err" }, `${sum.errs.length} validation error(s): the server refuses to publish if they would break the world.`) : "",
    sum.warns.length ? el("div", { class: "notice warn" }, `${sum.warns.length} warning(s).`) : "",
    sum.stale ? el("div", { class: "notice warn" }, force ? "Live changes made since the draft began will be overwritten." : "The live version changed since the draft began: the server will refuse unless you overwrite live changes.") : "",
    el("p", { class: "muted" }, `Message: ${message || "(none)"}`));
  if (!(await UI.confirm(`Publish ${key}?`, "Players will see these changes. It is recorded as a revision you can roll back.", { confirm: "Publish", details, wide: true }))) return;
  const r = await api("/api/draft/publish", { area: key, message, force });
  toast(r.accepted ? r.message : `Published ${key} as revision ${r.revision}`); activity("publish", `${key}${r.revision ? ` revision ${r.revision}` : ""}`, "ok");
  refreshBadge(); loadTree(); viewDrafts();
}
function historyTable(body, key, revs) {
  body.append(UI.table([
    { key: "n", label: "Revision", num: true, sort: (r) => r.n }, { key: "at", label: "When", render: (r) => (r.at || "").slice(0, 16).replace("T", " ") },
    { key: "by", label: "By" }, { key: "kind", label: "Kind" }, { key: "message", label: "Message" }
  ], { id: "revisions", rows: revs.revisions, rowKey: (r) => String(r.n), empty: "No revisions yet.",
    actions: (r) => [{ label: "Diff", run: () => revisionDiff(key, r) }, { label: "Roll back…", danger: true, run: async () => {
      if (!(await UI.confirm(`Roll ${key} back to revision ${r.n}?`, "The live version becomes revision " + r.n + " again. This is recorded as a new revision, so it can itself be undone.", { danger: true, confirm: "Roll back" }))) return;
      const x = await api("/api/revision/rollback", { area: key, n: r.n }); if (!x.accepted) toast(`Rolled back (revision ${x.revision})`); reviewDraft(key);
    } }] }));
}
async function revisionDiff(key, r) {
  let dd = await get("/api/revision/diff", { area: key, a: r.n });
  while (dd.accepted) { await new Promise((ok) => setTimeout(ok, 1000)); dd = await get("/api/revision/diff", { area: key, a: r.n }); }
  const entries = dd.lines.map(parseDiffLine);
  modal(el("h2", {}, `Revision ${r.n} → live`), entries.length ? el("table", {}, ...entries.map((e) => el("tr", {}, el("td", {}, el("span", { class: `op ${OP[e.op][1]}` }, OP[e.op][0])), el("td", {}, e.kind), el("td", {}, e.id), el("td", {}, e.detail))))
    : el("p", { class: "muted" }, "Same as live."));
}
// One entity, live beside draft: the changed fields first.
// What a review line compares (1.0.0): rooms and prototypes; an area's
// own settings; for the geography, zones (lines name them by level),
// terrains, global records ("global <type> <id>") and, from a zone,
// one of its records. The server decides what this role may see.
const GEO_LEVEL_KINDS = new Set(["zone", "world", "continent", "region", "subregion", "country", "province", "district", "city", "town", "village", "kingdom", "realm"]);
function entityQuery(key, e) {
  if (key === "geography") {
    if (e.kind === "global") { const [type, ...rest] = e.id.split(" "); return rest.length ? { kind: type, id: rest.join(" "), where: "global" } : null; }
    if (e.kind === "terrain") return { kind: "terrain", id: e.id };
    if (e.where) return { kind: e.kind, id: e.id, where: e.where };
    if (e.id && !e.id.includes(" ") && (GEO_LEVEL_KINDS.has(e.kind) || /^[a-z_]+$/.test(e.kind))) return { kind: "zone", id: e.id };
    return null;
  }
  if (e.kind === "area") return { kind: "area", id: key, focus: e.id };
  if (e.kind === "room" || e.kind === "prototype") return e.id ? { kind: e.kind, id: e.id } : null;
  return e.id ? { kind: e.kind, id: e.id } : null;
}
async function entityDiff(key, e) {
  const query = entityQuery(key, e);
  if (!query) { modal(el("h2", {}, `${OP[e.op][0]} ${e.kind} ${e.id}`), el("pre", {}, e.line)); return; }
  let d;
  const params = { area: key, kind: query.kind, id: query.id };
  if (query.where) params.where = query.where;
  try { d = await api(`/api/draft/entity?${q(params)}`, undefined, { quiet: true }); }
  catch (err) { modal(el("h2", {}, `${e.kind} ${e.id}`), el("pre", {}, e.line), el("p", { class: "muted" }, err.message)); return; }
  const show = (v) => (v === undefined ? "(not set)" : JSON.stringify(v, null, 1));
  const title = query.kind === "area" ? `area ${key} settings` : `${query.kind} ${query.id}${query.where && query.where !== "global" ? ` in ${query.where}` : query.where ? " (global)" : ""}`;
  const parts = [el("h2", {}, `${OP[e.op][0]}: ${title}`)];
  const hidden = d.hidden || [];
  for (const side of hidden) parts.push(el("p", { class: "muted" }, `The ${side} version isn't one you may see.`));
  if (!d.live && !hidden.includes("live")) parts.push(el("p", { class: "ok" }, "New in this draft."));
  if (!d.draft && !hidden.includes("draft")) parts.push(el("p", { class: "error" }, "Removed in this draft."));
  if (d.live && d.draft) {
    // (a settings line names one key: it comes first)
    const keys = query.focus && d.changed.includes(query.focus) ? [query.focus, ...d.changed.filter((k) => k !== query.focus)] : d.changed;
    parts.push(el("p", { class: "muted" }, keys.length ? `${keys.length} field(s) differ: ${keys.join(", ")}` : "No differences you may see."));
    for (const k of keys) parts.push(el("div", { class: "diff-key" }, k), el("div", { class: "diff2" }, el("div", {}, el("div", { class: "kind" }, "Live"), el("pre", {}, show(d.live[k]))), el("div", {}, el("div", { class: "kind" }, "Draft"), el("pre", {}, show(d.draft[k])))));
    // A zone's records, one by one.
    if (query.kind === "zone" && keys.includes("records")) {
      const recs = [];
      const lr = d.live.records || {}, dr = d.draft.records || {};
      for (const t of new Set([...Object.keys(lr), ...Object.keys(dr)])) {
        for (const id of new Set([...Object.keys(lr[t] || {}), ...Object.keys(dr[t] || {})])) {
          const a = (lr[t] || {})[id], b = (dr[t] || {})[id];
          if (JSON.stringify(a) !== JSON.stringify(b)) recs.push({ op: a === undefined ? "+" : b === undefined ? "-" : "~", kind: t, id, where: `zone:${query.id}`, line: `${t} ${id}` });
        }
      }
      if (recs.length) parts.push(el("div", { class: "row" }, ...recs.map((r) => el("button", { class: "ghost", onclick: () => entityDiff(key, r) }, `${OP[r.op][0]} ${r.kind} ${r.id}`))));
    }
  } else parts.push(el("pre", {}, show(d.live || d.draft)));
  if (key !== "geography" && e.op !== "-" && (e.kind === "room" || e.kind === "prototype")) parts.push(el("div", { class: "row" }, el("button", { onclick: () => { closeModal(); openEntity(key, e); } }, "Edit in the draft")));
  modal(...parts);
}
async function openEntity(key, e) {
  if (S.area !== key) await openArea(key);
  if (e.kind === "room") { showTab("map"); selectRoom(e.id).then(() => zoomTo([e.id])); }
  else if (e.kind === "prototype") editProto(e.id);
}

boot();

// ---------------------------------------------------------------- combat
async function viewCombat() {
  const v = clear($("view"));
  S.combatView = S.combatView || "definitions";
  const views = [["definitions", "Designer"], ["attack", "Attack preview"], ["space", "Trajectory & area"], ["simulator", "Simulator"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.combatView === id ? " active" : ""), onclick: () => { S.combatView = id; showTab("combat"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/combat/defs");
  S.combatDefs = d;
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Combat is not enabled (add the \"combat\" pack, or one of your own, to game.content_packs)."));
  ({ definitions: combatDefinitions, attack: combatAttack, space: combatSpace, simulator: combatSimulator, live: combatLive })[S.combatView](body, d);
}
function combatDefsOf(d) { return d.draft || d.live; }
function combatSummary(type, x) {
  switch (type) {
    case "combat_action": return [x.category, x.cost && `cost ${Object.entries(x.cost).map(([k, n]) => `${n} ${k}`).join(", ")}`, x.cooldown && `cooldown ${x.cooldown}s`].filter(Boolean).join(", ");
    case "range_band": return `${x.meters ?? "?"} m${x.melee ? ", melee" : ""}`;
    case "projectile_type": return `${x.behavior || "direct"}, speed ${x.speed ?? "?"}`;
    case "area_pattern": return `${x.shape || "single"}, ${x.rooms || 1} rooms`;
    case "combat_scenario": return `${(x.sides || []).map((sd) => sd.name).join(" vs ")}, ${x.battles || 100} battles`;
    case "death_policy": return x.outcome || "";
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function combatDefinitions(body, d) {
  const defs = combatDefsOf(d);
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft; revisions keep every published version for rollback)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("combat_policy", "default") }, "Policy…")));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "combat_policy") continue;
    const list = defs[type] || [];
    const det = el("details", {}, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, combatSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
}
function combatBuild(label, saved) {
  const stats = el("input", { value: saved.stats || "all=20", title: "statistics: all=20, strength=30, ..." });
  const weapon = el("input", { value: saved.weapon || "", placeholder: "weapon prototype (area:key)" });
  const armor = el("input", { value: saved.armor || "", placeholder: "armour prototypes, comma separated" });
  const ammo = el("input", { value: saved.ammo || "", placeholder: "ammunition prototype x count" });
  const read = () => {
    const st = {};
    for (const part of stats.value.split(",")) { const [k, n] = part.split("=").map((x) => x.trim()); if (k && n) st[k] = Number(n); }
    const out = { stats: st };
    if (weapon.value.trim()) out.weapon = weapon.value.trim();
    if (armor.value.trim()) out.armor = armor.value.split(",").map((x) => x.trim()).filter(Boolean);
    const m = ammo.value.trim().match(/^(\S+)(?:\s*x\s*(\d+))?$/);
    if (m) out.ammo = { proto: m[1], count: Number(m[2] || 20) };
    Object.assign(saved, { stats: stats.value, weapon: weapon.value, armor: armor.value, ammo: ammo.value });
    return out;
  };
  return { node: el("fieldset", {}, el("legend", {}, label), el("label", {}, "stats ", stats), el("label", {}, " weapon ", weapon),
    el("label", {}, " armour ", armor), el("label", {}, " ammo ", ammo)), read };
}
function combatAttack(body, d) {
  const defs = combatDefsOf(d);
  S.combatAtk = S.combatAtk || { a: {}, b: {} };
  const a = combatBuild("Attacker", S.combatAtk.a), b = combatBuild("Defender", S.combatAtk.b);
  const action = el("select", {}, ...(defs.combat_action || []).filter((x) => /attack/.test(x.category || "")).map((x) => el("option", { value: x.id }, x.name || x.id)));
  const defense = el("select", {}, ...["(stance)", "dodge", "block", "parry", "none"].map((x) => el("option", { value: x === "(stance)" ? "" : x }, x)));
  const rooms = el("input", { type: "number", value: 0, min: 0, max: 10, style: "width:4em" });
  const trials = el("input", { type: "number", value: 300, min: 1, max: 2000, style: "width:6em" });
  const out = el("div");
  const run = async () => {
    clear(out).append(el("p", { class: "muted" }, "running in the simulation sandbox…"));
    try {
      const r = (await api("/api/combat/preview/attack", { attacker: a.read(), defender: b.read(), action: action.value,
        defense: defense.value || undefined, rooms: Number(rooms.value), trials: Number(trials.value), draft: !!d.draft })).result;
      const pct = (x) => `${(100 * (x || 0)).toFixed(1)}%`;
      clear(out).append(
        el("p", {}, `${r.resolved}/${r.trials} resolved` + (r.timing ? ` · prep ${r.timing.prep}s, execute ${r.timing.exec}s, recover ${r.timing.recovery}s` : "") +
          ` · costs ${Object.entries(r.costs).map(([k, n]) => `${n} ${k}`).join(", ") || "none"}`),
        Object.keys(r.errors).length ? el("ul", {}, ...Object.entries(r.errors).map(([m, n]) => el("li", { class: "error" }, `${m} (${n}×)`))) : "",
        el("table", {}, ...Object.entries(r.rates).sort().map(([k, x]) => el("tr", {}, el("td", {}, k.replace(/_/g, " ")), el("td", {}, pct(x))))),
        el("p", {}, `damage: raw ${r.damage.avg_raw}, prevented ${r.damage.avg_prevented}, final ${r.damage.avg_final} (min ${r.damage.min}, max ${r.damage.max})`),
        el("table", {}, ...Object.entries(r.damage.distribution || {}).map(([k, n]) => el("tr", {}, el("td", {}, k), el("td", {}, String(n)),
          el("td", {}, el("div", { style: `background:#69c;height:.8em;width:${Math.round(300 * n / Math.max(1, r.resolved))}px` }))))),
        r.example ? el("details", {}, el("summary", {}, "One traced strike (value sources: controller, combatant, weapon, target, environment)"),
          el("pre", {}, JSON.stringify(r.example, null, 2))) : "");
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  body.append(a.node, b.node, el("div", { class: "row" }, "action ", action, " defense ", defense, " rooms apart ", rooms, " trials ", trials,
    el("button", { onclick: run }, "Preview")), out);
}
function combatSpace(body, d) {
  const defs = combatDefsOf(d);
  const room = el("input", { value: S.combatRoom || "", placeholder: "room id (area:key)" });
  const dir = el("input", { value: "north", style: "width:6em" });
  const arcing = el("input", { type: "checkbox" });
  const pat = el("select", {}, ...(defs.area_pattern || []).map((x) => el("option", { value: x.id }, x.name || x.id)));
  const out = el("div");
  const traj = async () => {
    S.combatRoom = room.value;
    try {
      const r = await api("/api/combat/preview/trajectory", { room: room.value.trim(), direction: dir.value.trim(), arcing: arcing.checked });
      clear(out).append(el("h3", {}, `From ${r.from} toward ${r.direction}`), r.steps.length ? el("table", {},
        el("tr", {}, ...["room", "exit", "metres", "sight", "effect", "blocked by"].map((h) => el("th", {}, h))),
        ...r.steps.map((x) => el("tr", {}, el("td", {}, `${x.name} `, el("span", { class: "muted" }, x.room)), el("td", {}, x.exit),
          el("td", {}, String(x.meters)), el("td", {}, x.sight ? "yes" : "no"), el("td", {}, x.effect ? "yes" : "no"), el("td", {}, x.blocked_by || "")))) :
        el("p", {}, "Nothing that way."));
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  const area = async () => {
    S.combatRoom = room.value;
    try {
      const r = await api("/api/combat/preview/area", { room: room.value.trim(), pattern: pat.value, direction: dir.value.trim() });
      clear(out).append(el("h3", {}, `${pat.value} from ${r.center}`), el("ul", {}, ...r.rooms.map((x) => el("li", {}, `${x.name} (${x.room}), depth ${x.depth}`))),
        r.excluded_safe ? el("p", { class: "muted" }, "Fewer rooms than the pattern allows (safe rooms, closed doors or the area limit).") : "");
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  body.append(el("div", { class: "row" }, room, " direction ", dir, el("label", {}, " arcing ", arcing), el("button", { onclick: traj }, "Trajectory")),
    el("div", { class: "row" }, "pattern ", pat, el("button", { onclick: area }, "Area")), out);
}
function combatReport(r) {
  const pct = (x) => `${(100 * x).toFixed(1)}%`;
  return el("div", {},
    el("p", {}, `${r.scenario}: ${r.battles} battles in ${r.seconds} s (seed ${r.seed}) · draws ${r.draws} · average ${r.avg_duration} s, 95th percentile ${r.duration_p95} s`),
    el("table", {}, el("tr", {}, ...["side", "wins", "95% CI", "damage/battle", "hit", "defended", "crits", "survival"].map((h) => el("th", {}, h))),
      ...Object.entries(r.sides).map(([name, sd]) => el("tr", {}, el("td", {}, name), el("td", {}, pct(sd.win_rate)), el("td", {}, `${pct(sd.win_ci[0])}–${pct(sd.win_ci[1])}`),
        el("td", {}, String(sd.avg_damage)), el("td", {}, pct(sd.hit_rate)), el("td", {}, pct(sd.defense_rate)), el("td", {}, pct(sd.crit_rate)), el("td", {}, pct(sd.survival_rate))))),
    (r.flags || []).length ? el("ul", {}, ...r.flags.map((f) => el("li", { class: "warn" }, f))) : "",
    el("button", { onclick: () => { const a = el("a", { href: URL.createObjectURL(new Blob([JSON.stringify(r, null, 2)], { type: "application/json" })), download: `${r.scenario}-report.json` }); a.click(); } }, "Export report"));
}
function combatSimulator(body, d) {
  const defs = combatDefsOf(d);
  const sc = el("select", {}, ...(defs.combat_scenario || []).map((x) => el("option", { value: x.id }, x.name || x.id)));
  const battles = el("input", { type: "number", value: 200, min: 1, max: 100000, style: "width:7em" });
  const seed = el("input", { placeholder: "seed (scenario default)", style: "width:10em" });
  const out = el("div");
  const run = async () => {
    clear(out).append(el("p", { class: "muted" }, "simulating in a separate process…"));
    try {
      const res = await api("/api/combat/simulate", { scenario: sc.value, battles: Number(battles.value), seed: seed.value ? Number(seed.value) : undefined, draft: !!d.draft });
      if (res.job) {
        const poll = async () => {
          const j = await get(`/api/combat/job?${q({ id: res.job })}`);
          if (j.state === "running") { clear(out).append(el("p", { class: "muted" }, `job ${j.id} running…`)); setTimeout(poll, 1500); return; }
          clear(out).append(j.error ? el("p", { class: "error" }, j.error) : combatReport(j.result));
        };
        poll();
      } else clear(out).append(combatReport(res.result));
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  const idx = el("input", { type: "number", value: 0, min: 0, style: "width:5em" });
  const replay = async () => {
    try {
      const r = (await api("/api/combat/replay", { scenario: sc.value, seed: Number(seed.value || (defs.combat_scenario.find((x) => x.id === sc.value) || {}).seed || 1), index: Number(idx.value) })).result;
      clear(out).append(el("p", {}, `winner ${r.winner ?? "none"} after ${r.duration} s · health ${JSON.stringify(r.health)}`),
        el("pre", {}, (r.entries || []).map((e) => `${e.t}s ${e.action} ${e.combatant}→${e.target}: ${e.contact}${e.final != null ? ` ${e.final}` : ""}`).join("\n")));
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message || String(e))); }
  };
  body.append(el("div", { class: "row" }, sc, " battles ", battles, " ", seed, el("button", { onclick: run }, "Simulate")),
    el("div", { class: "row" }, "replay battle # ", idx, el("button", { onclick: replay }, "Replay")), out);
}
async function combatLive(body) {
  let r;
  try { r = await get("/api/combat/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  const s = r.summary;
  body.append(el("p", {}, `${s.engagements} engagements, ${s.fighters} fighters, ${s.projectiles} projectiles in flight, ${s.timeline} scheduled`),
    el("table", {}, el("tr", {}, ...["engagement", "mode", "members", "log", ""].map((h) => el("th", {}, h))),
      ...r.engagements.map((e) => el("tr", {}, el("td", {}, e.id), el("td", {}, e.mode), el("td", {}, e.members.map((m) => `${m.name} (${m.health ?? "?"})`).join(", ")),
        el("td", {}, String(e.entries)),
        el("td", {}, el("button", { onclick: async () => { await api("/api/combat/peace", { engagement: e.id }); showTab("combat"); } }, "End"),
          el("button", { onclick: async () => { const l = await get(`/api/combat/log?${q({ engagement: e.id })}`);
            const a = el("a", { href: URL.createObjectURL(new Blob([l.lines.map((x) => JSON.stringify(x)).join("\n")], { type: "application/x-ndjson" })), download: `${e.id}.jsonl` }); a.click(); } }, "Log"))))));
}

// ---------------------------------------------------------------- vehicles and mounts
async function viewVehicles() {
  const v = clear($("view"));
  S.vehView = S.vehView || "definitions";
  const views = [["definitions", "Designer"], ["preview", "Vehicle preview"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.vehView === id ? " active" : ""), onclick: () => { S.vehView = id; showTab("vehicles"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/vehicles/defs");
  S.vehDefs = d;
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Vehicles are not enabled (add the \"vehicles\" pack, or one of your own, to game.content_packs)."));
  ({ definitions: vehDefinitions, preview: vehPreview, live: vehLive })[S.vehView](body, d);
}
function vehSummary(type, x) {
  switch (type) {
    case "vehicle_category": return [x.nature, x.scale && `scale ${x.scale}`, x.controller && `controller ${x.controller}`].filter(Boolean).join(", ");
    case "vehicle_scale": return `rank ${x.rank ?? 0}, size ${x.size ?? "?"}${x.room_size ? `, needs ${x.room_size} rooms` : ""}`;
    case "movement_mode": return [x.medium, x.indoors ? "indoors" : "", (x.terrains || []).length ? `${x.terrains.length} terrains` : "any terrain"].filter(Boolean).join(", ");
    case "movement_profile": return Object.keys(x.modes || {}).join(", ");
    case "crew_role": return (x.capabilities || []).join(" ");
    case "vehicle_interior": return `${Object.keys(x.rooms || {}).length} rooms${Object.keys(x.bays || {}).length ? `, ${Object.keys(x.bays).length} bays` : ""}`;
    case "power_system": return [x.resource, (x.channels || []).join("/")].filter(Boolean).join(", ");
    case "vehicle_state": return (x.restricts || []).length ? `restricts ${x.restricts.join(", ")}` : "";
    case "control_policy": return [x.description ? String(x.description).slice(0, 40) : "",
      (x.mounted_combat || x.mounted_modes) && `mounted: ${x.mounted_combat || (x.mounted_modes || [])[0]}${(x.mounted_modes || []).length ? ` (${x.mounted_modes.join("/")})` : ""}`,
      x.rider_weapons === false && "riders fight through the mount"].filter(Boolean).join(", ");
    case "vehicle_blueprint": return `${x.chassis || "?"}, ${(x.stages || []).length} stages`;
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function vehDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft; revisions keep every published version for rollback)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("vehicle_policy", "default") }, "Policy…")));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "vehicle_policy") continue;
    const list = defs[type] || [];
    const det = el("details", {}, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, vehSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("h3", {}, "Prototypes"), el("p", { class: "muted" }, "Mounts, vehicles, mechs, ships and drones are prototypes with a \"vehicle\" field (edit them in Objects / NPCs); components are items with gear \"vehicle\" data."),
    el("table", {}, el("tr", {}, ...["prototype", "name", "kind", "category", "layout", ""].map((h) => el("th", {}, h))),
      ...d.prototypes.map((p) => el("tr", {}, el("td", {}, p.id), el("td", {}, p.name), el("td", {}, p.kind), el("td", {}, p.category || "-"), el("td", {}, p.layout || "-"),
        el("td", {}, el("button", { onclick: () => { S.vehPreviewProto = p.id; S.vehView = "preview"; showTab("vehicles"); } }, "Preview"))))));
}
function vehPreview(body, d) {
  S.vehComps = S.vehComps || {};
  const protoSel = el("select", {}, ...d.prototypes.map((p) => el("option", { value: p.id, selected: p.id === S.vehPreviewProto }, `${p.name} (${p.id})`)));
  const comps = el("textarea", { rows: 4, cols: 60, placeholder: "slot = item prototype, one per line (mech_right_arm = motorpool:autocannon)" }, S.vehComps[protoSel.value] || "");
  const pilot = el("input", { value: S.vehPilot || "reflexes=40", title: "a would-be pilot's statistics: reflexes=40, perception=30" });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    const components = {};
    for (const line of comps.value.split("\n")) { const [k, v] = line.split("=").map((x) => x && x.trim()); if (k && v) components[k] = v; }
    const controller = {};
    for (const part of pilot.value.split(",")) { const [k, n] = part.split("=").map((x) => x.trim()); if (k && n) controller[k] = Number(n); }
    S.vehComps[protoSel.value] = comps.value; S.vehPilot = pilot.value; S.vehPreviewProto = protoSel.value;
    clear(out);
    let r;
    try { r = await api("/api/vehicles/preview", { prototype: protoSel.value, components, controller, draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    vehRenderPreview(out, r);
  };
  body.append(el("div", { class: "row" }, el("label", {}, "vehicle ", protoSel), el("label", {}, " pilot ", pilot), el("label", {}, " draft definitions ", useDraft)),
    el("div", {}, comps), el("div", { class: "toolbar" }, el("button", { onclick: run }, "Preview")),
    el("p", { class: "muted" }, "Computed from prototypes and definitions only: nothing is spawned. Components: " +
      d.components.map((c) => `${c.id} [${c.slots.join("/")}]`).join(", ")), out);
  protoSel.onchange = () => { comps.value = S.vehComps[protoSel.value] || ""; run(); };
  if (d.prototypes.length) run();
}
function vehTable(rows, head) {
  return el("table", {}, head ? el("tr", {}, ...head.map((h) => el("th", {}, h))) : "", ...rows.map((r) => el("tr", {}, ...r.map((c) => el("td", {}, c == null ? "-" : String(c))))));
}
function vehRenderPreview(out, r) {
  if (r.problems && r.problems.length) out.append(el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  out.append(el("h3", {}, `${r.name} · ${r.category || "?"} · ${r.nature} · scale ${r.scale} (rank ${r.scale_rank})`));
  out.append(el("h4", {}, "Effective statistics"), vehTable(Object.entries(r.statistics || {}).map(([k, s]) => [s.name || k, s.base, s.effective, s.effective !== s.base ? `${s.effective > s.base ? "+" : ""}${(s.effective - s.base).toFixed(1)}` : ""]), ["statistic", "base", "effective", "components"]));
  out.append(el("h4", {}, "Resources"), vehTable(Object.entries(r.resources || {}).map(([k, n]) => [k, n])));
  const e = r.engineering || {};
  out.append(el("h4", {}, "Power, mass, heat, cargo"), vehTable([["mass", e.mass], ["power output", e.power], ["power draw", `${e.total_draw} (${Object.entries(e.draw || {}).map(([c, n]) => `${c} ${n}`).join(", ")})`],
    ["heat / cooling", `${e.heat} / ${e.cooling}`], ["cargo capacity", e.cargo_capacity], ["thrust", e.thrust], ["shield", e.shield], ["armour protection", e.protection]]));
  if (r.power) out.append(el("p", {}, `Power system ${r.power.system}: ${r.power.resource || "-"}; channels ${Object.entries(r.power.allocation || {}).map(([c, n]) => `${c} ${n}%`).join(", ")}`));
  out.append(el("h4", {}, "Movement"), vehTable(Object.entries(r.movement || {}).map(([k, m]) => [`${m.name || k}${m.default ? " (default)" : ""}`, m.medium, `${m.seconds_per_room}s / room`,
    Object.entries(m.cost_per_room || {}).map(([res, n]) => `${n} ${res}`).join(", "), m.terrains.length ? m.terrains.join(" ") : "any", m.denied.join(" "), m.indoors ? "yes" : "no"]),
    ["mode", "medium", "full throttle", "cost", "terrains", "denied", "indoors"]));
  const a = r.armor || {};
  out.append(el("h4", {}, "Armour and damage"), el("p", {}, `${a.vital} ${a.vital_max ?? "-"}, structural durability ${a.structural_durability ?? "-"}, protection ${a.protection}, shield ${a.shield}; ` +
    `a person-scale weapon does ×${a.personal_weapon_factor} damage (scale policy)`),
    vehTable(Object.entries(a.parts || {}).map(([part, fx]) => [part, fx.map((x) => `below ${x.below}%: ${[x.disable && `disables ${x.disable.join(",")}`, x.weapons && `weapons ${x.weapons.join(",")}`, x.mobility != null && `mobility ×${x.mobility}`, x.state && `state ${x.state}`, x.leak && `leaks ${Object.keys(x.leak).join(",")}`].filter(Boolean).join(" ")}`).join("; ")]), ["part", "effects"]));
  out.append(el("h4", {}, "Positions"), vehTable(Object.entries(r.positions || {}).map(([k, p]) => [p.name, p.role, p.seats, p.controls ? "controls" : "", (p.capabilities || []).join(" "), p.protection ?? "-", p.room || "", (p.weapons || []).join(",")]),
    ["position", "role", "seats", "", "capabilities", "protection", "station", "weapons"]));
  out.append(el("h4", {}, "Installed and free"), vehTable((r.components || []).map((c) => [c.slot, c.name || c.item, c.kind])),
    el("p", { class: "muted" }, `free: ${Object.entries(r.free_slots || {}).map(([k, n]) => `${k}×${n}`).join(", ") || "none"}`));
  out.append(el("h4", {}, "Weapon compatibility"), vehTable(Object.entries(r.weapons || {}).map(([id, w]) => [w.name || id, w.size, w.draw, w.fits.join(", ") || "doesn't fit", w.free.join(", ")]),
    ["weapon", "size", "draw", "fits", "free now"]));
  if (r.control) out.append(el("h4", {}, "What combat reads (control policy)"), vehTable(Object.entries(r.control).map(([k, c]) => [k, c.from_vehicle, c.from_controller, c.total]),
    ["combat statistic", "from the vehicle", "from the pilot", "total"]));
  if (r.interior) out.append(el("p", {}, `Interior: ${r.interior.rooms.join(", ")}${Object.keys(r.interior.bays).length ? `; bays ${Object.entries(r.interior.bays).map(([k, b]) => `${k} (${b.capacity})`).join(", ")}` : ""}`));
}
async function vehLive(body) {
  let r;
  try { r = await get("/api/vehicles/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("p", {}, Object.entries(r.summary || {}).map(([k, n]) => `${k} ${n}`).join(" · ")),
    el("table", {}, el("tr", {}, ...["vehicle", "where", "owner", "state", "aboard", ""].map((h) => el("th", {}, h))),
      ...r.vehicles.map((v) => el("tr", {}, el("td", {}, `${v.name} `, el("span", { class: "muted" }, v.id)), el("td", {}, v.room || "-"), el("td", {}, v.owner),
        el("td", {}, `${v.state}${v.moving ? ", moving" : ""}${v.parked ? ", parked" : ""} (${v.mode})`),
        el("td", {}, Object.entries(v.aboard).map(([p, l]) => `${p}: ${l.join(", ")}`).join("; ") +
          (v.mounted ? ` — ${v.mounted.rider} rides ${v.mounted.mode}: ${v.mounted.fighting === "rider" ? "fights in person" : "the mount fights"}` : "")),
        el("td", {}, el("button", { onclick: async () => { await api("/api/vehicles/restore", { id: v.id }); showTab("vehicles"); } }, "Restore"))))));
}

// ---------------------------------------------------------------- environments and vessels
// Definitions are global records in the geography draft; the values of rooms
// and what equipment says are fields in their area's draft: undo, review,
// publishing and rollback are the ones everything else has.
const ENV_NEW = { gravity_profile: { min: 0, max: 1 }, exposure: { when: { medium: "ground" }, stages: [{ at: 0, message: "" }] }, environment_type: { medium: "ground" }, movement_capability: { media: ["ground"] },
  vehicle_drive: { charge: 10 }, hull_profile: { media: ["water"] }, life_support_system: { reserve: 120 }, combat_environment: { media: ["ground"] }, environment_trait: {}, atmosphere: { env: { oxygen: 100 } } };
const ENV_WORD = { environment_type: "kind of environment", atmosphere: "atmosphere", gravity_profile: "gravity profile", movement_capability: "way of moving", exposure: "exposure", environment_trait: "trait", hull_profile: "hull",
  life_support_system: "life support system", vehicle_drive: "long-distance drive", combat_environment: "rule for weapons" };
async function viewEnvirons() {
  const v = clear($("view")); S.envView = S.envView || "definitions";
  const views = [["definitions", "Definitions"], ["places", "Places"], ["protos", "Equipment and vessels"], ["preview", "Preview"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) => el("button", { class: "tool" + (S.envView === id ? " active" : ""), "aria-pressed": String(S.envView === id), onclick: () => { S.envView = id; showTab("environs"); } }, label))));
  const body = el("div"); v.append(body);
  const d = S.envDefs = await get("/api/environs/defs");
  if (!d.active) body.append(el("p", { class: "warn" }, "Environments are not in use: water, air and space are only colors on the map. Add the \"environments\" pack to game.content_packs, or definitions of your own here."));
  await ({ definitions: envDefinitions, places: envPlaces, protos: envProtos, preview: envPreview, live: envLive })[S.envView](body, d);
}
const envPairs = (h) => Object.entries(h || {}).map(([k, x]) => `${k.replace(/_/g, " ")} ${x}`).join(", ");
function envSummary(type, x) {
  const list = (l) => (Array.isArray(l) ? l.join("/") : "");
  return ({
    environment_type: () => [x.medium, envPairs(x.env), (x.needs || []).length && `needs ${x.needs.join(" or ")}`],
    atmosphere: () => [Object.entries(x.composition || {}).map(([g, n]) => `${g.replace(/_/g, " ")} ${n}%`).join(", "), envPairs(x.env)],
    gravity_profile: () => [`${x.min ?? "…"} to ${x.max ?? "…"} g`, x.cost != null && `cost ×${x.cost}`, x.falls != null && `falls ×${x.falls}`],
    movement_capability: () => [list(x.media), x.everyone ? "everyone" : "only with a flag, equipment or a trait", x.max_depth && `to ${x.max_depth} m deep`, x.max_altitude && `to ${x.max_altitude} m high`, x.skill && `skill ${x.skill}`],
    exposure: () => [x.measure ? `${x.measure.attribute} ${x.measure.above != null ? `above ${x.measure.above}` : `below ${x.measure.below}`}` : envPairs(Object.fromEntries(Object.entries(x.when || {}).map(([k, y]) => [k, JSON.stringify(y)]))), `up to ${x.severity || "damage"}`, `${(x.stages || []).length} stages`, x.enabled === false && "switched off"],
    environment_trait: () => [list(x.breathes) && `breathes ${list(x.breathes)}`, (x.grants || []).length && `can ${x.grants.join(", ")}`, envPairs(x.protects)],
    hull_profile: () => [list(x.media), x.max_depth && `to ${x.max_depth} m deep`, x.max_altitude && `to ${x.max_altitude} m high`, x.engine === false && "no engine", x.sealed && "sealed"],
    life_support_system: () => [x.resource && `uses ${x.resource}`, x.reserve && `${x.reserve} s reserve`, envPairs(x.env)],
    vehicle_drive: () => [x.range && `range ${x.range}`, x.charge && `charges ${x.charge} s`, envPairs(x.cost)],
    combat_environment: () => [list(x.media), `${(x.weapons || []).length} rules`]
  }[type] || (() => [x.description]))().filter(Boolean).join(" · ");
}
function envDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` + (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") + (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  if ((defs.problems || []).length) body.append(el("ul", {}, ...defs.problems.map((p) => el("li", { class: "error" }, p))));
  const off = Object.entries(d.switches || {}).filter(([, on]) => !on).map(([k]) => k);
  if (d.active) body.append(el("p", { class: "muted" }, off.length ? `Switched off in the configuration (environments.*): ${off.join(", ")}` : "Every mechanic is on (configuration: environments.*)."));
  for (const type of Object.keys(d.record_types)) {
    const list = defs[type] || []; const word = ENV_WORD[type] || type.replace(/_/g, " ");
    const det = el("details", { open: type === (S.envOpen || "environment_type"), ontoggle: (ev) => { if (ev.target.open) S.envOpen = type; } }, el("summary", {}, `${word}${/s$/.test(word) ? "" : "s"} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${word}`, [["id", ""]], (val) => statRecord(type, val.id.trim(), { name: val.id.trim().replace(/_/g, " "), ...(ENV_NEW[type] || {}) }), { help: "Lower-case letters, digits and _. It goes into the geography draft." }) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => { const { id, origin, ...data } = x;
      return el("tr", { title: x.description || "" }, el("td", {}, x.name || id), el("td", { class: "muted" }, id), el("td", { class: "muted" }, envSummary(type, x)), el("td", {}, el("span", { class: "chip" }, origin || "?")),
        el("td", {}, d.can_edit ? el("button", { "aria-label": `Edit ${id}`, onclick: () => statRecord(type, id, data) }, "Edit") : "")); })));
    body.append(det);
  }
}
async function envAreaSelect(change) {
  const r = await get("/api/environs/areas"); S.envArea = S.envArea && r.areas.some((a) => a.key === S.envArea) ? S.envArea : (r.areas.find((a) => Object.keys(a.unusual).length) || r.areas[0] || {}).key;
  return el("select", { "aria-label": "Area", onchange: (ev) => { S.envArea = ev.target.value; change(); } }, ...r.areas.map((a) => el("option", { value: a.key, selected: a.key === S.envArea }, `${a.name} (${a.key})${Object.keys(a.unusual).length ? ` — ${Object.entries(a.unusual).map(([k, n]) => `${n} ${k.toLowerCase()}`).join(", ")}` : ""}${a.ordinary ? " — older, not in use" : ""}`)));
}
async function envPlaces(body, d) {
  const out = el("div"); const odd = el("input", { type: "checkbox", checked: S.envOdd !== false, onchange: (ev) => { S.envOdd = ev.target.checked; draw(); } });
  const draw = async () => {
    const r = await get("/api/environs/places", { area: S.envArea }); clear(out);
    if (r.ordinary) out.append(el("p", { class: "warn" }, "This area is older than the environments of this game. Its rooms stay ordinary ones until an admin switches it on (Live)."));
    const normal = { temperature: 15, pressure: 1, oxygen: 100, gravity: 1, radiation: 0, toxicity: 0, corrosion: 0 };
    const rows = r.rooms.filter((x) => S.envOdd === false || x.medium !== "ground" || Object.entries(x.values).some(([k, [val]]) => k in normal && val !== normal[k]));
    const cols = d.place_fields.filter((f) => ["map_layer", "temperature", "pressure", "oxygen", "gravity"].includes(f) || rows.some((x) => x.values[f]));
    out.append(el("p", { class: "muted" }, `${rows.length} of ${r.total} rooms. Values in bold are the room's own; the rest come from its area, its atmosphere or its kind of place. Choose a value to change it; an empty value takes the room's own away.`),
      el("div", { class: "dt-scroll" }, el("table", {}, el("tr", {}, el("th", {}, "room"), ...cols.map((c) => el("th", {}, c.replace("map_layer", "kind").replace(/_/g, " ")))),
        ...rows.map((x) => el("tr", {}, el("td", {}, el("button", { class: "ghost", title: "Preview this place", onclick: () => { S.envRoom = x.id; S.envView = "preview"; showTab("environs"); } }, x.name), el("span", { class: "muted" }, ` ${x.id.split(":")[1]}`)),
          ...cols.map((c) => { const [val, from] = x.values[c] || ["", ""]; const set = () => formModal(`${c.replace(/_/g, " ")} of ${x.name}`, [["value", from === "room" ? String(val) : ""]], async (n) => { await api("/api/room/set", { id: x.id, field: c, value: n.value.trim() || "none" }); draw(); },
            { help: from && from !== "room" ? `Now ${val}, from its ${from}.` : "An empty value takes the room's own value away." });
            return el("td", {}, el("button", { class: "ghost", "aria-label": `${c} of ${x.name}: ${val === "" ? "not set" : val}`, title: from ? `from the ${from}` : "not set", onclick: set }, from === "room" ? el("strong", {}, String(val)) : el("span", { class: "muted" }, val === "" ? "–" : String(val)))); }))))));
  };
  body.append(el("div", { class: "toolbar" }, await envAreaSelect(draw), el("label", {}, odd, " only unusual rooms"))); body.append(out); if (S.envArea) await draw();
}
async function envProtos(body, d) {
  const kind = el("select", { "aria-label": "Kind", onchange: () => draw() }, ...[["", "All"], ["item", "Items"], ["npc", "NPCs"], ["vehicle", "Vehicles"]].map(([k, l]) => el("option", { value: k }, l)));
  const all = el("input", { type: "checkbox", onchange: () => draw() }); const out = el("div");
  const say = (h) => Object.entries(h).map(([k, x]) => `${k.replace(/_/g, " ")}: ${typeof x === "object" && !Array.isArray(x) ? envPairs(x) : Array.isArray(x) ? x.join(", ") : x}`).join(" · ");
  const draw = async () => {
    const r = await get("/api/environs/protos", { kind: kind.value, all: all.checked ? 1 : "" }); clear(out);
    out.append(el("table", {}, el("tr", {}, ...["prototype", "name", "kind", "what it says", ""].map((h) => el("th", {}, h))), ...r.protos.map((p) => el("tr", {}, el("td", {}, p.id), el("td", {}, p.name), el("td", {}, p.kind), el("td", { class: "muted" }, say(p.environment) || "–"),
      el("td", {}, el("button", { "aria-label": `Edit ${p.id}`, onclick: () => envProtoForm(p, d, draw) }, "Edit"))))));
  };
  body.append(el("p", { class: "muted" }, "What equipment, creatures and vehicles bring: protection, air, ways of moving, hulls, life support, firing arcs. It is kept in the prototype's area draft."),
    el("div", { class: "toolbar" }, el("label", {}, "Show ", kind), el("label", {}, all, " also those that say nothing"))); body.append(out); await draw();
}
function envProtoForm(p, d, done) {
  const h = JSON.parse(JSON.stringify(p.environment)); const live = d.draft || d.live; const err = el("p", { class: "error", role: "alert" });
  const row = (label, input, help) => [el("label", { title: help || "" }, label), el("div", { class: "field" }, (() => { input.setAttribute("aria-label", label); return input; })(), help ? el("p", { class: "help" }, `e.g. ${help}`) : "")];
  const text = (k) => el("input", { value: h[k] == null ? "" : typeof h[k] === "object" ? (Array.isArray(h[k]) ? h[k].join(", ") : Object.entries(h[k]).map(([a, b]) => `${a}=${b}`).join(", ")) : String(h[k]), oninput: (ev) => { const t = ev.target.value.trim(); h[k] = t === "" ? null : ENV_KIND[k] === "list" ? t.split(/[\s,]+/) : ENV_KIND[k] === "pairs" ? Object.fromEntries(t.split(/,/).map((x) => x.split("=").map((y) => y.trim())).filter((x) => x[0]).map(([a, b]) => [a, Number(b)])) : Number(t); } });
  const pick = (k, type) => el("select", { onchange: (ev) => { h[k] = ev.target.value || null; } }, el("option", { value: "" }, "–"), ...(live[type] || []).map((x) => el("option", { value: x.id, selected: h[k] === x.id }, `${x.name || x.id} (${x.id})`)));
  const tick = (k) => el("input", { type: "checkbox", checked: h[k] === true, onchange: (ev) => { h[k] = ev.target.checked ? true : null; } });
  const f = p.kind === "item"
    ? [row("Protects (what=how much)", text("protects"), "cold=30, pressure=5, vacuum=1"), row("Blocks (what=share 0 to 1)", text("blocks"), "radiation=0.7"), row("Gives ways of moving", text("grants"), "swim, dive, fly, glide, zero_g"), row("Lets one breathe", text("breathes"), "air, water, none"),
      row("Air for (seconds)", el("input", { value: h.air ? h.air.seconds : "", oninput: (ev) => { h.air = ev.target.value.trim() ? { seconds: Number(ev.target.value) } : null; } })), row("Buoyancy", text("buoyancy")), row("Swimming speed ×", text("swim")), row("Parachute", tick("parachute")), row("Tether", tick("tether")), row("Its own gravity (g)", text("gravity")),
      row("As a weapon it works in", el("input", { value: h.weapon ? (h.weapon.works || []).join(", ") : "", oninput: (ev) => { const l = ev.target.value.trim(); h.weapon = l ? { works: l.split(/[\s,]+/) } : null; } }), "ground, water, underwater, air, space"), row("Firing arcs", text("arc"), "fore, starboard, aft, port, up, down"), row("Point defense (0 to 1)", text("point_defense")), row("Long-distance drive", pick("drive", "vehicle_drive"))]
    : [row("Hull", pick("hull", "hull_profile")), row("Life support", pick("life_support", "life_support_system")), row("Built-in drive", pick("drive", "vehicle_drive")), row("Breathes", text("breathes")), row("Ways of moving", text("grants")), row("Protects (what=how much)", text("protects")), row("Blocks (what=share 0 to 1)", text("blocks")), row("Not harmed by", text("immune")), row("Swimming speed ×", text("swim")), row("Rules apply although it is no companion", tick("exposed"))];
  const save = async () => { err.textContent = ""; try { await api("/api/environs/proto", { id: p.id, environment: h }, { quiet: true }); toast(`${p.id} changed in the draft`); closeModal(); done(); } catch (e) { err.textContent = e.message || String(e); } };
  UI.openModal([el("h2", {}, `Environment data of ${p.name}`), el("p", { class: "muted" }, p.id), el("div", { class: "fields" }, ...f.flat()), err, el("div", { class: "toolbar" }, el("button", { class: "primary", onclick: save }, "Save to the draft"), el("button", { onclick: closeModal }, "Cancel"))]);
}
const ENV_KIND = { protects: "pairs", blocks: "pairs", grants: "list", breathes: "list", immune: "list", arc: "list" };
function envPreview(body, d) {
  const room = UI.picker("room", S.envRoom || (S.envArea ? `${S.envArea}:` : ""), (v) => { S.envRoom = v; }, { label: "Room" }); const items = el("textarea", { rows: 3, cols: 50, placeholder: "what they wear: item prototypes, one per line", "aria-label": "Equipment" }, S.envItems || "");
  const skills = el("input", { value: S.envSkills || "", placeholder: "diving=200, zero_gravity_maneuvering=100", "aria-label": "Proficiencies" }); const flags = el("input", { value: S.envFlags || "", placeholder: "flags: wings gills", "aria-label": "Flags" });
  const values = el("input", { value: S.envValues || "", placeholder: "other values: temperature=-40, water_depth=60, atmosphere=toxic", "aria-label": "Other values" }); const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft }); const out = el("div", { role: "status" });
  const pairs = (t, num) => Object.fromEntries(t.split(",").map((x) => x.split("=").map((y) => y.trim())).filter((x) => x[0] && x[1] !== undefined && x[1] !== "").map(([k, x]) => [k, num || /^-?\d+(\.\d+)?$/.test(x) ? Number(x) : x]));
  const run = async () => {
    S.envRoom = room.querySelector("input").value.trim().toLowerCase();
    [S.envItems, S.envSkills, S.envFlags, S.envValues] = [items, skills, flags, values].map((x) => x.value.trim()); clear(out); let r;
    try { r = await api("/api/environs/preview", { room: S.envRoom, items: S.envItems.split(/[\s,]+/).filter(Boolean), skills: pairs(S.envSkills, true), flags: S.envFlags.split(/[\s,]+/).filter(Boolean), values: pairs(S.envValues), draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    const dur = (n) => (n >= 60 ? `${Math.round(n / 6) / 10} min` : `${n} s`);
    out.append(el("h3", {}, `${r.name}: ${r.can_go ? "they can go there" : "they cannot go there"}`), r.refusal ? el("p", { class: "warn" }, r.refusal) : "",
      el("p", {}, { natural: "They can breathe.", thin: "The air is thin.", supply: `They breathe from what they carry, for ${dur(r.air || 0)}.`, none: "They cannot breathe there." }[r.breathing] || r.breathing),
      el("table", {}, ...r.readings.map(([l, t, w]) => el("tr", {}, el("td", {}, l), el("td", { class: w ? "warn" : "" }, t)))),
      el("h3", {}, "What it does to them"), r.exposures.length ? el("table", {}, el("tr", {}, ...["exposure", "strength", "goes as far as", "when", "first harm"].map((h) => el("th", {}, h))), ...r.exposures.map((x) => el("tr", {}, el("td", {}, x.name), el("td", {}, `×${x.strength}`), el("td", {}, x.severity),
        el("td", {}, [x.holds ? `held off for ${dur(x.holds)}` : "", ...x.stages.map((s) => `${dur(s.after)}: ${s.name || "effects"}${s.takes ? ` (${envPairs(s.takes)}${s.every ? ` every ${s.every} s` : ""})` : ""}`)].filter(Boolean).join("; ")), el("td", {}, x.harm_after != null ? dur(x.harm_after) : "–")))) : el("p", { class: "muted" }, "Nothing."),
      el("h3", {}, "How they can move there"), el("table", {}, ...r.ways.map((w) => el("tr", {}, el("td", {}, w.name), el("td", { class: "muted" }, w.problem || "yes")))));
  };
  body.append(el("p", { class: "muted" }, "Somebody with ordinary, full resources. Nothing is created and nobody goes there. Times are those of the definitions; proficiencies that raise Breath are not counted."),
    el("div", { class: "toolbar" }, room, values), el("div", { class: "toolbar" }, items), el("div", { class: "toolbar" }, skills, flags, el("label", {}, useDraft, " use the draft's definitions"), el("button", { class: "primary", onclick: run }, "Work it out"))); body.append(out); if (S.envRoom) run();
}
async function envLive(body) {
  let r; try { r = await get("/api/environs/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  const areas = (await get("/api/environs/areas")).areas; const put = async (area, on) => { await api("/api/environs/switch", { area, on }); toast(on ? "Environments apply there now" : "Its rooms are ordinary ones now"); showTab("environs"); };
  body.append(el("p", {}, `${r.summary.exposed} exposed · ${r.summary.vessels} vessels being looked after · ${r.summary.charging} drives charging`),
    el("h3", {}, "Older areas"), el("p", { class: "muted" }, "Areas that were in the world before environments were stay as they are: every room in them is an ordinary one. Switch one on when it is ready. This takes effect at once."),
    el("table", {}, ...areas.filter((a) => a.ordinary || Object.keys(a.unusual).length).map((a) => el("tr", {}, el("td", {}, a.name), el("td", { class: "muted" }, a.key), el("td", { class: "muted" }, Object.entries(a.unusual).map(([k, n]) => `${n} ${k.toLowerCase()}`).join(", ") || "nothing unusual"), el("td", {}, el("button", { onclick: () => put(a.key, !!a.ordinary) }, a.ordinary ? "Switch on" : "Switch off"))))),
    el("h3", {}, "Exposed now"), r.exposed.length ? el("table", {}, ...r.exposed.map((x) => el("tr", {}, el("td", {}, x.name), el("td", { class: "muted" }, x.room || "-"), el("td", {}, x.exposures.join(", ") || "recovering")))) : el("p", { class: "muted" }, "Nobody."),
    el("h3", {}, "Vessels"), el("table", {}, el("tr", {}, ...["vessel", "where", "hull", "life support", "water", "compartments"].map((h) => el("th", {}, h))), ...r.vessels.map((x) => el("tr", {}, el("td", {}, `${x.name} `, el("span", { class: "muted" }, x.id)), el("td", {}, x.room || "-"), el("td", {}, (x.hull || {}).name || "-"),
      el("td", {}, x.life_support ? `${x.life_support.state} ${x.life_support.level}%` : "-"), el("td", {}, x.sunk ? "sunk" : x.flooding ? `${x.flooding}%` : "-"), el("td", { class: "muted" }, (x.compartments || []).map((c) => `${c.name}: ${[c.breach && "breached", c.water && `${c.water}% water`, c.pressure != null && `${c.pressure} atm`, c.oxygen != null && `oxygen ${c.oxygen}%`].filter(Boolean).join(", ")}`).join("; ") || "-")))));
}

// ---------------------------------------------------------------- economy
// Definitions are global records (drafts, revisions, publish, rollback as
// everywhere); money itself (balances, transactions, escrow) is never a
// record, so no draft or rollback can touch what anyone has.
async function viewEconomy() {
  const v = clear($("view"));
  S.ecoView = S.ecoView || "definitions";
  const views = [["definitions", "Designer"], ["preview", "Price preview"], ["shops", "Shops"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.ecoView === id ? " active" : ""), onclick: () => { S.ecoView = id; showTab("economy"); } }, label))));
  const body = el("div"); v.append(body);
  if (S.ecoView === "shops") return ecoShops(body);
  const d = await get("/api/economy/defs");
  ({ definitions: ecoDefinitions, preview: ecoPreview, live: ecoLive })[S.ecoView](body, d);
}
function ecoSummary(type, x) {
  switch (type) {
    case "currency": return [x.representation, (x.denominations || []).map((dn) => dn.name).join(" / ") || (x.decimals ? `${x.decimals} decimals` : ""), x.value && x.value !== "1" ? `worth ${x.value}` : ""].filter(Boolean).join(", ");
    case "bank": return [(x.rooms || []).join(" ") || (x.remote ? "remote" : ""), x.interest && `${x.interest}%/yr`, (x.currencies || []).join(" ")].filter(Boolean).join(", ");
    case "economic_region": return [x.scale, x.parent && `in ${x.parent}`, x.currency, (x.taxes || []).length ? `taxes ${x.taxes.join(" ")}` : ""].filter(Boolean).join(", ");
    case "tax_policy": return [x.kind, x.rate && `${x.rate}%`, x.inclusive ? "included" : "", x.treasury ? `-> ${x.treasury}` : (x.destroy ? "destroyed" : "")].filter(Boolean).join(", ");
    case "marketplace": return [x.scope, (x.currencies || []).join(" "), x.commission && `commission ${x.commission}%`].filter(Boolean).join(", ");
    case "production_facility": return [x.room, (x.recipes || []).join(" ") || (x.blueprint && `blueprint ${x.blueprint}`), x.every && `every ${x.every}s`].filter(Boolean).join(", ");
    case "warehouse": return [(x.rooms || []).join(" "), x.fee ? `${x.fee}/unit/day` : "free"].join(", ");
    case "trade_route": return `${x.from} -> ${x.to}: ${(x.goods || []).join(" ")}${x.method ? ` by ${x.method}` : ""}`;
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function ecoDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    " · balances and transactions are never part of a draft" + (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("economy_policy", "default") }, "Economy policy…")));
  const lists = { currency: defs.currencies };
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "economy_policy") continue;
    const list = lists[type] || defs[type] || [];
    const det = el("details", { open: type === "currency" }, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, ecoSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || (x.implicit ? "implicit" : "?"))),
      el("td", {}, d.can_edit && !x.implicit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("h3", {}, "Merchants (shops)"), el("p", { class: "muted" }, "Shops are records of their area: edit them with the area (Records). Stock, money and prices live in the ledger and the shop's state."),
    el("table", {}, el("tr", {}, ...["shop", "name", "room / keeper", "currency", "items", "pricing", "services"].map((h) => el("th", {}, h))),
      ...d.shops.map((sh) => el("tr", {}, el("td", {}, sh.key), el("td", {}, sh.name), el("td", {}, sh.room || sh.keeper || "-"), el("td", {}, sh.currency || "default"),
        el("td", {}, String(sh.sells)), el("td", {}, sh.pricing), el("td", { class: "muted" }, [sh.instances && "instances", sh.consignment && `consignment ${sh.consignment}%`, sh.orders && "orders"].filter(Boolean).join(", "))))));
}
async function ecoPreview(body, d) {
  const shopSel = el("select", {}, ...d.shops.map((sh) => el("option", { value: sh.key }, `${sh.name} (${sh.key})`)));
  const proto = el("input", { placeholder: "item prototype, e.g. market:loaf" });
  const qty = el("input", { type: "number", value: "1", min: "1", max: "100", style: "width:5em" });
  const curSel = el("select", {}, ...(d.draft || d.live).currencies.map((c) => el("option", { value: c.id }, c.id)));
  const amounts = el("input", { value: "1 10 100 325 10000", placeholder: "amounts in smallest units" });
  const text = el("input", { placeholder: "parse, e.g. 3g2s" });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    clear(out);
    let r;
    try { r = await api("/api/economy/preview", { shop: shopSel.value, prototype: proto.value.trim(), qty: Number(qty.value), currency: curSel.value,
      amounts: amounts.value.split(/\s+/).filter(Boolean).map(Number), text: text.value || undefined, draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    if (r.quote) {
      const q = r.quote;
      const line = (label, x) => el("tr", {}, el("td", {}, label), el("td", {}, String(x.unit)), el("td", {}, x.text),
        el("td", { class: "muted" }, [...x.notes, ...x.taxes.map((t) => `${t.name || t.id} ${t.amount}${t.inclusive ? " incl." : ""}`)].join(", ")));
      out.append(el("h3", {}, `${q.shop} (${q.currency}${q.region ? `, region ${q.region}` : ""})`),
        el("p", { class: "muted" }, `region factor ${q.region_factor.toFixed(3)} · dynamic factor ${q.dynamic_factor.toFixed(3)}`),
        el("table", {}, el("tr", {}, ...["", "unit", "total", "notes and taxes"].map((h) => el("th", {}, h))), line("customer buys", q.buy), line("customer sells", q.sell)));
    }
    if (r.currency) {
      out.append(el("h3", {}, `${r.currency.plural}`), el("table", {}, ...Object.entries(r.currency.formatted).map(([n, t]) => el("tr", {}, el("td", {}, n), el("td", {}, t)))));
      if (r.currency.parsed != null) out.append(el("p", {}, `"${text.value}" = ${r.currency.parsed}`));
    }
  };
  body.append(el("p", { class: "muted" }, "Prices and amounts as the live (or draft) definitions make them. Nothing is bought, spawned or saved."),
    el("div", { class: "toolbar" }, shopSel, proto, "qty", qty, el("label", {}, useDraft, " draft"), el("button", { onclick: run }, "Quote")),
    el("div", { class: "toolbar" }, curSel, amounts, text, el("button", { onclick: run }, "Format")), out);
}
async function ecoLive(body) {
  let r;
  try { r = await get("/api/economy/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("h3", {}, "Money supply"), el("table", {}, el("tr", {}, ...["currency", "issued", "destroyed", "circulating", "in coins", "stored", "reserved", "transactions"].map((h) => el("th", {}, h))),
    ...Object.entries(r.supply).map(([c, s]) => el("tr", {}, el("td", {}, c), ...[s.issued, s.destroyed, s.text, s.physical, s.stored, s.reserved, s.transactions].map((x) => el("td", {}, String(x)))))));
  body.append(el("p", {}, Object.entries(r.counts).map(([k, n]) => `${k.replace(/_/g, " ")}: ${n}`).join(" · ")));
  if (r.problems.length) body.append(el("h3", {}, "Problems"), el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  else body.append(el("p", { class: "muted" }, "Ledger, coins and escrow agree."));
  body.append(el("h3", {}, "Treasuries"), el("table", {}, ...r.treasuries.map((t) => el("tr", {}, el("td", {}, t.id), el("td", {}, Object.values(t.balances).join(", ") || "empty")))));
  body.append(el("h3", {}, "Open listings"), el("table", {}, ...r.listings.map((l) => el("tr", {}, el("td", {}, l.id), el("td", {}, l.kind), el("td", {}, `${l.qty} x ${l.name}`), el("td", {}, l.seller_name), el("td", {}, l.market)))));
  body.append(el("h3", {}, "Businesses"), el("table", {}, ...r.businesses.map((b) => el("tr", {}, el("td", {}, b.name), el("td", {}, b.kind), el("td", {}, b.owners.join(", ")), el("td", {}, b.balance)))));
  body.append(el("h3", {}, "Production"), el("table", {}, ...r.facilities.map((f) => el("tr", {}, el("td", {}, f.name), el("td", {}, f.makes.join(" ")), el("td", {}, `${f.runs} runs, ${f.made} made`), el("td", { class: "muted" }, f.why || "")))));
  body.append(el("h3", {}, "Shipments"), el("table", {}, ...r.shipments.map((x) => el("tr", {}, el("td", {}, x.id), el("td", {}, x.state), el("td", {}, x.to), el("td", {}, x.where || "")))));
}

// ---------------------------------------------------------------- appearance
// Definitions are global records (drafts, revisions, publish, rollback as
// everywhere); a prototype's appearance is its "appearance" field (area
// drafts). The preview is text only: what players would read, from several
// points of view. Nothing is spawned, saved or drawn.
async function viewAppearance() {
  const v = clear($("view"));
  S.appView = S.appView || "definitions";
  const views = [["definitions", "Designer"], ["effects", "Equipment effects"], ["scene", "Scene"], ["prototypes", "NPCs, mounts, vehicles, items"], ["preview", "Preview"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.appView === id ? " active" : ""), onclick: () => { S.appView = id; showTab("appearance"); } }, label))));
  const body = el("div"); v.append(body);
  let d;
  try { d = await get("/api/appearance/defs"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  S.appDefs = d;
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Appearance is not enabled (add the \"appearance\" pack, or one of your own, to game.content_packs). Drafts can still be previewed."));
  ({ definitions: appDefinitions, effects: appEffects, scene: appScene, prototypes: appPrototypes, preview: appPreview })[S.appView](body, d);
}
// A scene (0.25.0): several characters, NPCs, companions, mounts (ridden or
// not), vehicles and mechs together, each with props, flags,
// transformations, own effects, a kit at chosen advancement levels and
// states; lit, dim or dark; seen by an observer with chosen flags and
// display mode; live or draft definitions.
function appSceneParseKV(text) {
  const out = {};
  String(text || "").split(/\s+/).filter(Boolean).forEach((w) => {
    const i = w.indexOf("=");
    if (i > 0) { const k = w.slice(0, i); const v = w.slice(i + 1); out[k] = v !== "" && !isNaN(Number(v)) ? Number(v) : v; }
  });
  return out;
}
function appSceneKit(text) {
  return String(text || "").split(";").map((l) => l.trim()).filter(Boolean).map((l) => {
    const [proto, ...rest] = l.split(/\s+/);
    const enh = {}; const effects = [];
    rest.forEach((w) => { if (w.startsWith("+")) effects.push(w.slice(1)); else if (w.includes("=")) { const [k, v] = w.split("="); enh[k] = Number(v); } });
    return { proto, enh, effects };
  });
}
function appScene(body, d) {
  const people = d.prototypes.filter((p) => p.role !== "item");
  S.sceneRows = S.sceneRows || [
    { who: "character", name: "Aria", props: "", flags: "", tfs: "", states: "", rides: "", kit: "", effects: "", powered: false },
    { who: (people.find((p) => p.role === "mount") || {}).id || "", name: "", props: "evolution=2", flags: "", tfs: "", states: "moving", rides: "", kit: "", effects: "", powered: false }
  ];
  const rowsBox = el("div");
  const words = (t) => String(t || "").split(/[\s,]+/).filter(Boolean);
  const drawRows = () => {
    clear(rowsBox);
    S.sceneRows.forEach((r, i) => {
      const who = el("select", { onchange: (e) => { r.who = e.target.value; } }, el("option", { value: "character", selected: r.who === "character" }, "a player character"),
        ...people.map((p) => el("option", { value: p.id, selected: p.id === r.who }, `${p.name} (${p.role}, ${p.id})`)));
      const inp = (key, ph, size) => el("input", { value: r[key] || "", placeholder: ph, size: size || 14, oninput: (e) => { r[key] = e.target.value; } });
      const rides = el("select", { onchange: (e) => { r.rides = e.target.value; } }, el("option", { value: "" }, "on foot"),
        ...S.sceneRows.map((_, j) => j === i ? null : el("option", { value: String(j), selected: String(j) === String(r.rides) }, `riding #${j + 1}`)).filter(Boolean));
      const powered = el("input", { type: "checkbox", checked: !!r.powered, onchange: (e) => { r.powered = e.target.checked; } });
      rowsBox.append(el("div", { class: "row" }, el("b", {}, `#${i + 1} `), who, inp("name", "name"), inp("props", "props: stage=shadow bond=60", 22),
        inp("flags", "flags"), inp("tfs", "transformations"), inp("effects", "own effects"), inp("states", "states: moving running"),
        rides, el("label", {}, " powered ", powered),
        el("button", { onclick: () => { S.sceneRows.splice(i, 1); drawRows(); } }, "remove")),
      el("div", { class: "row" }, inp("kit", "kit: armory:steel_sword refinement=15 ascension=1; armory:mail_hauberk", 70)));
    });
  };
  drawRows();
  const light = el("select", {}, ...["lit", "dim", "dark"].map((l) => el("option", { value: l, selected: l === (S.sceneLight || "lit") }, l)));
  const obsFlags = el("input", { value: S.sceneObs || "", placeholder: "observer flags: sense_magic spirit_sight", size: 30 });
  const mode = el("select", {}, ...["full", "simple", "color", "text", "off"].map((m) => el("option", { value: m, selected: m === (S.sceneMode || "full") }, m)));
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    S.sceneLight = light.value; S.sceneObs = obsFlags.value; S.sceneMode = mode.value;
    clear(out);
    const entities = S.sceneRows.map((r) => {
      const e = r.who === "character" ? { character: true } : { prototype: r.who };
      if (r.name) e.name = r.name;
      const props = appSceneParseKV(r.props); if (Object.keys(props).length) e.props = props;
      if (words(r.flags).length) e.flags = words(r.flags);
      if (words(r.tfs).length) e.transformations = words(r.tfs);
      if (words(r.effects).length) e.effects = words(r.effects);
      if (words(r.states).length) e.states = words(r.states);
      if (r.rides !== "" && r.rides != null) e.rides = Number(r.rides);
      if (r.powered) e.powered = true;
      const kit = appSceneKit(r.kit); if (kit.length) e.wearing = kit;
      e.equipped = true;
      return e;
    });
    let r;
    try { r = await api("/api/appearance/scene_preview", { entities, light: light.value, observer: { flags: words(obsFlags.value), mode: mode.value }, draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    out.append(el("h4", {}, `In the room (${r.light})`), el("pre", { class: "preview" }, r.listing.join("\n")));
    r.entities.forEach((x, i) => {
      out.append(el("h4", {}, `#${i + 1} ${x.name}`), el("p", { class: "muted" }, `roles: ${x.roles.join(", ")} · states: ${x.states.join(", ")}`),
        el("pre", { class: "preview" }, x.look));
      if (x.own.length) out.append(el("table", {}, el("tr", {}, ...["own effect", "from", "on", "intensity", "text"].map((h) => el("th", {}, h))),
        ...x.own.map((a) => el("tr", {}, el("td", {}, a.name), el("td", { class: "muted" }, a.sources.join(", ")),
          el("td", {}, a.part ? `${a.part}${a.part_state !== "ok" ? ` (${a.part_state})` : ""}` : ""), el("td", {}, String(a.intensity || 1)), el("td", {}, a.text || "")))));
      if (x.items.length) out.append(el("p", {}, `Equipment: ${x.items.map((a) => `${a.item}: ${a.name}`).join("; ")}`));
      if (Object.keys(x.scores).length) out.append(el("p", { class: "muted" }, `Scores: ${Object.entries(x.scores).map(([k, s]) => `${k} ${s.points}`).join(", ")}`));
      if (x.movement) out.append(el("p", {}, `Moving: ${x.movement}`));
      if (x.actions.length) out.append(el("p", { class: "muted" }, `Action lines: ${x.actions.join(", ")}`));
      out.append(el("details", {}, el("summary", {}, "GMCP (what the observer perceives)"), el("pre", { class: "preview" }, JSON.stringify(x.gmcp, null, 2))));
    });
  };
  body.append(el("p", { class: "muted" }, "Several entities together, as an observer would read them. Throwaway objects only: nothing is spawned, saved or announced."),
    rowsBox, el("div", { class: "row" }, el("button", { onclick: () => { S.sceneRows.push({ who: "character", name: "", props: "", flags: "", tfs: "", states: "", rides: "", kit: "", effects: "", powered: false }); drawRows(); } }, "+ entity"),
      el("label", {}, " light ", light), el("label", {}, " observer ", obsFlags), el("label", {}, " mode ", mode), el("label", {}, " draft ", useDraft),
      el("button", { class: "primary", onclick: run }, "Preview")), out);
  if (S.sceneAuto) run();
}
// Equipment appearance effects (docs/EFFECTS.md): categories, effects and
// scores as records (drafts, publishing, rollback as for every record),
// a previewer for one effect in every display mode, and a fully equipped
// preview (items at chosen advancement levels) from an observer's view.
const FX_KINDS = [["effect_category", "Categories"], ["appearance_effect", "Effects"], ["appearance_score", "Appearance scores"]];
function fxSummary(type, x) {
  const cond = (c) => c ? Object.keys(c).join(" ") : "";
  switch (type) {
    case "effect_category": return [x.visibility, x.short].filter(Boolean).join(", ");
    case "appearance_effect": return [x.category, x.scope === "wearer" || x.scope === "entity" ? "entity" : "", x.auto ? "automatic" : "", (x.applies || []).join(" "),
      (x.entities || []).length ? `for ${x.entities.join(" ")}` : "", (x.attach || []).length ? `on ${x.attach.join("/")}` : "",
      (x.states || []).length ? `while ${x.states.join("/")}` : "", x.intensity_from ? `intensity by ${x.intensity_from.from}` : "", x.move ? "trail" : "",
      x.when && `when ${cond(x.when)}`, x.group && `group ${x.group}`, x.priority != null && `priority ${x.priority}`, x.visibility,
      x.duration ? `${x.duration}s` : "", x.customize ? "customizable" : "", x.unlock ? "unlockable" : ""].filter(Boolean).join(", ");
    case "appearance_score": return [(x.applies || []).join(" "), (x.entities || []).length ? `entities ${x.entities.join(" ")}` : "", Object.keys(x.points || {}).join(" "),
      `thresholds ${Object.entries(x.thresholds || {}).map(([k, v]) => `${k}: ${[].concat(v).join(" ")}`).join("; ")}`].join(", ");
    default: return "";
  }
}
function appEffects(body, d) {
  const defs = d.draft || d.live;
  if (d.draft && d.draft.new_problems && d.draft.new_problems.length) body.append(el("ul", {}, ...d.draft.new_problems.map((p) => el("li", { class: "error" }, p))));
  body.append(el("p", { class: "muted" }, "Effects are cosmetic: they describe equipment and never change what it does. " +
    "Conditions read advancement, rarity, quality, sockets, sets, resonance, the environment and more; " +
    "visibility follows light, coverage and senses. Edits go to the draft; publish or roll back as usual."));
  for (const [type, label] of FX_KINDS) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "appearance_effect" }, el("summary", {}, `${label} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${label.toLowerCase().replace(/s$/, "")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, fxSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : ""),
      el("td", {}, type === "appearance_effect" ? el("button", { onclick: () => { S.fxEffect = x.id; fxPreviewOne(one, d); } }, "Preview") : "")))));
    body.append(det);
  }
  const one = el("div");
  const full = el("div");
  body.append(el("h3", {}, "One effect"), one, el("h3", {}, "Fully equipped"), full);
  fxPreviewOne(one, d);
  fxPreviewFull(full, d);
}
function fxPreviewOne(box, d) {
  clear(box);
  const defs = d.draft || d.live;
  const effects = defs.appearance_effect || [];
  const items = d.prototypes.filter((p) => p.role === "item");
  const effSel = el("select", {}, ...effects.map((x) => el("option", { value: x.id, selected: x.id === S.fxEffect }, x.name || x.id)));
  const itemSel = el("select", {}, el("option", { value: "" }, "(no item)"), ...items.map((p) => el("option", { value: p.id, selected: p.id === S.fxItem }, `${p.name} (${p.id})`)));
  const colors = el("input", { placeholder: "colors, e.g. azure gold", value: S.fxColors || "" });
  const style = el("input", { placeholder: "style", value: S.fxStyle || "", size: 10 });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    S.fxEffect = effSel.value; S.fxItem = itemSel.value; S.fxColors = colors.value; S.fxStyle = style.value;
    clear(out);
    if (!effSel.value) return;
    let r;
    try {
      r = await api("/api/appearance/effect_preview", { effect: effSel.value, item: itemSel.value || undefined,
        colors: colors.value.trim() ? colors.value.trim().split(/[\s,]+/) : undefined, style: style.value.trim() || undefined, draft: useDraft.checked }, { quiet: true });
    } catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    const modes = Object.keys(r.texts);
    const keys = [...new Set(modes.flatMap((m) => Object.keys(r.texts[m])))];
    out.append(el("p", { class: "muted" }, `seen: ${r.visibility} · colors: ${(r.colors || []).join(", ") || "none"}`),
      el("table", {}, el("tr", {}, el("th", {}, ""), ...modes.map((m) => el("th", {}, m))),
        ...keys.map((k) => el("tr", {}, el("td", {}, k), ...modes.map((m) => el("td", {}, r.texts[m][k] || ""))))));
    if (r.on_item) out.append(el("p", {}, r.on_item.active ? "Showing on this item." : `Not showing on this item: ${r.on_item.why.join("; ")}.`));
    if (r.problems && r.problems.length) out.append(el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  };
  [effSel, itemSel].forEach((s) => { s.onchange = run; });
  box.append(el("div", { class: "row" }, el("label", {}, "effect ", effSel), el("label", {}, " on ", itemSel), colors, style,
    el("label", {}, " draft ", useDraft), el("button", { class: "primary", onclick: run }, "Preview")), out);
  if (effects.length) run();
}
function fxPreviewFull(box, d) {
  const people = d.prototypes.filter((p) => p.role !== "item");
  const items = d.prototypes.filter((p) => p.role === "item");
  const who = el("select", {}, ...people.map((p) => el("option", { value: p.id, selected: p.id === S.fxWho }, `${p.name} (${p.role}, ${p.id})`)));
  const kit = el("textarea", { rows: 5, cols: 70, placeholder: `items worn, one a line: <prototype> [track=level ...] [+effect ...]\ne.g. ${items[0] ? items[0].id : "area:sword"} refinement=15 ascension=1` }, S.fxKit || "");
  const light = el("select", {}, ...["lit", "dim", "dark"].map((l) => el("option", { value: l, selected: l === (S.fxLight || "lit") }, l)));
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const parse = () => kit.value.split("\n").map((l) => l.trim()).filter(Boolean).map((l) => {
    const [proto, ...rest] = l.split(/\s+/);
    const enh = {}; const effects = [];
    rest.forEach((w) => { if (w.startsWith("+")) effects.push(w.slice(1)); else if (w.includes("=")) { const [k, v] = w.split("="); enh[k] = Number(v); } });
    return { proto, enh, effects };
  });
  const run = async () => {
    S.fxWho = who.value; S.fxKit = kit.value; S.fxLight = light.value;
    clear(out);
    let r;
    try { r = await api("/api/appearance/preview", { prototype: who.value, wearing: parse(), equipped: true, light: light.value, draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    const fx = r.effects;
    out.append(el("h4", {}, "look (a stranger)"), el("pre", { class: "preview" }, r.look));
    if (!fx) { out.append(el("p", { class: "muted" }, "Effects are off in this game.")); return; }
    if (fx.room) out.append(el("p", {}, `In the room: … is here, ${fx.room}.`));
    out.append(el("h4", {}, "By item"), el("table", {}, el("tr", {}, ...["item", "effects", "scores", "listed as"].map((h) => el("th", {}, h))),
      ...fx.items.map((i) => el("tr", {}, el("td", {}, i.name), el("td", {}, i.effects.map((e) => `${e.name} (${e.sources.join(", ")})`).join("; ") || "-"),
        el("td", { class: "muted" }, Object.entries(i.scores).map(([k, s]) => `${k} ${s.points}${s.thresholds.length ? ` ≥ ${s.thresholds.join(", ")}` : ""}`).join("; ")),
        el("td", {}, i.tag || "")))));
    if (fx.wearer.length) out.append(el("p", {}, `Around the wearer: ${fx.wearer.map((e) => e.name).join(", ")}`));
    out.append(el("h4", {}, "As each display mode shows it"), el("table", {}, ...Object.entries(fx.modes).map(([m, l]) => el("tr", {}, el("td", {}, m), el("td", {}, l.join(" ") || "(nothing)")))),
      el("h4", {}, "GMCP (what the observer perceives)"), el("pre", { class: "preview" }, JSON.stringify(fx.seen, null, 2)));
  };
  box.append(el("div", { class: "row" }, el("label", {}, "who ", who), el("label", {}, " light ", light), el("label", {}, " draft ", useDraft)),
    kit, el("div", {}, el("button", { class: "primary", onclick: run }, "Preview")), out);
  if (people.length && kit.value.trim()) run();
}
const APP_KINDS = [["appearance_attribute", "Attributes"], ["appearance_template", "Templates"], ["body_feature", "Anatomical features"],
  ["disguise_template", "Disguises"], ["appearance_transformation", "Transformations"], ["appearance_mod", "Modifications"],
  ["visible_condition", "Visible conditions"]];
function appSummary(type, x) {
  switch (type) {
    case "appearance_attribute": return [x.type, x.section, x.part && `on ${x.part}`, x.short_rank != null && `short #${x.short_rank}`, x.editable].filter(Boolean).join(", ");
    case "appearance_template": return [x.inherits && `inherits ${x.inherits}`, (x.applies || []).join(" "), x.noun && `noun ${x.noun}`, x.enclosure].filter(Boolean).join(", ");
    case "body_feature": return [x.kind, x.part && `on ${x.part}`, x.visible].filter(Boolean).join(", ");
    case "disguise_template": return [x.kind, x.identity ? "hides identity" : "", x.difficulty != null && `difficulty ${x.difficulty}`, (x.defeated_by || []).length ? `beaten by ${x.defeated_by.join(" ")}` : ""].filter(Boolean).join(", ");
    case "appearance_transformation": return [x.template && `as ${x.template}`, x.group && `group ${x.group} (${x.conflict || "replace"})`, x.recognition, x.permanent ? "permanent" : (x.duration ? `${x.duration}s` : "")].filter(Boolean).join(", ");
    case "appearance_mod": return [x.choose && `choose ${x.choose}`, x.add_mark && `adds ${x.add_mark.attribute}`, x.cost && `${x.cost.amount} ${x.cost.currency}`, x.permanent === false || x.duration ? `${x.duration}s` : "permanent", (x.sources || []).join(" ")].filter(Boolean).join(", ");
    case "visible_condition": return [x.source, (x.ids || []).join(" "), x.below != null && `below ${x.below}%`, x.group].filter(Boolean).join(", ");
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function appDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft; revisions keep every published version for rollback)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  const pol = defs.policy || {};
  body.append(el("h3", {}, "Recognition policy"),
    el("p", {}, `recognition: ${pol.recognition} · NPC names: ${pol.npc_names} · who shows names: ${pol.who_names ? "yes" : "no"} · default template: ${pol.default_template || "-"} · ` +
      `descriptions: ${pol.description_mode} · dim below light ${pol.dim_light}`),
    d.can_edit ? el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("appearance_policy", "default") }, "Edit policy…")) : "");
  for (const [type, label] of APP_KINDS) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "appearance_template" }, el("summary", {}, `${label} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${label.toLowerCase().replace(/s$/, "")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, appSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  const t = defs.templates || {};
  body.append(el("h3", {}, "Templates as resolved (inheritance applied)"), el("table", {}, el("tr", {}, ...["template", "noun", "attributes", "features"].map((h) => el("th", {}, h))),
    ...Object.values(t).map((x) => el("tr", {}, el("td", {}, x.id), el("td", {}, x.noun || (x.noun_attribute ? `by ${x.noun_attribute}` : "-")),
      el("td", { class: "muted" }, Object.keys(x.attrs || {}).join(" ")), el("td", {}, Object.entries(x.features || {}).map(([p, f]) => `${p}: ${f}`).join(", "))))));
}
const APP_ROLES = [["npc", "NPCs"], ["mount", "Mounts"], ["vehicle", "Vehicles and mechs"], ["item", "Equipment: coverage and cosmetics"]];
const APP_EXAMPLE = {
  npc: { template: "human", known: false, attributes: { presentation: "man", height: 185, hair_color: "black" }, features: {}, mode: "hybrid", services: [] },
  mount: { template: "horse", attributes: { coat_color: "bay", size: "large" } },
  vehicle: { template: "vehicle", enclosure: "windowed", attributes: { chassis: "jeep", color_scheme: "olive-drab", paint_finish: "weathered" } },
  item: { worn: "a long grey coat", layer: 3, covers: ["arms", "back"], closable: true, closed_covers: ["chest", "waist"], transparency: 0, colors: ["grey"], material: "wool" }
};
function appPrototypes(body, d) {
  body.append(el("p", { class: "muted" }, "A prototype's appearance is its \"appearance\" field, saved to its area's draft (publish it with the area). " +
    `Keys: ${d.proto_keys.join(", ")}.`));
  for (const [role, label] of APP_ROLES) {
    const list = d.prototypes.filter((p) => p.role === role);
    const det = el("details", { open: role === "npc" }, el("summary", {}, `${label} (${list.length}, ${list.filter((p) => p.has_appearance).length} with an appearance)`));
    det.append(el("table", {}, ...list.map((p) => el("tr", {}, el("td", {}, p.id), el("td", {}, p.name), el("td", { class: "muted" }, p.has_appearance ? (p.template || "look set") : "none"),
      el("td", {}, d.can_edit_prototypes ? el("button", { onclick: () => appEditProto(p, role) }, "Edit appearance") : ""),
      el("td", {}, role === "item" ? "" : el("button", { onclick: () => { S.appPreviewProto = p.id; S.appView = "preview"; showTab("appearance"); } }, "Preview"))))));
    body.append(det);
  }
}
async function appEditProto(p, role) {
  const info = await get("/api/proto", { id: p.id });
  const box = inspectorLegacy("proto");
  const current = (info.data && info.data.appearance) || null;
  const text = el("textarea", { rows: 16, cols: 60 }, JSON.stringify(current || APP_EXAMPLE[role], null, 2));
  const msg = el("p", { class: "muted" }, current ? "Edit the JSON; it is checked when saved." : "No appearance yet: an example to start from.");
  const save = async (value) => {
    try { await api("/api/proto/set", { id: p.id, field: "appearance", value, etag: info.etag }); toast("appearance saved to the draft"); refreshBadge(); appEditProto(p, role); }
    catch (e) { msg.textContent = e.message || String(e); msg.className = "error"; }
  };
  box.append(el("h2", {}, `${p.name}`), el("p", { class: "muted" }, `${p.id} · ${role}`), text, msg,
    el("div", { class: "row" }, el("button", { class: "primary", onclick: () => { try { JSON.parse(text.value); } catch (e) { msg.textContent = `not valid JSON: ${e.message}`; msg.className = "error"; return; } save(text.value); } }, "Save"),
      current ? el("button", { class: "danger", onclick: () => confirm("Remove this prototype's appearance?") && save("none") }, "Remove") : "",
      role === "item" ? "" : el("button", { onclick: () => { S.appPreviewProto = p.id; S.appUnsaved = text.value; S.appView = "preview"; showTab("appearance"); } }, "Preview these changes")));
}
function appPreview(body, d) {
  const defs = d.draft || d.live;
  const people = d.prototypes.filter((p) => p.role !== "item");
  const items = d.prototypes.filter((p) => p.role === "item");
  const protoSel = el("select", {}, ...people.map((p) => el("option", { value: p.id, selected: p.id === S.appPreviewProto }, `${p.name} (${p.id})`)));
  const unsaved = el("textarea", { rows: 6, cols: 60, placeholder: "unsaved appearance changes, merged over the prototype's: {\"attributes\": {\"hair_color\": \"red\"}}" }, S.appUnsaved || "");
  const wearing = el("select", { multiple: true, size: 6 }, ...items.map((p) => el("option", { value: p.id, selected: (S.appWearing || []).includes(p.id) }, `${p.name} (${p.id})`)));
  const disguises = el("select", { multiple: true, size: 4 }, ...(defs.disguise_template || []).map((x) => el("option", { value: x.id, selected: (S.appDisguises || []).includes(x.id) }, x.name || x.id)));
  const tfs = el("select", { multiple: true, size: 4 }, ...(defs.appearance_transformation || []).map((x) => el("option", { value: x.id, selected: (S.appTfs || []).includes(x.id) }, x.name || x.id)));
  const light = el("select", {}, ...["lit", "dim", "dark"].map((l) => el("option", { value: l, selected: l === (S.appLight || "lit") }, l)));
  const knownAs = el("input", { value: S.appKnownAs || "", placeholder: "the name acquaintances know (default: its name)" });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const picked = (sel) => [...sel.selectedOptions].map((o) => o.value);
  const run = async () => {
    S.appPreviewProto = protoSel.value; S.appUnsaved = unsaved.value; S.appWearing = picked(wearing); S.appDisguises = picked(disguises);
    S.appTfs = picked(tfs); S.appLight = light.value; S.appKnownAs = knownAs.value;
    clear(out);
    let changes;
    if (unsaved.value.trim()) { try { changes = JSON.parse(unsaved.value); } catch (e) { out.append(el("p", { class: "error" }, `unsaved changes: not valid JSON (${e.message})`)); return; } }
    let r;
    try {
      r = await api("/api/appearance/preview", { prototype: protoSel.value, appearance: changes, wearing: S.appWearing, disguises: S.appDisguises,
        transformations: S.appTfs, light: light.value, known_as: knownAs.value || undefined, draft: useDraft.checked }, { quiet: true });
    } catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    appRenderPreview(out, r);
  };
  body.append(el("p", { class: "muted" }, "What players would read, from several points of view, against the live (or draft) definitions. Nothing is spawned, saved or drawn."),
    el("div", { class: "row" }, el("label", {}, "who ", protoSel), el("label", {}, " light ", light), el("label", {}, " draft definitions ", useDraft)),
    el("div", { class: "row" }, el("label", {}, "wearing ", wearing), el("label", {}, " disguises ", disguises), el("label", {}, " transformations ", tfs)),
    el("div", {}, unsaved), el("div", { class: "row" }, knownAs, el("button", { class: "primary", onclick: run }, "Preview")), out);
  protoSel.onchange = run;
  if (people.length) run();
}
function appRenderPreview(out, r) {
  if (r.problems && r.problems.length) out.append(el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  const pre = (t) => el("pre", { class: "preview" }, t);
  out.append(el("h3", {}, `${r.short}${r.disguised ? " (disguised)" : ""} · ${r.light} light`),
    el("table", {}, el("tr", {}, ...["", "in the room", ""].map((h) => el("th", {}, h))),
      el("tr", {}, el("td", {}, "a stranger"), el("td", {}, r.room.stranger)),
      el("tr", {}, el("td", {}, "an acquaintance"), el("td", {}, r.room.acquaintance), el("td", { class: "muted" }, r.disguised ? "taken in by the disguise" : "")),
      el("tr", {}, el("td", {}, "an acquaintance who sees through it"), el("td", {}, r.room.discerning)),
      el("tr", {}, el("td", {}, "as a shape (dim light, a room away)"), el("td", {}, r.vague))),
    el("h4", {}, "look (a stranger)"), pre(r.look), el("h4", {}, "examine / inspect"), pre(r.examine),
    el("h4", {}, "look (an acquaintance)"), pre(r.acquaintance));
  if (r.disguised) out.append(el("h4", {}, "look (an acquaintance who sees through it)"), pre(r.discerning));
  if (r.equipment.length) {
    out.append(el("h4", {}, "Layers"), el("table", {}, el("tr", {}, ...["item", "worn as", "layer", "covers", "shows"].map((h) => el("th", {}, h))),
      ...r.equipment.map((w) => el("tr", {}, el("td", {}, w.item), el("td", {}, w.worn), el("td", {}, w.layer), el("td", {}, w.covers.join(" ")),
        el("td", { class: w.visible ? "" : "muted" }, w.visible ? "yes" : "hidden")))),
      el("p", { class: "muted" }, `covered parts: ${r.covered.join(", ") || "none"}`));
  }
}

// ---------------------------------------------------------------- companions
// Companions (0.26.0, docs/COMPANIONS.md): every companion definition is a
// global record (geography draft); the preview shows a template at a level,
// rebirth count and bond against the live or draft definitions (nothing is
// spawned); Live lists companions in the world (admins).
// (1.0.0) Parties: definitions (roles, reward types, the policy as global
// records in the geography draft), a reward-sharing simulator, and live
// parties with staff actions (admins; audited). docs/PARTIES.md
async function viewParties() {
  const v = clear($("view"));
  S.partyView = S.partyView || "definitions";
  const views = [["definitions", "Designer"], ["simulate", "Simulate rewards"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.partyView === id ? " active" : ""), onclick: () => { S.partyView = id; showTab("parties"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/parties/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Parties are not enabled (add the \"parties\" pack, or a party_policy of your own, to game.content_packs)."));
  ({ definitions: partyDefinitions, simulate: partySimulate, live: partyLive })[S.partyView](body, d);
}
function partyDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("party_policy", "default") }, "Policy…")));
  const pol = defs.policy || {};
  body.append(el("h3", {}, "Policy"), compTable([
    ["size", `${pol.max_size} (assistants ${pol.max_assistants}${pol.companions_count ? ", companions count" : ""})`],
    ["visibility", pol.visibility], ["invitations", `${pol.invite_seconds}s, ${pol.invite_rate}/min, ${pol.max_pending} waiting, ${pol.invite_cooldown}s after a decline`],
    ["leaving", `leader grace ${pol.leader_grace}s, members ${pol.member_grace || "never"}${pol.member_grace ? "s" : ""}, empty party ${pol.expire_seconds}s, ${pol.persistence}`],
    ["chat", `range ${pol.comm?.range}, instances ${pol.comm?.instances}, blocked by ${(pol.comm?.block_flags || []).join(", ") || "-"}`],
    ["permissions", Object.entries(pol.permissions || {}).map(([k, v]) => `${k}: ${v}`).join(", ")],
    ["members see", `location: ${pol.show_location}, resources: ${(pol.resources || []).join(", ") || "all"}, level: ${pol.level_stat || "-"}, ranks: ${pol.show_ranks}`],
    ["combat", `allies ${pol.allies}, friendly fire ${pol.friendly_fire}, follow ${pol.follow}, retreat ${pol.retreat}`],
    ["rewards", Object.entries(pol.rewards || {}).map(([k, v]) => `${k}: ${Array.isArray(v) ? v.join("/") : v}`).join(", ")],
    ["loot", Object.entries(pol.loot || {}).map(([k, v]) => `${k}: ${Array.isArray(v) ? v.join("/") : v}`).join(", ")],
    ["instances", Object.entries(pol.instances || {}).map(([k, v]) => `${k}: ${v}`).join(", ")]
  ]));
  body.append(el("p", { class: "muted" }, `Pack hooks: ${Object.entries(defs.hooks || {}).map(([k, v]) => `${k}: ${v.length ? v.join(", ") : "-"}`).join(" · ")}`));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "party_policy") continue;
    const list = defs[type] || [];
    const det = el("details", { open: true }, el("summary", {}, `${type.replace(/^party_/, "").replace(/_/g, " ")}s (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""),
      el("td", { class: "muted" }, type === "party_role" ? [x.abbrev, x.max != null && `at most ${x.max}`, x.default && "default"].filter(Boolean).join(", ")
        : [x.kind, x.target, x.amount != null && `${x.amount}${x.rule ? ` (${x.rule})` : ""}`, `per ${x.per || "defeat"}`, x.split === false ? "each" : "split", x.solo === false && "parties only"].filter(Boolean).join(", ")),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("p", { class: "muted" }, "Roles are organizational labels: they restrict and grant nothing. Disable one with its record's \"enabled: false\"."));
}
// -- Notes and boards (docs/NOTES.md) --------------------------------------------------------------
async function viewNotes() {
  const v = clear($("view"));
  S.notesView = S.notesView || "definitions";
  const views = [["definitions", "Definitions"], ["preview", "Preview"], ["boards", "Boards (admin)"], ["moderation", "Moderation (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.notesView === id ? " active" : ""), onclick: () => { S.notesView = id; showTab("notes"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/notes/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Notes and boards are not enabled (add the \"notes\" pack, or note_board records of your own)."));
  ({ definitions: notesDefinitions, preview: notesPreview, boards: notesBoards, moderation: notesModeration })[S.notesView](body, d);
}
function notesDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("notes_policy", "default") }, "Policy…")));
  const pol = defs.policy || {};
  body.append(el("h3", {}, "Policy"), compTable(Object.entries(pol).map(([k, x]) => [k, typeof x === "object" && x ? JSON.stringify(x) : x])));
  body.append(el("p", { class: "muted" }, `Pack hooks: ${Object.entries(defs.hooks || {}).map(([k, x]) => `${k}: ${x.length ? x.join(", ") : "-"}`).join(" · ")}`));
  const where = (b) => b.scope === "object" ? `object ${(b.objects || []).join(", ")}` + ((d.placements[b.id] || []).length ? ` in ${d.placements[b.id].map((p) => p.room).join(", ")}` : " (not placed)")
    : b.scope === "room" ? `rooms ${(b.rooms || []).join(", ")}` : b.scope === "area" ? `areas ${(b.areas || []).join(", ")}` : b.scope;
  const describe = {
    note_board: (x) => [where(x), x.class, x.category && `in ${x.category}`, x.remote && "remote", x.important && "important", x.listed === false && "unlisted",
      x.requires && `requires ${JSON.stringify(x.requires)}`, x.access && `access ${JSON.stringify(x.access)}`, x.members && `members ${x.members.join(", ")}`,
      x.anonymous !== "never" && `anonymous ${x.anonymous}`].filter(Boolean).join(" · "),
    note_type: (x) => [(x.fields || []).length && `fields ${x.fields.join(", ")}`, x.expires_days && `expires after ${x.expires_days} days`, x.hook && `hook ${x.hook}`].filter(Boolean).join(" · "),
    writing_material: (x) => [`tools ${(x.tools || []).join(", ") || "-"}`, `uses ${JSON.stringify(x.consumes || {})}`].join(" · ")
  };
  for (const type of ["note_category", "note_board", "note_type", "journal_folder", "writing_material"]) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "note_board" }, el("summary", {}, `${type.replace(/^note_/, "").replace(/_/g, " ")}s (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, (describe[type] || (() => x.description || ""))(x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("p", { class: "muted" }, `Access requirements: ${d.access_keys.join(", ")} · permissions: ${d.permissions.join(", ")}. Note types are hooks for other systems: they carry fields and expiry, never behaviour.`));
}
function notesPreview(body, d) {
  const boards = (d.draft || d.live).note_board || [];
  const pick = el("select", {}, ...boards.map((b) => el("option", { value: b.id }, `${b.name} (${b.id})`)));
  const view = el("select", {}, el("option", { value: "note" }, "a note"), el("option", { value: "board" }, "the board's list"));
  const width = el("input", { type: "number", value: 80, size: 4 });
  const subject = el("input", { value: "A sample note", size: 30 });
  const text = el("textarea", { rows: 5, cols: 60 }, "What a note looks like.\nColor codes like {r this} show as typed unless the board allows colors.");
  const out = el("div");
  const run = async () => {
    clear(out);
    const b = boards.find((x) => x.id === pick.value);
    const params = { view: view.value, width: Number(width.value), note: { subject: subject.value, body: text.value } };
    if (d.draft && b) params.record = Object.fromEntries(Object.entries(b).filter(([k]) => !["id", "origin"].includes(k))); else params.board = pick.value;
    try {
      const r = await api("/api/notes/preview", params);
      out.append(el("pre", { class: "terminal", style: `width:${r.width + 2}ch` }, ...r.segments.map(([t, css]) => css ? el("span", { style: css }, t) : t)));
    } catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); }
  };
  body.append(el("div", { class: "toolbar" }, pick, view, "width", width, el("button", { onclick: run }, "Preview")),
    el("div", {}, "Subject ", subject), text, el("p", { class: "muted" }, "A preview uses this sample, never anyone's real notes; nothing is written."), out);
}
async function notesBoards(body) {
  let r;
  try { r = await get("/api/notes/boards"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("p", { class: "muted" }, Object.entries(r.stats || {}).map(([k, x]) => `${k} ${x}`).join(" · ")));
  const detail = el("div");
  const show = async (b, page = 1) => {
    clear(detail);
    let priv = false;
    if (b.private) { if (!confirm(`${b.name} is private. Reading it is logged. Go on?`)) return; priv = true; }
    const x = await get(`/api/notes/board?id=${encodeURIComponent(b.id)}&page=${page}${priv ? "&private=true" : ""}`);
    const act = async (n, action) => {
      const why = action === "delete" || action === "purge" ? prompt(`Why ${action} #${n.num}?`) : null;
      if ((action === "delete" || action === "purge") && why === null) return;
      await api("/api/notes/action", { board: b.id, num: n.num, action, why });
      show(b, page);
    };
    detail.append(el("h3", {}, `${x.board.name} (${x.total} notes, page ${x.page}/${x.pages})`),
      el("div", { class: "toolbar" }, x.page > 1 ? el("button", { onclick: () => show(b, x.page - 1) }, "← newer") : "", x.page < x.pages ? el("button", { onclick: () => show(b, x.page + 1) }, "older →") : ""),
      partyTable(x.notes.map((n) => [`#${n.num}`, n.subject, `${n.author}${n.anonymous ? " (anonymous)" : ""}`, n.status + (n.pinned ? ", pinned" : "") + (n.locked ? ", locked" : ""),
        new Date(n.created * 1000).toLocaleString(), n.replies,
        el("span", {}, ...[[n.pinned ? "unpin" : "pin"], [n.locked ? "unlock" : "lock"], [n.status === "archived" ? "unarchive" : "archive"],
          [n.status === "deleted" ? "restore" : "delete"], ["purge"]].map(([a]) => el("button", { onclick: () => act(n, a) }, a)))]),
      ["#", "subject", "author", "state", "written", "replies", ""]));
  };
  body.append(partyTable(r.boards.map((b) => [b.name, b.scope, b.class, b.published, b.archived, b.deleted, b.capacity, b.reports,
    el("button", { onclick: () => show(b) }, b.private ? "Inspect (logged)" : "Inspect")]), ["board", "scope", "kind", "notes", "archived", "deleted", "capacity", "reports", ""]), detail);
}
async function notesModeration(body) {
  let r;
  try { r = await get("/api/notes/moderation"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("h3", {}, `Open reports (${r.reports.length})`));
  body.append(partyTable(r.reports.map((x) => [x.id, `${x.board} #${x.num}`, x.by, x.why, new Date(x.t * 1000).toLocaleString(),
    el("button", { onclick: async () => { const o = prompt("Outcome?"); if (o === null) return; await api("/api/notes/resolve", { id: x.id, outcome: o }); showTab("notes"); } }, "Resolve")]),
  ["#", "note", "by", "why", "when", ""]));
  body.append(el("h3", {}, "Moderation log"), partyTable(r.log.map((e) => [new Date(e.t * 1000).toLocaleString(), e.by, e.action,
    [e.board, e.num && `#${e.num}`, e.character].filter(Boolean).join(" "), e.why || ""]), ["when", "by", "action", "what", "why"]));
}
// -- Resource extraction (docs/EXTRACTION.md) ------------------------------------------------------
// The room inspector's deposits: what is placed here or in the area, live amounts; builders place
// new ones as their area's own records (extraction_deposit), drafted and published like the rest.
async function roomDeposits(box, roomId) {
  let r;
  try { r = await api(`/api/extraction/room?${q({ id: roomId })}`, undefined, { quiet: true }); } catch (e) { return; }
  if (!r.enabled) return;
  box.append(el("h3", {}, "Resource deposits"));
  for (const d of r.deposits) {
    box.append(el("div", { class: "row" }, el("span", {}, `${d.name} — ${d.quantity}/${d.capacity} (${d.kind}, ${d.regen}${d.visibility !== "visible" ? ", " + d.visibility : ""})`),
      d.id.includes(".") ? el("button", { onclick: () => editRecord("extraction_deposit", d.id.split(".").slice(1).join("."), d.id.split(".")[0]) }, "edit") : el("span", { class: "muted" }, d.place)));
  }
  if (!r.deposits.length) box.append(el("p", { class: "muted" }, "No deposits here."));
  if (r.can_place && r.area) {
    box.append(el("div", { class: "row" }, el("button", { onclick: () => formModal("Place a deposit here", [["id", ""], ["type", r.types[0] ? r.types[0].id : ""], ["name", ""]],
      async (v) => {
        await api("/api/record/create", { type: "extraction_deposit", where: r.area, id: v.id, data: { type: v.type, room: roomId, name: v.name || undefined } });
        refreshBadge(); selectRoom(roomId);
        toast(`Deposit ${r.area}.${v.id} drafted: publish the area to place it.`);
      }) }, "+ Place deposit")));
    box.append(el("p", { class: "muted" }, `Types: ${r.types.map((t) => t.id).join(", ") || "none"}`));
  }
}

async function viewExtraction() {
  const v = clear($("view"));
  S.exView = S.exView || "definitions";
  const views = [["definitions", "Definitions"], ["monitor", "Monitor"], ["simulator", "Yield simulator"], ["admin", "Administration"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.exView === id ? " active" : ""), onclick: () => { S.exView = id; showTab("extraction"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/extraction/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Extraction is not enabled (add the \"extraction\" pack, or extraction records of your own)."));
  ({ definitions: exDefinitions, monitor: exMonitor, simulator: exSimulator, admin: exAdmin })[S.exView](body, d);
}
function exDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only here: global definitions are admins'; place deposits from the room inspector")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("extraction_policy", "default") }, "Policy…")));
  body.append(el("h3", {}, "Policy"), compTable(Object.entries(defs.policy || {}).map(([k, x]) => [k, typeof x === "object" && x ? JSON.stringify(x) : x])));
  body.append(el("p", { class: "muted" }, `Pack hooks: ${Object.entries(defs.hooks || {}).map(([k, x]) => `${k}: ${x.length ? x.join(", ") : "-"}`).join(" · ")}`));
  const describe = {
    extraction_resource: (x) => [x.category, x.rarity, `→ ${x.item}`, x.tools && x.tools.length && `tools ${x.tools.join(", ")}`, x.difficulty && `difficulty ${x.difficulty}`,
      x.yield && `yield ${JSON.stringify(x.yield)}`, x.qualities && `qualities ${JSON.stringify(x.qualities)}`].filter(Boolean).join(" · "),
    extraction_activity: (x) => [x.mode, x.command && `command ${x.command}${x.aliases && x.aliases.length ? " (" + x.aliases.join(", ") + ")" : ""}`,
      x.tools && x.tools.length && `tools ${x.tools.join(", ")}`, x.categories && x.categories.length && `takes ${x.categories.join(", ")}`, x.seconds && `${x.seconds}s`,
      x.costs && `costs ${JSON.stringify(x.costs)}`, x.consumes && `uses ${JSON.stringify(x.consumes)}`].filter(Boolean).join(" · "),
    deposit_type: (x) => [x.kind, `capacity ${x.capacity}`, x.resources && JSON.stringify(x.resources), x.regen && `regen ${x.regen.model || "continuous"}`,
      x.visibility && x.visibility !== "visible" && x.visibility, x.extractors && `≤${x.extractors} at once`, x.effects && x.effects.length && "environmental effects"].filter(Boolean).join(" · "),
    extraction_deposit: (x) => [x.type, x.room || `area ${x.area}`, x.access && "restricted", x.fee && "fee"].filter(Boolean).join(" · "),
    extraction_machine: (x) => [`${x.rate}/h`, x.storage && `stores ${x.storage}`, x.fuel && `fuel ${x.fuel.item} ${x.fuel.per_hour}/h`, (x.items || []).join(", ")].filter(Boolean).join(" · "),
    extraction_quality: (x) => [`rank ${x.rank || 0}`, x.gear && `equipment quality ${x.gear}`].filter(Boolean).join(" · ")
  };
  for (const type of ["extraction_category", "extraction_quality", "extraction_resource", "extraction_activity", "deposit_type", "extraction_deposit", "extraction_machine"]) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "extraction_resource" }, el("summary", {}, `${type.replace(/^extraction_/, "").replace(/_/g, " ")}s (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, (describe[type] || (() => x.description || ""))(x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit && !String(x.origin || "").startsWith("area:") ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("p", { class: "muted" }, `Regeneration: ${d.regen_models.join(", ")} · kinds: ${d.deposit_kinds.join(", ")} · visibility: ${d.visibility.join(", ")} · access: ${d.access_keys.join(", ")}`));
}
async function exMonitor(body) {
  const area = el("input", { value: S.area || "", placeholder: "area (empty: all)", size: 12 });
  const out = el("div");
  const load = async () => {
    clear(out);
    const r = await get("/api/extraction/deposits", area.value ? { area: area.value } : {});
    if (!r.enabled) { out.append(el("p", { class: "muted" }, "Not enabled.")); return; }
    out.append(el("p", { class: "muted" }, Object.entries(r.stats || {}).map(([k, x]) => `${k} ${x}`).join(" · ")));
    out.append(el("h3", {}, "Consumption and regrowth by resource"), partyTable(Object.entries(r.resources).map(([k, x]) => [k, x.deposits, x.extracted, x.regenerated]),
      ["resource", "deposits", "taken", "regrown"]));
    out.append(el("h3", {}, `Deposits (${r.total})`), partyTable(r.deposits.map((x) => [x.id, x.name, x.place, `${x.quantity}/${x.capacity}`,
      `${Math.round(x.fraction * 100)}%`, x.regen, x.kind + (x.exhausted ? " (exhausted)" : ""), x.effects.join(", ") || "-", x.working, x.extracted, x.regenerated]),
      ["id", "name", "where", "amount", "%", "regrowth", "kind", "effects", "working", "taken", "regrown"]));
  };
  body.append(el("div", { class: "toolbar" }, area, el("button", { onclick: load }, "Refresh")), out);
  load();
}
function exSimulator(body, d) {
  const defs = d.draft || d.live;
  const act = el("select", {}, ...(defs.extraction_activity || []).filter((a) => a.mode === "extract").map((a) => el("option", { value: a.id }, a.name)));
  const dep = el("select", {}, ...(defs.deposit_type || []).map((t) => el("option", { value: t.id }, `${t.name} (type)`)),
    ...(defs.extraction_deposit || []).map((t) => el("option", { value: t.id }, `${t.name || t.id} (deposit)`)));
  const nums = Object.fromEntries([["skill", 0], ["power", 1], ["efficiency", 1], ["rank", 0], ["speed", 1], ["trials", 500]].map(([k, x]) => [k, el("input", { type: "number", value: x, size: 5, step: "any" })]));
  const out = el("div");
  const run = async () => {
    clear(out);
    try {
      const r = await api("/api/extraction/simulate", { activity: act.value, deposit: dep.value, ...Object.fromEntries(Object.entries(nums).map(([k, x]) => [k, Number(x.value)])) });
      out.append(compTable([["successes", `${r.success} of ${r.trials}`], ["criticals", r.critical], ["units", r.units], ["per cycle", r.per_cycle], ["per success", r.per_success],
        ["seconds a cycle", r.seconds], ["units an hour", r.per_hour], ["cycles to empty", r.cycles_to_empty], ["resources", JSON.stringify(r.resources)], ["qualities", JSON.stringify(r.qualities)]]));
    } catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); }
  };
  body.append(el("div", { class: "toolbar" }, act, dep), el("div", { class: "toolbar" }, ...Object.entries(nums).flatMap(([k, x]) => [k, x])),
    el("button", { onclick: run }, "Simulate"), el("p", { class: "muted" }, "Nothing is extracted: the numbers come from the definitions and the policy."), out);
}
async function exAdmin(body) {
  let r;
  try { r = await get("/api/extraction/deposits", {}); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  const pick = el("select", {}, ...(r.deposits || []).map((x) => el("option", { value: x.id }, `${x.name} (${x.id}) ${x.quantity}/${x.capacity}`)));
  const amount = el("input", { type: "number", value: 0, size: 6 });
  const why = el("input", { placeholder: "why (logged)", size: 24 });
  const doit = async (action) => {
    try { await api("/api/extraction/admin", { deposit: pick.value, action, quantity: Number(amount.value), why: why.value }); toast(`${action} done`); showTab("extraction"); }
    catch (e) { toast(e.message || String(e), true); }
  };
  body.append(el("div", { class: "toolbar" }, pick, "quantity", amount, why),
    el("div", { class: "toolbar" }, ...["set", "reset", "refill", "exhaust", "clear_effects"].map((a) => el("button", { onclick: () => doit(a) }, a.replace("_", " ")))),
    el("p", { class: "muted" }, "Admins only; every change is audited and kept in the log."));
  try {
    const log = await get("/api/extraction/log", {});
    body.append(el("h3", {}, "Log"), partyTable(log.log.map((e) => [new Date(e.t * 1000).toLocaleString(), e.by, e.action, e.deposit || "", e.why || ""]), ["when", "by", "action", "deposit", "why"]));
  } catch (e) { /* builders: no log */ }
}
// -- Territorial claims and sovereignty (docs/TERRITORY.md) -----------------------------------------
// The room inspector's territories: which territories hold this room (outermost first), whether it is
// on their border; admins add the room to a territory or take it out (audited).
async function roomTerritories(box, roomId) {
  let r;
  try { r = await api(`/api/territory/room?${q({ id: roomId })}`, undefined, { quiet: true }); } catch (e) { return; }
  if (!r.enabled) return;
  box.append(el("h3", {}, "Territories"));
  for (const t of r.territories) {
    box.append(el("div", { class: "row" }, el("span", {}, `${"· ".repeat(Math.max(t.level - 1, 0))}${t.name} (${t.type}, level ${t.level}) — ${t.state}${t.holder ? ", " + t.holder : ""}${r.border.includes(t.id) ? " · border" : ""}`),
      el("button", { onclick: () => { S.trView = "territories"; S.trPick = t.id; showTab("territory"); } }, "open"),
      r.can_edit ? el("button", { onclick: () => trAdmin({ id: t.id, action: "remove_room", room: roomId }, () => selectRoom(roomId)) }, "remove room") : ""));
  }
  if (!r.territories.length) box.append(el("p", { class: "muted" }, "No territory holds this room."));
  if (r.can_edit) box.append(el("div", { class: "row" }, el("button", { onclick: () => formModal("Add this room to a territory", [["territory", ""], ["why", ""]],
    (v) => trAdmin({ id: v.territory, action: "add_room", room: roomId, why: v.why }, () => selectRoom(roomId))) }, "+ Add to territory")));
}

async function trAdmin(body, after) {
  try { const r = await api("/api/territory/admin", body); toast(`${body.action.replace("_", " ")} done${r.done && r.done.length ? ": " + r.done.join("; ") : ""}`); if (after) after(r); }
  catch (e) { /* toast shown */ }
}

async function viewTerritory() {
  const v = clear($("view"));
  S.trView = S.trView || "territories";
  const views = [["territories", "Territories"], ["definitions", "Definitions"], ["validation", "Validation"], ["audit", "Audit"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.trView === id ? " active" : ""), onclick: () => { S.trView = id; showTab("territory"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/territory/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Territory is not enabled (add the \"territory\" pack, or territory records of your own)."));
  ({ territories: trTerritories, definitions: trDefinitions, validation: trValidation, audit: trAudit })[S.trView](body, d);
}
function trDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: territory definitions are admins'")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("territory_policy", "default") }, "Policy…")));
  body.append(el("h3", {}, "Policy"), compTable(Object.entries(defs.policy || {}).map(([k, x]) => [k, typeof x === "object" && x ? JSON.stringify(x) : x])));
  body.append(el("p", { class: "muted" }, `Pack hooks: ${Object.entries(defs.hooks || {}).map(([k, x]) => `${k}: ${x.length ? x.join(", ") : "-"}`).join(" · ")}`));
  const describe = {
    territory_type: (x) => [`level ${x.level}`, x.claimable ? "claimable" : "not claimable", x.foundable && "foundable", x.contiguous && "contiguous",
      x.max_rooms && `≤${x.max_rooms} rooms`, x.parents && x.parents.length && `inside ${x.parents.join("/")}`, x.cost && `cost ${x.cost.amount}`,
      x.establish && `${x.establish}s to establish`, x.upkeep && `upkeep ${x.upkeep.amount || 0}/${x.upkeep.every || 24}h`].filter(Boolean).join(" · "),
    territory: (x) => [x.type, x.parent && `in ${x.parent}`, x.rooms && x.rooms.length && `${x.rooms.length} rooms`, x.areas && x.areas.length && `areas ${x.areas.join(", ")}`,
      x.zones && x.zones.length && `zones ${x.zones.join(", ")}`, x.controller && `held by ${x.controller}`, x.protected && "protected", x.price && `for sale ${x.price}`].filter(Boolean).join(" · "),
    territory_alliance: (x) => (x.members || []).join(", ")
  };
  for (const type of ["territory_type", "territory", "territory_alliance"]) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "territory" }, el("summary", {}, `${type.replace(/^territory_/, "").replace(/_/g, " ")} definitions (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, describe[type](x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("p", { class: "muted" }, `States: ${d.states.join(", ")} · topics: ${d.topics.join(", ")} · rule words: ${d.rule_words.join(", ")} · relations: ${d.relations.join(", ")} · agreements: ${d.agreements.join(", ")}`));
  body.append(el("h3", {}, "Valid state changes"), compTable(Object.entries(d.transitions).map(([k, x]) => [k, x.join(", ")])));
}
async function trTerritories(body, d) {
  const type = el("select", {}, el("option", { value: "" }, "every type"), ...((d.live.territory_type || []).map((t) => el("option", { value: t.id }, t.name))));
  const state = el("select", {}, el("option", { value: "" }, "every state"), ...d.states.map((s) => el("option", { value: s }, s)));
  const out = el("div");
  const detail = el("div");
  const load = async () => {
    clear(out);
    const r = await get("/api/territory/list", { type: type.value, state: state.value });
    if (!r.enabled) { out.append(el("p", { class: "muted" }, "Not enabled.")); return; }
    out.append(el("p", { class: "muted" }, Object.entries(r.stats || {}).map(([k, x]) => `${k} ${x}`).join(" · ")));
    out.append(el("table", {}, el("tr", {}, ...["", "territory", "type", "level", "state", "holder", "in", "rooms", "origin"].map((h) => el("th", {}, h))),
      ...r.territories.map((t) => el("tr", {},
        el("td", {}, el("button", { onclick: () => { S.trPick = t.id; show(t.id); } }, "open")),
        el("td", {}, `${t.name}${t.suspended ? " (suspended)" : ""}${t.protected ? " (protected)" : ""}`), el("td", {}, t.type), el("td", {}, t.level),
        el("td", {}, t.state), el("td", {}, t.holder || "-"), el("td", {}, t.parent || "-"),
        el("td", {}, `${t.rooms}${t.areas.length ? " + areas " + t.areas.join(",") : ""}${t.zones.length ? " + zones " + t.zones.join(",") : ""}`),
        el("td", {}, el("span", { class: "chip" }, t.origin))))));
  };
  const show = async (id) => {
    clear(detail);
    let t;
    try { t = await get("/api/territory/show", { id }); } catch (e) { return; }
    detail.append(el("h3", {}, `${t.name} (${t.id})`), el("p", { class: "muted" }, t.description || ""));
    detail.append(compTable([["type / level", `${t.type} / ${t.level}`], ["state", `${t.state}${t.suspended ? " (suspended)" : ""} → ${t.transitions.join(", ") || "-"}`],
      ["holder", t.holder ? `${t.holder} (${t.controller})` : "nobody"], ["part of", t.parent || "-"], ["subdivisions", t.children.join(", ") || "-"],
      ["extent", `${t.room_ids.length} rooms`], ["treasury", t.treasury], ["officers", t.officers.join(", ") || "-"],
      ["pending", t.pending ? JSON.stringify(t.pending) : "-"], ["offer", t.offer ? JSON.stringify(t.offer) : "-"],
      ["upkeep", t.upkeep_spec ? `${JSON.stringify(t.upkeep_spec)} · ${JSON.stringify(t.upkeep || {})}` : "none"]]));
    detail.append(el("h4", {}, "Statistics"), compTable(Object.entries(t.stats).map(([k, x]) => [k, Math.round(x * 100) / 100])));
    detail.append(el("h4", {}, "Policies (in force)"), compTable(Object.entries(t.policies).map(([k, x]) => [k, JSON.stringify(x) + (t.own_policies[k] ? " (holder's)" : "")])));
    detail.append(el("h4", {}, `Boundary: ${t.room_ids.length} rooms, ${Object.keys(t.borders).length} on the border`),
      el("div", {}, ...t.room_ids.slice(0, 400).map((r) => el("span", { class: "chip" + (t.borders[r] ? " warn" : ""), title: t.borders[r] ? t.borders[r].map((b) => `${b.dir} → ${b.to}${b.territory ? " (" + b.territory + ")" : ""}`).join("; ") : "" }, r))));
    if (d.can_edit) {
      const why = el("input", { placeholder: "why (audited)", size: 24 });
      detail.append(el("h4", {}, "Administration"), el("div", { class: "toolbar" }, why,
        el("button", { onclick: () => formModal("Assign a holder", [["controller", t.controller || ""]], (v) => trAdmin({ id, action: "assign", controller: v.controller, why: why.value }, () => show(id))) }, "Assign…"),
        el("button", { onclick: () => formModal("Set the state", [["state", t.state]], (v) => trAdmin({ id, action: "state", state: v.state, why: why.value }, () => show(id))) }, "State…"),
        el("button", { onclick: () => formModal("Set a statistic", [["stat", "influence"], ["value", "50"]], (v) => trAdmin({ id, action: "stat", stat: v.stat, value: Number(v.value), why: why.value }, () => show(id))) }, "Statistic…"),
        el("button", { onclick: () => formModal("Set a policy (word, JSON or default)", [["topic", "entry"], ["rule", "public"]], (v) => trAdmin({ id, action: "policy", topic: v.topic, rule: v.rule, why: why.value }, () => show(id))) }, "Policy…"),
        el("button", { onclick: () => formModal("Add a room", [["room", ""]], (v) => trAdmin({ id, action: "add_room", room: v.room, why: why.value }, () => show(id))) }, "+ room"),
        el("button", { onclick: () => formModal("Remove a room", [["room", ""]], (v) => trAdmin({ id, action: "remove_room", room: v.room, why: why.value }, () => show(id))) }, "− room"),
        el("button", { onclick: () => trAdmin({ id, action: "repair", why: why.value }, () => show(id)) }, "Repair")));
    }
    detail.append(el("h4", {}, "History"), partyTable(t.history.map((e) => [new Date(e.t * 1000).toLocaleString(), e.event,
      Object.entries(e).filter(([k]) => !["t", "event"].includes(k)).map(([k, x]) => `${k} ${typeof x === "object" ? JSON.stringify(x) : x}`).join(", ")]), ["when", "what", "details"]));
  };
  body.append(el("div", { class: "toolbar" }, type, state, el("button", { onclick: load }, "Refresh"),
    d.can_edit ? el("button", { onclick: () => trAdmin({ action: "sweep" }, load) }, "Sweep now") : ""), out, detail);
  await load();
  if (S.trPick) show(S.trPick);
}
async function trValidation(body) {
  const r = await get("/api/territory/validate");
  if (!r.enabled) return;
  body.append(el("p", { class: "muted" }, "Conflicts and broken references: overlaps at one level, rooms outside their parent territory, missing rooms, areas or zones, broken contiguity, impossible states. Repair from a territory's page."));
  body.append(r.problems.length ? partyTable(r.problems.map((p) => [p.severity, p.territory || "-", p.problem]), ["severity", "territory", "problem"])
    : el("p", {}, "Every territory is sound."));
}
async function trAudit(body) {
  let r;
  try { r = await get("/api/territory/audit", { n: 500 }); } catch (e) { body.append(el("p", { class: "muted" }, "The audit is for admins.")); return; }
  body.append(partyTable(r.log.map((e) => [new Date(e.t * 1000).toLocaleString(), e.territory || "-", e.event, e.by || "-",
    Object.entries(e).filter(([k]) => !["t", "territory", "event", "by"].includes(k)).map(([k, x]) => `${k} ${typeof x === "object" ? JSON.stringify(x) : x}`).join(", ")]),
    ["when", "territory", "what", "by", "details"]));
}
// -- Property ownership and real estate (docs/PROPERTY.md) ---------------------------------------
// The room inspector's property: which property the room belongs to, its owners, whether it is an
// entrance; admins open it or add the room to a property (audited).
async function roomProperty(box, roomId) {
  let r;
  try { r = await api(`/api/property/room?${q({ id: roomId })}`, undefined, { quiet: true }); } catch (e) { return; }
  if (!r.enabled) return;
  box.append(el("h3", {}, "Property"));
  if (r.property) {
    const p = r.property;
    box.append(el("div", { class: "row" }, el("span", {}, `${p.name} (${p.type}) — ${p.state}, ${p.owner_names}${r.entrance ? " · entrance" : ""}`),
      el("button", { onclick: () => { S.prView = "properties"; S.prPick = p.id; showTab("property"); } }, "open")));
  } else {
    box.append(el("p", { class: "muted" }, "Not part of any property."));
    if (r.can_edit) box.append(el("div", { class: "row" }, el("button", { onclick: () => formModal("Add this room to a property", [["property", ""], ["why", ""]],
      (v) => prAdmin({ id: v.property, action: "add_room", room: roomId, why: v.why }, () => selectRoom(roomId))) }, "+ Add to property")));
  }
}

async function prAdmin(body, after) {
  try { const r = await api("/api/property/admin", body); toast(`${body.action.replace("_", " ")} done${r.done && r.done.length ? ": " + r.done.join("; ") : ""}`); if (after) after(r); }
  catch (e) { /* toast shown */ }
}

async function viewProperty() {
  const v = clear($("view"));
  S.prView = S.prView || "properties";
  const views = [["properties", "Properties"], ["definitions", "Definitions"], ["validation", "Validation"], ["audit", "Audit"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.prView === id ? " active" : ""), onclick: () => { S.prView = id; showTab("property"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/property/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Property is not enabled (add the \"property\" pack, or property records of your own)."));
  ({ properties: prList, definitions: prDefinitions, validation: prValidation, audit: prAudit })[S.prView](body, d);
}
function prDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: property definitions are admins'")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("property_policy", "default") }, "Policy…")));
  body.append(el("h3", {}, "Policy"), compTable(Object.entries(defs.policy || {}).map(([k, x]) => [k, typeof x === "object" && x ? JSON.stringify(x) : x])));
  const describe = {
    property_type: (x) => [x.category, `≤${x.max_rooms} rooms`, `storage ${x.storage}`, `furnishing ${x.furnishing}`, x.price && `price ${x.price}`, x.rent && `rent ${x.rent}`,
      x.tiers && x.tiers.length && `tiers ${x.tiers.join("/")}`, x.tax && "tax", x.maintenance && "maintenance"].filter(Boolean).join(" · "),
    property: (x) => [x.type, `${(x.rooms || []).length} rooms`, x.owners && Object.keys(x.owners).join(", "), x.listed && "listed", x.price && `price ${x.price}`].filter(Boolean).join(" · "),
    property_tier: (x) => [`rank ${x.rank || 0}`, x.cost && `cost ${x.cost.amount}`, x.storage && `+${x.storage} storage`, x.rooms && `+${x.rooms} rooms`, x.value && `×${x.value} value`].filter(Boolean).join(" · "),
    furnishing_category: (x) => [x.items && x.items.length && x.items.join(", "), x.tags && x.tags.length && `tags ${x.tags.join(", ")}`, `${x.slots || 1} slots`, x.flags && x.flags.length && `gives ${x.flags.join(", ")}`].filter(Boolean).join(" · "),
    lease_template: (x) => [`every ${x.period}h`, x.periods && `${x.periods} periods`, x.deposit && `deposit ×${x.deposit}`, x.renew && "renews", x.sublease && "may be sublet"].filter(Boolean).join(" · "),
    property_service: (x) => [x.kind, `${x.amount} every ${x.every || 24}h`, x.to && `to ${x.to}`].filter(Boolean).join(" · "),
    remodel_template: (x) => [x.action, x.cost && `cost ${x.cost.amount}`, x.seconds && `${x.seconds}s`].filter(Boolean).join(" · ")
  };
  for (const type of ["property_type", "property", "property_tier", "furnishing_category", "lease_template", "property_service", "remodel_template"]) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "property" }, el("summary", {}, `${type.replace(/_/g, " ")} definitions (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, describe[type](x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("h3", {}, "Default permissions by role"), compTable(Object.entries(d.default_perms).map(([k, x]) => [k, x.join(", ") || "-"])));
}
async function prList(body, d) {
  const type = el("select", {}, el("option", { value: "" }, "every type"), ...((d.live.property_type || []).map((t) => el("option", { value: t.id }, t.name))));
  const state = el("select", {}, el("option", { value: "" }, "every state"), ...["available", "owned", "leased", "vacant"].map((s) => el("option", { value: s }, s)));
  const out = el("div");
  const detail = el("div");
  const load = async () => {
    clear(out);
    const r = await get("/api/property/list", { type: type.value, state: state.value });
    if (!r.enabled) { out.append(el("p", { class: "muted" }, "Not enabled.")); return; }
    out.append(el("p", { class: "muted" }, Object.entries(r.stats || {}).map(([k, x]) => `${k} ${x}`).join(" · ")));
    out.append(el("table", {}, el("tr", {}, ...["", "property", "type", "state", "owners", "rooms", "for sale", "value", "origin"].map((h) => el("th", {}, h))),
      ...r.properties.map((p) => el("tr", {},
        el("td", {}, el("button", { onclick: () => { S.prPick = p.id; show(p.id); } }, "open")),
        el("td", {}, p.name), el("td", {}, p.type), el("td", {}, p.state + (p.auction ? " (auction)" : "")), el("td", {}, p.owner_names),
        el("td", {}, p.rooms.length), el("td", {}, p.listed || "-"), el("td", {}, p.value), el("td", {}, el("span", { class: "chip" }, p.origin))))));
  };
  const show = async (id) => {
    clear(detail);
    let p;
    try { p = await get("/api/property/show", { id }); } catch (e) { return; }
    detail.append(el("h3", {}, `${p.name} (${p.id})`), el("p", { class: "muted" }, p.description || ""));
    detail.append(compTable([["type / tier", `${p.type} / ${p.tier || "-"}`], ["state", p.state], ["owners", p.owner_names],
      ["lease", p.lease ? `${p.lease.tenant}: ${p.lease.rent} every ${p.lease.period}h, ${p.lease.arrears || 0} late${p.lease.sub ? ", sublet to " + p.lease.sub.tenant : ""}` : "-"],
      ["listing", p.listing ? `${p.listing.price} ${p.listing.currency || ""}` : "-"], ["auction", p.auction_state ? JSON.stringify(p.auction_state) : "-"],
      ["value / condition", `${p.value} / ${Math.round(p.condition)}%`], ["account", p.balance],
      ["capacity", `rooms ${p.rooms.length}/${p.capacity.rooms} · storage ${p.used.storage}/${p.capacity.storage} · furnishing ${p.used.furnishing}/${p.capacity.furnishing}`],
      ["front door", p.exterior || "-"], ["work", (p.jobs || []).map((j) => j.template || j.tier).join(", ") || "-"]]));
    detail.append(el("h4", {}, "Rooms and entrances"), el("div", {}, ...p.rooms.map((r) => el("span", { class: "chip" + (p.borders.some((b) => b.room === r) ? " warn" : "") }, r))),
      el("p", { class: "muted" }, p.borders.map((b) => `${b.room} ${b.dir} → ${b.to}`).join(" · ")));
    detail.append(el("h4", {}, "Permissions"), compTable(Object.entries(p.permissions).map(([k, x]) => [k, x.join(", ") || "-"])));
    detail.append(el("h4", {}, "Charges"), compTable(Object.entries(p.charges).map(([k, x]) => [k, JSON.stringify(x)])));
    detail.append(el("h4", {}, `Furniture (${Object.keys(p.furniture).length})`), compTable(Object.entries(p.furniture).map(([k, x]) => [k, `${x.cat} in ${x.room}`])));
    if (d.can_edit) {
      const why = el("input", { placeholder: "why (audited)", size: 24 });
      detail.append(el("h4", {}, "Administration"), el("div", { class: "toolbar" }, why,
        el("button", { onclick: () => formModal("Assign an owner", [["owner", "c:"]], (v) => prAdmin({ id, action: "assign", owner: v.owner, why: why.value }, () => show(id))) }, "Assign…"),
        el("button", { onclick: () => prAdmin({ id, action: "release", why: why.value }, () => show(id)) }, "Release"),
        el("button", { onclick: () => formModal("List for sale", [["price", "100"]], (v) => prAdmin({ id, action: "list", price: Number(v.price), why: why.value }, () => show(id))) }, "List…"),
        el("button", { onclick: () => prAdmin({ id, action: "unlist", why: why.value }, () => show(id)) }, "Unlist"),
        el("button", { onclick: () => prAdmin({ id, action: "end_lease", why: why.value }, () => show(id)) }, "End lease"),
        el("button", { onclick: () => formModal("A role's permissions (comma list, or default)", [["role", "guest"], ["perms", "enter"]], (v) => prAdmin({ id, action: "perms", role: v.role, perms: v.perms === "default" ? "default" : v.perms.split(/[\s,]+/).filter(Boolean), why: why.value }, () => show(id))) }, "Permissions…"),
        el("button", { onclick: () => formModal("Add a room", [["room", ""]], (v) => prAdmin({ id, action: "add_room", room: v.room, why: why.value }, () => show(id))) }, "+ room"),
        el("button", { onclick: () => formModal("Remove an added room", [["room", ""]], (v) => prAdmin({ id, action: "remove_room", room: v.room, why: why.value }, () => show(id))) }, "− room"),
        el("button", { onclick: () => prAdmin({ id, action: "repair", why: why.value }, () => show(id)) }, "Repair"),
        el("button", { onclick: () => { if (confirm(`Remove ${p.name} as a property? Occupants are shown out and belongings held for their owners.`)) prAdmin({ id, action: "delete", why: why.value }, load); } }, "Remove…")));
    }
    detail.append(el("h4", {}, "Statement"), partyTable(p.statement.map((e) => [new Date(e.t * 1000).toLocaleString(), e.what, e.amount, e.currency || ""]), ["when", "what", "amount", "currency"]));
    detail.append(el("h4", {}, "History"), partyTable(p.history.map((e) => [new Date(e.t * 1000).toLocaleString(), e.event,
      Object.entries(e).filter(([k]) => !["t", "event"].includes(k)).map(([k, x]) => `${k} ${typeof x === "object" ? JSON.stringify(x) : x}`).join(", ")]), ["when", "what", "details"]));
  };
  body.append(el("div", { class: "toolbar" }, type, state, el("button", { onclick: load }, "Refresh"),
    d.can_edit ? el("button", { onclick: () => prAdmin({ action: "sweep" }, load) }, "Sweep now") : ""), out, detail);
  await load();
  if (S.prPick) show(S.prPick);
}
async function prValidation(body) {
  const r = await get("/api/property/validate");
  if (!r.enabled) return;
  body.append(r.problems.length ? partyTable(r.problems.map((p) => [p.severity, p.property || "-", p.problem]), ["severity", "property", "problem"])
    : el("p", {}, "Every property is sound."));
}
async function prAudit(body) {
  let r;
  try { r = await get("/api/property/audit", { n: 500 }); } catch (e) { body.append(el("p", { class: "muted" }, "The audit is for admins.")); return; }
  body.append(partyTable(r.log.map((e) => [new Date(e.t * 1000).toLocaleString(), e.property || "-", e.event, e.by || "-",
    Object.entries(e).filter(([k]) => !["t", "property", "event", "by"].includes(k)).map(([k, x]) => `${k} ${typeof x === "object" ? JSON.stringify(x) : x}`).join(", ")]),
    ["when", "property", "what", "by", "details"]));
}
function partySimulate(body, d) {
  const cols = ["name", "damage", "prevented", "healing", "taken", "support", "level", "idle", "present", "online"];
  S.partySim = S.partySim || [
    { name: "Tank", damage: 40, prevented: 120, healing: 0, taken: 300, support: 2, level: 20, idle: 0, present: true, online: true },
    { name: "Striker", damage: 260, prevented: 0, healing: 0, taken: 60, support: 0, level: 20, idle: 0, present: true, online: true },
    { name: "Healer", damage: 0, prevented: 0, healing: 280, taken: 20, support: 4, level: 18, idle: 0, present: true, online: true },
    { name: "Bystander", damage: 0, prevented: 0, healing: 0, taken: 0, support: 0, level: 5, idle: 900, present: true, online: true }];
  const pool = el("input", { type: "number", value: S.partyPool || 100, size: 6 });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const grid = el("table", {}, el("tr", {}, ...cols.map((c) => el("th", {}, c))), ...S.partySim.map((m, i) => el("tr", {}, ...cols.map((c) => {
    const isBool = c === "present" || c === "online";
    const inp = el("input", isBool ? { type: "checkbox", checked: m[c] !== false } : { value: m[c] ?? "", size: c === "name" ? 10 : 5 });
    inp.onchange = () => { S.partySim[i][c] = isBool ? inp.checked : (c === "name" ? inp.value : Number(inp.value)); };
    return el("td", {}, inp);
  }))));
  const out = el("div");
  const run = async () => {
    S.partyPool = pool.value;
    clear(out);
    let r;
    try { r = await api("/api/parties/simulate", { members: S.partySim, pool: Number(pool.value), draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    const names = Object.keys(r.members);
    const methods = Object.keys(r.shares);
    out.append(compTable(names.map((n) => [n, r.members[n].score, r.members[n].excluded || "eligible", ...methods.map((m) => r.shares[m][n])]),
      ["member", "contribution", "status", ...methods]));
    out.append(el("p", { class: "muted" }, `Healing counts up to ${r.policy.heal_cap}× what the party lost; support up to ${r.policy.support_cap} actions × ${r.policy.support_value}; ` +
      `idle past ${r.policy.idle_seconds}s without contributing: excluded; ${r.level_stat ? `more than ${r.policy.level_gap} levels below the highest: ×${r.policy.level_penalty}` : "no level statistic: no level adjustment"}.`));
    if (r.rewards.length) out.append(el("p", {}, `Reward types granted on these shares: ${r.rewards.map((x) => `${x.name || x.id} (${x.kind} ${x.target || ""} ${x.amount ?? ""} per ${x.per || "defeat"})`).join(", ")}`));
  };
  body.append(el("p", { class: "muted" }, "How a defeat's rewards would be shared by each method (the pool is the party's part). Nothing in the world changes."),
    grid, el("div", { class: "toolbar" },
      el("button", { onclick: () => { S.partySim.push({ name: `member ${S.partySim.length + 1}`, present: true, online: true }); showTab("parties"); } }, "+ member"),
      el("label", {}, "pool ", pool), el("label", {}, useDraft, " draft"), el("button", { class: "primary", onclick: run }, "Simulate")), out);
  run();
}
function partyTable(rows, head) {
  const cell = (c) => el("td", {}, c == null ? "-" : (typeof c === "object" ? c : String(c)));
  return el("table", {}, head ? el("tr", {}, ...head.map((h) => el("th", {}, h))) : "", ...rows.map((r) => el("tr", {}, ...r.map(cell))));
}
async function partyLive(body) {
  let r;
  try { r = await get("/api/parties/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("p", { class: "muted" }, Object.entries(r.stats).map(([k, v]) => `${k} ${v}`).join(" · ")));
  if (r.problems.length) body.append(el("ul", {}, ...r.problems.map((p) => el("li", { class: "error" }, p))));
  if (!r.parties.length) { body.append(el("p", {}, "No parties.")); return; }
  const detail = el("div");
  const show = async (id) => {
    clear(detail);
    const x = await get(`/api/parties/show?id=${encodeURIComponent(id)}`);
    const act = async (action, member) => {
      if (!confirm(`${action}${member ? ` ${member}` : ""} in ${x.name}?`)) return;
      await api("/api/parties/action", { id: x.id, action, member });
      showTab("parties");
    };
    detail.append(el("h3", {}, `${x.name} (${x.id})`),
      el("div", { class: "toolbar" }, el("button", { onclick: () => act("disband") }, "Disband"), el("button", { onclick: () => act("clear_marks") }, "Clear marks"),
        x.check ? el("button", { onclick: () => act("cancel_check") }, "Cancel ready check") : ""),
      partyTable(x.members.map((m) => [m.name, m.pos, m.role || "", m.online ? "online" : "away", m.follow || "", m.ready == null ? "" : String(m.ready),
        el("span", {}, m.pos !== "leader" ? el("button", { onclick: () => act("leader", m.id) }, "Make leader") : "", el("button", { onclick: () => act("kick", m.id) }, "Remove"))]),
      ["member", "position", "role", "", "following", "ready", ""]),
      el("p", { class: "muted" }, `loot ${x.loot} · rewards ${x.rewards} · ${x.visibility}${x.recruiting ? ` · recruiting: ${x.recruiting.note}` : ""}`),
      x.invites.length ? el("p", {}, `Invitations: ${x.invites.map((i) => `${i.target} by ${i.by_name}`).join(", ")}`) : "",
      x.rolls.length ? el("p", {}, `Rolls: ${x.rolls.map((r2) => `#${r2.n} ${r2.name} (${Object.keys(r2.answers).length}/${r2.eligible.length})`).join(", ")}`) : "",
      x.instances.length ? el("p", {}, `Instances: ${x.instances.map((i) => `${i.key} (${i.roster.length} on the roster${i.completed ? ", completed" : ""})`).join(", ")}`) : "",
      Object.keys(x.marks || {}).length ? el("p", {}, `Marks: ${Object.entries(x.marks).map(([k, m]) => `${k}: ${m.name || m.room} by ${m.by}`).join(", ")}`) : "",
      el("h4", {}, "Recent history"), el("ul", {}, ...x.history.map((h) => el("li", {}, `${new Date(h.t * 1000).toLocaleTimeString()} ${h.from ? `${h.from}: ` : ""}${h.text}`))));
  };
  body.append(partyTable(r.parties.map((x) => [x.name, x.leader, `${x.size} (${x.online} online)`, x.visibility, x.loot, x.rewards,
    el("button", { onclick: () => show(x.id) }, "Inspect")]), ["party", "leader", "members", "visibility", "loot", "rewards", ""]), detail);
}
async function viewCompanions() {
  const v = clear($("view"));
  S.compView = S.compView || "definitions";
  const views = [["definitions", "Designer"], ["preview", "Template preview"], ["live", "Live (admin)"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.compView === id ? " active" : ""), onclick: () => { S.compView = id; showTab("companions"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/companions/defs");
  S.compDefs = d;
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Companions are not enabled (add the \"companions\" pack, or one of your own, to game.content_packs)."));
  ({ definitions: compDefinitions, preview: compPreview, live: compLive })[S.compView](body, d);
}
function compSummary(type, x) {
  switch (type) {
    case "companion_category": return [x.capacity && `capacity ${x.capacity}`, x.max_active != null && `${x.max_active} active`, x.temporary && "temporary", x.telepathic && "telepathic", x.recovery && `recovery ${x.recovery}`].filter(Boolean).join(", ");
    case "companion_template": return [x.category, x.inherits && `inherits ${x.inherits}`, x.proto, x.growth && `growth ${x.growth}`, (x.abilities || []).length && `${x.abilities.length} abilities`].filter(Boolean).join(", ");
    case "companion_acquisition": return [x.method, (x.templates || []).join("/"), (x.targets || []).join("/")].filter(Boolean).join(" · ");
    case "companion_evolution": return `${(x.from || []).join("/")} → ${x.to}${x.reversible ? " (reversible)" : ""}`;
    case "companion_ability": return [x.kind || "active", x.action && `action ${x.action}`, (x.mods || []).length && `${x.mods.length} modifiers`].filter(Boolean).join(", ");
    case "companion_recovery": return [x.outcome, x.delay && `${x.delay}s`, x.permanent && "permanent"].filter(Boolean).join(", ");
    case "companion_summon": return [x.template, x.duration && `${x.duration}s`, x.upkeep && `upkeep ${x.upkeep.amount} ${x.upkeep.resource}`].filter(Boolean).join(", ");
    case "companion_fusion": return `${x.kind || "fusion"}: ${(x.sources || []).join("/")}${x.result ? ` → ${x.result}` : ""}${x.item ? ` with ${x.item}` : ""}`;
    case "companion_breeding": return `${(x.templates || []).join("/")} → ${x.result || "-"}${x.egg ? ` (egg ${x.egg})` : ""}`;
    case "companion_storage": return [(x.rooms || []).join(" "), x.capacity && `${x.capacity} places`, x.fee && Object.entries(x.fee).map(([c, n]) => `${n} ${c}/day`).join(" ")].filter(Boolean).join(", ");
    default: return x.description ? String(x.description).slice(0, 60) : "";
  }
}
function compDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft; revisions keep every published version for rollback)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: definitions are global records (admins)")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("companion_policy", "default") }, "Policy…")));
  body.append(el("p", { class: "muted" }, `Modes: ${d.modes.join(", ")} · acquisition: ${d.methods.join(", ")} · defeat: ${d.outcomes.join(", ")}`));
  for (const [type] of Object.entries(d.kinds)) {
    if (type === "companion_policy") continue;
    const list = defs[type] || [];
    const det = el("details", { open: type === "companion_template" }, el("summary", {}, `${type.replace(/^companion_/, "").replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim())) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" },
      el("td", {}, x.id), el("td", {}, x.name || ""), el("td", { class: "muted" }, compSummary(type, x)),
      el("td", {}, el("span", { class: "chip" }, x.origin || "?")),
      el("td", {}, type === "companion_template" ? el("button", { onclick: () => { S.compPreviewTemplate = x.id; S.compView = "preview"; showTab("companions"); } }, "Preview") : ""),
      el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
}
function compTable(rows, head) {
  return el("table", {}, head ? el("tr", {}, ...head.map((h) => el("th", {}, h))) : "", ...rows.map((r) => el("tr", {}, ...r.map((c) => el("td", {}, c == null ? "-" : String(c))))));
}
function compRange(v) { return Array.isArray(v) ? (v.length > 1 ? `${v[0]}–${v[1]}` : String(v[0])) : String(v ?? "-"); }
function compTree(list, depth) {
  return el("ul", {}, ...(list || []).map((e) => el("li", {}, `${e.to_name || e.to} (${e.id})${e.reversible ? ", reversible" : ""}` +
    `${e.requires ? ` — needs ${JSON.stringify(e.requires)}` : ""}${e.cost_text && e.cost_text !== "nothing" ? `, costs ${e.cost_text}` : ""}` +
    `${(e.grants || []).length ? `, grants ${e.grants.join(", ")}` : ""}`, depth < 8 && e.next && e.next.length ? compTree(e.next, depth + 1) : "")));
}
function compPreview(body, d) {
  const defs = d.draft || d.live;
  const templates = defs.companion_template || [];
  if (!templates.length) { body.append(el("p", {}, "No companion templates.")); return; }
  const sel = el("select", {}, ...templates.map((t) => el("option", { value: t.id, selected: t.id === S.compPreviewTemplate }, `${t.name || t.id} (${t.id})`)));
  const level = el("input", { type: "number", min: 1, value: S.compLevel || 10, size: 5 });
  const rebirths = el("input", { type: "number", min: 0, value: S.compRebirths || 0, size: 3 });
  const ascension = el("input", { type: "number", min: 0, value: S.compAscension || 0, size: 3 });
  const bond = el("input", { type: "number", min: 0, value: S.compBond || 0, size: 5 });
  const useDraft = el("input", { type: "checkbox", checked: !!d.draft, disabled: !d.draft });
  const out = el("div");
  const run = async () => {
    S.compPreviewTemplate = sel.value; S.compLevel = level.value; S.compRebirths = rebirths.value; S.compAscension = ascension.value; S.compBond = bond.value;
    clear(out);
    let r;
    try { r = await api("/api/companions/preview", { template: sel.value, level: Number(level.value), rebirths: Number(rebirths.value), ascension: Number(ascension.value), bond: Number(bond.value), draft: useDraft.checked }, { quiet: true }); }
    catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
    compRenderPreview(out, r);
  };
  body.append(el("div", { class: "row" }, el("label", {}, "template ", sel), el("label", {}, " level ", level), el("label", {}, " rebirths ", rebirths),
    el("label", {}, " ascension ", ascension), el("label", {}, " bond ", bond), el("label", {}, " draft definitions ", useDraft),
    el("button", { onclick: run }, "Preview")),
  el("p", { class: "muted" }, "Worked out from the definitions: nothing is spawned. Random growth shows its range."), out);
  sel.onchange = run;
  run();
}
function compRenderPreview(out, r) {
  const t = r.template;
  out.append(el("h3", {}, `${t.name || t.id} · ${r.category ? r.category.name || r.category.id : t.category} · level ${r.level}/${r.cap}`));
  if (t.inherits) out.append(el("p", { class: "muted" }, `inherits ${t.inherits}`));
  out.append(el("h4", {}, "Statistics"), compTable(Object.entries(r.statistics).map(([k, s]) => [k, compRange(s.start), compRange(s.at_level), compRange(s.per_level), s.cap ?? "-", s.training ?? "-"]),
    ["statistic", "level 1", `level ${r.level}`, "per level", "cap", "training"]));
  out.append(el("h4", {}, "Experience"), el("p", {}, `${r.total_xp} experience to reach level ${r.level}`),
    compTable(r.curve.slice(0, 20).map(([l, n]) => [`${l} → ${l + 1}`, n == null ? "-" : Math.round(n)]), ["level", "experience"]));
  out.append(el("h4", {}, "Evolution"), r.evolution.length ? compTree(r.evolution, 0) : el("p", { class: "muted" }, "no further forms"));
  out.append(el("h4", {}, `Abilities${r.slots != null ? ` (${r.slots} slots)` : ""}`), compTable(r.abilities.map((a) => [a.name, a.kind, a.action || "", a.starting ? "starting" : (a.learn ? JSON.stringify(a.learn) : "any time"), a.slots,
    (a.mods || []).map((m) => `${m.stat || m.resource} ${m.op || "+"}${m.value}`).join(" "), (a.mastery || []).map((m) => `${m.uses}: ${m.name || ""}`).join(", ")]),
  ["ability", "kind", "action", "learned", "slots", "modifiers", "mastery"]));
  if (r.bond) out.append(el("h4", {}, `Bond (max ${r.bond.max})`), compTable(r.bond.milestones.map((m) => [m.at, m.name || "", JSON.stringify(m.unlocks || {}), r.bond.at >= m.at ? "reached" : ""]), ["at", "milestone", "unlocks", ""]),
    el("p", { class: "muted" }, `gains: ${Object.entries(r.bond.gains || {}).map(([k, n]) => `${k} ${n}`).join(", ")} · losses: ${Object.entries(r.bond.losses || {}).map(([k, n]) => `${k} ${n}`).join(", ") || "none"}`));
  if (r.care.length) out.append(el("h4", {}, "Care"), compTable(r.care.map((c) => [c.name || c.id, c.max, `${c.decay}/hour`, c.low ?? "-", c.hours_to_low ?? "-", (c.foods || []).join(" ")]), ["need", "max", "falls", "low below", "hours to low", "foods"]));
  if (r.acquisition.length) out.append(el("h4", {}, "Acquisition"), compTable(r.acquisition.map((a) => [a.name || a.id, a.method, a.cost_text, (a.targets || []).join(" "), (a.npcs || []).join(" ") || a.station || ""]), ["", "method", "costs", "targets", "where"]));
  if (r.rebirth) out.append(el("p", {}, `Rebirth ${r.rebirth.count}/${r.rebirth.max || "∞"}: keeps ${Math.round((r.rebirth.retain || 0) * 100)}% of growth, +${Math.round((r.rebirth.growth_bonus || 0) * 100)}% growth each; costs ${r.rebirth.cost_text}`));
  if (r.ascension) out.append(el("p", {}, `Ascension tier ${r.ascension.tier}/${r.ascension.max || "∞"}: ${Object.entries(r.ascension.mods || {}).map(([k, n]) => `${k} +${n}`).join(", ") || "no modifiers"}; costs ${r.ascension.cost_text}`));
  if (r.recovery) out.append(el("p", {}, `Defeat: ${r.recovery.name || r.recovery.id} (${r.recovery.outcome}${r.recovery.delay ? `, ${r.recovery.delay}s` : ""})`));
  if (r.sync.length) out.append(el("p", {}, `Synchronization: ${r.sync.map((s) => `${s.name || s.id} (${s.duration}s${s.bond ? `, bond ${s.bond}` : ""})`).join("; ")}`));
  if (r.fusion.length) out.append(el("p", {}, `Fusion and augmentation: ${r.fusion.map((f) => compSummary("companion_fusion", f)).join("; ")}`));
  if (r.breeding.length) out.append(el("p", {}, `Breeding: ${r.breeding.map((b) => compSummary("companion_breeding", b)).join("; ")}`));
  out.append(el("h4", {}, "Body and appearance"), el("p", {}, `${r.appearance.name || r.appearance.prototype || "no prototype"}${r.appearance.description ? ` — ${r.appearance.description}` : ""}`),
    el("p", { class: "muted" }, `equipment slots: ${r.equipment.join(", ") || "none"}${(r.appearance.fx || []).length ? ` · effects ${r.appearance.fx.join(", ")}` : ""}${r.appearance.props ? ` · props ${JSON.stringify(r.appearance.props)}` : ""}`));
}
async function compLive(body, d) {
  let r;
  try { r = await get("/api/companions/live"); } catch (e) { body.append(el("p", { class: "error" }, e.message || String(e))); return; }
  body.append(el("p", { class: "muted" }, `${r.companions.length} companions · ${Object.entries(r.stats).map(([k, n]) => `${k} ${n}`).join(", ")}`),
    compTable(r.companions.map((c) => [c.id, c.name, c.template, c.owner || "-", c.status, c.mode, c.level, c.bond, c.room || "-", c.temporary ? "summoned" : "", (c.timers || []).join(" ")]),
      ["id", "name", "template", "owner", "status", "mode", "level", "bond", "room", "", "timers"]));
  void d;
}

// ---------------------------------------------------------------- presentation (1.0.0)
// Help files and categories, colour themes, message templates and prompts:
// records edited like every other (drafts, publishing, rollback), with live
// previews rendered by the server exactly as a player's client shows them.
async function viewPresentation() {
  const v = clear($("view"));
  S.presView = S.presView || "help";
  const views = [["help", "Help files"], ["categories", "Help categories"], ["themes", "Themes"], ["messages", "Messages"], ["combat", "Combat"], ["prompt", "Prompt designer"], ["preview", "Output preview"]];
  v.append(el("div", { class: "toolbar" }, ...views.map(([id, label]) =>
    el("button", { class: "tool" + (S.presView === id ? " active" : ""), onclick: () => { S.presView = id; showTab("presentation"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/presentation/defs");
  S.presDefs = d;
  body.append(el("p", { class: "muted" }, d.can_edit ? "Edits are records in the geography draft: publish them from Drafts. Packs may also define help_topic, help_category, presentation_theme, message_template, combat_narration and combat_presentation." :
    "Read-only: presentation records are global (admins edit them)."));
  ({ help: presHelp, categories: presCategories, themes: presThemes, messages: presMessages, combat: presCombat, prompt: presPrompt, preview: presOutput })[S.presView](body, d);
}
// (1.0.12) Combat presentation: the feed previewed in every mode, the
// narration templates in force (pack or Studio), and the settings record
// (labels, terms, display defaults, boss lines, effect descriptions).
function presCombat(body, d) {
  const c = d.combat || { templates: [], config: {}, terms: {}, filters: {}, tokens: [], conditions: [], contacts: [] };
  const out = el("div");
  const run = () => presRender(out, { kind: "sample", screen: "combat" });
  const rows = c.templates.map((t) => el("tr", {}, el("td", {}, t.id), el("td", {}, el("span", { class: "chip" }, t.source)),
    el("td", { class: "muted" }, Object.entries(t.when || {}).map(([k, v]) => `${k}: ${[].concat(v).join("|")}`).join(", ") || "every attack"),
    el("td", {}, (t.text || []).join(" / ")),
    el("td", {}, d.can_edit && t.source === "studio" ? el("button", { onclick: () => statRecord("combat_narration", t.id) }, "Edit") : "")));
  body.append(presOptions(d, run),
    el("h4", {}, "The combat feed"), el("p", { class: "muted" }, "Players choose compact, standard, cinematic or detailed ('combat <mode>'), and filters ('combat filter'). Words only: nothing here changes how a fight resolves."), out,
    el("h4", {}, "Narration templates"),
    el("p", { class: "muted" }, `Conditions: ${c.conditions.join(", ")}. Contacts: ${c.contacts.join(", ")}. Tokens: ${c.tokens.map((x) => "%{" + x + "}").join(" ")}. The most specific template applies; an action's own messages come first.`),
    el("table", {}, el("tr", {}, ...["id", "source", "when", "text", ""].map((h) => el("th", {}, h))), ...rows),
    d.can_edit ? el("button", { onclick: () => formModal("New narration template", [["id", ""]], (v) => statRecord("combat_narration", v.id.trim().toLowerCase(),
      { when: { contact: "hit" }, text: ["%{attackers} %{weapon} %{verb3} %{location}."] })) }, "+ new template") : "",
    el("h4", {}, "Settings"),
    el("p", { class: "muted" }, "labels (headers: technique, spell, tech, ultimate, ability, defense, elite, boss, world_boss; categories), terms, defaults (combat display defaults), bosses (announce, victory by prototype), effects (descriptions). Packs' first, then the record's."),
    el("pre", {}, JSON.stringify(c.config, null, 2)),
    d.can_edit ? el("button", { onclick: () => statRecord("combat_presentation", "settings") }, "Edit the settings record") : "",
    el("h4", {}, "Filters"), compTable(Object.entries(c.filters).map(([k, f]) => [k, f.values.join(", "), f.default, f.help]), ["filter", "choices", "default", ""]));
  run();
}
// Preview options (width, characters, screen reader, detail, theme) shared by every preview.
function presOptions(d, onchange) {
  S.presOpt = S.presOpt || { width: 80, charset: "unicode", screenreader: false, detail: "standard", theme: "default", color: "truecolor" };
  const o = S.presOpt;
  const theme = el("select", {}, ...Object.keys(d.themes).sort().map((t) => el("option", { value: t, selected: t === o.theme }, t)));
  const width = el("input", { type: "number", min: 40, max: 250, value: o.width, size: 4 });
  const charset = el("select", {}, ...["unicode", "ascii"].map((c) => el("option", { value: c, selected: c === o.charset }, c)));
  const detail = el("select", {}, ...["compact", "standard", "detailed"].map((c) => el("option", { value: c, selected: c === o.detail }, c)));
  const sr = el("input", { type: "checkbox", checked: o.screenreader });
  // (1.0.0) the colours a client shows: true colour, 256, 16 or none
  const color = el("select", { "aria-label": "color depth" }, ...[["truecolor", "true color"], ["256", "256 colors"], ["16", "16 colors"], ["none", "no color"]].map(([v, l]) => el("option", { value: v, selected: v === (o.color || "truecolor") }, l)));
  const widths = el("select", { "aria-label": "common widths", onchange: () => { if (widths.value) { width.value = widths.value; changed(); } } }, el("option", { value: "" }, "…"), ...[40, 60, 80, 100, 120].map((n) => el("option", { value: String(n) }, `${n}`)));
  const changed = () => { Object.assign(o, { theme: theme.value, width: Number(width.value), charset: charset.value, detail: detail.value, screenreader: sr.checked, color: color.value }); onchange(); };
  [theme, width, charset, detail, sr, color].forEach((x) => x.addEventListener("change", changed));
  return el("div", { class: "row" }, el("label", {}, "theme ", theme), el("label", {}, " width ", width, widths), el("label", {}, " characters ", charset),
    el("label", {}, " colors ", color), el("label", {}, " detail ", detail), el("label", {}, " screen reader ", sr));
}
async function presRender(out, req) {
  clear(out);
  let r;
  try { r = await api("/api/presentation/preview", Object.assign({}, S.presOpt, req), { quiet: true }); }
  catch (e) { out.append(el("p", { class: "error" }, e.message || String(e))); return; }
  // (text and colours as nodes: the Studio never inserts HTML)
  // (colours through the CSSOM: the CSP refuses inline style attributes)
  const pre = el("pre", { class: "terminal", "aria-label": `Preview at ${r.width} columns` }, ...r.segments.map(([t, css]) => css ? styled(el("span", {}, t), css) : t));
  if (pre.style) pre.style.width = `${r.width + 2}ch`;
  out.append(pre);
}
function presHelp(body, d) {
  const q = el("input", { placeholder: "help <words>, as a player types it", value: S.presHelpQuery || "", size: 40 });
  const out = el("div");
  const run = () => { S.presHelpQuery = q.value; presRender(out, { kind: "help", query: q.value }); };
  q.addEventListener("keydown", (ev) => { if (ev.key === "Enter") run(); });
  const filter = el("input", { placeholder: "filter entries", size: 20 });
  const table = el("table");
  const fill = () => {
    clear(table).append(el("tr", {}, ...["entry", "category", "kind", "source", "who", "summary", ""].map((h) => el("th", {}, h))));
    for (const e of d.help.filter((x) => !filter.value || x.id.includes(filter.value) || x.summary.toLowerCase().includes(filter.value.toLowerCase()))) {
      table.append(el("tr", {}, el("td", {}, e.id), el("td", {}, e.category), el("td", {}, e.kind), el("td", {}, el("span", { class: "chip" }, e.source)),
        el("td", {}, e.permission), el("td", { class: "muted" }, e.summary.slice(0, 70)),
        el("td", {}, el("button", { onclick: () => { q.value = e.id; run(); } }, "Preview"),
          d.can_edit ? el("button", { onclick: () => statRecord("help_topic", e.id) }, e.source === "studio" ? "Edit" : "Override") : "")));
    }
  };
  filter.addEventListener("input", fill);
  body.append(presOptions(d, run), el("div", { class: "row" }, q, el("button", { onclick: run }, "Preview"),
    d.can_edit ? el("button", { onclick: () => formModal("New help file", [["id", ""]], (v) => statRecord("help_topic", v.id.trim().toLowerCase())) }, "+ new help file") : ""),
  out, el("h4", {}, `Entries (${d.help.length}): commands are generated from their metadata; topics come from the engine, packs and the Studio`), filter, table);
  fill(); run();
}
function presCategories(body, d) {
  const out = el("div");
  body.append(presOptions(d, () => {}), el("table", {}, el("tr", {}, ...["id", "title", "order", "entries", ""].map((h) => el("th", {}, h))),
    ...Object.entries(d.categories).map(([id, c]) => el("tr", {}, el("td", {}, id), el("td", {}, c.title), el("td", {}, String(c.order)),
      el("td", {}, String(d.help.filter((e) => e.category === id).length)),
      el("td", {}, el("button", { onclick: () => presRender(out, { kind: "help", query: id }) }, "Preview"),
        d.can_edit ? el("button", { onclick: () => statRecord("help_category", id) }, "Edit") : "")))),
  d.can_edit ? el("button", { onclick: () => formModal("New help category", [["id", ""]], (v) => statRecord("help_category", v.id.trim().toLowerCase())) }, "+ new category") : "", out);
}
function presThemes(body, d) {
  const names = Object.keys(d.themes).sort();
  S.presTheme = S.presTheme && d.themes[S.presTheme] ? S.presTheme : names[0];
  const sel = el("select", {}, ...names.map((n) => el("option", { value: n, selected: n === S.presTheme }, n)));
  const out = el("div");
  const inputs = {};
  const styleInputs = {};
  const grid = el("div", { class: "fields" });
  // (1.0.0) the screen to preview the theme on: its sample of every role, or one of the game's screens
  const screen = el("select", { "aria-label": "Preview screen" }, el("option", { value: "" }, "every role"),
    ...(d.samples || []).map((x) => el("option", { value: x, selected: x === S.presThemeScreen }, x.replace("_", " "))));
  const run = () => {
    const roles = {}, style = {};
    for (const [r, i] of Object.entries(inputs)) if (i.value !== (d.themes[S.presTheme][r] || "")) roles[r] = i.value;
    for (const [k, i] of Object.entries(styleInputs)) if (i.value !== (d.themes[S.presTheme][`style.${k}`] || d.styles[k].default)) style[k] = i.value;
    S.presThemeScreen = screen.value;
    presRender(out, screen.value ? { kind: "sample", screen: screen.value, theme: S.presTheme, roles, style } : { kind: "theme", theme: S.presTheme, roles, style });
  };
  screen.onchange = run;
  const load = () => {
    S.presTheme = sel.value; clear(grid);
    // (1.0.0) layout: header, borders, bars, spacing, notices, density, prompt, separator
    grid.append(el("label", { class: "muted" }, "layout"), el("span"));
    for (const [k, spec] of Object.entries(d.styles || {})) {
      const cur = d.themes[S.presTheme][`style.${k}`] || spec.default;
      const i = spec.values ? el("select", { title: spec.help }, ...spec.values.map((v) => el("option", { value: v, selected: v === cur }, v)))
        : el("input", { value: cur, title: spec.help, size: 6 });
      i.addEventListener(spec.values ? "change" : "input", run); styleInputs[k] = i;
      grid.append(el("label", { title: spec.help }, k), i);
    }
    grid.append(el("label", { class: "muted" }, "colours"), el("span"));
    for (const [r, help] of Object.entries(d.roles)) {
      const i = el("input", { value: d.themes[S.presTheme][r] || "", title: help });
      i.addEventListener("input", run); inputs[r] = i;
      grid.append(el("label", { title: help }, r), i);
    }
    run();
  };
  sel.onchange = load;
  body.append(presOptions(d, run), el("div", { class: "row" }, el("label", {}, "theme ", sel), el("label", {}, " preview on ", screen),
    d.can_edit ? el("button", { onclick: () => statRecord("presentation_theme", S.presTheme) }, "Save as record…") : "",
    d.can_edit ? el("button", { onclick: () => formModal("New theme", [["id", ""]], (v) => statRecord("presentation_theme", v.id.trim().toLowerCase())) }, "+ new theme") : ""),
  el("p", { class: "muted" }, "Each role is color tags ({bold}{red}, {#ff8800}, {c208}); layout sets headers, borders, bars and spacing. Edit them here to try them on any screen; a record keeps only what it changes from its base (roles and style)."),
  el("div", { class: "split" }, grid, out));
  load();
}
function presMessages(body, d) {
  const out = el("div");
  const text = el("textarea", { rows: 3, cols: 80 });
  let current = null;
  const run = () => presRender(out, { kind: "message", id: current, text: text.value });
  text.addEventListener("input", run);
  body.append(presOptions(d, run), el("table", {}, el("tr", {}, ...["id", "source", "text", ""].map((h) => el("th", {}, h))),
    ...Object.entries(d.messages).map(([id, m]) => el("tr", {}, el("td", {}, id), el("td", {}, el("span", { class: "chip" }, m.source)),
      el("td", { class: "muted" }, m.text), el("td", {}, el("button", { onclick: () => { current = id; text.value = m.text; run(); } }, "Try"),
        d.can_edit ? el("button", { onclick: () => statRecord("message_template", m.record) }, m.source === "studio" ? "Edit" : "Override") : "")))),
  el("h4", {}, "Try a message"), el("p", { class: "muted" }, "%{name} values are filled with samples; {@role} takes the theme's color."), text, out);
}
function presPrompt(body, d) {
  const tpl = el("input", { size: 90, value: S.presPrompt || d.prompt.presets.standard });
  const out = el("div");
  const run = () => { S.presPrompt = tpl.value; presRender(out, { kind: "prompt", template: tpl.value }); };
  tpl.addEventListener("input", run);
  body.append(presOptions(d, run), el("div", { class: "row" }, ...Object.entries(d.prompt.presets).map(([n, t]) => el("button", { onclick: () => { tpl.value = t; run(); } }, n))),
    tpl, out, el("p", { class: "muted" }, "Players set theirs with 'prompt custom <template>'. Sections %{?token}...%{/} show only when the token has something to show. Sample values stand in for a character."),
    compTable(Object.entries(d.prompt.tokens).map(([k, h]) => [`%{${k}}`, h]), ["token", "shows"]));
  run();
}
function presOutput(body, d) {
  const kind = el("select", {}, ...["sample", "command", "text", "theme"].map((k) => el("option", { value: k, selected: k === (S.presOutputKind || "sample") }, k)));
  const sample = el("select", { "aria-label": "Sample screen" }, ...(d.samples || []).map((x) => el("option", { value: x, selected: x === S.presSample }, x.replace("_", " "))));
  const input = el("textarea", { rows: 4, cols: 80 });
  input.value = S.presOutputText || "help newplayer";
  const out = el("div");
  const run = () => {
    S.presOutputText = input.value; S.presOutputKind = kind.value; S.presSample = sample.value;
    input.classList.toggle("hidden", kind.value === "sample" || kind.value === "theme");
    sample.classList.toggle("hidden", kind.value !== "sample");
    presRender(out, kind.value === "command" ? { kind: "command", command: input.value } : kind.value === "sample" ? { kind: "sample", screen: sample.value } : { kind: kind.value, text: input.value });
  };
  kind.onchange = run; sample.onchange = run; input.addEventListener("input", run);
  body.append(presOptions(d, run), el("div", { class: "row" }, el("label", {}, "show ", kind), sample),
    el("p", { class: "muted" }, "sample: the game's screens (character sheet, equipment, item, room, combat in every verbosity, HUD) with made-up values. command: a read-only screen (help ..., commands). text: any text with color tags. theme: every role."), input, out);
  run();
}

// -- Faction Warfare (1.0.0) -------------------------------------------------------------------------
// Monitoring (builders): wars in progress, objectives and their capture, factions, diplomacy,
// supplies, contribution, history, a read-only capture simulation, validation. Definitions are
// records, edited through the geography draft (review, publish, rollback in Drafts). Admin actions
// (end a war, set an objective, a relation or supplies, dissolve) are audited on the server.
const WF_VIEWS = [["overview", "Wars"], ["objectives", "Objectives"], ["factions", "Factions"], ["diplomacy", "Diplomacy"], ["logistics", "Logistics"],
  ["history", "History"], ["simulate", "Simulation"], ["definitions", "Definitions"], ["validation", "Validation"], ["audit", "Audit"]];
const WF_TYPES = ["war_faction_type", "war_faction", "war_diplomacy_state", "war_relation", "war_rule", "war_objective", "war_reward", "war_supply"];
async function viewWarfare() {
  const v = clear($("view"));
  S.wfView = S.wfView || "overview";
  v.append(el("div", { class: "toolbar", role: "tablist", "aria-label": "Warfare views" }, ...WF_VIEWS.map(([id, label]) =>
    el("button", { class: "tool" + (S.wfView === id ? " active" : ""), role: "tab", "aria-selected": String(S.wfView === id), onclick: () => { S.wfView = id; showTab("warfare"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/warfare/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Faction warfare is not enabled (add the \"warfare\" pack, or warfare records of your own)."));
  const fn = { overview: wfOverview, objectives: wfObjectives, factions: wfFactions, diplomacy: wfDiplomacy, logistics: wfLogistics,
    history: wfHistory, simulate: wfSimulate, definitions: wfDefinitions, validation: wfValidation, audit: wfAudit }[S.wfView];
  await fn(body, d);
}
function wfBar(frac, label) {
  const bar = el("div", { class: "bar", role: "progressbar", "aria-valuemin": "0", "aria-valuemax": "100", "aria-valuenow": String(Math.round((frac || 0) * 100)), title: label || "" }, el("div"));
  bar.firstChild.style.width = `${Math.round(Math.max(0, Math.min(1, frac || 0)) * 100)}%`;
  return bar;
}
async function wfAdmin(body, after) {
  try { await api("/api/warfare/admin", body); toast(`${body.action.replace(/_/g, " ")} done`); if (after) after(); } catch (e) { toast(e.message, "error"); }
}
async function wfOverview(body, d) {
  const o = await get("/api/warfare/overview");
  if (!o.enabled) return;
  const st = o.stats;
  body.append(el("div", { class: "summary-cards" }, ...[["Factions", st.factions], ["Wars", st.wars], ["Being fought", st.fighting], ["Objectives", st.objectives],
    ["NPC units", st.units], ["Proposals", st.proposals], ["Tick", st.last_tick_ms == null ? "-" : `${st.last_tick_ms} ms`]].map(([k, x]) => el("div", { class: "scard" }, el("div", { class: "kind" }, k), el("b", {}, String(x))))));
  if (!o.wars.length) body.append(UI.empty("No war is being fought. Wars are declared in the game ('war declare'); finished ones are under History."));
  const fname = Object.fromEntries(o.factions.map((f) => [f.id, f.name]));
  for (const w of o.wars) {
    const sec = el("section", { class: "card" });
    sec.append(el("h3", {}, `${w.name} `, el("span", { class: "chip" }, w.phase), " ", el("span", { class: "muted" }, w.id)));
    const total = Math.max(1, (w.score.attackers || 0) + (w.score.defenders || 0));
    for (const side of ["attackers", "defenders"]) {
      sec.append(el("div", { class: "row" }, el("b", {}, side), " ", (w[side] || []).map((x) => fname[x] || x).join(", "),
        el("span", { class: "muted" }, ` score ${w.score[side]} · territories ${w.captures[side] || 0}`)), wfBar((w.score[side] || 0) / total, `${side} share of the score`));
    }
    sec.append(el("p", { class: "muted" }, `zone: ${(w.territories || []).join(", ") || "-"} · objectives: ${w.objectives} · ends by ${new Date(w.ends_by * 1000).toISOString().slice(0, 16).replace("T", " ")} UTC`));
    sec.append(el("div", { class: "row" }, el("button", { onclick: () => wfWar(w.id) }, "Details"),
      d.can_edit ? el("button", { class: "danger", onclick: () => formModal(`End ${w.name}`, [["outcome", "cancelled"], ["winner", ""]],
        (x) => UI.confirm(`End ${w.name} as ${x.outcome}?`, "Rewards and consequences of the outcome apply; this can't be undone.").then((ok) => ok && wfAdmin({ action: "end_war", war: w.id, outcome: x.outcome, winner: x.winner }, () => showTab("warfare")))) }, "End…") : ""));
    body.append(sec);
  }
}
async function wfWar(id) {
  const w = await get("/api/warfare/war", { id });
  modal(el("h2", {}, w.name), el("p", { class: "muted" }, `${w.phase} · ${w.contributors} contributors · rewards paid: ${w.rewards_paid}${w.settled ? " · settled" : ""}`),
    el("h3", {}, "Objectives"), compTable(w.objectives.map((o) => [o.name, o.state, o.owner_name || "-", `${Math.round(o.progress * 100)}%`, o.max_durability ? `${o.durability}/${o.max_durability}` : ""]), ["objective", "state", "held by", "progress", "structure"]),
    el("h3", {}, "Contribution"), compTable(w.rankings.map((r, i) => [String(i + 1), r.name, r.side, String(Math.round(r.total * 10) / 10), Object.entries(r.by).map(([k, x]) => `${k} ${Math.round(x)}`).join(", ")]), ["#", "who", "side", "points", "by kind"]),
    el("h3", {}, "Log"), compTable(w.log.map((e) => [new Date(e.t * 1000).toISOString().slice(5, 16).replace("T", " "), e.event, Object.entries(e).filter(([k]) => !["t", "event"].includes(k)).map(([k, x]) => `${k}=${x}`).join(" ")])));
}
async function wfObjectives(body, d) {
  const o = await get("/api/warfare/overview");
  if (!o.enabled) return;
  const states = d.objective_states;
  const filter = el("select", { "aria-label": "objective state" }, el("option", { value: "" }, "every state"), ...states.map((x) => el("option", { value: x }, x)));
  const out = el("div");
  const draw = () => {
    const list = o.objectives.filter((x) => !filter.value || x.state === filter.value);
    clear(out).append(UI.table([
        { key: "name", label: "Objective" }, { key: "kind", label: "Kind" }, { key: "state", label: "State", render: (x) => el("span", { class: "chip" }, x.state) },
        { key: "owner_name", label: "Held by", render: (x) => x.owner_name || "-" },
        { key: "progress", label: "Capture", render: (x) => el("div", {}, wfBar(x.progress, `${Math.round(x.progress * 100)}% towards ${x.capturer || "-"}`), el("span", { class: "muted" }, x.progress ? `${Math.round(x.progress * 100)}% ${x.capturer || ""}` : "")) },
        { key: "durability", label: "Structure", render: (x) => x.max_durability ? el("div", {}, wfBar(x.durability / x.max_durability), el("span", { class: "muted" }, `${x.durability}/${x.max_durability}`)) : "" },
        { key: "room", label: "Room", render: (x) => el("button", { class: "link", onclick: () => { S.mapFocus = x.room; showTab("map"); } }, x.room) },
        { key: "blocked", label: "Why not", render: (x) => x.blocked || "" }
      ], { id: "wf-objectives", rows: list, empty: "No objectives.",
      actions: d.can_edit ? (x) => [{ label: "Set…", run: () => formModal(`Set ${x.name}`, [["owner", x.owner || "none"], ["state", x.state]],
        (val) => wfAdmin({ action: "objective", objective: x.id, owner: val.owner, state: val.state }, () => showTab("warfare"))) }] : null }));
  };
  filter.addEventListener("change", draw);
  body.append(el("div", { class: "toolbar" }, filter, el("button", { onclick: () => showTab("warfare") }, "Refresh")), out);
  draw();
}
async function wfFactions(body, d) {
  const o = await get("/api/warfare/overview");
  if (!o.enabled) return;
  body.append(UI.table([{ key: "name", label: "Faction" }, { key: "origin", label: "Origin" }, { key: "members", label: "Members" }, { key: "leader", label: "Leader", render: (f) => f.leader || "-" },
      { key: "territories", label: "Holds", render: (f) => f.territories.join(", ") }, { key: "wars", label: "Wars" }, { key: "treasury", label: "Treasury" },
      { key: "shortage", label: "Supplies", render: (f) => (f.shortage ? "short · " : "") + Object.entries(f.supplies || {}).map(([k, x]) => `${k} ${Math.floor(x)}`).join(", ") }],
    { id: "wf-factions", rows: o.factions, empty: "No factions.", onOpen: (f) => wfFaction(f.id, d), actions: (f) => [{ label: "Open", run: () => wfFaction(f.id, d) }] }));
}
async function wfFaction(id, d) {
  const f = await get("/api/warfare/faction", { id });
  const parts = [el("h2", {}, f.name), el("p", { class: "muted" }, `${f.origin} · ${f.members} members · leader ${f.leader || "none"} · treasury ${f.treasury}`)];
  parts.push(el("h3", {}, "Ranks"), compTable(f.ranks.map((r) => [r.name, String(r.level), r.permissions.join(" ")]), ["rank", "level", "permissions"]));
  parts.push(el("h3", {}, "Members"), compTable(f.member_list.map((m) => [m.name, m.rank, new Date(m.joined * 1000).toISOString().slice(0, 10)]), ["member", "rank", "joined"]));
  if (f.applications.length) parts.push(el("h3", {}, "Applications"), compTable(f.applications.map((a) => [a.name, a.message || ""])));
  parts.push(el("h3", {}, "Diplomacy"), compTable(f.diplomacy.map((x) => [x.name, x.state, x.relation, x.war || ""]), ["with", "state", "relation", "war"]));
  parts.push(el("h3", {}, "History"), compTable(f.history.map((h) => [new Date(h.t * 1000).toISOString().slice(0, 16).replace("T", " "), h.event, Object.entries(h).filter(([k]) => !["t", "event"].includes(k)).map(([k, x]) => `${k}=${x}`).join(" ")])));
  if (d.can_edit) parts.push(el("div", { class: "row" }, el("button", { class: "danger", onclick: () => UI.confirm(`Dissolve ${f.name}?`, "Its members leave, its territories are abandoned, its wars end in surrender.").then((ok) => ok && wfAdmin({ action: "dissolve", faction: f.id }, () => { closeModal(); showTab("warfare"); })) }, "Dissolve…")));
  modal(...parts);
}
async function wfDiplomacy(body, d) {
  const o = await get("/api/warfare/overview");
  if (!o.enabled) return;
  const fname = Object.fromEntries(o.factions.map((f) => [f.id, f.name]));
  body.append(el("h3", {}, "Relations (other than neutral)"), compTable(o.relations.map((r) => [fname[r.a] || r.a, fname[r.b] || r.b, r.state, r.relation]), ["faction", "and", "state", "territory relation"]));
  body.append(el("h3", {}, "Proposals"), o.proposals.length ? compTable(o.proposals.map((p) => [p.id, fname[p.from] || p.from, fname[p.to] || p.to, p.state, new Date(p.until * 1000).toISOString().slice(0, 16).replace("T", " ")]), ["id", "from", "to", "state", "lapses"]) : UI.empty("No proposals."));
  if (d.can_edit) body.append(el("div", { class: "row" }, el("button", { onclick: () => formModal("Set a relation", [["a", ""], ["b", ""], ["state", "neutral"]], (x) => wfAdmin({ action: "relation", a: x.a, b: x.b, state: x.state }, () => showTab("warfare"))) }, "Set a relation…")));
}
async function wfLogistics(body, d) {
  const o = await get("/api/warfare/overview");
  if (!o.enabled) return;
  const kinds = (d.live.war_supply || []).map((x) => x.id);
  body.append(compTable(o.factions.map((f) => [f.name, ...kinds.map((k) => String(Math.floor((f.supplies || {})[k] || 0))), f.shortage ? "short" : ""]), ["faction", ...kinds, ""]));
  if (d.can_edit) body.append(el("div", { class: "row" }, el("button", { onclick: () => formModal("Adjust supplies", [["faction", ""], ["supply", kinds[0] || ""], ["amount", "10"]], (x) => wfAdmin({ action: "supply", faction: x.faction, supply: x.supply, amount: x.amount }, () => showTab("warfare"))) }, "Adjust…")));
}
async function wfHistory(body) {
  const h = await get("/api/warfare/history");
  body.append(el("h3", {}, "Finished wars"), h.wars.length ? compTable(h.wars.map((w) => [new Date((w.ended || 0) * 1000).toISOString().slice(0, 10), w.name, w.outcome, w.winner || "-", `${Math.round(w.score.attackers)} : ${Math.round(w.score.defenders)}`, (w.top || []).map((t) => `${t.name} ${t.total}`).join(", ")]), ["ended", "war", "outcome", "winner", "score", "top"]) : UI.empty("No war has been fought yet."));
  const r = h.rankings || {};
  if (r.factions) body.append(el("h3", {}, "Factions"), compTable(r.factions.map((f) => [f.name, String(f.wins), String(f.losses), String(f.wars)]), ["faction", "won", "lost", "wars"]));
  if (r.players) body.append(el("h3", {}, "Fighters"), compTable(r.players.map((p) => [p.name || p.id, String(p.points), String(p.wars), String(p.wins)]), ["who", "points", "wars", "won"]));
}
async function wfSimulate(body, d) {
  const objs = d.live.war_objective || [];
  const sel = el("select", { "aria-label": "objective" }, ...objs.map((o) => el("option", { value: o.id }, o.name || o.id)));
  const fields = [["attackers", "3"], ["defenders", "1"], ["durability", ""], ["stability", ""]].map(([k, x]) => { const i = el("input", { "aria-label": k, value: x, placeholder: k }); i.dataset.k = k; return i; });
  const supplied = el("input", { type: "checkbox", checked: true, "aria-label": "supplied" });
  const out = el("div");
  const run = async () => {
    const q = { objective: sel.value, supplied: String(supplied.checked) };
    fields.forEach((i) => { if (i.value !== "") q[i.dataset.k] = i.value; });
    try {
      const r = await get("/api/warfare/simulate", q);
      clear(out).append(compTable([["rate per second", String(r.rate_per_second)], ["factor", String(r.factor)],
        ["time to capture", r.seconds_to_capture == null ? "never" : `${r.seconds_to_capture} s`], ["blocked", r.blocked.join("; ") || "-"]]));
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message)); }
  };
  body.append(el("p", { class: "muted" }, "How long a capture would take under this world's formulas. Nothing changes in the game."),
    el("div", { class: "toolbar" }, sel, ...fields, el("label", {}, supplied, " supplied"), el("button", { class: "primary", onclick: run }, "Simulate")), out);
  if (objs.length) run();
}
function wfDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: warfare definitions are admins'")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("war_policy", "default") }, "Policy…")));
  body.append(el("h3", {}, "Policy"), compTable(Object.entries(defs.policy || {}).map(([k, x]) => [k, typeof x === "object" && x ? JSON.stringify(x) : String(x)])));
  body.append(el("p", { class: "muted" }, `Pack hooks: ${Object.entries(defs.hooks || {}).map(([k, x]) => `${k}: ${x.length ? x.join(", ") : "-"}`).join(" · ")}`));
  for (const type of WF_TYPES) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "war_objective" }, el("summary", {}, `${type.replace(/^war_/, "").replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim(), d.templates[type])) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" }, el("td", {}, x.id), el("td", {}, x.name || ""),
      el("td", { class: "muted" }, wfDescribe(type, x)), el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("p", { class: "muted" }, `Rank permissions: ${d.permissions.join(", ")} · objective kinds: ${d.objective_kinds.join(", ")} · requirements: ${d.requirements.join(", ")} · contribution kinds: ${d.contributions.join(", ")} · reward types: ${d.reward_types.join(", ")} · consequences: ${d.consequences.join(", ")}`));
}
function wfDescribe(type, x) {
  switch (type) {
    case "war_objective": return [x.kind, x.room, x.territory && `in ${x.territory}`, (x.requires || []).join("+"), x.capture_seconds && `${x.capture_seconds}s`, x.durability && `structure ${x.durability}`, x.garrison && `garrison ${x.garrison.count}× ${x.garrison.proto}`].filter(Boolean).join(" · ");
    case "war_rule": return [x.preparation_hours != null && `prepare ${x.preparation_hours}h`, x.max_hours && `≤${x.max_hours}h`, x.victory && `victory ${JSON.stringify(x.victory)}`, (x.territories || []).length && `zone ${x.territories.join(", ")}`].filter(Boolean).join(" · ");
    case "war_faction": return [x.type, x.npc && "npc", x.open && "open", x.hq && `hq ${x.hq}`].filter(Boolean).join(" · ");
    case "war_diplomacy_state": return [x.relation, x.proposal ? "by agreement" : "declared", x.hours && `${x.hours}h → ${x.after}`].filter(Boolean).join(" · ");
    case "war_relation": return `${x.a} ↔ ${x.b}: ${x.state}`;
    case "war_reward": return (x.entries || []).map((e) => `${e.type}${e.amount ? ` ${e.amount}` : ""}${e.who ? ` (${e.who})` : ""}`).join(", ");
    case "war_supply": return [x.unit, Object.keys(x.items || {}).join(", "), x.generated && `from ${Object.keys(x.generated).join(", ")}`].filter(Boolean).join(" · ");
    default: return [x.player && "players found", x.max_members && `≤${x.max_members}`].filter(Boolean).join(" · ");
  }
}
async function wfValidation(body) {
  const r = await get("/api/warfare/validate");
  body.append(r.problems.length ? el("ul", {}, ...r.problems.map((p) => el("li", { class: p.level === "error" ? "error" : "warn" }, p.text))) : el("p", { class: "ok" }, "No problems."));
}
async function wfAudit(body) {
  let r;
  try { r = await get("/api/warfare/audit"); } catch (e) { body.append(el("p", { class: "muted" }, "The audit is for admins.")); return; }
  body.append(r.log.length ? compTable(r.log.map((e) => [new Date(e.t * 1000).toISOString().slice(0, 16).replace("T", " "), e.event, e.by, Object.entries(e).filter(([k]) => !["t", "event", "by"].includes(k)).map(([k, x]) => `${k}=${x}`).join(" ")]), ["when", "what", "by", ""]) : UI.empty("Nothing audited yet."));
}

// -- Construction (1.0.0) ------------------------------------------------------------------------------
// Definitions (builders): categories, blueprints (materials, stages, upgrade paths, functions, terrain,
// utilities), zones, utilities and workers, as records edited through the geography draft, with a
// preview of the rooms and exits a blueprint makes. Inspection: projects in progress, structures,
// their owners and permissions, validation. Admin actions (finish or cancel a project, remove,
// protect or re-own a structure, review room texts) are audited on the server. Rooms players built
// are the world's own rooms: they are on the map, marked when Overlays is on.
const CN_VIEWS = [["structures", "Structures"], ["projects", "Projects"], ["blueprints", "Blueprints"], ["definitions", "Definitions"],
  ["validation", "Validation"], ["audit", "Audit"]];
const CN_TYPES = ["construction_category", "construction_blueprint", "construction_zone", "construction_utility", "construction_worker"];
async function viewConstruction() {
  const v = clear($("view"));
  S.cnView = S.cnView || "structures";
  v.append(el("div", { class: "toolbar", role: "tablist", "aria-label": "Construction views" }, ...CN_VIEWS.map(([id, label]) =>
    el("button", { class: "tool" + (S.cnView === id ? " active" : ""), role: "tab", "aria-selected": String(S.cnView === id), onclick: () => { S.cnView = id; showTab("construction"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/construction/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Construction is not enabled (add the \"construction\" pack, or construction records of your own)."));
  const fn = { structures: cnStructures, projects: cnProjects, blueprints: cnBlueprints, definitions: cnDefinitions, validation: cnValidation, audit: cnAudit }[S.cnView];
  await fn(body, d);
}
async function cnAdmin(body, after) {
  try { await api("/api/construction/admin", body); toast(`${body.action.replace(/_/g, " ")} done`); if (after) after(); } catch (e) { toast(e.message, "error"); }
}
function cnWhen(t) { return t ? new Date(t * 1000).toISOString().slice(0, 16).replace("T", " ") : "-"; }
async function cnStructures(body, d) {
  const o = await get("/api/construction/overview");
  if (o.stats) body.append(el("p", { class: "muted" }, `${o.structures.length} structures · ${o.stats.rooms} rooms built by players · ${o.projects.length} projects in progress` +
    (o.hidden ? ` · ${o.hidden} more in areas you don't build in` : "") + (o.stats.last_tick_ms != null ? ` · last tick ${o.stats.last_tick_ms} ms` : "")));
  if (o.pending_texts && o.pending_texts.length) {
    body.append(el("h3", {}, "Room texts waiting for review"), el("table", {}, ...o.pending_texts.map((t) => el("tr", {}, el("td", {}, t.name), el("td", {}, `${t.what} of ${t.room}`), el("td", {}, t.text),
      el("td", {}, el("button", { onclick: () => cnAdmin({ action: "review", id: t.id, approve: true }, () => showTab("construction")) }, "Approve"), " ",
        el("button", { class: "danger", onclick: () => cnAdmin({ action: "review", id: t.id, approve: false }, () => showTab("construction")) }, "Reject"))))));
  }
  if (!o.structures.length) { body.append(UI.empty("Nothing has been built yet. Players plan projects in the game ('build plan <blueprint>').")); return; }
  const filter = el("input", { type: "search", placeholder: "Filter by name, owner, blueprint or place", "aria-label": "Filter structures" });
  const out = el("div");
  const draw = () => {
    const q = filter.value.trim().toLowerCase();
    const list = o.structures.filter((x) => !q || [x.name, x.owner_name, x.owner, x.blueprint, x.site, x.site_name, x.state].some((f) => String(f || "").toLowerCase().includes(q)));
    clear(out).append(el("table", {}, el("tr", {}, ...["id", "structure", "blueprint", "owner", "where", "state", "condition", ""].map((h) => el("th", {}, h))),
      ...list.map((x) => el("tr", {}, el("td", {}, x.id), el("td", {}, x.name), el("td", { class: "muted" }, `${x.blueprint} · ${x.kind}`), el("td", {}, x.owner_name || x.owner),
        el("td", { class: "muted" }, `${x.site_name || x.site}${x.rooms ? ` · ${x.rooms} rooms` : ""}${x.property ? ` · property ${x.property}` : ""}`),
        el("td", {}, `${x.state}${x.working ? "" : " (not working)"}${x.protected ? " · protected" : ""}${x.objective ? " · objective" : ""}`),
        el("td", {}, wfBar(x.max ? x.durability / x.max : 0, `${x.durability}/${x.max}`)),
        el("td", {}, el("button", { onclick: () => cnStructure(x.id, o) }, "Inspect"))))));
  };
  filter.oninput = draw;
  body.append(el("div", { class: "toolbar" }, filter, el("button", { onclick: () => showTab("construction") }, "Refresh")), out);
  draw();
}
async function cnStructure(id, o) {
  const st = await get("/api/construction/structure", { id });
  const v = st.view;
  const parts = [el("h3", {}, `${st.name} (${st.id})`),
    compTable([["blueprint", st.blueprint], ["kind", v.kind], ["state", v.state], ["owner", `${st.owner_name} (${st.owner})`],
      ["co-owners", (v.co_owners || []).join(", ") || "-"], ["property", st.property_name ? `${st.property_name} (${st.property})` : "-"],
      ["place", `${v.place || "-"}${v.zone ? ` · zone ${v.zone}` : ""}`], ["site", `${st.site}${st.dir ? ` · ${st.dir}` : ""}${st.target ? ` → ${st.target}` : ""}`],
      ["durability", `${st.durability}/${st.max} (${v.condition}%)`], ["quality", String(v.quality)], ["functions", `${(v.functions || []).join(", ") || "-"}${v.working ? "" : " (not working)"}`],
      ["locked", v.locked ? "yes" : "no"], ["objective", st.objective || "-"], ["built", cnWhen(st.built)],
      ["dismantling", st.dismantle_refusal ? `refused: ${st.dismantle_refusal}` : `would recover ${Object.entries(st.recoverable || {}).map(([k, n]) => `${n}× ${k}`).join(", ") || "nothing"}`]])];
  if (st.room_list.length) {
    parts.push(el("h3", {}, "Rooms and exits"), el("table", {}, ...st.room_list.map((r) => el("tr", {}, el("td", {}, el("button", { class: "ghost", onclick: () => { closeModal(); selectRoom(r.id); } }, r.id)), el("td", {}, r.name),
      el("td", { class: "muted" }, Object.entries(r.exits).map(([dir, to]) => `${dir} → ${to}`).join(" · ")), el("td", { class: "muted" }, (st.restricted || {})[r.id] ? `kept for ${st.restricted[r.id]}` : "")))));
  }
  parts.push(el("h3", {}, "Permissions"), st.property_name ? el("p", { class: "muted" }, `Part of ${st.property_name}: its access is the property's (see Property).`) :
    compTable(Object.entries(st.roles_text).map(([role, perms]) => [role, perms.join(", ") || "-"]), ["role", "may"]));
  const roles = Object.values(st.roles || {});
  if (roles.length) parts.push(el("p", {}, `Appointed: ${roles.map((r) => `${r.name} (${r.role})`).join(", ")}`));
  if (st.utilities.length) parts.push(el("h3", {}, "Utilities"), compTable(st.utilities.map((u) => [u.name, u.produced, u.consumed, `${u.stored}/${u.capacity} ${u.unit || ""}`]), ["utility", "makes", "uses", "stored"]));
  if ((st.history || []).length) parts.push(el("h3", {}, "History"), compTable(st.history.slice(-15).reverse().map((h) => [cnWhen(h.t), h.event, Object.entries(h).filter(([k]) => !["t", "event"].includes(k)).map(([k, x]) => `${k}=${x}`).join(" ")]), ["when", "what", ""]));
  if (o.can_edit) {
    const again = () => { closeModal(); showTab("construction"); };
    parts.push(el("div", { class: "row" },
      el("button", { onclick: () => cnAdmin({ action: "protect", structure: st.id, on: !st.protected }, again) }, st.protected ? "Unprotect" : "Protect"),
      el("button", { onclick: () => formModal("Set durability", [["value", String(st.durability)]], (x) => cnAdmin({ action: "durability", structure: st.id, value: x.value }, again)) }, "Durability…"),
      el("button", { onclick: () => formModal("Give to another owner", [["owner", st.owner]], (x) => cnAdmin({ action: "owner", structure: st.id, owner: x.owner }, again)) }, "Owner…"),
      el("button", { class: "danger", onclick: () => UI.confirm(`Remove ${st.name}?`, "Its rooms are removed (what is in them goes to its site). Nothing is recovered. This can't be undone.").then((ok) => ok && cnAdmin({ action: "remove", structure: st.id }, again)) }, "Remove…")));
  }
  modal(...parts);
}
async function cnProjects(body) {
  const o = await get("/api/construction/overview");
  if (!o.projects.length) { body.append(UI.empty("No project is under way.")); return; }
  body.append(el("table", {}, el("tr", {}, ...["id", "project", "kind", "for", "where", "stage", "progress", ""].map((h) => el("th", {}, h))),
    ...o.projects.map((p) => el("tr", {}, el("td", {}, p.id), el("td", {}, p.name), el("td", { class: "muted" }, `${p.kind} · ${p.blueprint}`), el("td", {}, `${p.owner_name} (by ${p.by})`),
      el("td", { class: "muted" }, p.site_name || p.site), el("td", {}, `${p.status}${p.stage_name ? ` · ${p.stage_name} (${p.stage_index + 1}/${p.stages})` : ""}${p.blocked ? ` · held up: ${p.blocked}` : ""}`),
      el("td", {}, wfBar(p.progress / 100, `${p.progress}%`)), el("td", {}, el("button", { onclick: () => cnProject(p.id, o) }, "Inspect"))))));
}
async function cnProject(id, o) {
  const p = await get("/api/construction/project", { id });
  const parts = [el("h3", {}, `${p.name} (${p.id})`),
    compTable([["blueprint", p.blueprint], ["kind", p.kind], ["status", p.status + (p.blocked ? ` · held up: ${p.blocked}` : "")], ["for", `${p.owner_name} (${p.owner})`], ["planned by", p.by.name],
      ["site", `${p.site_name || p.site}${p.dir ? ` · ${p.dir}` : ""}`], ["progress", `${p.progress}%`], ["estimated completion", p.eta == null ? "-" : `${p.eta} s`],
      ["spent", Object.entries(p.spent || {}).map(([c, n]) => `${n} ${c}`).join(", ") || "-"], ["public work", p.public ? "yes" : "no"]]),
    el("h3", {}, "Stages"), compTable(p.stage_list.map((s, i) => [`${i + 1}. ${s.name}`, s.done ? "done" : (i === p.stage_index ? "now" : ""),
      Object.entries(s.materials || {}).map(([k, n]) => `${(s.delivered || {})[k] || 0}/${n} ${k}`).join(", ") || "-", s.cost ? `${s.paid || 0}/${s.cost.amount}` : "-",
      s.work ? `${Math.round((s.worked || 0) * 10) / 10}/${s.work}` : "-", s.seconds ? `${s.seconds} s` : "-"]), ["stage", "", "materials", "money", "work", "time"])];
  const contrib = Object.values(p.contributions || {});
  if (contrib.length) parts.push(el("h3", {}, "Contributions"), compTable(contrib.map((c) => [c.name, Object.entries(c.materials || {}).map(([k, n]) => `${n}× ${k}`).join(", ") || "-", String(c.money || 0), String(Math.round((c.work || 0) * 10) / 10)]), ["who", "materials", "money", "work"]));
  if ((p.workers || []).length) parts.push(el("p", {}, `Workers: ${p.workers.map((w) => `${w.name} (${w.rate}/h)`).join(", ")}`));
  const allowed = Object.values(p.contributors || {});
  if (allowed.length) parts.push(el("p", { class: "muted" }, `May contribute: ${allowed.join(", ")}`));
  if (o.can_edit && ["planned", "active"].includes(p.status)) {
    const again = () => { closeModal(); showTab("construction"); };
    parts.push(el("div", { class: "row" },
      el("button", { onclick: () => UI.confirm(`Finish ${p.name} now?`, "Its remaining stages are completed without their materials, money or work.").then((ok) => ok && cnAdmin({ action: "complete", project: p.id }, again)) }, "Complete…"),
      el("button", { class: "danger", onclick: () => UI.confirm(`Cancel ${p.name}?`, "What its unfinished stage holds goes back to those who gave it.").then((ok) => ok && cnAdmin({ action: "cancel", project: p.id }, again)) }, "Cancel…")));
  }
  modal(...parts);
}
async function cnBlueprints(body, d) {
  const defs = d.draft || d.live;
  const list = defs.construction_blueprint || [];
  if (!list.length) { body.append(UI.empty("No blueprints are defined. Add one under Definitions.")); return; }
  const sel = el("select", { "aria-label": "Blueprint" }, ...list.map((b) => el("option", { value: b.id }, `${b.name || b.id} (${b.kind || "building"})`)));
  if (S.cnBlueprint && list.some((b) => b.id === S.cnBlueprint)) sel.value = S.cnBlueprint;
  const out = el("div");
  const run = async () => {
    S.cnBlueprint = sel.value;
    const b = list.find((x) => x.id === sel.value);
    try {
      const r = await get("/api/construction/preview", { blueprint: sel.value, draft: d.draft ? 1 : null });
      const rows = [["kind", r.kind], ["category", b.category || "-"], ["stages", String(r.stages)],
        ["materials", Object.entries(r.materials).map(([k, m]) => `${m.count}× ${m.name}${m.exists ? "" : " (no such prototype!)"}`).join(", ") || "-"],
        ["money", String(r.money)], ["work", String(r.work)], ["time", `${r.seconds} s`], ["durability", String(b.durability)],
        ["functions", Object.keys(b.functions || {}).join(", ") || "-"],
        ["utilities", b.utilities ? ["produces", "consumes", "stores"].filter((k) => b.utilities[k]).map((k) => `${k} ${Object.entries(b.utilities[k]).map(([u, n]) => `${n} ${u}`).join(", ")}`).join(" · ") : "-"],
        ["terrain", b.site ? JSON.stringify(b.site) : "anywhere its zone allows"], ["ownership", b.ownership ? JSON.stringify(b.ownership) : "anyone, anywhere its zone allows"],
        ["upgrade path", cnPath(r.upgrade_path) || "-"]];
      clear(out).append(compTable(rows));
      if (r.rooms.length) out.append(el("h3", {}, "Rooms and exits it makes"), cnPlan(r), compTable(r.rooms.map((x) => [x.key === r.entrance ? `${x.key} (entrance)` : x.key, x.name, x.coords ? x.coords.join(", ") : "-",
        Object.entries(x.exits).map(([dir, to]) => `${dir} → ${to}`).join(" · ") || "-", [x.function, x.restricted && `kept for ${x.restricted}`].filter(Boolean).join(" · ")]), ["room", "name", "offset", "exits", ""]));
      if (d.can_edit) out.append(el("div", { class: "row" }, el("button", { onclick: () => statRecord("construction_blueprint", b.id) }, "Edit this blueprint…")));
    } catch (e) { clear(out).append(el("p", { class: "error" }, e.message)); }
  };
  sel.onchange = run;
  body.append(el("p", { class: "muted" }, "What a blueprint costs in all and the rooms and exits it would make. Nothing changes in the game."), el("div", { class: "toolbar" }, sel), out);
  await run();
}
function cnPath(list) { return (list || []).map((u) => `${u.name}${u.then && u.then.length ? ` → ${cnPath(u.then)}` : ""}`).join(" | "); }
// A small plan of one floor of a blueprint (the entrance's level): rooms as boxes, exits as lines.
function cnPlan(r) {
  const rooms = r.rooms.filter((x) => x.coords && x.coords[2] === 0);
  if (!rooms.length) return el("span");
  const xs = rooms.map((x) => x.coords[0]), ys = rooms.map((x) => x.coords[1]);
  const minX = Math.min(...xs), maxY = Math.max(...ys), cell = 56, box = 36;
  const w = (Math.max(...xs) - minX + 1) * cell, h = (maxY - Math.min(...ys) + 1) * cell;
  const at = (c) => [(c[0] - minX) * cell + cell / 2, (maxY - c[1]) * cell + cell / 2];
  const svg = el("svg:svg", { class: "cn-plan", width: w, height: h, viewBox: `0 0 ${w} ${h}`, role: "img", "aria-label": `Plan of ${r.name}: ${rooms.map((x) => x.name).join(", ")}` });
  const byKey = Object.fromEntries(r.rooms.map((x) => [x.key, x]));
  for (const room of rooms) for (const to of Object.values(room.exits)) {
    const other = byKey[to];
    if (!other || !other.coords || other.coords[2] !== 0) continue;
    const [x1, y1] = at(room.coords), [x2, y2] = at(other.coords);
    svg.append(el("svg:line", { x1, y1, x2, y2 }));
  }
  for (const room of rooms) {
    const [x, y] = at(room.coords);
    svg.append(el("svg:rect", { class: room.key === r.entrance ? "entrance" : "", x: x - box / 2, y: y - box / 2, width: box, height: box, rx: 3 }), el("svg:text", { x, y: y + 3, "text-anchor": "middle" }, room.key.slice(0, 6)));
  }
  return svg;
}
function cnDefinitions(body, d) {
  const defs = d.draft || d.live;
  body.append(el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : " · read-only: construction definitions are admins'")));
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("construction_policy", "default") }, "Policy…")));
  body.append(el("h3", {}, "Policy"), compTable(Object.entries(defs.policy || {}).map(([k, x]) => [k, typeof x === "object" && x ? JSON.stringify(x) : String(x)])));
  body.append(el("p", { class: "muted" }, `Pack hooks: ${Object.entries(defs.hooks || {}).map(([k, x]) => `${k}: ${x.length ? x.join(", ") : "-"}`).join(" · ")}`));
  for (const type of CN_TYPES) {
    const list = defs[type] || [];
    const det = el("details", { open: type === "construction_blueprint" }, el("summary", {}, `${type.replace(/^construction_/, "").replace(/_/g, " ")} (${list.length})`));
    if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim(), d.templates[type])) }, "+ new"));
    det.append(el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" }, el("td", {}, x.id), el("td", {}, x.name || ""),
      el("td", { class: "muted" }, cnDescribe(type, x)), el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))));
    body.append(det);
  }
  body.append(el("p", { class: "muted" }, `Kinds: ${d.kinds.join(", ")} · functions: ${d.functions.join(", ")} · roles: ${d.roles.join(", ")} · permissions: ${d.permissions.join(", ")} · owners: ${d.owner_kinds.join(", ")} · built on: ${d.places.join(", ")}`));
}
function cnDescribe(type, x) {
  switch (type) {
    case "construction_blueprint": return [x.kind, x.category, (x.stages || []).length ? `${x.stages.length} stages` : Object.entries(x.materials || {}).map(([k, n]) => `${n}× ${k}`).join(", "),
      (x.rooms || []).length && `${x.rooms.length} rooms`, x.durability && `durability ${x.durability}`, Object.keys(x.functions || {}).join("+"), (x.upgrades || []).length && `→ ${x.upgrades.join(", ")}`, x.warfare && "military"].filter(Boolean).join(" · ");
    case "construction_zone": return [(x.rooms || []).join(", "), (x.areas || []).length && `areas ${x.areas.join(", ")}`, x.room_flag && `flag ${x.room_flag}`, (x.categories || []).length && `for ${x.categories.join(", ")}`,
      x.wilderness && "private building", x.public && "public works", x.barriers && "barriers", x.links && "links"].filter(Boolean).join(" · ");
    case "construction_worker": return [x.kind, x.rate && `${x.rate} work/h`, x.wage && `${x.wage.amount}/h`, x.item].filter(Boolean).join(" · ");
    case "construction_utility": return x.unit || "";
    default: return [x.military && "military", x.max_per_owner && `≤${x.max_per_owner} an owner`].filter(Boolean).join(" · ");
  }
}
async function cnValidation(body) {
  const r = await get("/api/construction/validate");
  body.append(r.problems.length ? el("ul", {}, ...r.problems.map((p) => el("li", { class: p.level === "error" ? "error" : "warn" }, p.text))) : el("p", { class: "ok" }, "No problems."));
}
async function cnAudit(body) {
  let r;
  try { r = await get("/api/construction/audit"); } catch (e) { body.append(el("p", { class: "muted" }, "The audit is for admins.")); return; }
  body.append(r.log.length ? compTable(r.log.map((e) => [cnWhen(e.t), e.event, e.by, Object.entries(e).filter(([k]) => !["t", "event", "by"].includes(k)).map(([k, x]) => `${k}=${typeof x === "object" ? JSON.stringify(x) : x}`).join(" ")]), ["when", "what", "by", ""]) : UI.empty("Nothing audited yet."));
}

// ---------------------------------------------------------------- achievements and rankings
const AC_VIEWS = [["overview", "Overview"], ["achievements", "Achievements"], ["titles", "Titles"], ["records", "Records"], ["leaderboards", "Leaderboards"],
  ["players", "Players"], ["hall", "Hall of fame"], ["validation", "Validation"], ["audit", "Audit"]];
async function viewAchievements() {
  const v = clear($("view"));
  S.acView = S.acView || "overview";
  v.append(el("div", { class: "toolbar", role: "tablist", "aria-label": "Achievements views" }, ...AC_VIEWS.map(([id, label]) =>
    el("button", { class: "tool" + (S.acView === id ? " active" : ""), role: "tab", "aria-selected": String(S.acView === id), onclick: () => { S.acView = id; showTab("achievements"); } }, label))));
  const body = el("div"); v.append(body);
  const d = await get("/api/achievements/defs");
  if (!d.enabled) body.append(el("p", { class: "warn" }, "Achievements are not enabled (add the \"achievements\" pack, or records of your own: an achievement, a title, a record or a leaderboard)."));
  const fn = { overview: acOverview, achievements: acAchievements, titles: acTitles, records: acRecords, leaderboards: acBoards, players: acPlayers, hall: acHall,
    validation: acValidation, audit: acAudit }[S.acView];
  await fn(body, d);
}
async function acAdmin(body, after) {
  try { await api("/api/achievements/admin", body); toast(`${body.action.replace(/_/g, " ")} done`); if (after) after(); } catch (e) { toast(e.message, "error"); }
}
function acNote(d, type) {
  return el("p", { class: "muted" }, `definitions version ${d.live.version}` +
    (d.draft ? " · showing the geography draft (publish or discard it in Drafts → Geography draft)" : " · live (edits start a geography draft)") +
    (d.can_edit ? "" : ` · read-only: ${type} are admins'`));
}
function acProblems(body, d) {
  const defs = d.draft || d.live;
  const problems = [...(defs.problems || []), ...((d.draft && d.draft.new_problems) || []).map((p) => `draft: ${p}`)];
  if (problems.length) body.append(el("ul", {}, ...problems.map((p) => el("li", { class: "error" }, p))));
}
function acCriterion(c) {
  const q = [c.min != null && `≥ ${c.min}`, c.period && c.period !== "lifetime" && c.period, c.kind, c.region && `in ${c.region}`].filter(Boolean).join(" ");
  if (c.record) return `record ${c.record} ${q}`.trim();
  if (c.stat) return `stat ${c.stat} ${q || "≥ 1"} (${c.kind || "natural"})`;
  if (c.achievements) return `achievements ${c.achievements.join(", ")}`;
  if (c.points != null) return `${c.points} points`;
  if (c.requires) return `condition ${JSON.stringify(c.requires)}`;
  if (c.hook) return `hook ${c.hook}`;
  if (c.title) return `title ${c.title}`;
  if (c.faction_rank != null) return `faction rank ${c.faction_rank}${c.faction ? ` in ${c.faction}` : ""}`;
  return JSON.stringify(c);
}
function acRewards(r) {
  if (!r) return "";
  return Object.entries(r).map(([k, x]) => `${k}: ${Array.isArray(x) ? x.map((i) => (typeof i === "object" ? `${i.count > 1 ? `${i.count}× ` : ""}${i.item}` : i)).join(", ") : Object.entries(x).map(([a, n]) => `${n} ${a}`).join(", ")}`).join(" · ");
}
function acTypeTable(body, d, type, describe, open) {
  const defs = d.draft || d.live;
  const list = defs[type] || [];
  const det = el("details", { open: !!open }, el("summary", {}, `${type.replace(/_/g, " ")} (${list.length})`));
  if (d.can_edit) det.append(el("button", { onclick: () => formModal(`New ${type.replace(/_/g, " ")}`, [["id", ""]], (val) => statRecord(type, val.id.trim(), d.templates[type])) }, "+ new"));
  det.append(list.length ? el("table", {}, ...list.map((x) => el("tr", { title: x.description || "" }, el("td", {}, x.id), el("td", {}, x.name || ""),
    el("td", { class: "muted" }, describe(x)), el("td", {}, d.can_edit ? el("button", { onclick: () => statRecord(type, x.id) }, "Edit") : "")))) : UI.empty("None defined."));
  body.append(det);
}
async function acOverview(body, d) {
  const o = await get("/api/achievements/overview");
  if (!o.enabled) return;
  const st = o.stats;
  body.append(el("p", { class: "muted" }, `${st.achievements} achievements · ${st.titles} titles · ${st.records} records · ${st.leaderboards} leaderboards · ${st.subjects} characters, accounts and factions on record` +
    ` · ${st.events} engine events heard` + (st.last_tick_ms != null ? ` · last tick ${st.last_tick_ms} ms` : "")));
  // seasons
  body.append(el("h3", {}, "Season"));
  const seasons = ((d.draft || d.live).ranking_season || []);
  if (o.season) {
    body.append(el("p", {}, `${o.season.name} (${o.season.key}) since ${cnWhen(o.season.started)}${o.season.ends ? `, until ${cnWhen(o.season.ends)}` : ""} `,
      o.can_edit ? el("button", { class: "danger", onclick: () => confirm(`End ${o.season.name}? Its boards' best go to the hall of fame, and seasonal records start again.`) && acAdmin({ action: "season_end" }, () => showTab("achievements")) }, "End the season") : ""));
  } else {
    body.append(el("p", { class: "muted" }, "No season is running. Seasonal records, achievements and boards wait for one."));
    if (o.can_edit) {
      const sel = el("select", { "aria-label": "Season to start" }, ...seasons.map((x) => el("option", { value: x.id }, `${x.name || x.id}${x.starts ? ` (${x.starts} to ${x.ends || "…"})` : ""}`)), el("option", { value: "" }, "one of your own naming…"));
      body.append(el("div", { class: "toolbar" }, sel, el("button", { onclick: () => {
        if (sel.value) return acAdmin({ action: "season_start", season: sel.value }, () => showTab("achievements"));
        formModal("Start a season", [["name", ""]], (val) => api("/api/achievements/admin", { action: "season_start", season: val.name }).then(() => showTab("achievements")), { submit: "Start" });
      } }, "Start a season")));
    }
  }
  if (o.seasons.length) {
    body.append(el("details", {}, el("summary", {}, `Seasons so far (${o.seasons.length})`), compTable(o.seasons.map((x) => [x.name, x.key, cnWhen(x.started), x.ended ? cnWhen(x.ended) : "running",
      Object.entries(x.standings || {}).map(([b, top]) => `${b}: ${top.map(([n, v]) => `${n} (${v})`).join(", ")}`).join(" · ")]), ["season", "key", "started", "ended", "standings"])));
  }
  acTypeTable(body, d, "ranking_season", (x) => [x.starts && `from ${x.starts}`, x.ends && `to ${x.ends}`, !x.starts && "started by staff"].filter(Boolean).join(" · "));
  // review
  body.append(el("h3", {}, "Awaiting review"));
  if (!o.can_edit) body.append(el("p", { class: "muted" }, "Approvals are admins'."));
  else if (!o.pending.length) body.append(UI.empty("Nothing awaits review."));
  else {
    body.append(el("table", {}, el("tr", {}, ...["id", "who", "achievement", "since", ""].map((h) => el("th", {}, h))), ...o.pending.map((x) => el("tr", {}, el("td", {}, x.id), el("td", {}, x.name),
      el("td", {}, x.achievement_name || x.achievement), el("td", { class: "muted" }, cnWhen(x.t)),
      el("td", {}, el("button", { onclick: () => formModal(`Approve ${x.achievement_name || x.achievement} for ${x.name}`, [["note", ""]], (val) => api("/api/achievements/admin", { action: "approve", id: x.id, note: val.note }).then(() => showTab("achievements")), { submit: "Approve" }) }, "Approve"), " ",
        el("button", { class: "danger", onclick: () => formModal(`Deny ${x.achievement_name || x.achievement} for ${x.name}`, [["note", ""]], (val) => api("/api/achievements/admin", { action: "deny", id: x.id, note: val.note }).then(() => showTab("achievements")), { submit: "Deny" }) }, "Deny"))))));
  }
  // policy
  const defs = d.draft || d.live;
  acProblems(body, d);
  if (d.can_edit) body.append(el("div", { class: "toolbar" }, el("button", { onclick: () => statRecord("achievement_policy", "default") }, "Policy…"),
    el("button", { onclick: () => acAdmin({ action: "tick" }, () => showTab("achievements")) }, "Run a tick"),
    el("button", { onclick: () => confirm("Rebuild every record's leaderboard from what is on file?") && acAdmin({ action: "rebuild" }, () => showTab("achievements")) }, "Rebuild the boards")));
  body.append(el("details", {}, el("summary", {}, "Policy"), compTable(Object.entries(defs.policy || {}).map(([k, x]) => [k, typeof x === "object" && x ? JSON.stringify(x) : String(x)])),
    el("p", { class: "muted" }, `Pack hooks: ${Object.entries(defs.hooks || {}).map(([k, x]) => `${k}: ${x.length ? x.join(", ") : "-"}`).join(" · ")}`)));
}
async function acAchievements(body, d) {
  const o = d.enabled ? await get("/api/achievements/overview") : { earned: {}, firsts: {} };
  body.append(acNote(d, "achievement definitions"));
  acProblems(body, d);
  acTypeTable(body, d, "achievement_category", (x) => x.description || "");
  acTypeTable(body, d, "achievement", (x) => [x.category, x.points ? `${x.points} pts` : null, (x.criteria || []).map(acCriterion).join(x.any ? " OR " : " AND ") || (x.manual ? "given by staff" : ""),
    acRewards(x.rewards) && `gives ${acRewards(x.rewards)}`, (x.requires || []).length && `after ${x.requires.join(", ")}`,
    ["hidden", "secret", "unique", "first", "review", "manual", "hall"].filter((k) => x[k]).join(", "), x.scope === "account" && "account-wide", x.season && `seasonal (${x.season})`,
    x.repeatable && `repeatable${x.repeatable.max ? ` ×${x.repeatable.max}` : ""}`, `${(o.earned || {})[x.id] || 0} hold it`, (o.firsts || {})[x.id] && `first: ${o.firsts[x.id].name}`].filter(Boolean).join(" · "), true);
  body.append(el("p", { class: "muted" }, `Criteria: ${d.criteria.join(", ")} · rewards: ${d.reward_keys.join(", ")}. Rewards are paid once for each time an achievement is earned.`));
}
function acTitles(body, d) {
  body.append(acNote(d, "title definitions"));
  acProblems(body, d);
  acTypeTable(body, d, "title", (x) => [`“${x.position === "prefix" ? `${x.text || x.name} Name` : x.position === "standalone" ? `Name, ${x.text || x.name}` : `Name ${x.text || x.name}`}”`, x.kind, x.rarity,
    (x.requires || []).length && `asks ${x.requires.map(acCriterion).join(" AND ")}`, ["auto", "lapse", "exclusive", "transferable", "permanent", "staff"].filter((k) => x[k]).join(", "),
    x.duration && `lasts ${Math.round(x.duration / 3600)} h`, x.scope === "account" && "account-wide", (x.effects || []).length ? `EFFECTS: ${x.effects.map((m) => `${m.stat} ${m.op || "add"} ${m.value}`).join(", ")}` : "no effects"].filter(Boolean).join(" · "), true);
  body.append(el("p", { class: "muted" }, `Kinds: ${d.title_kinds.join(", ")} · positions: ${d.title_positions.join(", ")}. A title changes no statistic unless it lists effects.`));
}
function acRecords(body, d) {
  body.append(acNote(d, "record definitions"));
  acProblems(body, d);
  acTypeTable(body, d, "record_category", (x) => x.description || "");
  acTypeTable(body, d, "record_stat", (x) => [x.category, x.source ? `source ${x.source}` : (x.track || []).map((t) => `on ${t.event}`).join(", ") || "scripts and staff only", x.aggregate !== "sum" && x.aggregate, x.unit,
    x.regional && "by region", x.faction && "for factions too", x.visibility !== "public" && x.visibility, x.cooldown && `once per ${x.cooldown}s`, x.max_per_hour && `≤${x.max_per_hour}/h`].filter(Boolean).join(" · "), true);
  body.append(el("details", {}, el("summary", {}, `Built-in sources (${Object.keys(d.sources).length})`), compTable(Object.entries(d.sources).map(([id, x]) => [id, x.text, x.events.join(", ")]), ["source", "counts", "engine events"])));
}
async function acBoards(body, d) {
  body.append(acNote(d, "leaderboard definitions"));
  acProblems(body, d);
  acTypeTable(body, d, "leaderboard", (x) => [x.category, Object.entries(x.source || {}).map(([k, v]) => `${k} ${v}`).join(" "), x.subject !== "character" && `ranks ${x.subject}s`, x.period !== "lifetime" && x.period,
    x.region && `in ${x.region}`, x.sort === "asc" && "lowest first", x.minimum != null && `min ${x.minimum}`, x.min_participants && `needs ${x.min_participants}`, `ties ${x.ties}`,
    x.hall && "followed by the hall", x.include_staff && "staff included", x.visibility === "staff" && "staff only"].filter(Boolean).join(" · "));
  if (!d.enabled) return;
  const o = await get("/api/achievements/overview");
  body.append(el("h3", {}, "Standings"));
  const out = el("div");
  const sel = el("select", { "aria-label": "Leaderboard" }, ...o.boards.map((b) => el("option", { value: b.id }, `${b.name} (${b.total})`)));
  let page = 1;
  const draw = async () => {
    if (!sel.value) { clear(out).append(UI.empty("No leaderboards are defined.")); return; }
    const p = await get("/api/achievements/board", { id: sel.value, page });
    clear(out).append(el("p", { class: "muted" }, `${p.period}${p.key && p.key !== "l" ? ` (${p.key})` : ""} · ${p.total} ranked · page ${p.page} of ${p.pages}` + (p.open ? "" : ` · not shown to players yet: needs ${p.min_participants}`)),
      p.rows.length ? compTable(p.rows.map((r) => [r.rank, r.name, r.value, r.subject, cnWhen(r.t)]), ["rank", "name", "score", "subject", "reached"]) : UI.empty("Nobody is ranked."),
      el("div", { class: "toolbar" }, el("button", { disabled: p.page <= 1, onclick: () => { page = p.page - 1; draw(); } }, "‹ Previous"), el("button", { disabled: p.page >= p.pages, onclick: () => { page = p.page + 1; draw(); } }, "Next ›")),
      p.previous && p.previous.top.length ? el("p", { class: "muted" }, `Last period (${p.previous.key}): ${p.previous.top.map(([n, v2]) => `${n} (${v2})`).join(", ")}`) : "");
  };
  if (S.acBoard && o.boards.some((b) => b.id === S.acBoard)) sel.value = S.acBoard;
  sel.onchange = () => { S.acBoard = sel.value; page = 1; draw(); };
  body.append(el("div", { class: "toolbar" }, sel, el("button", { onclick: draw }, "Refresh")), out);
  await draw();
}
async function acPlayers(body, d) {
  if (!d.can_edit) { body.append(el("p", { class: "muted" }, "Players' achievements, titles and records are admins' to see and change.")); return; }
  const name = el("input", { type: "search", placeholder: "Character name", "aria-label": "Character name", value: S.acPlayer || "" });
  const out = el("div");
  const defs = d.live;
  const show = async () => {
    S.acPlayer = name.value.trim();
    if (!S.acPlayer) { clear(out).append(UI.empty("Look up a character to see what is on record, give or take an achievement or a title, or set a record.")); return; }
    let s;
    try { s = await get("/api/achievements/subject", { name: S.acPlayer }); } catch (e) { clear(out).append(el("p", { class: "error" }, e.message)); return; }
    const act = (b) => acAdmin({ name: s.name, ...b }, show);
    const pick = (title, list, go) => { const sel2 = el("select", { "aria-label": title }, ...list.map((x) => el("option", { value: x.id }, `${x.name || x.id} (${x.id})`))); const note = el("input", { placeholder: "note (audited)", "aria-label": "note" });
      modal(el("h2", {}, title), el("div", { class: "fields" }, sel2, note), el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Cancel"), el("button", { class: "primary", onclick: () => { closeModal(); go(sel2.value, note.value); } }, "Confirm"))); };
    clear(out).append(el("h3", {}, `${s.name} `, el("span", { class: "muted" }, `${s.id} · account ${s.account || "-"} · ${s.points} points${s.online ? " · online" : ""}${s.excluded ? " · excluded from rankings (staff or test)" : ""}${s.private ? " · hides their standings" : ""}${s.gone ? " · remembered in the hall" : ""}`)),
      el("div", { class: "toolbar" },
        el("button", { onclick: () => pick("Give an achievement", defs.achievement, (id, note) => act({ action: "grant", achievement: id, note })) }, "Give an achievement…"),
        el("button", { onclick: () => pick("Give a title", defs.title, (id, note) => act({ action: "title_grant", title: id, note })) }, "Give a title…"),
        el("button", { onclick: () => formModal(`Set a record of ${s.name}`, [["record", ""], ["value", "0"]], (val) => api("/api/achievements/admin", { action: "record", name: s.name, record: val.record, value: val.value }).then(show), { submit: "Set" }) }, "Set a record…"),
        el("button", { onclick: () => formModal(`Write ${s.name} into the hall of fame`, [["text", ""]], (val) => api("/api/achievements/admin", { action: "hall_add", name: s.name, text: val.text }).then(show), { submit: "Write" }) }, "Hall of fame…"),
        el("button", { class: "danger", onclick: () => confirm(`Record ${s.name}'s legacy? They leave every leaderboard and nothing more is recorded for them.`) && act({ action: "legacy" }) }, "Legacy…")),
      el("h4", {}, `Achievements (${s.achievements.length})`),
      s.achievements.length ? el("table", {}, ...s.achievements.map((a) => el("tr", {}, el("td", {}, a.name), el("td", { class: "muted" }, `${a.scope}${a.n > 1 ? ` · ×${a.n}` : ""} · ${cnWhen(a.last || a.t)}${a.by ? ` · by ${a.by}` : ""}${a.note ? ` · ${a.note}` : ""}${(a.paid || 0) < a.n ? " · rewards waiting" : ""}`),
        el("td", {}, el("button", { class: "danger", onclick: () => confirm(`Take ${a.name} from ${s.name}? What it paid is not taken back.`) && act({ action: "revoke", achievement: a.id }) }, "Revoke"))))) : UI.empty("None."),
      el("h4", {}, `Titles (${s.titles.length})`),
      s.titles.length ? el("table", {}, ...s.titles.map((t) => el("tr", {}, el("td", {}, `${t.name}${s.title === t.id ? " (worn)" : ""}`), el("td", { class: "muted" }, `from ${t.from}${t.until ? ` · until ${cnWhen(t.until)}` : ""}`),
        el("td", {}, el("button", { class: "danger", onclick: () => act({ action: "title_revoke", title: t.id }) }, "Revoke"), " ", el("button", { class: "danger", title: "Also a permanent title", onclick: () => confirm("Take it back even if it is permanent?") && act({ action: "title_revoke", title: t.id, force: true }) }, "Force"))))) : UI.empty("None."),
      el("h4", {}, `Rewards owed (${s.owed.length})`),
      s.owed.length ? el("table", {}, ...s.owed.map((r) => el("tr", {}, el("td", {}, r.op), el("td", { class: r.state === "failed" ? "error" : "muted" }, `${r.kind} · ${r.state} · ${r.tries} tries${r.error ? ` · ${r.error}` : ""}${r.want ? ` · ${r.got || 0}/${r.want}` : ""}${r.next ? ` · next ${cnWhen(r.next)}` : ""}`),
        el("td", {}, el("button", { onclick: () => act({ action: "retry", op: r.op }) }, "Retry"))))) : UI.empty("Nothing owed: every reward was given."),
      el("h4", {}, "Records"), compTable(s.records.filter((r) => r.lifetime).map((r) => [r.name, r.lifetime, r.weekly, r.monthly, r.season]), ["record", "lifetime", "week", "month", "season"]),
      el("h4", {}, "Audit"), s.audit.length ? compTable(s.audit.map((e) => [cnWhen(e.t), e.event, e.by, Object.entries(e).filter(([k]) => !["t", "event", "by", "subject"].includes(k)).map(([k, x]) => `${k}=${x}`).join(" ")]), ["when", "what", "by", ""]) : UI.empty("Nothing audited for them."));
  };
  name.addEventListener("keydown", (ev) => { if (ev.key === "Enter") show(); });
  body.append(el("div", { class: "toolbar" }, name, el("button", { onclick: show }, "Look up")), out);
  await show();
}
async function acHall(body, d) {
  if (!d.enabled) return;
  const o = await get("/api/achievements/overview");
  if (!o.hall.length) { body.append(UI.empty("The hall stands empty. World-firsts, unique feats, board leaders, season standings, legacies and what staff write down appear here.")); return; }
  body.append(el("table", {}, el("tr", {}, ...["when", "kind", "who", "what", ""].map((h) => el("th", {}, h))), ...o.hall.map((h) => el("tr", {}, el("td", { class: "muted" }, cnWhen(h.t)), el("td", {}, h.kind),
    el("td", {}, `${h.name}${h.title ? ` (${h.title})` : ""}`), el("td", {}, `${h.text}${h.value != null ? ` (${h.value})` : ""}${h.until ? ` · until ${cnWhen(h.until)}` : ""}${h.note ? ` · ${h.note}` : ""}`),
    el("td", {}, o.can_edit ? el("button", { class: "danger", onclick: () => confirm("Remove this entry from the hall?") && acAdmin({ action: "hall_remove", id: h.id }, () => showTab("achievements")) }, "Remove") : "")))));
}
async function acValidation(body) {
  const r = await get("/api/achievements/validate");
  body.append(r.problems.length ? el("ul", {}, ...r.problems.map((p) => el("li", { class: p.level === "error" ? "error" : p.level === "warning" ? "warn" : "muted" }, p.text))) : el("p", { class: "ok" }, "No problems."));
}
async function acAudit(body) {
  let r;
  try { r = await get("/api/achievements/audit"); } catch (e) { body.append(el("p", { class: "muted" }, "The audit is for admins.")); return; }
  body.append(r.log.length ? compTable(r.log.map((e) => [cnWhen(e.t), e.event, e.by, Object.entries(e).filter(([k]) => !["t", "event", "by"].includes(k)).map(([k, x]) => `${k}=${typeof x === "object" ? JSON.stringify(x) : x}`).join(" ")]), ["when", "what", "by", ""]) : UI.empty("Nothing audited yet."));
}

// -- Updates & Deployment (admin) --------------------------------------------
async function viewDeployment() {
  const v = clear($("view"));
  if (!S.me || !S.me.admin) {
    v.append(el("p", { class: "muted" }, "Updates & Deployment is restricted to administrators."));
    return;
  }
  let st, hist;
  try {
    [st, hist] = await Promise.all([get("/api/deployment/status"), get("/api/deployment/history", { limit: 15 })]);
  } catch (e) {
    v.append(el("p", { class: "error" }, e.message));
    return;
  }

  // Long work (GitHub, downloads, extraction, hashing, tests) runs in a
  // background operation: follow its progress, allow cancelling it.
  const opBox = el("div", { class: "deploy-op", "aria-live": "polite" });
  const draw = S.deployDraw = (S.deployDraw || 0) + 1;
  const follow = async (op) => {
    const cancelBtn = el("button", { class: "danger", onclick: async () => {
      try { await api("/api/deployment/operation/cancel", { id: op.id }); } catch (e) { toast(e.message, "error"); }
    } }, "Cancel operation");
    for (;;) {
      clear(opBox).append(el("p", {}, `${op.kind} ${op.id}: ${op.state}${op.progress ? ` — ${op.progress}` : ""}`), cancelBtn);
      if (!["queued", "running"].includes(op.state)) break;
      await new Promise((r) => setTimeout(r, 1000));
      if (S.tab !== "deployment" || S.deployDraw !== draw) return; // left the view, or it was redrawn (that one follows)
      try { op = await get("/api/deployment/operation", { id: op.id }); } catch (e) { toast(e.message, "error"); return; }
    }
    toast(`${op.kind}: ${op.state}${op.error ? ` (${op.error})` : ""}`, op.state === "done" ? undefined : "error");
    await viewDeployment();
  };
  const run = async (path, payload = {}) => {
    try {
      const r = await api(path, payload);
      if (r && r.operation) return follow(r.operation);
      toast(r && r.state ? `Deployment ${r.id || ""}: ${r.state}` : "Deployment action completed.");
      await viewDeployment();
    } catch (e) {
      toast(e.message, "error");
    }
  };

  const localInput = el("input", { placeholder: "file or folder in the inbox", "aria-label": "Local release", style: "width:16em" });
  const refInput = el("input", { placeholder: "tag, branch or commit (optional)", "aria-label": "GitHub ref" });
  const shaInput = el("input", { placeholder: "expected archive SHA-256 (optional)", "aria-label": "Expected SHA-256", style: "width:16em" });
  const delayInput = el("input", { type: "number", value: "60", min: "0", style: "width:5em", "aria-label": "Delay seconds" });
  const approveBox = el("input", { type: "checkbox", "aria-label": "Approve migration" });
  const pinsBox = el("input", { type: "checkbox", "aria-label": "Approve content pin changes" });
  const skipTests = el("input", { type: "checkbox", "aria-label": "Skip the automated tests" });
  const exceptionInput = el("input", { placeholder: "reason tests may be skipped (recorded)", "aria-label": "Test exception reason", style: "width:16em" });
  // Approval is bound to the exact validated tree (its digest).
  const approval = st.validation && st.validation.ok ? st.validation.digest : undefined;
  const applyPayload = () => ({ approve_migration: approveBox.checked, approve_content_pins: pinsBox.checked, approval });
  const validatePayload = () => skipTests.checked ? { run_tests: false, test_exception: exceptionInput.value.trim() } : {};

  v.append(
    el("div", { class: "toolbar" },
      localInput,
      el("button", { onclick: () => run("/api/deployment/import", { source: localInput.value.trim() }) }, "Import Local Release")),
    el("div", { class: "toolbar" },
      refInput, shaInput,
      el("button", { onclick: () => run("/api/deployment/check", refInput.value ? { ref: refInput.value.trim() } : {}) }, "Check GitHub"),
      el("button", { onclick: () => run("/api/deployment/fetch", Object.assign(refInput.value ? { ref: refInput.value.trim() } : {}, shaInput.value ? { expected_sha256: shaInput.value.trim() } : {})) }, "Stage Update"),
      el("button", { onclick: () => run("/api/deployment/validate", validatePayload()) }, "Validate Staged"),
      el("label", { class: "muted" }, skipTests, " Skip tests"), exceptionInput),
    el("div", { class: "toolbar" },
      el("button", { class: "primary", disabled: !approval, title: approval ? `approves ${approval.slice(0, 12)}` : "validate the staged release first", onclick: () => confirm(`Activate the staged release (${(approval || "").slice(0, 12)})?`) && run("/api/deployment/apply", applyPayload()) }, "Apply"),
      el("button", { disabled: !approval, onclick: () => confirm(`Hotboot into the staged release (${(approval || "").slice(0, 12)}) via copyover?`) && run("/api/deployment/hotboot", applyPayload()) }, "Hotboot"),
      delayInput,
      el("button", { disabled: !approval, onclick: () => run("/api/deployment/schedule", Object.assign(applyPayload(), { delay: Number(delayInput.value || 60) })) }, "Schedule"),
      el("button", { onclick: () => run("/api/deployment/cancel") }, "Cancel"),
      el("button", { class: "danger", onclick: () => confirm("Roll back to the last known good release? Refused if it can't run on the current data schema.") && run("/api/deployment/rollback") }, "Rollback"),
      el("label", { class: "muted" }, approveBox, " Approve migration"),
      el("label", { class: "muted" }, pinsBox, " Approve content pin changes")),
    opBox,
    el("h3", {}, "Engine & Repository"),
    compTable([
      ["Enabled", String(st.enabled)],
      ["Current version", `${st.current_version} (schema ${st.current_schema})`],
      ["Current release", st.current_release || "(unmanaged root)"],
      ["Repository", `${st.repository || "(unset)"} · ${st.branch || "main"} (${st.channel || "stable"})`],
      ["Connected players", String(st.connected_players)],
      ["Copyover", st.copyover_available ? "Available" : "Unavailable (restart required)"],
      ["Deployment lock", st.locked ? "Locked (in progress)" : "Idle"],
      ["Activation", st.activation_mode || "-"],
      ["Pointer", st.pointer && st.pointer.state ? `${st.pointer.state} (current ${st.pointer.current || "-"}, previous ${st.pointer.previous || "-"})` : "-"],
      ["Health", st.health ? `${st.health.state}${st.health.failed ? ` — ${st.health.failed}` : ""}` : "-"],
      ["Failed attempts", `${st.failed_attempts || 0} / ${st.max_attempts}`],
      ["Last known good", st.last_known_good ? `${st.last_known_good.release_id} (v${st.last_known_good.version})` : "-"],
      ["Previous release", st.previous_release || "-"],
      ["Recent backups", st.backups && st.backups.length ? st.backups.slice(0, 3).join(", ") : "None"]
    ], ["Field", "Value"])
  );

  // Recovery and safety: what an administrator needs to decide anything.
  if (st.intervention) {
    v.append(el("div", { class: "error", role: "alert" },
      `Administrator intervention required: ${st.intervention.reason || "see the supervisor status"}` +
      (st.intervention.backup ? ` (pre-deployment backup: ${st.intervention.backup})` : "")));
  }
  const iso = st.isolation || {};
  const hb = st.heartbeat;
  const wd = st.watchdog;
  const bv = st.backup_verification;
  const sn = st.snapshot;
  const tx = st.content_transaction;
  const mig = st.migration;
  const digests = st.content_digests && st.content_digests.packs;
  v.append(
    el("h3", {}, "Transactions & Recovery"),
    compTable([
      ["Deployment transaction", st.journal ? `${st.journal.id} ${st.journal.state} → ${(st.journal.target || {}).release_id || "-"}` : "none in flight"],
      ["Migration", mig ? `${mig.id} ${mig.state} → ${mig.release_id} (schema ${mig.from_schema} → ${mig.to_schema})` : "none"],
      ["Content transaction", tx ? `${tx.id} ${tx.state} (${tx.mode}: ${(tx.packs || []).join(", ") || "-"})${tx.held ? " — held for an administrator" : ""}` : "none open"],
      ["Active content digests", digests ? Object.entries(digests).map(([k, d]) => `${k} ${(d || "-").slice(0, 12)}`).join(", ") : "computing"],
      ["Backup verification", bv ? `${bv.name}: ${bv.verified ? "verified" : "NOT verified"} (${bv.files} files, fsck errors ${bv.fsck_errors})` : "-"],
      ["Validation snapshot", sn ? `${sn.ok ? "consistent" : "INCONSISTENT"} — ${sn.files} files, ${sn.source}` : "-"],
      ["Candidate isolation", `${iso.level || "-"} (policy ${iso.policy || "-"})${(iso.limitations || []).length ? ": " + iso.limitations.join("; ") : ""}`],
      ["Heartbeat", hb ? `pid ${hb.pid}, boot ${hb.boot_id}, ${hb.release_id || "-"}, ${hb.age}s old, loop delay ${hb.lag}s` : "none"],
      ["Watchdog", wd ? `${wd.phase || "-"}${wd.last_kill ? ` — last kill: ${wd.last_kill.why}` : ""}` : "no supervisor"],
      ["Pending recovery", (st.pending_recovery || []).length ? st.pending_recovery.join("; ") : "none"],
      ["Consistency", st.consistency && !st.consistency.ok ? st.consistency.notes.join("; ") : "running code and content match"]
    ], ["Field", "Value"])
  );

  if (st.last_check) {
    v.append(
      el("h3", {}, "Available Update"),
      compTable([
        ["Available", `${st.last_check.name || "-"} (${st.last_check.update_available ? "update available" : "up to date"})`],
        ["Latest commit", st.last_check.commit || "-"],
        ["Release notes", (st.last_check.notes || "-").slice(0, 500)]
      ], ["Field", "Value"])
    );
  }

  if (st.staged) {
    const cls = st.staged.classification || {};
    v.append(
      el("h3", {}, `Staged Release: ${st.staged.release_id}`),
      compTable([
        ["Version / Schema", `${st.staged.version || "-"} / schema ${st.staged.schema || "-"}`],
        ["Classification", `${cls.category || "-"} (${(cls.reasons || []).join("; ")})`],
        ["Affected systems", (cls.affected_systems || []).join(", ") || "-"],
        ["Changed files", String(cls.file_count || 0)]
      ], ["Field", "Value"])
    );
    try {
      const d = await get("/api/deployment/diff");
      const files = [...(d.added || []).map((f) => `+ ${f}`), ...(d.modified || []).map((f) => `~ ${f}`), ...(d.removed || []).map((f) => `- ${f}`)];
      if (files.length) v.append(el("pre", { class: "code" }, files.slice(0, 50).join("\n")));
    } catch (_) { /* ignore */ }
  }

  if (st.validation) {
    v.append(
      el("h3", {}, `Validation: ${st.validation.ok ? "PASSED" : "FAILED"}`),
      compTable((st.validation.checks || []).map((c) => [c.ok ? "OK" : "FAIL", c.name, c.detail]), ["Status", "Check", "Detail"])
    );
  }

  if ((st.failed_attempts || 0) > 0) {
    v.append(el("div", { class: "toolbar" }, el("button", { onclick: () => confirm("Reset the failed-attempt counter?") && run("/api/deployment/reset_attempts") }, "Reset failed attempts")));
  }

  if (st.operations && st.operations.length) {
    v.append(el("h3", {}, "Background Operations"),
      compTable(st.operations.map((o) => [o.id, o.kind, o.state, o.by || "-", o.progress || o.error || ""]), ["ID", "Kind", "State", "By", "Progress"]));
    const live = st.operations.find((o) => ["queued", "running"].includes(o.state));
    if (live) follow(live);
  }

  if (st.scheduled) {
    v.append(el("h3", {}, "Pending Scheduled Deployment"),
      el("p", {}, `Release ${st.scheduled.release_id} scheduled by ${st.scheduled.scheduled_by} in ${st.scheduled.remaining}s (${st.scheduled.execute_at}).`));
  }

  if (st.journal) {
    v.append(el("h3", {}, `Active Deployment Progress (${st.journal.state})`),
      compTable((st.journal.steps || []).map((s) => [s.at, s.state, s.detail || ""]), ["Time", "State", "Detail"]));
  }

  v.append(
    el("h3", {}, `Previous Releases (${(st.releases || []).length})`),
    st.releases && st.releases.length
      ? el("ul", {}, ...st.releases.map((r) => el("li", {}, r, r === st.current_release ? " (active)" : "")))
      : UI.empty("No staged/activated releases yet."),
    el("h3", {}, "Deployment History"),
    hist.history && hist.history.length
      ? compTable(hist.history.map((h) => [h.id, h.target && h.target.release_id || "-", h.category || "-", h.state, h.by || "-", (h.started_at || "").slice(0, 19)]),
        ["ID", "Release", "Category", "State", "By", "Started"])
      : UI.empty("No deployment history recorded yet.")
  );
}
