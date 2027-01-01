// Hotbars: rows of buttons that send a command. A button knows what the
// server last said about its technique (ready, cooling down, what it costs,
// why it can't be used) and shows it; whether it works is the server's to say,
// so an "unavailable" button may still be pressed.

const Dialog = {
  open(title, content, options = {}) {
    const last = document.activeElement;
    const d = h("dialog", { class: `dialog ${options.class || ""}`, "aria-label": title }, h("header", {}, h("h2", {}, title), h("button", { class: "mini", "aria-label": "Close", click: () => d.close() }, "\u00d7")), h("div", { class: "content" }, content));
    d.addEventListener("close", () => { d.remove(); if (options.closed) options.closed(); if (last && last.isConnected) last.focus(); });
    d.addEventListener("click", (e) => { if (e.target === d) d.close(); });
    document.body.append(d);
    d.showModal();
    return d;
  }
};

const Hotbar = {
  ROWS: 2, SLOTS: 9, PAGES: 6,

  start() {
    this.box = $("hotbar"); this.pages = $("hot-pages"); this.dots = $("hot-dots");
    Bus.on("state", (p) => { if (["techniques", "combat", "resources", "items", "all"].includes(p)) { if (p === "techniques" || p === "all") this.fill(); Frame.ask("hotbar", () => this.draw()); } });
    Bus.on("settings", (s) => { if (!s || s === "bars") { this.built = null; Frame.ask("hotbar", () => this.draw()); } });
    Bus.on("character", () => { this.built = null; Frame.ask("hotbar", () => this.draw()); });
    this.pages.addEventListener("scroll", () => { clearTimeout(this.settle); this.settle = setTimeout(() => {
      const n = Math.round(this.pages.scrollLeft / Math.max(1, this.pages.clientWidth));
      if (this.phone()) { if (n !== this.view) { this.view = n; this.draw(); } } else if (n !== this.page() && n < this.list().length) { Settings.data.bars.page = n; Settings.save("bars", true); this.draw(); }
    }, 120); }, { passive: true });
    $("hot-edit").addEventListener("click", () => this.setEditing(!this.editing));
    setInterval(() => { if (this.cooling) this.draw(); }, 500);
  },

  list() { const p = Settings.data.bars.pages; if (!p.length) p.push([]); return p; },
  page() { return clamp(Math.round(num(Settings.data.bars.page)), 0, this.list().length - 1); },
  phone() { return Small.on; },

  // The first six buttons on a phone: everyday commands, those this game
  // has, until the player chooses others.
  quick() {
    const own = Settings.data.bars.quick; if (own.length) return own;
    const has = (n) => State.me.commands.some((c) => c.name === n);
    return [["Score", "score"], [Settings.welcome.terms.inventory || "Items", "inventory"], ["Gear", "equipment"], ["Flee", "flee"], ["Rest", "rest"], ["Quests", "quest"], ["Who", "who"], ["Help", "help"]].filter((x) => has(x[1])).slice(0, 6).map(([label, cmd]) => ({ label, cmd }));
  },
  slot(page, i) { const s = obj(((page === "q" ? this.quick() : this.list()[page]) || [])[i]); return s.cmd ? { label: str(s.label, 40), cmd: line(str(s.cmd, 200)), tech: str(s.tech, 60) } : null; },

  // A character who has never arranged a bar finds the techniques they have
  // on it, in order; the first change they make ends that.
  fill() {
    const b = Settings.data.bars;
    if (b.touched || !State.me.techniques.length) return;
    // (what one has learned first, then what anyone can do)
    const mine = (t) => !!(State.me.extra[t.name] || {}).learned; const usable = State.me.techniques.filter((t) => t.usable);
    const list = [...usable.filter(mine).slice(0, 6), ...usable.filter((t) => !mine(t))].slice(0, 9).map((t) => ({ label: t.name, cmd: `perform ${t.name.toLowerCase()}`, tech: t.name }));
    if (JSON.stringify(b.pages[0] || []) !== JSON.stringify(list)) { b.pages = [list]; this.built = null; }
  },

  set(page, i, slot) {
    if (page === "q") Settings.data.bars.quick = this.quick().slice();
    const p = page === "q" ? Settings.data.bars.quick : this.list()[page];
    while (p.length <= i) p.push(null);
    p[i] = slot; if (page !== "q") Settings.data.bars.touched = true;
    Settings.save("bars");
  },

  // What the server last said about a slot.
  about(slot) {
    const me = State.me;
    const t = slot.tech && me.techniques.find((x) => x.name === slot.tech);
    const x = (slot.tech && me.extra[slot.tech]) || {};
    if (!slot.tech) {
      const item = slot.cmd.match(/^(?:eat|drink|use|read|quaff)\s+(.+)$/i);
      if (item) {
        const w = item[1].toLowerCase(); let n = 0;
        for (const i of me.items.values()) if (i.name.toLowerCase().includes(w)) n += i.qty || 1;
        return { count: n, off: n ? "" : "You carry none." };
      }
      return {};
    }
    if (!t) return { off: "You don't have this technique." };
    const cd = me.combat.cooldowns.find((c) => c.name === slot.tech || c.id === slot.tech);
    const left = State.left(Math.max(t.until, cd ? cd.until : 0));
    const lacks = Object.entries(x.costs || {}).map(([id, n]) => { const r = State.resource(id); return r && r.value < n ? `${r.name} ${short(n)}` : null; }).filter(Boolean);
    const costs = Object.entries(x.costs || {}).map(([id, n]) => `${short(n)} ${((State.resource(id) || {}).name || words(id)).toLowerCase()}`);
    return { left, total: x.cooldown || 0, lacks, costs, off: x.why || (t.usable ? "" : "You can't use this now."), next: me.combat.queue.includes(slot.tech), now: !!(me.combat.action && me.combat.action.name === slot.tech) };
  },

  draw() {
    const show = Settings.data.bars.shown && State.me.playing;
    this.box.hidden = !show;
    if (!show) return;
    const phone = this.phone(); const pages = this.list(); const keys = phone ? ["q", ...pages.keys()] : [...pages.keys()];
    const sig = `${pages.length}${phone}`;
    if (this.built !== sig) {
      clear(this.pages); this.made = new Map(); this.view = 0;
      for (const p of keys) {
        const page = h("div", { class: `hot-page${p === "q" ? " quick" : ""}`, role: "group", "aria-label": p === "q" ? "Quick commands" : `Hotbar page ${p + 1}` }); const list = [];
        for (let r = 0; r < (p === "q" ? 1 : this.ROWS); r++) { const box = h("div", { class: "hot-row" }); for (let i = 0; i < (p === "q" ? 6 : this.SLOTS); i++) { const b = this.button(p, r * this.SLOTS + i); list.push(b); box.append(b); } page.append(box); }
        this.pages.append(page); this.made.set(p, { page, list });
      }
      this.built = sig;
      this.pages.scrollLeft = phone ? 0 : this.page() * this.pages.clientWidth;
    }
    this.cooling = false;
    const now = this.page(); let views = 0;
    for (const p of keys) {
      const { page, list } = this.made.get(p);
      const used = list.map((_, i) => !!this.slot(p, i));
      // (a phone shows six at a time: a view for each six that has something)
      const n = p === "q" || !phone ? 1 : this.editing ? 3 : Math.max(1, Math.ceil((used.lastIndexOf(true) + 1) / 6));
      page.style.setProperty("--views", n); views += n;
      if (!phone) setAttr(page, "aria-hidden", p !== now);
      toggle(page, "bare", !this.editing && !used.slice(this.SLOTS).some(Boolean));
      list.forEach((b, i) => { b.hidden = phone && i >= n * 6; this.paint(b, p, i, phone || p === now); });
    }
    const dots = phone ? views : pages.length > 1 || this.editing ? pages.length : 0;
    keyed(this.dots, [...Array(dots).keys()], (i) => i, (i) => h("button", { type: "button", class: "dot", "aria-label": `Hotbar page ${i + 1}`, click: () => this.go(i) }, String(i + 1)), (el, i) => setAttr(el, "aria-current", i === (phone ? this.view : now) ? "page" : null));
  },

  go(i) { if (this.phone()) this.view = i; else { Settings.data.bars.page = i; Settings.save("bars", true); } this.pages.scrollTo({ left: i * this.pages.clientWidth, behavior: document.documentElement.dataset.motion === "reduce" ? "auto" : "smooth" }); this.draw(); },

  button(p, i) {
    const b = h("button", { class: "hot", type: "button", click: () => this.press(p, i, true), contextmenu: (e) => { e.preventDefault(); this.edit(p, i); } },
      h("span", { class: "key", "aria-hidden": "true" }, i < 9 ? String(i + 1) : `\u21e7${i - 8}`), h("span", { class: "label" }), h("span", { class: "note", "aria-hidden": "true" }), h("span", { class: "fill", "aria-hidden": "true" }));
    Drag.from(b, () => { const s = this.slot(p, i); return s && { kind: "slot", ...s, from: [p, i] }; });
    Drag.onto(b, "slot", ({ kind, from, ...slot }) => {
      if (from && from[0] === p && from[1] === i) return;
      if (from) this.set(from[0], from[1], this.slot(p, i));
      this.set(p, i, slot);
    });
    // where it goes when six are shown at a time
    b.style.setProperty("--c", Math.floor(i / 6) * 3 + (i % 3) + 1); b.style.setProperty("--r", Math.floor((i % 6) / 3) + 1);
    return b;
  },

  paint(b, p, i, current) {
    const s = this.slot(p, i);
    const a = s ? this.about(s) : {};
    const cd = a.left > 0;
    const out = s && !cd && (a.off || (a.lacks && a.lacks.length));
    if (cd) this.cooling = true;
    setText(b.children[1], s ? s.label : this.editing ? "+" : "");
    setText(b.children[2], cd ? `${Math.ceil(a.left)}s` : a.now ? "now" : a.next ? "next" : a.count > 1 ? `\u00d7${a.count}` : out ? "\u2013" : "");
    b.children[3].style.width = cd && a.total ? `${clamp((100 * a.left) / a.total, 0, 100)}%` : cd ? "100%" : "0";
    toggle(b, "long", !!s && s.label.split(" ").some((w) => w.length > 10)); toggle(b, "empty", !s); toggle(b, "cooling", cd); toggle(b, "out", !!out); toggle(b, "next", !!(a.next || a.now));
    b.tabIndex = current && (s || this.editing) ? 0 : -1;
    const key = p === "q" ? "" : i < 9 ? `key ${i + 1}` : `Shift and ${i - 8}`;
    const state = !s ? "" : cd ? `ready in ${Math.ceil(a.left)} seconds` : a.off ? `unavailable: ${a.off}` : a.lacks && a.lacks.length ? `not enough: ${a.lacks.join(", ")}` : a.now ? "being done now" : a.next ? "next in the queue" : "";
    const label = s ? [s.label, state, a.costs && a.costs.length ? `costs ${a.costs.join(", ")}` : "", key].filter(Boolean).join("; ") : `Empty slot, ${key}`;
    setAttr(b, "aria-label", label); setAttr(b, "title", s ? `${label}\n${s.cmd}` : null);
  },

  press(p, i, pointed) {
    if (this.editing) { this.edit(p, i); return; }
    const s = this.slot(p, i);
    if (!s) { if (pointed) this.edit(p, i); return; }
    const me = State.me;
    // an attack with nobody to fight yet goes at whoever is selected
    const aim = s.tech && !me.combat.engaged && me.selected && (me.extra[s.tech] || {}).kind === "attack" ? ` ${me.selected}` : "";
    Game.send(s.cmd + aim, { by: "hotbar", label: aim ? `${s.cmd} ${State.named(me.selected)}` : undefined });
  },

  setEditing(on) {
    this.editing = on; setAttr($("hot-edit"), "aria-pressed", on); toggle(this.box, "editing", on);
    clear($("hot-tools")); $("hot-tools").hidden = !on;
    if (on) add($("hot-tools"), [h("span", {}, "Choose a slot to change it, or drag techniques and items here."),
      h("button", { click: () => { if (this.list().length < this.PAGES) { this.list().push([]); Settings.data.bars.touched = true; Settings.save("bars"); this.draw(); this.go(this.list().length - 1); } } }, "Add a page"),
      h("button", { click: () => { if (this.list().length > 1) { this.list().splice(this.page(), 1); Settings.data.bars.page = 0; Settings.data.bars.touched = true; Settings.save("bars"); } } }, "Remove this page"),
      h("button", { click: () => this.setEditing(false) }, "Done")]);
    this.draw();
  },

  // What a slot does, chosen from what the character has or written out.
  edit(p, i, preset) {
    const s = preset || this.slot(p, i) || { label: "", cmd: "", tech: "" };
    let tech = s.tech;
    const label = h("input", { value: s.label, maxlength: 40, "aria-label": "Label" });
    const cmd = h("input", { value: s.cmd, maxlength: 200, "aria-label": "Command" });
    const find = h("input", { type: "search", placeholder: "Search techniques, items and commands", "aria-label": "Search techniques, items and commands" });
    const list = h("div", { class: "picks" });
    const use = (l, c, t) => { label.value = l; cmd.value = c; tech = t || ""; };
    const choices = () => {
      const me = State.me; const out = [];
      for (const t of me.techniques) out.push([t.name, `perform ${t.name.toLowerCase()}`, "Technique", t.name]);
      for (const it of me.items.values()) for (const a of it.acts) if (!/^(Inspect|Drop|Give…|Store…|Split…|Look inside|Open|Unequip|Equip|Repair)$/.test(a[0])) { const n = it.name.replace(/^(an?|the) /i, ""); out.push([`${a[0]} ${n}`, `${a[1].split(" ")[0]} ${n.split(" ").pop()}`, "Item"]); }
      for (const k of ["combat", "companion", "vehicle", "mount", "party"]) for (const a of me.controls[k] || []) if (!/\s$/.test(a[1])) { if (a[1].includes("{}")) { if (k === "companion") for (const c of me.companions.values()) out.push([`${a[0]}: ${c.name}`, a[1].replace("{}", (c.name || "").split(" ").pop()), "Companion"]); } else out.push([a[0], a[1], cap(k)]); }
      for (const c of me.commands) out.push([cap(c.name), c.name, "Command"]);
      return out;
    };
    const all = choices();
    const draw = () => { const q = find.value.toLowerCase(); clear(list); add(list, all.filter((x) => `${x[0]} ${x[1]} ${x[2]}`.toLowerCase().includes(q)).slice(0, 60).map((x) => h("button", { type: "button", click: () => use(x[0], x[1], x[3]) }, x[0], h("small", {}, x[2])))); };
    find.addEventListener("input", draw); draw();
    const save = () => { const c = line(cmd.value).trim(); this.set(p, i, c ? { label: str(label.value, 40) || c, cmd: c, tech: tech && c === `perform ${tech.toLowerCase()}` ? tech : "" } : null); d.close(); };
    const d = Dialog.open(p === "q" ? `Quick button ${i + 1}` : `Hotbar ${i < 9 ? i + 1 : `Shift+${i - 8}`}`, [h("label", {}, "Label", label), h("label", {}, "Command it sends", cmd), find, list,
      h("div", { class: "row" }, h("button", { class: "main", click: save }, "Save"), h("button", { click: () => { this.set(p, i, null); d.close(); } }, "Empty the slot"))]);
    cmd.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); save(); } });
  }
};

// Something in a panel that can be dragged to a hotbar.
function draggable(el, slot) { return Drag.from(el, () => ({ kind: "slot", ...(typeof slot === "function" ? slot() : slot) })); }

// Keys. A plain key does something only when nothing is being typed into;
// function keys are the player's to set.
const Keys = {
  MOVES: { arrows: { ArrowUp: "north", ArrowDown: "south", ArrowLeft: "west", ArrowRight: "east", PageUp: "up", PageDown: "down" }, wasd: { w: "north", s: "south", a: "west", d: "east", q: "northwest", e: "northeast", z: "southwest", c: "southeast", r: "up", f: "down" },
    numpad: { Numpad8: "north", Numpad2: "south", Numpad4: "west", Numpad6: "east", Numpad7: "northwest", Numpad9: "northeast", Numpad1: "southwest", Numpad3: "southeast", NumpadAdd: "up", NumpadSubtract: "down" } },
  start() { document.addEventListener("keydown", (e) => this.key(e)); },
  typing(el) { return el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName)); },
  key(e) {
    if (e.defaultPrevented || e.isComposing || e.repeat || document.querySelector("dialog[open]") || !$("signin").hidden) return;
    const el = document.activeElement;
    const inLine = el === Input.box;
    const free = !this.typing(el) || (inLine && Settings.data.play.keysWhenEmpty && !Input.box.value);
    if (/^F\d{1,2}$/.test(e.key)) {
      const c = Settings.data.bars.keys[e.key];
      if (c && !Game.masked) { e.preventDefault(); Game.send(c, { by: "key" }); }
      return;
    }
    if (e.altKey && e.code === "KeyM" && State.me.playing) { e.preventDefault(); Big.open(); return; }
    if (e.key === "Escape") { if (inLine) el.blur(); else Input.focus(); return; }
    if (!free || Game.masked || e.ctrlKey || e.metaKey) return;
    const moves = this.MOVES[Settings.data.play.moveKeys];
    if (moves && !e.altKey && !e.shiftKey) {
      const dir = moves[e.code] || moves[e.key];
      const inside = el && el.closest && el.closest("[role=tablist], .scroll, #map-canvas, summary");
      if (dir && !(inside && e.key.startsWith("Arrow"))) { e.preventDefault(); Game.send(dir, { by: "key" }); return; }
    }
    const d = e.code.match(/^Digit([1-9])$/);
    if (d && Settings.data.bars.shown && !e.altKey) { e.preventDefault(); Hotbar.press(Hotbar.page(), Number(d[1]) - 1 + (e.shiftKey ? 9 : 0)); return; }
    // anything else typed goes where it was meant to
    if (e.key.length === 1 && !e.altKey && !inLine && e.key !== " " && (!el || el === document.body || el.id === "out")) Input.focus();
  }
};
