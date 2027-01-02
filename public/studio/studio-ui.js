// YamiMUD Studio components (1.0.0): the shared building blocks of every
// editor: preferences, sections, data tables, structured field editors,
// entity pickers, dialogs, menus, notifications, keyboard shortcuts.
// No frameworks and no third-party code. Like the rest of the Studio,
// everything is built as nodes and text, never as HTML, so names and
// descriptions written by builders cannot inject markup. Nothing here
// decides what a builder may do: every change still goes to the server's
// validated API, which checks permissions and values as before.
"use strict";

(function () {
  const g = globalThis;
  const SVG = "http://www.w3.org/2000/svg";

  function el(tag, attrs, ...kids) {
    const e = tag.startsWith("svg:") ? document.createElementNS(SVG, tag.slice(4)) : document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (v === undefined || v === null || v === false) continue;
      if (k.startsWith("on") && typeof v === "function") e.addEventListener(k.slice(2), v);
      else if (k === "class") e.setAttribute("class", v);
      // the CSP refuses inline style attributes; the CSSOM is allowed
      else if (k === "style") { if (e.style) e.style.cssText = String(v); }
      else if (k === "value" && "value" in e) e.value = v;
      else e.setAttribute(k, v === true ? "" : String(v));
    }
    for (const kid of kids.flat()) if (kid !== null && kid !== undefined && kid !== false) e.append(kid instanceof g.Node ? kid : String(kid));
    return e;
  }
  function clear(node) { while (node.firstChild) node.removeChild(node.firstChild); return node; }
  const byId = (id) => document.getElementById(id);
  const hasClass = (node, c) => (` ${node.getAttribute("class") || ""} `).includes(` ${c} `);
  function setClass(node, c, on) {
    const list = (node.getAttribute("class") || "").split(/\s+/).filter((x) => x && x !== c);
    if (on) list.push(c);
    node.setAttribute("class", list.join(" "));
  }

  // ------------------------------------------------------------ preferences
  // Kept in the browser only (layout, theme, favourites, recent editors).
  const PREF_KEY = "yamimud.studio.prefs";
  const DEFAULTS = { theme: "yamimud", scale: 1, nav: "open", explorer: true, inspector: true, activity: false,
                     navW: 216, explorerW: 248, inspectorW: 360, activityH: 180, favorites: [], recent: [], groups: {},
                     sections: {}, tables: {}, map: { labels: true, overlays: false, legend: true, grid: true } };
  let prefCache = null;
  const prefs = {
    all() {
      if (prefCache) return prefCache;
      let stored = {};
      try { stored = JSON.parse(g.localStorage.getItem(PREF_KEY) || "{}") || {}; } catch (e) { stored = {}; }
      prefCache = Object.assign(JSON.parse(JSON.stringify(DEFAULTS)), stored);
      return prefCache;
    },
    get(k) { return prefs.all()[k]; },
    set(k, v) {
      prefs.all()[k] = v;
      try { g.localStorage.setItem(PREF_KEY, JSON.stringify(prefCache)); } catch (e) { /* private mode: in memory only */ }
      return v;
    },
    reset() { prefCache = null; try { g.localStorage.removeItem(PREF_KEY); } catch (e) { /* ignore */ } }
  };

  // ------------------------------------------------------------ notifications
  const log = [];
  const listeners = [];
  function notify(msg, level = "info", detail) {
    const entry = { at: new Date(), level, msg: String(msg), detail };
    log.push(entry); while (log.length > 300) log.shift();
    for (const f of listeners) { try { f(entry); } catch (e) { /* a panel failing must not stop others */ } }
    const stack = byId("toast");
    if (!stack) return entry;
    const t = el("div", { class: `toast ${level === "error" ? "error" : level}`, role: level === "error" ? "alert" : "status" }, String(msg));
    stack.append(t);
    while (stack.children && stack.children.length > 4) stack.removeChild(stack.firstChild);
    setTimeout(() => t.remove(), level === "error" ? 7000 : 2600);
    return entry;
  }

  // ------------------------------------------------------------ dialogs
  let lastFocus = null;
  function openModal(content, opts = {}) {
    const m = byId("modal"), body = clear(byId("modal-body"));
    body.setAttribute("class", `card${opts.narrow ? " narrow" : ""}${opts.cls ? " " + opts.cls : ""}`);
    if (opts.label) m.setAttribute("aria-label", opts.label);
    body.append(...[].concat(content));
    lastFocus = document.activeElement || null;
    setClass(m, "hidden", false);
    const first = body.querySelector && body.querySelector("input, select, textarea, button");
    if (first && first.focus) first.focus();
    return body;
  }
  function closeModal() {
    setClass(byId("modal"), "hidden", true);
    if (lastFocus && lastFocus.focus) { try { lastFocus.focus(); } catch (e) { /* gone */ } }
  }
  // A confirmation for anything destructive or published: resolves true or
  // false. `details` may be nodes (a summary of what will happen).
  function confirmDialog(title, message, opts = {}) {
    return new Promise((resolve) => {
      const done = (v) => { closeModal(); resolve(v); };
      const yes = el("button", { class: opts.danger ? "danger" : "primary", onclick: () => done(true), "data-role": "confirm" }, opts.confirm || "Confirm");
      openModal([el("h2", {}, title), message ? el("p", {}, message) : "", ...(opts.details ? [].concat(opts.details) : []),
        el("div", { class: "actions" }, el("button", { onclick: () => done(false), "data-role": "cancel" }, opts.cancel || "Cancel"), yes)],
      { narrow: !opts.wide, label: title });
      if (yes.focus) yes.focus();
    });
  }

  // ------------------------------------------------------------ menus
  function menu(items, x, y) {
    closeMenu();
    const m = el("div", { class: "menu", role: "menu", id: "ctx-menu" });
    for (const it of items) {
      if (it === "-") { m.append(el("hr")); continue; }
      m.append(el("button", { role: "menuitem", class: it.danger ? "error" : "", disabled: it.disabled,
        onclick: () => { closeMenu(); it.run(); } }, it.label));
    }
    if (m.style) { m.style.left = `${Math.max(0, Math.min(x, (g.innerWidth || 1200) - 200))}px`; m.style.top = `${Math.max(0, y)}px`; }
    document.body.append(m);
    setTimeout(() => document.addEventListener("click", closeMenu, { once: true }), 0);
    return m;
  }
  function closeMenu() { const m = byId("ctx-menu"); if (m && m.parentNode) m.parentNode.removeChild(m); }

  // ------------------------------------------------------------ small pieces
  const spinner = (text) => el("div", { class: "loading", role: "status" }, el("span", { class: "spinner", "aria-hidden": "true" }), text || "Loading…");
  function empty(text, action) {
    return el("div", { class: "empty" }, el("div", {}, text), action ? el("div", { class: "act" }, el("button", { class: "primary", onclick: action.run }, action.label)) : "");
  }
  function status(text, level) { return el("span", { class: `status ${level || ""}` }, text); }

  // A collapsible section; its open state is remembered per id.
  function section(title, body, opts = {}) {
    const open = opts.id && prefs.get("sections")[opts.id] !== undefined ? prefs.get("sections")[opts.id] : opts.open !== false;
    const d = el("details", { class: "section", open: open ? true : null, "data-section": opts.id || title });
    const sum = el("summary", {}, el("span", {}, title), opts.count !== undefined ? el("span", { class: "chip count" }, String(opts.count)) : "");
    d.append(sum, el("div", { class: "sec-b" }, ...[].concat(body)));
    if (opts.id) d.addEventListener("toggle", () => { const s = prefs.get("sections"); s[opts.id] = !!d.open; prefs.set("sections", s); });
    return d;
  }
  // Turns an inspector built with <h3> headings into collapsible sections
  // (every inspector gets the same layout without being rewritten).
  function sectionize(box, scope) {
    const kids = [...(box.children || [])];
    const out = [];
    let cur = null;
    for (const k of kids) {
      if (k.tagName && k.tagName.toLowerCase() === "h3") { cur = { title: k.textContent.trim(), nodes: [] }; out.push(cur); continue; }
      if (k.tagName && k.tagName.toLowerCase() === "details" && hasClass(k, "section")) { out.push({ node: k }); cur = null; continue; }
      if (cur) cur.nodes.push(k); else out.push({ node: k });
    }
    clear(box);
    for (const part of out) {
      if (part.node) box.append(part.node);
      else box.append(section(part.title, part.nodes, { id: scope ? `${scope}:${part.title}` : null }));
    }
    return box;
  }

  // ------------------------------------------------------------ data tables
  // columns: [{ key, label, render(row), sort(row) (value), num, hidden, width }]
  // opts: { id (remembers columns and page size), rows, rowKey, onOpen(row),
  //         actions(row) -> [{label, run, danger}], bulk -> [{label, run(rows), danger}],
  //         filters -> [{ key, label, options:[[value,label]], test(row, value) }],
  //         status(row) -> [text, level], empty: "text", emptyAction: {label, run}, pageSize }
  // Filtering and sorting run over the rows in memory; only one page is
  // built as nodes, so thousands of rows stay quick.
  function table(columns, opts = {}) {
    const saved = (opts.id && prefs.get("tables")[opts.id]) || {};
    const st = { q: "", sort: saved.sort || null, asc: saved.asc !== false, page: 0, size: saved.size || opts.pageSize || 50,
                 hidden: new Set(saved.hidden || columns.filter((c) => c.hidden).map((c) => c.key)), filters: {}, sel: new Set() };
    let rows = opts.rows || [];
    const keyOf = opts.rowKey || ((r) => r.id);
    const root = el("div", { class: "dt", "data-table": opts.id || "" });
    const search = el("input", { type: "search", placeholder: opts.searchPlaceholder || "Search", "aria-label": "Search the table" });
    const bar = el("div", { class: "dt-bar" }, search);
    const bulkBar = el("div", { class: "dt-bulk hidden", role: "region", "aria-label": "Selected rows" });
    const scroll = el("div", { class: "dt-scroll" });
    const foot = el("div", { class: "dt-foot" });
    const remember = () => {
      if (!opts.id) return;
      const t = prefs.get("tables"); t[opts.id] = { sort: st.sort, asc: st.asc, size: st.size, hidden: [...st.hidden] }; prefs.set("tables", t);
    };
    for (const f of opts.filters || []) {
      const s = el("select", { "aria-label": f.label, onchange: () => { st.filters[f.key] = s.value; st.page = 0; draw(); } },
        el("option", { value: "" }, `${f.label}: all`), ...f.options.map(([v, l]) => el("option", { value: v }, l)));
      bar.append(s);
    }
    bar.append(el("span", { class: "spacer" }));
    bar.append(el("button", { class: "ghost", title: "Choose columns", "aria-label": "Choose columns", onclick: (ev) => {
      const r = ev.target.getBoundingClientRect ? ev.target.getBoundingClientRect() : { left: 0, bottom: 0 };
      menu(columns.map((c) => ({ label: `${st.hidden.has(c.key) ? "☐" : "☑"} ${c.label}`, run: () => { st.hidden.has(c.key) ? st.hidden.delete(c.key) : st.hidden.add(c.key); remember(); draw(); } })), r.left, r.bottom);
    } }, "Columns ▾"));
    search.addEventListener("input", () => { st.q = search.value.trim().toLowerCase(); st.page = 0; draw(); });
    root.append(bar, bulkBar, scroll, foot);

    const text = (c, r) => { const v = c.sort ? c.sort(r) : r[c.key]; return v === undefined || v === null ? "" : v; };
    function visible() {
      let list = rows;
      if (st.q) list = list.filter((r) => columns.some((c) => String(text(c, r)).toLowerCase().includes(st.q)));
      for (const f of opts.filters || []) {
        const v = st.filters[f.key];
        if (v) list = list.filter((r) => (f.test ? f.test(r, v) : String(r[f.key]) === v));
      }
      if (st.sort) {
        const c = columns.find((x) => x.key === st.sort);
        if (c) {
          list = list.slice().sort((a, b) => {
            const x = text(c, a), y = text(c, b);
            const cmp = typeof x === "number" && typeof y === "number" ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true });
            return st.asc ? cmp : -cmp;
          });
        }
      }
      return list;
    }
    function draw() {
      const shown = columns.filter((c) => !st.hidden.has(c.key));
      const list = visible();
      const pages = Math.max(1, Math.ceil(list.length / st.size));
      st.page = Math.min(st.page, pages - 1);
      const slice = list.slice(st.page * st.size, (st.page + 1) * st.size);
      clear(scroll);
      if (!rows.length || !list.length) {
        scroll.append(empty(rows.length ? "Nothing matches the search or filters." : (opts.empty || "Nothing here yet."), rows.length ? null : opts.emptyAction));
      } else {
        const t = el("table", { role: "grid" });
        const head = el("tr");
        if (opts.bulk) {
          const all = el("input", { type: "checkbox", "aria-label": "Select all rows on this page", onchange: () => { for (const r of slice) all.checked ? st.sel.add(keyOf(r)) : st.sel.delete(keyOf(r)); draw(); } });
          all.checked = slice.length > 0 && slice.every((r) => st.sel.has(keyOf(r)));
          head.append(el("th", { class: "sel" }, all));
        }
        for (const c of shown) {
          const th = el("th", { class: `${c.num ? "num " : ""}${c.nosort ? "" : "sortable"}${st.sort === c.key ? " sorted" + (st.asc ? " asc" : "") : ""}`, scope: "col",
            "aria-sort": st.sort === c.key ? (st.asc ? "ascending" : "descending") : "none", tabindex: c.nosort ? null : "0" }, c.label);
          if (!c.nosort) {
            const sortBy = () => { if (st.sort === c.key) st.asc = !st.asc; else { st.sort = c.key; st.asc = true; } remember(); draw(); };
            th.addEventListener("click", sortBy);
            th.addEventListener("keydown", (ev) => { if (ev.key === "Enter" || ev.key === " ") { ev.preventDefault(); sortBy(); } });
          }
          head.append(th);
        }
        if (opts.status) head.append(el("th", {}, "Status"));
        if (opts.actions) head.append(el("th", { class: "sr-only" }, "Actions"));
        const thead = el("thead", {}, head), tbody = el("tbody");
        for (const r of slice) {
          const k = keyOf(r);
          const tr = el("tr", { class: `${st.sel.has(k) ? "selected " : ""}${opts.onOpen ? "clickable" : ""}`, "data-key": k });
          if (opts.bulk) {
            const cb = el("input", { type: "checkbox", "aria-label": `Select ${k}`, onclick: (ev) => ev.stopPropagation && ev.stopPropagation(),
              onchange: () => { cb.checked ? st.sel.add(k) : st.sel.delete(k); draw(); } });
            cb.checked = st.sel.has(k);
            tr.append(el("td", { class: "sel" }, cb));
          }
          for (const c of shown) {
            const v = c.render ? c.render(r) : r[c.key];
            tr.append(el("td", { class: c.num ? "num" : "" }, v === undefined || v === null ? "" : v));
          }
          if (opts.status) { const s = opts.status(r); tr.append(el("td", {}, s ? status(s[0], s[1]) : "")); }
          if (opts.actions) {
            const acts = opts.actions(r) || [];
            tr.append(el("td", {}, ...acts.map((a) => el("button", { class: a.danger ? "danger" : "ghost", onclick: (ev) => { if (ev.stopPropagation) ev.stopPropagation(); a.run(r); } }, a.label))));
          }
          if (opts.onOpen) {
            tr.addEventListener("click", () => opts.onOpen(r));
            tr.addEventListener("contextmenu", (ev) => {
              if (!opts.actions) return;
              ev.preventDefault();
              menu((opts.actions(r) || []).map((a) => ({ label: a.label, run: () => a.run(r), danger: a.danger })), ev.clientX, ev.clientY);
            });
          }
          tbody.append(tr);
        }
        t.append(thead, tbody);
        scroll.append(t);
      }
      clear(foot).append(
        el("span", {}, `${list.length}${list.length !== rows.length ? ` of ${rows.length}` : ""} ${list.length === 1 ? "row" : "rows"}`),
        el("span", { class: "spacer" }),
        el("label", {}, "Per page ", (() => {
          const s = el("select", { "aria-label": "Rows per page", onchange: () => { st.size = Number(s.value); st.page = 0; remember(); draw(); } },
            ...[25, 50, 100, 250].map((n) => el("option", { value: String(n), selected: n === st.size ? true : null }, String(n))));
          return s;
        })()),
        el("button", { class: "ghost", disabled: st.page === 0 ? true : null, "aria-label": "Previous page", onclick: () => { st.page--; draw(); } }, "‹"),
        el("span", {}, `${st.page + 1} / ${pages}`),
        el("button", { class: "ghost", disabled: st.page >= pages - 1 ? true : null, "aria-label": "Next page", onclick: () => { st.page++; draw(); } }, "›"));
      clear(bulkBar);
      const picked = rows.filter((r) => st.sel.has(keyOf(r)));
      setClass(bulkBar, "hidden", !picked.length);
      if (picked.length) {
        bulkBar.append(el("strong", {}, `${picked.length} selected`),
          ...(opts.bulk || []).map((b) => el("button", { class: b.danger ? "danger" : "", onclick: async () => { await b.run(picked); st.sel.clear(); draw(); } }, b.label)),
          el("button", { class: "ghost", onclick: () => { st.sel.clear(); draw(); } }, "Clear selection"));
      }
    }
    root.update = (next) => { rows = next || []; const keys = new Set(rows.map(keyOf)); for (const k of [...st.sel]) if (!keys.has(k)) st.sel.delete(k); draw(); };
    root.selected = () => rows.filter((r) => st.sel.has(keyOf(r)));
    root.state = st;
    draw();
    return root;
  }

  // ------------------------------------------------------------ entity picker
  // A searchable selector over the server's search API (rooms, prototypes,
  // areas): type to search, arrows to choose, Enter to take.
  function picker(kind, value, onPick, opts = {}) {
    const box = el("div", { class: "picker" });
    const input = el("input", { value: value || "", placeholder: opts.placeholder || `${kind} id`, "aria-label": opts.label || `${kind} id`, autocomplete: "off", role: "combobox", "aria-expanded": "false" });
    const drop = el("div", { class: "drop hidden", role: "listbox" });
    box.append(input, drop);
    let hits = [], on = -1, timer = null;
    const close = () => { setClass(drop, "hidden", true); input.setAttribute("aria-expanded", "false"); };
    const take = (h) => { input.value = h.id; close(); onPick(h.id, h); };
    const render = () => {
      clear(drop);
      hits.forEach((h, i) => drop.append(el("div", { class: i === on ? "on" : "", role: "option", onmousedown: (ev) => { ev.preventDefault(); take(h); } },
        el("span", {}, h.name || h.id), " ", el("span", { class: "muted" }, h.id))));
      setClass(drop, "hidden", !hits.length);
      input.setAttribute("aria-expanded", hits.length ? "true" : "false");
    };
    input.addEventListener("input", () => {
      clearTimeout(timer);
      timer = setTimeout(async () => {
        const text = input.value.trim();
        if (text.length < 2 || !g.studioSearch) { hits = []; render(); return; }
        try { hits = (await g.studioSearch(text, kind)).slice(0, 20); } catch (e) { hits = []; }
        on = hits.length ? 0 : -1; render();
      }, 180);
    });
    input.addEventListener("keydown", (ev) => {
      if (ev.key === "ArrowDown") { ev.preventDefault(); on = Math.min(hits.length - 1, on + 1); render(); }
      else if (ev.key === "ArrowUp") { ev.preventDefault(); on = Math.max(0, on - 1); render(); }
      else if (ev.key === "Enter") { ev.preventDefault(); if (on >= 0 && hits[on]) take(hits[on]); else { close(); onPick(input.value.trim()); } }
      else if (ev.key === "Escape") close();
    });
    input.addEventListener("blur", () => setTimeout(close, 120));
    box.input = input;
    return box;
  }

  // ------------------------------------------------------------ structured values
  // An editor for a JSON value built from its own shape: objects as named
  // rows, lists of records as small tables, lists of words as chips, and
  // numbers, booleans and colours with fitting controls. `change(value)` is
  // called on every edit. Shapes it cannot show fall back to raw JSON.
  // `report(node, ok)` (optional) hears when a part holds text that is
  // not valid JSON or not a number, so the field can refuse to save it.
  function valueEditor(value, change, depth = 0, report = null) {
    const bad = (node, on) => { setClass(node, "error", on); if (report) report(node, !on); };
    if (value === undefined) value = "";
    if (value === null) {
      const t = el("input", { "aria-label": "text", placeholder: "(none)" });
      t.addEventListener("input", () => change(t.value === "" ? null : t.value));
      return t;
    }
    if (typeof value === "boolean") {
      const cb = el("input", { type: "checkbox", "aria-label": "on or off" }); cb.checked = value;
      cb.addEventListener("change", () => change(cb.checked));
      return el("label", { class: "toggle" }, cb);
    }
    if (typeof value === "number") {
      const n = el("input", { type: "number", step: "any", value: String(value), "aria-label": "number" });
      n.addEventListener("input", () => {
        const v = n.value === "" ? 0 : Number(n.value);
        if (!Number.isFinite(v)) { bad(n, true); return; }
        bad(n, false); change(v);
      });
      return n;
    }
    if (typeof value === "string") {
      if (/^\{?#[0-9a-f]{6}\}?$/i.test(value)) return colourEditor(value, change);
      const t = value.length > 70 ? el("textarea", { "aria-label": "text" }) : el("input", { "aria-label": "text" });
      t.value = value; t.addEventListener("input", () => change(t.value));
      return t;
    }
    if (Array.isArray(value) && depth < 6) {
      // Lists of words or of numbers as chips (each kept as typed: no
      // splitting of phrases, no merging of repeats); mixed lists as JSON.
      const numbers = value.length > 0 && value.every((x) => typeof x === "number");
      if (numbers || value.every((x) => typeof x === "string")) {
        return listEditor(value.map(String), (l) => {
          if (numbers && l.some((x) => !Number.isFinite(Number(x)))) { if (report) report(change, false); return; }
          if (report) report(change, true);
          change(numbers ? l.map(Number) : l);
        }, { phrases: true });
      }
      if (value.every((x) => x && typeof x === "object" && !Array.isArray(x))) return recordsEditor(value, change, depth, report);
    }
    if (value && typeof value === "object" && !Array.isArray(value) && depth < 6) return objectEditor(value, change, depth, report);
    const raw = el("textarea", { "aria-label": "JSON" }); raw.value = JSON.stringify(value, null, 1);
    raw.addEventListener("input", () => { try { const v = JSON.parse(raw.value); bad(raw, false); change(v); } catch (e) { bad(raw, true); } });
    return raw;
  }
  function colourEditor(value, change) {
    const braces = value.startsWith("{");
    const hex = value.replace(/[{}]/g, "");
    const c = el("input", { type: "color", value: hex, "aria-label": "colour" });
    const t = el("input", { value, "aria-label": "color code" });
    c.addEventListener("input", () => { t.value = braces ? `{${c.value}}` : c.value; change(t.value); });
    t.addEventListener("input", () => { const m = t.value.match(/#[0-9a-f]{6}/i); if (m) c.value = m[0]; change(t.value); });
    return el("span", { class: "ctl" }, c, t);
  }
  function listEditor(list, change, opts = {}) {
    let items = list.slice();
    const box = el("div", { class: "list-edit" });
    const input = el("input", { placeholder: opts.placeholder || "add…", "aria-label": opts.label || "add an entry" });
    const draw = () => {
      clear(box);
      items.forEach((x, i) => box.append(el("span", { class: "chip" }, x, el("button", { "aria-label": `remove ${x}`, title: "remove", onclick: () => { items.splice(i, 1); change(items.slice()); draw(); } }, "×"))));
      box.append(input);
    };
    // (opts.phrases: an entry is the whole text typed, spaces and repeats
    // included, added with Enter: values inside JSON, not word lists)
    const take = () => {
      if (opts.phrases) items.push(input.value.trim());
      else for (const w of input.value.split(/[\s,]+/).filter(Boolean)) if (!items.includes(w)) items.push(w);
      input.value = ""; change(items.slice()); draw();
    };
    input.addEventListener("keydown", (ev) => {
      const sep = ev.key === "Enter" || (!opts.phrases && (ev.key === "," || ev.key === " "));
      if (sep && input.value.trim()) {
        ev.preventDefault(); take();
        if (input.focus) input.focus();
      } else if (ev.key === "Backspace" && !input.value && items.length) { items.pop(); change(items.slice()); draw(); }
    });
    box.commitPending = () => { if (input.value.trim()) take(); };
    draw();
    return box;
  }
  function objectEditor(obj, change, depth, report) {
    const cur = Object.assign({}, obj);
    const box = el("div", { class: "struct" });
    const draw = () => {
      clear(box);
      for (const k of Object.keys(cur)) {
        box.append(el("div", { class: "kv" }, el("span", { class: "k" }, k),
          valueEditor(cur[k], (v) => { cur[k] = v; change(Object.assign({}, cur)); }, depth + 1, report),
          el("button", { class: "ghost", "aria-label": `remove ${k}`, title: "remove", onclick: () => { delete cur[k]; change(Object.assign({}, cur)); draw(); } }, "×")));
      }
      const key = el("input", { placeholder: "new key", "aria-label": "new key" });
      const kind = el("select", { "aria-label": "new value type" }, ...["text", "number", "yes/no", "list", "object"].map((x) => el("option", {}, x)));
      box.append(el("div", { class: "struct-tools" }, key, kind, el("button", { onclick: () => {
        const k = key.value.trim(); if (!k || Object.prototype.hasOwnProperty.call(cur, k)) return;
        cur[k] = { text: "", number: 0, "yes/no": false, list: [], object: {} }[kind.value];
        change(Object.assign({}, cur)); draw();
      } }, "+ Add")));
    };
    draw();
    return box;
  }
  function recordsEditor(list, change, depth, report) {
    const rows = list.map((x) => Object.assign({}, x));
    const cols = [...new Set(rows.flatMap((r) => Object.keys(r)))];
    const box = el("div", { class: "struct" });
    const draw = () => {
      clear(box);
      const simple = cols.every((c) => rows.every((r) => r[c] === undefined || typeof r[c] !== "object"));
      if (simple && cols.length <= 6) {
        const t = el("table", { class: "objtable" }, el("tr", {}, ...cols.map((c) => el("th", {}, c)), el("th", {})));
        rows.forEach((r, i) => {
          const tr = el("tr");
          for (const c of cols) {
            const v = r[c];
            const inp = typeof v === "boolean" ? el("input", { type: "checkbox", "aria-label": c }) : el("input", { "aria-label": c, type: typeof v === "number" ? "number" : "text", step: "any" });
            if (typeof v === "boolean") inp.checked = v; else inp.value = v === undefined ? "" : String(v);
            inp.addEventListener(typeof v === "boolean" ? "change" : "input", () => {
              if (typeof v === "boolean") r[c] = inp.checked;
              else if (inp.value === "") delete r[c];
              else if (typeof v === "number") {
                const n = Number(inp.value);
                setClass(inp, "error", !Number.isFinite(n)); if (report) report(inp, Number.isFinite(n));
                if (!Number.isFinite(n)) return;
                r[c] = n;
              } else r[c] = v === undefined && /^-?\d+(\.\d+)?$/.test(inp.value) && !rows.some((x) => typeof x[c] === "string") ? Number(inp.value) : inp.value;
              change(rows.map((x) => Object.assign({}, x)));
            });
            tr.append(el("td", {}, inp));
          }
          tr.append(el("td", {}, el("button", { class: "ghost", "aria-label": "remove row", onclick: () => { rows.splice(i, 1); change(rows.map((x) => Object.assign({}, x))); draw(); } }, "×")));
          t.append(tr);
        });
        box.append(t);
      } else {
        rows.forEach((r, i) => box.append(el("div", { class: "kv" }, el("span", { class: "k" }, `#${i + 1}`),
          objectEditor(r, (v) => { rows[i] = v; change(rows.map((x) => Object.assign({}, x))); }, depth + 1, report),
          el("button", { class: "ghost", "aria-label": "remove entry", onclick: () => { rows.splice(i, 1); change(rows.map((x) => Object.assign({}, x))); draw(); } }, "×"))));
      }
      box.append(el("div", { class: "struct-tools" }, el("button", { onclick: () => {
        const blank = {}; for (const c of cols) { const s = rows.find((x) => x[c] !== undefined); blank[c] = s ? (typeof s[c] === "number" ? 0 : typeof s[c] === "boolean" ? false : "") : ""; }
        rows.push(blank); change(rows.map((x) => Object.assign({}, x))); draw();
      } }, "+ Add entry")));
    };
    draw();
    return box;
  }

  // ------------------------------------------------------------ field editors
  // One editor field as the server describes it: {name, help, value (text as
  // the old text field showed it), kind, options, range, group}. `save(name,
  // value)` returns a promise; while it is pending or has failed, the field
  // shows it (unsaved, or the server's own validation message beneath).
  // Values are sent as the old text fields sent them, so nothing on the
  // server changes; Ctrl+Enter or leaving the field saves.
  const dirty = new Set();
  function field(f, save, opts = {}) {
    const kind = f.kind || "string";
    const wrap = el("div", { class: "field", "data-field": f.name, "data-kind": kind });
    const ctl = el("div", { class: "ctl" });
    const err = el("div", { class: "err-msg", role: "alert" });
    const id = `f-${opts.scope || "x"}-${f.name}`.replace(/[^a-z0-9_-]/gi, "_");
    // Structured kinds start from the server's JSON value ("json"), never
    // from display text; what is compared and sent is canonical JSON text.
    const structuredKind = kind === "hash" || kind === "json";
    let parsed;
    if (structuredKind) {
      if (f.json !== undefined) parsed = f.json === null ? (kind === "hash" ? {} : []) : f.json;
      else { try { parsed = f.value ? JSON.parse(f.value) : (kind === "hash" ? {} : []); } catch (e) { parsed = undefined; } }
    }
    const listText = kind === "list_text" && Array.isArray(f.json);
    let orig = structuredKind && parsed !== undefined ? (f.json === null || (!f.value && f.json === undefined) ? "" : JSON.stringify(parsed))
      : listText ? f.json.join(" | ") : (f.value || "");
    let current = orig;
    // Saving is serialised per field: the value sent is remembered, and an
    // edit made while it is on its way stays unsaved (and is sent next)
    // rather than being taken as saved with the earlier value.
    let inflight = null;
    let again = false;
    const invalid = new Set(); // parts of a structured editor that hold bad text
    const label = el("label", { for: id, title: f.help }, f.name);
    const markDirty = (on) => {
      setClass(wrap, "dirty", on); setClass(label, "dirty", on);
      on ? dirty.add(wrap) : dirty.delete(wrap);
      if (g.studioDirtyChanged) g.studioDirtyChanged(dirty.size);
    };
    const set = (v) => { current = v; markDirty(current !== orig); if (!invalid.size) { setClass(wrap, "invalid", false); err.textContent = ""; } };
    const fail = (msg) => { setClass(wrap, "invalid", true); err.textContent = msg; };
    const report = (node, ok) => { ok ? invalid.delete(node) : invalid.add(node); if (!ok) fail("Fix the highlighted value first"); else if (!invalid.size) { setClass(wrap, "invalid", false); err.textContent = ""; } };
    const commit = () => {
      if (inflight) { again = true; return inflight; }
      if (current === orig) return Promise.resolve();
      if (invalid.size) { fail("Fix the highlighted value first"); return Promise.resolve(); }
      if (structuredKind && current !== "") {
        try { JSON.parse(current); } catch (e) { fail(`Not valid JSON: ${e.message}`); return Promise.resolve(); }
      }
      const sent = current;
      inflight = (async () => {
        let ok = false;
        try {
          await save(f.name, sent);
          ok = true;
          orig = sent;
          if (current === orig) { setClass(wrap, "invalid", false); err.textContent = ""; setClass(wrap, "saved", true); setTimeout(() => setClass(wrap, "saved", false), 900); }
          markDirty(current !== orig);
        } catch (e) {
          fail(e && e.message ? e.message : "Not saved");
        } finally { inflight = null; }
        const more = again; again = false;
        // A later edit goes next: after a success, or after a failure when
        // the text has changed since (it may be the fix).
        if (more && current !== orig && (ok || current !== sent)) return commit();
        return undefined;
      })();
      return inflight;
    };
    wrap.commit = commit;
    wrap.pending = () => inflight;
    wrap.revert = () => { current = orig; invalid.clear(); setClass(wrap, "invalid", false); err.textContent = ""; markDirty(false); };

    const text = (multi) => {
      const t = multi ? el("textarea", { id, "aria-describedby": `${id}-h` }) : el("input", { id, "aria-describedby": `${id}-h` });
      t.value = orig;
      t.addEventListener("input", () => set(t.value));
      t.addEventListener("keydown", (ev) => {
        if (ev.key === "Enter" && (!multi || ev.ctrlKey || ev.metaKey)) { ev.preventDefault(); commit(); }
        if (ev.key === "Escape") { t.value = orig; set(orig); }
      });
      t.addEventListener("blur", commit);
      return t;
    };
    const raw = () => text(orig.length > 60 || kind === "text" || structuredKind);
    let main;
    switch (kind) {
      case "text": main = text(true); break;
      case "int": case "num": {
        main = el("input", { id, type: "number", step: kind === "int" ? "1" : "any", min: f.range ? f.range[0] : null, max: f.range ? f.range[1] : null, "aria-describedby": `${id}-h` });
        main.value = orig;
        main.addEventListener("input", () => set(main.value));
        main.addEventListener("keydown", (ev) => { if (ev.key === "Enter") { ev.preventDefault(); commit(); } });
        main.addEventListener("blur", commit);
        break;
      }
      case "bool": {
        const cb = el("input", { id, type: "checkbox", role: "switch" });
        cb.checked = /^(true|yes|on|1)$/i.test(orig);
        cb.addEventListener("change", () => { set(cb.checked ? "yes" : (orig === "" ? "" : "no")); if (current === "") set("no"); commit(); });
        main = el("label", { class: "toggle" }, cb, el("span", { class: "muted" }, cb.checked ? "yes" : "no"));
        cb.addEventListener("change", () => { main.lastChild.textContent = cb.checked ? "yes" : "no"; });
        break;
      }
      case "enum": case "id": {
        if (f.options && f.options.length) {
          main = el("select", { id }, el("option", { value: "" }, "(none)"), ...f.options.map((o) => el("option", { value: o, selected: o === orig ? true : null }, o)));
          main.addEventListener("change", () => { set(main.value); commit(); });
        } else main = text(false);
        break;
      }
      case "flags": {
        const on = new Set(orig.split(/\s+/).filter(Boolean));
        const opts2 = [...new Set([...(f.options || []), ...on])];
        main = el("div", { class: "flags", id, role: "group", "aria-label": f.name });
        for (const o of opts2) {
          const cb = el("input", { type: "checkbox", "aria-label": o }); cb.checked = on.has(o);
          const lab = el("label", { class: on.has(o) ? "on" : "" }, cb, o);
          cb.addEventListener("change", () => { cb.checked ? on.add(o) : on.delete(o); setClass(lab, "on", cb.checked); set([...on].sort().join(" ")); commit(); });
          main.append(lab);
        }
        break;
      }
      case "list": case "refs": {
        main = listEditor(orig.split(/\s+/).filter(Boolean), (l) => { set(l.join(" ")); commit(); }, { label: f.name });
        break;
      }
      case "ref": {
        main = picker(opts.refKind || "room", orig, (v) => { set(v); commit(); }, { label: f.name });
        break;
      }
      case "coords": {
        const parts = orig.split(/\s+/);
        const ins = ["x", "y", "z"].map((a, i) => el("input", { type: "number", step: "1", "aria-label": a, placeholder: a, value: parts[i] || "" }));
        const upd = () => set(ins.every((x) => x.value === "") ? "none" : ins.map((x) => x.value || "0").join(" "));
        for (const x of ins) { x.addEventListener("input", upd); x.addEventListener("blur", commit); x.addEventListener("keydown", (ev) => { if (ev.key === "Enter") commit(); }); }
        main = el("div", { class: "coords", id }, ...ins);
        break;
      }
      case "list_text": {
        // Phrases, one per line (sent "a | b", as the server reads them).
        main = el("textarea", { id, "aria-describedby": `${id}-h`, "aria-label": `${f.name}, one per line` });
        main.value = listText ? f.json.join("\n") : orig.split("|").map((x) => x.trim()).filter(Boolean).join("\n");
        main.addEventListener("input", () => set(main.value.split("\n").map((x) => x.trim()).filter(Boolean).join(" | ")));
        main.addEventListener("blur", commit);
        break;
      }
      case "hash": case "json": {
        if (parsed === undefined || opts.raw) { main = raw(); break; }
        const edit = (v) => { set(JSON.stringify(v)); };
        const fresh = (v) => { invalid.clear(); return valueEditor(v, edit, 0, report); };
        const structured = fresh(parsed);
        const holder = el("div", {}, structured);
        const apply = el("button", { class: "primary", onclick: () => commit() }, "Save");
        const rawBtn = el("button", { class: "ghost raw-toggle", "aria-pressed": "false", onclick: () => {
          const showingRaw = rawBtn.getAttribute("aria-pressed") === "true";
          if (showingRaw) {
            let v; try { v = current ? JSON.parse(current) : parsed; } catch (e) { fail("Not valid JSON: fix it before going back"); return; }
            clear(holder).append(fresh(v));
            rawBtn.setAttribute("aria-pressed", "false"); rawBtn.textContent = "Raw JSON";
          } else {
            clear(holder);
            invalid.clear();
            const ta = el("textarea", { id, "aria-label": `${f.name} as JSON` });
            let shown = ""; try { shown = current ? JSON.stringify(JSON.parse(current), null, 1) : ""; } catch (e) { shown = current; }
            ta.value = shown;
            // Raw text is sent as canonical JSON once it parses; until then
            // the field is marked and refuses to save.
            ta.addEventListener("input", () => {
              const t = ta.value.trim();
              if (!t) { report(ta, true); set(""); return; }
              try { const v = JSON.parse(t); report(ta, true); set(JSON.stringify(v)); } catch (e) { report(ta, false); }
            });
            holder.append(ta);
            rawBtn.setAttribute("aria-pressed", "true"); rawBtn.textContent = "Structured";
          }
        } }, "Raw JSON");
        main = el("div", { class: "struct-wrap" }, holder, el("div", { class: "struct-tools" }, apply, rawBtn, el("button", { class: "ghost", onclick: () => {
          let v = parsed; try { v = orig ? JSON.parse(orig) : parsed; } catch (e) { v = parsed; }
          clear(holder).append(fresh(v)); rawBtn.setAttribute("aria-pressed", "false"); rawBtn.textContent = "Raw JSON"; wrap.revert();
        } }, "Revert")));
        break;
      }
      default: main = raw();
    }
    ctl.append(main);
    wrap.append(ctl, err);
    if (f.help && opts.showHelp !== false) wrap.append(el("div", { class: "help", id: `${id}-h` }, f.help));
    return { label, node: wrap };
  }
  // Fields grouped as the server suggests, in sections; empty optional
  // fields are folded away behind "Show N more" so only what matters shows.
  function form(fields, save, opts = {}) {
    const groups = {};
    const order = [];
    for (const f of fields) {
      const gname = opts.flat ? "" : (f.group || "Details");
      if (!groups[gname]) { groups[gname] = []; order.push(gname); }
      groups[gname].push(f);
    }
    const prio = ["Basics", "Placement", "Behaviour", "Environment", "Details", "Advanced"];
    order.sort((a, b) => (prio.indexOf(a) + 1 || 99) - (prio.indexOf(b) + 1 || 99));
    const out = el("div", { class: "form" });
    for (const gname of order) {
      const list = groups[gname];
      const filled = list.filter((f) => (f.value || "") !== "" || ["name", "description"].includes(f.name));
      const blank = list.filter((f) => !filled.includes(f));
      const grid = el("div", { class: "fields" });
      const add = (f) => { const x = field(f, save, opts); grid.append(x.label, x.node); };
      (opts.showEmpty ? list : filled).forEach(add);
      const body = [grid];
      if (!opts.showEmpty && blank.length) {
        const more = el("button", { class: "ghost", onclick: () => { blank.forEach(add); more.remove(); } }, `Show ${blank.length} more (unset)`);
        body.push(el("div", { class: "row" }, more));
      }
      out.append(gname && !opts.flat ? section(gname, body, { id: opts.scope ? `${opts.scope}:${gname}` : null, open: gname !== "Advanced", count: list.length }) : el("div", {}, ...body));
    }
    return out;
  }

  // ------------------------------------------------------------ keyboard
  const shortcuts = [];
  function shortcut(keys, label, run) { shortcuts.push({ keys, label, run }); }
  function matches(ev, keys) {
    const parts = keys.toLowerCase().split("+");
    const key = parts.pop();
    const want = { ctrl: parts.includes("ctrl"), shift: parts.includes("shift"), alt: parts.includes("alt") };
    return (ev.key || "").toLowerCase() === key && !!(ev.ctrlKey || ev.metaKey) === want.ctrl && !!ev.shiftKey === want.shift && !!ev.altKey === want.alt;
  }
  function typing(ev) {
    const t = ev.target;
    const tag = t && t.tagName ? t.tagName.toLowerCase() : "";
    return tag === "input" || tag === "textarea" || tag === "select" || (t && t.isContentEditable);
  }
  function onKey(ev) {
    for (const s of shortcuts) {
      if (!matches(ev, s.keys)) continue;
      if (typing(ev) && !s.keys.toLowerCase().includes("ctrl") && s.keys !== "Escape") continue;
      ev.preventDefault(); s.run(ev); return;
    }
  }
  function shortcutHelp() {
    openModal([el("h2", {}, "Keyboard shortcuts"),
      el("table", {}, ...shortcuts.map((s) => el("tr", {}, el("td", {}, ...s.keys.split("+").map((k, i) => [i ? "+" : "", el("kbd", {}, k)])), el("td", {}, s.label)))),
      el("div", { class: "actions" }, el("button", { onclick: closeModal }, "Close"))], { narrow: true, label: "Keyboard shortcuts" });
  }

  // ------------------------------------------------------------ resizing
  // Splitters set CSS variables on the root (the CSP forbids inline style
  // attributes; CSSOM changes are allowed) and are remembered.
  function setVar(name, px) { if (document.documentElement && document.documentElement.style && document.documentElement.style.setProperty) document.documentElement.style.setProperty(name, px); }
  function splitter(axis, getPos, onMove, onDone) {
    const s = el("div", { class: `splitter ${axis}`, role: "separator", "aria-orientation": axis === "v" ? "vertical" : "horizontal", tabindex: "0" });
    let drag = false;
    s.addEventListener("pointerdown", (ev) => { drag = true; setClass(s, "drag", true); if (s.setPointerCapture) s.setPointerCapture(ev.pointerId); ev.preventDefault(); });
    s.addEventListener("pointermove", (ev) => { if (drag) onMove(axis === "v" ? ev.clientX : ev.clientY); });
    s.addEventListener("pointerup", () => { if (!drag) return; drag = false; setClass(s, "drag", false); onDone(); });
    s.addEventListener("keydown", (ev) => {
      const step = ev.shiftKey ? 40 : 10;
      const p = getPos();
      if (ev.key === "ArrowLeft" || ev.key === "ArrowUp") { ev.preventDefault(); onMove(p - step); onDone(); }
      if (ev.key === "ArrowRight" || ev.key === "ArrowDown") { ev.preventDefault(); onMove(p + step); onDone(); }
    });
    return s;
  }

  g.UI = { el, clear, byId, hasClass, setClass, prefs, notify, log, onLog: (f) => listeners.push(f), openModal, closeModal, confirm: confirmDialog,
           menu, closeMenu, spinner, empty, status, section, sectionize, table, picker, valueEditor, listEditor, field, form, dirty,
           shortcut, shortcuts, onKey, shortcutHelp, setVar, splitter };
})();
