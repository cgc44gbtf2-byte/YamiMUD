// The panels round the game's text. Each is made once and afterwards only
// changed where what it shows has changed.

const bar = (r) => {
  const el = h("div", { class: "bar" }, h("div", { class: "bar-top", "aria-hidden": "true" }, h("span", { class: "bar-name" }), h("span", { class: "bar-num" })), h("div", { class: "track", role: "meter", "aria-valuemin": "0" }, h("div", { class: "fill" })));
  if (r) drawBar(el, r);
  return el;
};
function drawBar(el, r, options = {}) {
  const max = Math.max(0, num(r.max)); const v = num(r.value); const pct = max > 0 ? clamp((100 * v) / max, 0, 100) : 0;
  // (what builds up, such as heat or exposure, is well when it is low)
  const load = options.load || r.load; const low = !load && pct <= Settings.data.play.warnAt && max > 0;
  const rate = num(r.per_second); const moving = rate > 0 ? v < max : rate < 0 && v > 0;
  setText(el.firstChild.firstChild, r.name || words(r.id));
  setText(el.firstChild.lastChild, `${short(v)} / ${short(max)}${options.percent === false || !Settings.data.play.percent ? "" : ` \u00b7 ${Math.round(pct)}%`}${moving ? `  ${rate > 0 ? "\u25b2" : "\u25bc"}` : ""}${low ? "  low" : ""}`);
  const track = el.lastChild;
  setAttr(track, "aria-label", r.name || words(r.id)); setAttr(track, "aria-valuemax", short(max)); setAttr(track, "aria-valuenow", short(v)); setAttr(track, "aria-valuetext", `${short(v)} of ${short(max)}, ${Math.round(pct)} percent${low ? ", low" : ""}${moving ? (rate > 0 ? (load ? ", rising" : ", recovering") : ", falling") : ""}`);
  track.firstChild.style.width = `${pct}%`; track.firstChild.style.backgroundColor = deep(Settings.resourceColor(r.id, r.color));
  toggle(el, "low", low);
  setAttr(el, "title", rate ? `${rate > 0 ? "+" : ""}${Math.round(rate * 100) / 100} a second${r.reserved ? `; ${short(r.reserved)} held in reserve` : ""}` : null);
}
const none = (el, list, text) => { let p = el.querySelector(":scope > .none"); if (list) { if (p) p.remove(); } else if (!p) el.append(h("p", { class: "none" }, text)); else setText(p, text); };
const button = (label, fn, props) => h("button", { type: "button", click: fn, ...(props || {}) }, label);
const act = (a, name) => button(a[0], () => Game.act(a[1], name));

const clock = (s) => (s >= 3600 ? `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m` : s >= 60 ? `${Math.floor(s / 60)}m ${Math.round(s % 60)}s` : `${Math.max(0, Math.ceil(s))}s`);

// The menu of one thing: its commands, from the server.
function menu(title, rows, extra) {
  const d = Dialog.open(title, [extra || null, h("div", { class: "menu" }, rows.map(([label, fn, props]) => button(label, () => { d.close(); fn(); }, props)))], { class: "small" });
  const first = d.querySelector(".menu button"); if (first) first.focus();
}

const Panels = {
  // Which messages each panel is about, and how it is drawn.
  defs: {
    resources: { on: ["resources"], title: "Resources", build(b) { b.list = b.appendChild(h("div")); }, draw(b, me) { keyed(b.list, me.resources, (r) => r.id, () => bar(), drawBar); none(b, me.resources.length, "Nothing to show yet."); } },

    stats: { on: ["stats", "vehicle"], title: "Statistics",
      build(b) { b.list = b.appendChild(h("div", { class: "stats" })); },
      draw(b, me) {
        keyed(b.list, me.stats, (s) => s.id, () => h("button", { type: "button", class: "stat" }, h("span", { class: "n" }), h("span", { class: "r" }), h("span", { class: "v" })), (el, s) => {
          const d = s.effective - s.natural;
          setText(el.children[0], s.name); setText(el.children[1], s.effective_rank || ""); setText(el.children[2], `${short(s.effective)}${d ? ` (${d > 0 ? "+" : "\u2212"}${short(Math.abs(d))})` : ""}`);
          toggle(el, "up", d > 0); toggle(el, "down", d < 0);
          setAttr(el, "aria-label", `${s.name} ${short(s.effective)}${s.effective_rank ? `, rank ${s.effective_rank}` : ""}${d ? `, ${short(s.natural)} natural` : ""}`);
          el.onclick = () => Panels.stat(s);
        });
        none(b, me.stats.length, "This game has no statistics to show.");
      } },

    effects: { on: ["effects", "combat"], title: "Active effects", ticks: true, auto: (me) => me.effects.length > 0,
      build(b) { b.list = b.appendChild(h("ul", { class: "plain" })); },
      draw(b, me) {
        keyed(b.list, me.effects, (e) => e.name + e.kind, () => h("li", { class: "effect" }, h("span", { class: "n" }), h("span", { class: "k" }), h("span", { class: "v" })), (el, e) => {
          const good = /buff|positive|blessing|heal|transformation|shield/.test(e.kind || "") && !/debuff/.test(e.kind || "");
          setText(el.children[0], `${good ? "\u25b4" : "\u25be"} ${e.name}${e.stacks > 1 ? ` \u00d7${e.stacks}` : ""}`); setText(el.children[1], words(e.kind || "")); setText(el.children[2], e.until ? clock(Math.max(0, e.until - State.now())) : "");
          toggle(el, "good", good); setAttr(el, "title", e.note || null);
        });
        none(b, me.effects.length, "No effects.");
      } },

    environment: { on: ["environment"], title: "Surroundings", auto: (me) => !!me.env,
      build(b) { b.name = b.appendChild(h("p", { class: "big" })); b.air = b.appendChild(h("div")); b.warn = b.appendChild(h("ul", { class: "plain" })); b.facts = b.appendChild(h("dl")); },
      draw(b, me) {
        const e = me.env; toggle(b, "gone", !e); if (!e) return;
        setText(b.name, e.name);
        const breath = { none: "You cannot breathe here", thin: "The air is thin", supply: "" }[e.breathing] || "";
        keyed(b.air, e.air ? [{ id: "air", name: `Air: ${e.air.name}`, value: e.air.seconds, max: e.air.of }] : [], (r) => r.id, () => bar(), (el, r) => { drawBar(el, r, { percent: false }); setText(el.firstChild.lastChild, clock(r.value)); });
        const list = [...(breath ? [{ id: "breath", name: breath }] : []), ...e.exposures];
        keyed(b.warn, list, (x) => x.id, () => h("li", { class: "effect" }, h("span", { class: "n" }), h("span", { class: "v" })), (el, x) => { setText(el.children[0], `\u25be ${x.name}`); setText(el.children[1], [x.level ? `level ${Math.round(x.level)}` : "", x.fading ? "wearing off" : x.strength > 2 ? "strong" : ""].filter(Boolean).join(", ")); toggle(el, "good", !!x.fading); });
        const way = (p, unit) => (p && p[1] ? `${short(p[1])}${unit}${p[0] ? ` ${p[0]}` : ""}` : "");
        const facts = [["Temperature", `${Math.round(e.temperature)} \u00b0C`], ["Depth", e.depth === null ? "" : Panels.meters(e.depth)], ["Altitude", e.altitude === null ? "" : Panels.meters(e.altitude)], ["Pressure", e.pressure === null ? "" : `${short(e.pressure)} atm`], ["Gravity", e.gravity === null ? "" : `${e.gravity} g`],
          ["Oxygen", e.oxygen === null ? "" : `${e.oxygen}%`], ["Radiation", e.radiation ? short(e.radiation) : ""], ["Poison", e.toxicity ? `${e.toxicity}%` : ""], ["Corrosion", e.corrosion ? `${e.corrosion}%` : ""], ["Current", way(e.current, "")], ["Wind", way(e.wind, " km/h")], ["Waves", e.waves ? Panels.meters(e.waves) : ""],
          ["You can", e.ways.filter((w) => w.here).map((w) => w.name.toLowerCase()).join(", ")]].filter((f) => f[1]);
        keyed(b.facts, facts, (f) => f[0], (f) => h("div", {}, h("dt", {}, f[0]), h("dd")), (x, f) => setText(x.lastChild, f[1]));
      } },

    equipment: { on: ["equipment", "items"], title: "Equipment", more: () => [[Settings.data.play.emptySlots ? "Hide empty slots" : "Show empty slots", () => { Settings.data.play.emptySlots = !Settings.data.play.emptySlots; Settings.save("play"); }]],
      build(b) { b.list = b.appendChild(h("div", { class: "slots" })); b.more = b.appendChild(h("p", { class: "sum" })); },
      draw(b, me) {
        const all = Settings.data.play.emptySlots;
        keyed(b.list, me.slots.filter((s) => s.items.length || all), (s) => s.slot, () => h("div", { class: "slot" }, h("span", { class: "k" }), h("div")), (el, s) => {
          setText(el.firstChild, s.name);
          keyed(el.lastChild, s.items, (i) => i.id, () => Panels.itemRow(), (x, i) => Panels.drawItem(x, { ...i, ...(me.items.get(i.id) || {}) }, true));
          none(el.lastChild, s.items.length, "\u2013");
        });
        // ranks and sets in a line; how far to the next in its tooltip
        const ranks = me.ranks.filter((r) => r.rank_name && !/unranked/i.test(r.rank_name));
        setText(b.more, [...ranks.map((r) => `${r.name}: ${r.rank_name}`), ...me.sets.map((s) => `${s.name || s.id} ${s.count}/${s.max}`)].join(" \u00b7 "));
        setAttr(b.more, "title", me.ranks.map((r) => `${r.name}: ${short(r.score)}${r.next_name ? `, ${r.next_name} at ${short(r.next_at)}` : ""}`).join("\n") || null);
        none(b.list, me.slots.some((s) => s.items.length) || all, "You wear nothing.");
      } },

    inventory: { on: ["inventory", "items"], title: "Inventory",
      build(b) {
        b.find = h("input", { type: "search", placeholder: "Search", "aria-label": "Search the inventory", input: () => Panels.refresh("inventory") });
        b.kind = h("select", { "aria-label": "Kind of item", change: () => Panels.refresh("inventory") });
        b.tier = h("select", { "aria-label": "Rarity", change: () => Panels.refresh("inventory") });
        b.sort = h("select", { "aria-label": "Order", change: () => Panels.refresh("inventory") }, [["", "As carried"], ["name", "Name"], ["tier", "Rarity"], ["weight", "Weight"], ["durability", "Condition"]].map(([v, t]) => h("option", { value: v }, t)));
        b.extra = h("div", { class: "filters", hidden: true }, b.kind, b.tier, b.sort);
        b.open = h("button", { type: "button", class: "mini", "aria-expanded": "false", click: () => { b.extra.hidden = !b.extra.hidden; setAttr(b.open, "aria-expanded", !b.extra.hidden); } }, "Filter");
        b.top = b.appendChild(h("div", { class: "filters" }, b.find, b.open)); b.append(b.extra); b.load = b.appendChild(h("p", { class: "sum" })); b.list = b.appendChild(h("div", { class: "items" })); b.end = b.appendChild(h("p", { class: "none" })); b.limit = 100;
        b.end.addEventListener("click", () => { b.limit += 100; Panels.refresh("inventory"); });
      },
      draw(b, me) {
        const all = me.order.map((i) => ({ ...i, ...(me.items.get(i.id) || {}) }));
        const pick = (sel, name, list) => { const was = sel.value; const opts = [["", name], ...[...new Set(list.filter(Boolean))].sort().map((x) => [x, words(x)])]; const sig = opts.map((o) => o[0]).join("|"); if (sel.sig === sig) return; sel.sig = sig; clear(sel); add(sel, opts.map(([v, t]) => h("option", { value: v }, t))); sel.value = opts.some((o) => o[0] === was) ? was : ""; };
        pick(b.kind, "All kinds", all.map((i) => i.category)); pick(b.tier, "Any rarity", all.map((i) => i.rarity));
        const q = b.find.value.trim().toLowerCase();
        const test = (i) => (!q || `${i.name} ${i.category || ""} ${i.kind || ""} ${i.rarity || ""} ${i.quality || ""} ${(i.sets || []).join(" ")} ${(i.slots || []).join(" ")}`.toLowerCase().includes(q)) && (!b.kind.value || i.category === b.kind.value) && (!b.tier.value || i.rarity === b.tier.value);
        const list = all.filter(test);
        const by = { name: (x, y) => x.name.localeCompare(y.name), tier: (x, y) => num(y.tier) - num(x.tier), weight: (x, y) => num(y.weight) * (y.qty || 1) - num(x.weight) * (x.qty || 1), durability: (x, y) => (x.durability ? x.durability[0] / x.durability[1] : 2) - (y.durability ? y.durability[0] / y.durability[1] : 2) }[b.sort.value];
        if (by) list.sort(by);
        // (a handful of things needs no search)
        b.top.hidden = all.length < 9 && !q && !b.kind.value && !b.tier.value; if (b.top.hidden) b.extra.hidden = true;
        const w = me.weight; const full = w.capacity ? w.weight / w.capacity : 0;
        setText(b.load, w.capacity ? `${short(w.weight)} of ${short(w.capacity)} carried${w.state_name && !/unencumbered/i.test(w.state_name) ? ` \u00b7 ${w.state_name}` : ""}` : ""); toggle(b.load, "bad", full > 1);
        keyed(b.list, list.slice(0, b.limit), (i) => i.id, () => Panels.itemRow(), (el, i) => Panels.drawItem(el, i));
        setText(b.end, list.length > b.limit ? `${list.length - b.limit} more: show them` : list.length ? "" : all.length ? "Nothing you carry matches." : "You are carrying nothing.");
      } },

    map: { on: ["room"], title: "Map",
      build(b) {
        b.area = h("select", { "aria-label": "Area", change: () => b.view.look(b.area.value) });
        b.canvas = h("canvas", { id: "map-canvas", tabindex: "0", role: "img" }); b.floor = h("span", { class: "k" });
        b.info = h("div", { class: "map-info" }); b.exits = h("div", { class: "exits", role: "group", "aria-label": "Exits" });
        const tool = (sign, label, fn) => h("button", { type: "button", "aria-label": label, title: label, click: fn }, sign);
        b.floors = h("div", { class: "map-floors" }, tool("\u25b4", "Floor above", () => b.view.shift(1)), b.floor, tool("\u25be", "Floor below", () => b.view.shift(-1)));
        b.append(h("div", { class: "filters" }, b.area, button("Places", () => Panels.places()), button("Atlas", () => Big.open(), { title: "The map over the whole window (Alt+M)" })), h("div", { class: "map-box" }, b.canvas, h("div", { class: "map-tools" }, tool("+", "Zoom in", () => b.view.glide(1.25)), tool("\u2212", "Zoom out", () => b.view.glide(0.8)), tool("\u2316", "Center on me", () => b.view.centre())), b.floors), b.info, b.exits);
        b.view = Panels.view = new MapView(b.canvas);
        Bus.on("map-info", () => this.draw(b, State.me)); Bus.on("map-found", () => Panels.showFound());
      },
      draw(b, me) {
        const areas = me.areas.slice(); const sig = areas.map((a) => a.key).join("|"); const v = b.view;
        if (b.sig !== sig) { b.sig = sig; clear(b.area); add(b.area, areas.map((a) => h("option", { value: a.key }, a.name))); }
        if (v.area && b.area.value !== v.area) b.area.value = v.area;
        const fs = v.floors(); b.floors.hidden = fs.length < 2; setText(b.floor, String(v.floor === null ? 0 : v.floor)); setAttr(b.floor, "title", v.data ? Atlas.floorName(v.space || v.data.space, v.floor || 0) : null);
        const n = Atlas.chosen; const c = n && Atlas.find(n); const j = Atlas.travel; const mark = Atlas.mark(n); const note = Atlas.note(n);
        const key = JSON.stringify([n, c && [c.name, c.marks], Atlas.at, j.state, j.left, j.name, j.why, mark, note, Atlas.booked(n), Atlas.known]);
        if (b.key !== key) {
          b.key = key; clear(b.info);
          if (Atlas.active()) add(b.info, [h("p", {}, `Traveling to ${j.name}${j.left ? `: ${plural(j.left, "room")} to go` : ""}.`), h("div", { class: "row tight" }, button("Pause", () => Atlas.journey("pause")), button("Stop", () => Atlas.journey("stop")))]);
          else if (j.state === "paused" && !c) add(b.info, [h("p", {}, `Paused on the way to ${j.name}: ${j.why}.`), h("div", { class: "row tight" }, button("Go on", () => Atlas.journey("resume")), button("Stop", () => Atlas.journey("stop")))]);
          else if (c) add(b.info, [h("p", {}, h("strong", {}, c.name), c.terrain ? ` \u00b7 ${c.terrain}` : "", c.marks.length ? ` \u00b7 ${c.marks.map((m) => Atlas.kind(m[0]).name).join(", ")}` : c.flags.length ? ` \u00b7 ${c.flags.map(words).join(", ")}` : "", mark ? ` \u00b7 ${mark.name}` : "", note ? h("em", {}, ` ${note.text}`) : null),
            h("div", { class: "row tight" }, n !== Atlas.at ? button("Go there", () => Atlas.go(n)) : null, button(mark ? "Unmark" : "Mark", () => (mark ? Atlas.unmark(mark) : Panels.mark(c))), button("Note\u2026", () => Panels.note(c)), button("Atlas", () => Big.open({ n })))]);
          else if (Atlas.known === false && Atlas.at) add(b.info, [h("p", { class: "none" }, "This place can't be mapped.")]);
        }
        const exits = Object.keys(me.info.exits || {}).map((x) => DIRS[x] || x);
        keyed(b.exits, exits, (x) => x, (x) => button({ north: "N", south: "S", east: "E", west: "W", northeast: "NE", northwest: "NW", southeast: "SE", southwest: "SW" }[x] || cap(x), () => Game.send(STEP[x] ? x : `go ${x}`, { by: "button" }), { "aria-label": `Go ${x}` }));
        setAttr(b.canvas, "aria-label", `Map of ${(v.data || {}).name || "the area"}. You are in ${me.info.name || "an unknown place"}. Exits: ${exits.join(", ") || "none"}. The rooms are listed under Places.`);
      } },

    occupants: { on: ["occupants"], title: "Here",
      build(b) { b.list = b.appendChild(h("div", { class: "people" })); },
      draw(b, me) {
        const order = ["enemy", "companion", "player", "npc", "someone", "mount", "vehicle", "object"];
        const list = me.things.slice().sort((x, y) => order.indexOf(x.kind) - order.indexOf(y.kind));
        keyed(b.list, list, (t) => t.ref, () => { const el = h("button", { type: "button", class: "person" }, h("span", { class: "sign", "aria-hidden": "true" }), h("span", { class: "n" }), h("span", { class: "k" })); return el; }, (el, t) => {
          setText(el.children[0], { enemy: "\u2694", companion: "\u25c6", player: "\u263b", npc: "\u25cf", someone: "?", mount: "\u25b2", vehicle: "\u25a3", object: "\u25a1" }[t.kind] || "\u00b7");
          setText(el.children[1], `${cap(t.name)}${t.count ? ` \u00d7${t.count}` : ""}`);
          const label = { enemy: "Enemy", companion: t.mine ? "Your companion" : "Companion", player: "Player", npc: "", someone: "", mount: "Mount", vehicle: "Vehicle", object: "" }[t.kind];
          setText(el.children[2], [label, t.condition, t.fighting && t.kind !== "enemy" ? "fighting" : "", t.away ? "away" : ""].filter(Boolean).join(" \u00b7 "));
          el.className = `person is-${t.kind}${me.selected === t.ref ? " chosen" : ""}`;
          setAttr(el, "title", t.short || null);
          el.onclick = () => { if (t.kind !== "object" && t.kind !== "vehicle") { me.selected = t.ref; Panels.refresh("occupants"); } menu(cap(t.name), t.acts.map((a) => [a[0], () => Game.act(a[1])]), t.short && t.short !== t.name ? h("p", {}, cap(t.short)) : null); };
        });
        none(b, list.length, me.dark ? "It is too dark to see." : "Nobody and nothing else is here.");
      } },

    target: { on: ["combat"], title: "Target", auto: (me) => me.combat.engaged,
      build(b) { b.name = b.appendChild(h("p", { class: "big" })); b.bar = b.appendChild(bar()); b.info = b.appendChild(h("p")); b.notes = b.appendChild(h("p", { class: "k" })); b.acts = b.appendChild(h("div", { class: "row tight" })); },
      draw(b, me) {
        const c = me.combat; const t = c.target; const boss = c.boss;
        setText(b.name, t ? cap(t.name) : "No target");
        // (a number only for bosses, whose health the server tells everyone)
        const known = boss && Number.isFinite(boss.health); b.bar.hidden = !known;
        if (known) drawBar(b.bar, { id: "health", name: boss.label || "Health", value: boss.health, max: 100 }, { percent: false });
        setText(b.info, t ? [t.condition, t.distance, c.stance ? `your stance: ${c.stance}` : "", t.rooms ? `${plural(t.rooms, "room")} ${t.direction || "away"}` : ""].filter(Boolean).join(" \u00b7 ") : "");
        setText(b.notes, boss ? [boss.phase ? `Phase ${boss.phase}${boss.phase_label ? `: ${boss.phase_label}` : ""}` : "", boss.target ? `Attacking ${boss.target}` : "", ...boss.notes].filter(Boolean).join(" \u00b7 ") : "");
        keyed(b.acts, me.controls.combat || [], (a) => a[1], (a) => act(a));
      } },

    party: { on: ["party"], title: "Party", auto: (me) => me.party.in_party || me.invites.length > 0,
      build(b) { b.name = b.appendChild(h("p", { class: "k" })); b.asks = b.appendChild(h("div")); b.list = b.appendChild(h("div")); b.acts = b.appendChild(h("div", { class: "row tight" })); },
      draw(b, me) {
        const p = me.party; setText(b.name, p.in_party ? `${p.name || "Party"} \u00b7 ${plural(num(p.size), "member")}` : "");
        const can = (tag) => (me.controls.party || []).filter((a) => (a[2] || "") === tag);
        keyed(b.asks, me.invites, (i) => i.party, (i) => h("div", { class: "ask" }, h("p", {}, `${i.by || "Someone"} invites you to ${i.name || "a party"}.`), h("div", { class: "row tight" }, can("invite").map((a) => act(a, i.by)))));
        keyed(b.list, p.in_party ? me.members : [], (m) => m.name, () => h("div", { class: "member" }, h("button", { type: "button", class: "person" }, h("span", { class: "n" }), h("span", { class: "k" })), h("div", { class: "mini-bars" })), (el, m) => {
          setText(el.firstChild.children[0], `${p.leader === m.name ? "\u2605 " : ""}${m.name}`);
          setText(el.firstChild.children[1], [p.leader === m.name ? "leader" : "", m.online === false ? "disconnected" : "", m.fighting ? "fighting" : "", m.here ? "" : m.location, ...(m.states || [])].filter(Boolean).join(" \u00b7 "));
          toggle(el, "off", m.online === false);
          keyed(el.lastChild, (m.resources || []).slice(0, 4), (r) => r.id, () => bar(), (x, r) => drawBar(x, r, { percent: false }));
          el.firstChild.onclick = () => menu(m.name, [["Tell\u2026", () => Bus.emit("compose", `tell ${m.name} `)], ...can("member").map((a) => [a[0], () => Game.act(a[1], m.name)])], h("p", {}, [m.role, m.mount ? `riding ${m.mount}` : "", (m.companions || []).join(", ")].filter(Boolean).join(" \u00b7 ")));
        });
        keyed(b.acts, p.in_party ? can("") : can("alone").concat(can("").filter((a) => /invite/i.test(a[0]))), (a) => a[1], (a) => act(a));
        none(b, p.in_party || me.invites.length, "You are not in a party.");
      } },

    companions: { on: ["companions"], title: "Companions", auto: (me) => me.companions.size > 0,
      build(b) { b.list = b.appendChild(h("div")); },
      draw(b, me) {
        keyed(b.list, [...me.companions.values()], (c) => c.id, () => h("details", { class: "comp" }, h("summary", {}, h("span", { class: "n" }), h("span", { class: "k" })), h("div", { class: "mini-bars" }), h("dl"), h("div", { class: "row tight" })), (el, c) => {
          const word = (c.name || "").split(" ").pop();
          setText(el.children[0].children[0], cap(c.name || "")); setText(el.children[0].children[1], [c.status, c.fighting ? "fighting" : "", c.here === false ? c.room || "elsewhere" : ""].filter(Boolean).join(" \u00b7 "));
          keyed(el.children[1], c.resources && c.resources.length ? c.resources : c.health !== undefined ? [{ id: "health", name: "Health", value: c.health, max: 100 }] : [], (r) => r.id, () => bar(), drawBar);
          const names = Object.fromEntries(me.stats.map((s) => [s.id, s.abbrev || s.name]));
          const facts = [["Kind", c.category], ["Level", c.level ? `${c.level}${c.next ? ` (${short(c.xp)}/${short(c.next)})` : ""}` : ""], ["Bond", c.bond !== undefined ? `${short(c.bond)}${c.bond_max ? `/${short(c.bond_max)}` : ""}${c.bond_next ? `; ${c.bond_next.name} at ${short(c.bond_next.at)}` : ""}` : ""], ["Behavior", c.mode], ["Doing", c.fighting ? "Fighting" : c.following ? "Following you" : c.here ? "Waiting here" : ""],
            ["Statistics", (c.stats || []).map(([k, v]) => `${names[k] || words(k)} ${short(v)}`).join(", ")], ["Abilities", (c.abilities || []).map((a) => a.name).join(", ")], ["Wearing", (c.worn || []).join(", ")], ["Needs", (c.needs || []).map(([k, v]) => `${k} ${short(v)}`).join(", ")], ["Stage", c.stage], ["Can become", (c.evolutions || []).join(", ")], ["Looks", c.short]].filter((f) => f[1]);
          keyed(el.children[2], facts, (f) => f[0], (f) => h("div", {}, h("dt", {}, f[0]), h("dd")), (x, f) => setText(x.lastChild, f[1]));
          const on = c.status !== "stored" && c.status !== "dismissed" && c.status !== "inactive";
          keyed(el.children[3], (me.controls.companion || []).filter((a) => (a[2] === "inactive" ? !on : on)), (a) => a[1], (a) => act(a, word));
        });
        none(b, me.companions.size, "You have no companions.");
      } },

    vehicle: { on: ["vehicle"], title: "Mount and vehicle", auto: (me) => !!me.vehicle,
      build(b) { b.name = b.appendChild(h("p", { class: "big" })); b.state = b.appendChild(h("p", { class: "k" })); b.bars = b.appendChild(h("div")); b.facts = b.appendChild(h("dl")); b.acts = b.appendChild(h("div", { class: "row tight" })); },
      draw(b, me) {
        const v = me.vehicle; toggle(b, "gone", !v); if (!v) return;
        const m = me.machine && me.machine.id === v.id ? me.machine : null; const mount = m ? m.mount : v.nature === "biological";
        setText(b.name, cap(v.name)); setText(b.state, [v.state, v.controlling ? "you have the controls" : v.position ? `you are ${v.position}` : "", v.combat ? "fighting" : ""].filter(Boolean).join(" \u00b7 "));
        const known = Object.fromEntries((m ? m.resources : []).map((r) => [r.id, r]));
        keyed(b.bars, v.resources.map((r) => ({ ...known[r.id], ...r, name: (known[r.id] || {}).name || r.name })), (r) => r.id, () => bar(), (el, r) => drawBar(el, r, { load: r.id === "heat" }));
        const facts = [...Panels.vesselFacts(v.env), ["Speed", `${short(v.speed)}${v.moving ? ", moving" : ""}`], ["Throttle", mount ? "" : `${Math.round(v.throttle * 100)}%`], ["Movement", v.movement], ["State", (v.states || []).map(words).join(", ")], ["Damaged", v.disabled.map(words).join(", ")], ["Its statistics", m ? m.stats.map((s) => `${s.abbrev || s.name} ${short(s.value)}`).join(", ") : ""],
          ["Weapons", v.weapons.join(", ")], ["Locked on", v.lock], ["Aboard", v.crew.map(([k, l]) => `${k}: ${l.join(", ")}`).join("; ")], ["Parts", v.components.map((c) => `${c.name} ${c.ok === false ? "broken" : `${short(c.condition)}%`}`).join(", ")], ["Cargo", v.cargo ? plural(v.cargo, "item") : ""]].filter((f) => f[1]);
        keyed(b.facts, facts, (f) => f[0], (f) => h("div", {}, h("dt", {}, f[0]), h("dd")), (x, f) => setText(x.lastChild, f[1]));
        keyed(b.acts, [...(me.controls[mount ? "mount" : "vehicle"] || []), ...(v.env ? me.controls.vessel || [] : [])], (a) => a[1], (a) => act(a));
      } },

    journal: { on: ["journal"], title: "Journal",
      build(b) {
        b.tab = "quests"; const tabs = [["quests", "Quests"], ["done", "Completed"], ["skills", "Proficiencies"], ["titles", "Achievements"]];
        b.tabs = b.appendChild(h("div", { class: "subtabs", role: "group", "aria-label": "Journal pages" }, tabs.map(([k, t]) => button(t, () => { b.tab = k; Panels.refresh("journal"); }, { "data-k": k })))); b.list = b.appendChild(h("div"));
      },
      draw(b, me) {
        for (const x of b.tabs.children) { setAttr(x, "aria-pressed", x.dataset.k === b.tab); const t = { quests: "quests", skills: "proficiencies", titles: "achievements" }[x.dataset.k]; if (t) setText(x, Settings.term(t)); }
        const track = arr(Settings.data.words.shortcuts.tracked, 50);
        let rows = []; let empty = "";
        if (b.tab === "quests") {
          rows = me.quests.active.slice().sort((x, y) => track.includes(y.id) - track.includes(x.id)).map((q) => ({ k: `q${q.id}`, title: `${track.includes(q.id) ? "\u2605 " : ""}${q.name}`, text: q.summary, list: q.objectives.map((o) => `${o.done ? "\u2713" : "\u25cb"} ${o.text}`), open: track.includes(q.id) || me.quests.active.length < 4,
            acts: [[track.includes(q.id) ? "Untrack" : "Track", () => { Settings.data.words.shortcuts.tracked = track.includes(q.id) ? track.filter((x) => x !== q.id) : [...track, q.id]; Settings.save("words"); }], ["Details", () => Game.send(`quest info ${q.name}`, { by: "button" })]] }));
          empty = "You have no quests under way.";
        } else if (b.tab === "done") { rows = me.quests.completed.map((q) => ({ k: `d${q.name}`, title: q.name, text: q.times > 1 ? `${q.times} times` : "" })); empty = "You have completed no quests yet."; } else if (b.tab === "skills") {
          rows = me.skills.map((s) => ({ k: s.id, title: s.name, text: `${s.rank || ""} \u00b7 ${short(s.value)}${s.next_at ? `; next rank at ${short(s.next_at)}` : ""}`, bar: { id: s.id, name: words(s.category || ""), value: s.value, max: s.next_at || s.cap || 100 } })); empty = "You have learned no proficiencies yet.";
        } else {
          const a = me.achievements; rows = a.total ? [{ k: "sum", title: `${a.earned} of ${a.total} achievements`, text: `${plural(num(a.points), "point")}`, acts: [["See them all", () => Game.send("achievements", { by: "button" })]] }] : [];
          rows.push(...me.titles.titles.map((t) => ({ k: `t${t.id}`, title: `${t.id === me.titles.equipped ? "\u2605 " : ""}${t.name}`, text: t.id === me.titles.equipped ? "The title you wear" : "", acts: [[t.id === me.titles.equipped ? "Take off" : "Wear", () => Game.send(t.id === me.titles.equipped ? "title none" : `title ${t.name}`, { by: "button" })]] }))); empty = "No achievements or titles yet.";
        }
        keyed(b.list, rows, (r) => r.k, (r) => h("details", { class: "entry" }, h("summary"), h("p"), h("ul", { class: "plain" }), h("div"), h("div", { class: "row tight" })), (el, r) => {
          if (!el.made) { el.made = true; el.open = r.open !== undefined ? r.open : true; }
          setText(el.children[0], r.title); setText(el.children[1], r.text || "");
          keyed(el.children[2], r.list || [], (x) => x, (x) => h("li", {}, x));
          if (r.bar) { if (!el.children[3].firstChild) el.children[3].append(bar()); drawBar(el.children[3].firstChild, r.bar, { percent: false }); }
          const sig = (r.acts || []).map((a) => a[0]).join(); if (el.sig !== sig) { el.sig = sig; clear(el.children[4]); add(el.children[4], (r.acts || []).map((a, i) => button(a[0], () => el.acts[i][1]()))); } el.acts = r.acts;
        });
        none(b, rows.length, empty);
      } },

    techniques: { on: ["techniques", "combat"], title: "Techniques", ticks: true,
      build(b) { b.find = b.appendChild(h("input", { type: "search", placeholder: "Search", "aria-label": "Search techniques", input: () => Panels.refresh("techniques") })); b.list = b.appendChild(h("div")); },
      draw(b, me) {
        const q = b.find.value.toLowerCase();
        keyed(b.list, me.techniques.filter((t) => t.name.toLowerCase().includes(q)).slice(0, 200), (t) => t.name, (t) => draggable(h("button", { type: "button", class: "person" }, h("span", { class: "n" }), h("span", { class: "k" })), () => ({ label: t.name, cmd: `perform ${t.name.toLowerCase()}`, tech: t.name })), (el, t) => {
          const slot = { label: t.name, cmd: `perform ${t.name.toLowerCase()}`, tech: t.name }; const a = Hotbar.about(slot);
          setText(el.children[0], t.name); setText(el.children[1], a.left > 0 ? `ready in ${clock(a.left)}` : a.off ? "not now" : (a.costs || []).join(", ")); toggle(el, "off", !!a.off);
          setAttr(el, "title", a.off || (t.aliases.length ? `Also: ${t.aliases.join(", ")}` : null));
          el.onclick = () => menu(t.name, [["Use", () => Game.send(slot.cmd, { by: "button" })], ["Queue it next", () => Game.send(`queue ${t.name.toLowerCase()}`, { by: "button" })], ["Put on the hotbar\u2026", () => { const p = Hotbar.page(); let i = 0; while (i < 18 && Hotbar.slot(p, i)) i += 1; Hotbar.edit(p, i % 18, slot); }], ["Help", () => Game.send(`help ${t.name.toLowerCase()}`, { by: "button" })]], h("p", {}, [(a.costs || []).length ? `Costs ${a.costs.join(", ")}.` : "", a.total ? `Cooldown ${clock(a.total)}.` : "", a.off || ""].filter(Boolean).join(" ")));
        });
        none(b, me.techniques.length, "You have no techniques.");
      } },

    wallet: { on: ["wallet"], title: "Money", build(b) { b.list = b.appendChild(h("ul", { class: "plain" })); }, draw(b, me) { keyed(b.list, [...me.wallet, ...me.accounts.map((a) => ({ id: `a${a.name}`, text: `${a.name}: ${a.text}` }))], (c) => c.id, () => h("li"), (el, c) => setText(el, c.text)); none(b, me.wallet.length + me.accounts.length, "You have no money."); } }
  },

  boxes: {},

  start() {
    for (const id of PANELS) this.make(id);
    Bus.on("state", (part) => { for (const id of PANELS) if (part === "all" || this.defs[id].on.includes(part)) this.refresh(id); });
    Bus.on("settings", (s) => { if (!s || ["layout", "look", "play", "words", "map"].includes(s)) { this.arrange(); for (const id of PANELS) this.refresh(id); } });
    Bus.on("connection", () => this.arrange());
    setInterval(() => { for (const id of PANELS) if (this.defs[id].ticks) this.refresh(id); }, 1000);
    this.splitters(); this.arrange();
  },

  meters(n) { return n >= 10000 ? `${short(Math.round(n / 100) / 10)} km` : `${short(n)} m`; },

  // Hull, air and water aboard: only what there is something to say about.
  vesselFacts(e) {
    if (!e) return [];
    const s = e.support; const room = (c) => `${c.name}: ${[c.breach ? "breached" : "", c.water ? `${c.water}% water` : "", c.pressure !== null && c.pressure < 0.6 ? `${c.pressure} atm` : "", c.oxygen !== null && c.oxygen < 95 ? `oxygen ${c.oxygen}%` : ""].filter(Boolean).join(", ") || "recovering"}`;
    return [["Outside", [words(e.outside.medium || ""), e.outside.depth ? `${this.meters(e.outside.depth)} deep` : "", e.outside.altitude ? this.meters(e.outside.altitude) : ""].filter(Boolean).join(", ")], ["Heading", e.heading],
      ["Life support", s ? { on: s.level >= 95 ? "working" : `${s.level}%`, reserve: `reserve, ${clock(s.reserve)}`, off: "off" }[s.state] || s.state : ""], ["Water in it", e.flooding ? `${Math.round(e.flooding)}%${e.list ? `, leaning ${e.list}\u00b0` : ""}` : ""],
      ["Compartments", e.rooms.map(room).join("; ")], ["Status", [e.sunk ? "sunk" : "", e.anchored ? "at anchor" : "", e.ballast ? `ballast ${e.ballast}%` : "", e.charging ? "drive charging" : ""].filter(Boolean).join(", ")], ["Drive", e.drive]];
  },

  title(id) { return Settings.term(id === "stats" ? "statistics" : id, this.defs[id].title); },

  make(id) {
    const body = h("div", { class: "body scroll", id: `body-${id}` });
    const head = h("button", { type: "button", class: "fold", "aria-expanded": "true", "aria-controls": `body-${id}`, click: () => { const c = Settings.data.layout.closed; Settings.data.layout.closed = c.includes(id) ? c.filter((x) => x !== id) : [...c, id]; Settings.save("layout"); } });
    const top = h("header", {}, h("h2", {}, head), h("button", { type: "button", class: "mini move", "aria-label": `Arrange ${this.defs[id].title}`, click: () => this.arrangeMenu(id) }, "\u22ee"));
    const el = h("section", { class: "panel", id: `panel-${id}`, "data-panel": id, "aria-label": this.defs[id].title }, top, body);
    Drag.from(top, () => { el.classList.add("lifted"); return { kind: "panel", label: this.title(id), id }; }, () => el.classList.remove("lifted"));
    Drag.onto(el, "panel", (p) => { if (p.id !== id) this.move(p.id, this.side(id), Settings.data.layout[this.side(id)].indexOf(id)); });
    if (window.ResizeObserver) new ResizeObserver(() => { const s = body.style.height; if (s && Settings.data.layout.heights[id] !== s) { Settings.data.layout.heights[id] = s; clearTimeout(this.ht); this.ht = setTimeout(() => Settings.save("layout", true), 500); } }).observe(body);
    this.defs[id].build(body);
    this.boxes[id] = { el, body, head };
  },

  side(id) { return ["left", "right"].find((s) => Settings.data.layout[s].includes(id)) || "hidden"; },
  move(id, side, at) {
    const l = Settings.data.layout; const from = l[this.side(id)].indexOf(id); const same = this.side(id) === side;
    l[this.side(id)] = l[this.side(id)].filter((x) => x !== id);
    if (same && at > from) at -= 1;
    l[side].splice(at === undefined ? l[side].length : clamp(at, 0, l[side].length), 0, id); Settings.save("layout");
  },
  arrangeMenu(id) {
    const s = this.side(id); const l = Settings.data.layout; const i = l[s].indexOf(id);
    menu(`Arrange ${this.title(id)}`, [i > 0 && s !== "hidden" ? ["Move up", () => this.move(id, s, i - 1)] : null, s !== "hidden" && i < l[s].length - 1 ? ["Move down", () => this.move(id, s, i + 2)] : null, s === "left" ? ["Move to the right side", () => this.move(id, "right")] : ["Move to the left side", () => this.move(id, "left")],
      ...(this.defs[id].more ? this.defs[id].more() : []), ["Taller", () => this.grow(id, 60)], ["Shorter", () => this.grow(id, -60)], ["Height that fits", () => { delete l.heights[id]; Settings.save("layout"); }], ["Hide", () => this.move(id, "hidden")]].filter(Boolean));
  },
  grow(id, by) { const b = this.boxes[id].body; Settings.data.layout.heights[id] = `${clamp(b.offsetHeight + by, 60, 900)}px`; Settings.save("layout"); },

  // Puts the panels where the player has them.
  arrange() {
    const l = Settings.data.layout; const app = $("app");
    for (const side of ["left", "right"]) { const col = $(side); let at = null; for (const id of l[side]) { const el = this.boxes[id].el; if (el.parentNode !== col || el.previousSibling !== at) col.insertBefore(el, at ? at.nextSibling : col.firstChild); at = el; } }
    for (const id of l.hidden) { const el = this.boxes[id].el; if (el.parentNode !== $("stash")) $("stash").append(el); }
    for (const id of PANELS) {
      const b = this.boxes[id]; const closed = l.closed.includes(id);
      setText(b.head, this.title(id)); setAttr(b.head, "aria-expanded", !closed); setAttr(b.el, "aria-label", this.title(id)); b.body.hidden = closed;
      const height = /^\d{2,4}px$/.test(l.heights[id] || "") ? l.heights[id] : ""; if (b.body.style.height !== height) b.body.style.height = height;
    }
    app.style.setProperty("--left", `${l.leftWidth}px`); app.style.setProperty("--right", `${l.rightWidth}px`); app.style.setProperty("--chat", `${l.chatHeight}px`);
    toggle(app, "no-left", !l.leftOpen || !l.left.length); toggle(app, "no-right", !l.rightOpen || !l.right.length); toggle(app, "no-chat", !l.chat);
    toggle(app, "events", l.events);
  },

  // Only what can be seen is drawn; the rest catches up when it is shown.
  shown(id) { const b = this.boxes[id]; return !b.body.hidden && b.el.parentNode !== $("stash") && b.el.offsetParent !== null; },
  refresh(id) { Frame.ask(`panel-${id}`, () => this.draw(id)); },
  draw(id) {
    const d = this.defs[id]; const b = this.boxes[id]; const me = State.me;
    if (d.auto) toggle(b.el, "auto-off", !d.auto(me));
    if (this.shown(id)) d.draw(b.body, me);
  },
  all() { for (const id of PANELS) this.refresh(id); },

  splitters() {
    const grab = (bar, key, sign, axis, lo, hi) => {
      const set = (v) => { Settings.data.layout[key] = clamp(Math.round(v), lo, hi); this.arrange(); setAttr(bar, "aria-valuenow", Settings.data.layout[key]); };
      setAttr(bar, "aria-valuemin", lo); setAttr(bar, "aria-valuemax", hi); setAttr(bar, "aria-valuenow", Settings.data.layout[key]);
      bar.addEventListener("pointerdown", (e) => {
        e.preventDefault(); bar.setPointerCapture(e.pointerId); const from = axis === "x" ? e.clientX : e.clientY; const was = Settings.data.layout[key];
        const go = (m) => set(was + sign * ((axis === "x" ? m.clientX : m.clientY) - from));
        const end = () => { bar.removeEventListener("pointermove", go); Settings.save("layout", true); Atlas.paint(); };
        bar.addEventListener("pointermove", go); bar.addEventListener("pointerup", end, { once: true }); bar.addEventListener("pointercancel", end, { once: true });
      });
      bar.addEventListener("keydown", (e) => { const d = { ArrowLeft: axis === "x" ? -16 : 0, ArrowRight: axis === "x" ? 16 : 0, ArrowUp: axis === "y" ? -16 : 0, ArrowDown: axis === "y" ? 16 : 0 }[e.key]; if (d) { e.preventDefault(); set(Settings.data.layout[key] + sign * d); Settings.save("layout", true); } });
    };
    grab($("split-left"), "leftWidth", 1, "x", 180, 520); grab($("split-right"), "rightWidth", -1, "x", 180, 560); grab($("split-chat"), "chatHeight", -1, "y", 80, 600);
    for (const side of ["left", "right"]) Drag.onto($(side), "panel", (p) => this.move(p.id, side));
  },

  // -- items ---------------------------------------------------------------------
  itemRow() { const el = h("button", { type: "button", class: "item" }, h("span", { class: "n" }), h("span", { class: "k" })); return draggable(el, () => { const i = el.item; const use = (i.acts || []).find((a) => /^(eat|drink|use|quaff|read|light)\b/.test(a[1])); const w = i.name.replace(/^(an?|the) /i, ""); return { label: w, cmd: `${use ? use[1].split(" ")[0] : i.worn && i.worn.length ? "remove" : "wear"} ${w.split(" ").pop()}`, tech: "" }; }); },
  drawItem(el, i, worn) {
    el.item = i;
    setText(el.firstChild, `${cap(i.name)}${i.qty > 1 ? ` \u00d7${i.qty}` : ""}`);
    const wear = i.durability && i.durability[1] ? Math.round((100 * i.durability[0]) / i.durability[1]) : null;
    setText(el.lastChild, [i.rarity && !/^common$/i.test(i.rarity) ? i.rarity : "", i.broken || (wear !== null && wear <= 0) ? "broken" : wear !== null && wear < 100 ? `${wear}%` : "", i.reserved ? "in use" : "", worn && i.active === false ? "no effect" : ""].filter(Boolean).join(" \u00b7 "));
    el.className = `item tier${i.tier !== undefined ? ` t${clamp(Math.round(i.tier), 0, 6)}` : ""}${i.broken ? " broken" : ""}`;
    el.onclick = () => this.item(el.item);
  },
  item(i) {
    const facts = [["Rarity", i.rarity], ["Quality", i.quality], ["Kind", [i.category, i.kind].filter(Boolean).map(words).join(", ")], ["Condition", i.durability ? `${i.condition || ""} ${short(i.durability[0])}/${short(i.durability[1])}` : i.condition], ["Weight", i.weight !== undefined ? `${short(i.weight)}${i.qty > 1 ? ` each, ${short(i.weight * i.qty)} in all` : ""}` : ""],
      ["Worn on", (i.worn && i.worn.length ? i.worn : i.slots || []).join(", or ")], ["Rank", (i.ranks || []).map((r) => `${r[0]}: ${r[1]}`).join(", ")], ["Set", (i.sets || []).join(", ")], ["Enhancements", (i.enhancements || []).map((e) => `${e[0]} ${e[1]}`).join(", ")], ["Capacity", i.capacity ? `${short(i.capacity[0])}/${short(i.capacity[1])}` : ""],
      ["Sockets", (i.sockets || []).map((s) => `${s.type}: ${s.filled.length}/${s.count}${s.filled.length ? ` (${s.filled.join(", ")})` : ""}`).join("; ")], ["Resonance", (i.resonance || []).map((r) => `${r[0]} ${short(r[1])}`).join(", ")], ["Ascension", i.ascension ? i.ascension.name || `Tier ${i.ascension.tier}` : ""], ["Bound", i.bound ? "Yes" : ""]].filter((f) => f[1] && String(f[1]).trim());
    menu(cap(i.name), (i.acts || []).map((a) => [a[0], () => Game.act(a[1])]), h("dl", {}, facts.map((f) => h("div", {}, h("dt", {}, f[0]), h("dd", {}, f[1])))));
  },
  stat(s) {
    const d = s.effective - s.natural;
    Dialog.open(s.name, [h("dl", {}, [["Natural", `${short(s.natural)}${s.natural_rank ? ` (${s.natural_rank})` : ""}`], ["Now", `${short(s.effective)}${s.effective_rank ? ` (${s.effective_rank})` : ""}`], ["Change", d ? `${d > 0 ? "+" : "\u2212"}${short(Math.abs(d))}` : "none"], ["Modifiers", s.modifiers ? String(s.modifiers) : ""], ["Progress", s.progression ? short(s.progression) : ""]].filter((f) => f[1]).map((f) => h("div", {}, h("dt", {}, f[0]), h("dd", {}, f[1])))),
      h("div", { class: "row" }, button("Where it comes from", () => Game.send(`stats ${s.name.toLowerCase()}`, { by: "button" })))], { class: "small" });
  },

  // -- the map's dialogs ------------------------------------------------------------
  // Marks and notes are kept with the character by the game itself.
  ask(title, label, value, max, done) {
    const box = h("input", { maxlength: String(max), "aria-label": label, value }); const ok = () => { const v = box.value.trim(); d.close(); done(v); };
    box.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); ok(); } });
    const d = Dialog.open(title, [h("label", {}, label, box), h("div", { class: "row" }, h("button", { type: "button", class: "main", click: ok }, "Save"))], { class: "small" }); box.focus(); box.select();
  },
  mark(r) { this.ask(`Mark: ${r.name}`, "What do you want to call it?", r.name.replace(/[^\p{L}\p{N} '-]/gu, "").slice(0, 32).trim(), 32, (v) => { if (v) Atlas.setMark(r, v); }); },
  note(r) { this.ask(`Note: ${r.name}`, "Your note (empty removes it)", (Atlas.note(r.n) || {}).text || "", 200, (v) => { if (v || Atlas.note(r.n)) Atlas.setNote(r, v); }); },
  // Marks and notes earlier versions kept in this browser: given to the
  // character when the player says so, and only then taken out of here.
  older() {
    const m = Settings.data.map; const marks = Object.entries(m.points).slice(0, 100); const notes = Object.entries(m.notes).slice(0, 100); if (!marks.length && !notes.length) return null;
    return h("div", {}, h("p", { class: "k" }, `${plural(marks.length + notes.length, "mark or note", "marks and notes")} from an earlier version ${marks.length + notes.length === 1 ? "is" : "are"} kept in this browser only.`), button("Keep them with my character", (e) => {
      e.target.disabled = true; const jobs = [...marks.map(([n, name]) => () => { Atlas.setMark({ n: num(n), name: str(name, 80) }, str(name, 80).replace(/[^\p{L}\p{N} '-]/gu, "").slice(0, 32).trim() || "mark"); delete m.points[n]; }), ...notes.map(([n, t]) => () => { Atlas.setNote({ n: num(n), name: "a place" }, str(t, 200)); delete m.notes[n]; })];
      const next = () => { const f = jobs.shift(); if (!f) return; f(); Settings.save("map", true); setTimeout(next, 400); }; next();
    }));
  },
  places() {
    const a = this.view.data; const m = Atlas.mine;
    const go = (n, name, where) => button(name, () => { d.close(); Atlas.go(num(n)); }, where ? { "aria-label": `${name}, ${where}` } : {});
    const f = h("input", { type: "search", placeholder: "Search everywhere you have been", "aria-label": "Search everywhere you have been" }); this.foundList = h("div", { class: "picks", "aria-live": "polite" });
    const list = (title, rows) => (rows.length ? [h("h3", {}, title), h("div", { class: "picks" }, rows)] : []);
    const here = h("div", {}, this.older(), list("Marked", m.marks.map((x) => go(x.n, x.name, x.where))), list("Bookmarks", m.bookmarks.map((x) => go(x.n, x.name))), list("Saved routes", m.routes.map((x) => button(x.name, () => { d.close(); Game.send(`travel ${x.name}`, { by: "button" }); }))),
      h("h3", {}, a ? a.name : "This area"), h("div", { class: "picks" }, a ? [...a.rooms.values()].sort((x, y) => x.name.localeCompare(y.name)).slice(0, 400).map((r) => go(r.n, r.name, r.n === Atlas.at ? "you are here" : "")) : null));
    let t = null; f.addEventListener("input", () => { clearTimeout(t); here.hidden = !!f.value.trim(); if (!here.hidden) clear(this.foundList); t = setTimeout(() => f.value.trim() && Atlas.search(f.value), 350); });
    const d = Dialog.open("Places", [f, this.foundList, here], { class: "small" }); this.foundIn = d;
  },
  showFound() {
    if (!this.foundList || !this.foundList.isConnected) return;
    const r = Atlas.results ? Atlas.results.rooms : []; clear(this.foundList);
    add(this.foundList, r.length ? r.map((x) => h("button", { type: "button", click: () => { this.foundIn.close(); if (this.view.area !== x.area) this.view.look(x.area); Atlas.chosen = x.n; Atlas.go(x.n); } }, x.name, h("small", {}, x.where))) : h("p", { class: "none" }, "You have been nowhere with that name."));
  }
};
