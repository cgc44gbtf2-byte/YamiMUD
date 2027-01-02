// Communication tabs, notifications and the player's own logs.

const TABS = [["all", "All"], ["gameplay", "Gameplay"], ["combat", "Combat"], ["general", "General"], ["tells", "Tells"], ["party", "Party"], ["faction", "Faction"],
  ["trade", "Trade"], ["roleplay", "Roleplay"], ["system", "System"], ["quests", "Quests"], ["companions", "Companions"], ["vehicles", "Vehicles"], ["loot", "Loot"],
  ["money", "Money"], ["world", "World"], ["dialogue", "Conversations"]];
const TAB_IDS = TABS.map((t) => t[0]);
// What a line is about (as the server says) and the tab that gathers it.
const FEEDS = { combat: "combat", system: "system", quest: "quests", companion: "companions", vehicle: "vehicles", loot: "loot", economy: "money", faction: "faction",
  environment: "world", survival: "world", dialogue: "dialogue" };
// Those a player may take out of the running text. What one may have to act
// on at once (fights, weather and places, hunger and heat, the server) stays.
const MOVABLE = { quest: "Quests and progress", companion: "Companions", vehicle: "Mounts and vehicles", loot: "Loot", economy: "Money and trade", faction: "Factions and territories" };
// Only in its tab? An answer to one's own command is always in the text too.
const apart = (kind) => Object.prototype.hasOwnProperty.call(MOVABLE, kind) && Settings.data.chat.routes[kind] === "feed";
const LOGS = { gameplay: "Gameplay", combat: "Combat", communications: "Communications", roleplay: "Roleplay", system: "System messages" };

const Chat = {
  KEEP: 400, lists: Object.fromEntries(TAB_IDS.map((t) => [t, []])), unread: {}, seq: 0, query: "",

  start() {
    this.box = $("chat-list"); this.tabs = $("chat-tabs");
    $("chat-more").addEventListener("click", () => this.others());
    this.search = $("chat-search");
    this.search.addEventListener("input", () => { this.query = this.search.value.trim().toLowerCase(); this.redraw(); });
    this.tabs.addEventListener("keydown", (e) => {
      const d = { ArrowRight: 1, ArrowLeft: -1, Home: -99, End: 99 }[e.key];
      if (!d) return;
      e.preventDefault();
      const open = this.visible(); const i = open.indexOf(this.tab());
      const to = Math.abs(d) === 99 ? (d < 0 ? 0 : open.length - 1) : (i + d + open.length) % open.length;
      this.show(open[to]); this.tabs.querySelector("[aria-selected=true]").focus();
    });
    Bus.on("Comm.Channel.Text", (d) => this.said(obj(d)));
    Bus.on("line", (l) => this.line(l));
    Bus.on("notice", (t) => this.put({ tabs: ["system"], text: t, who: "", ch: "" }));
    Bus.on("character", () => { for (const t of TAB_IDS) this.lists[t] = []; this.unread = {}; this.redraw(); this.drawTabs(); });
    Bus.on("settings", (s) => { if (!s || s === "chat") { this.drawTabs(); this.redraw(); } });
    this.drawTabs();
  },

  tab() { return TAB_IDS.includes(Settings.data.chat.tab) ? Settings.data.chat.tab : "all"; },
  // The tabs in the row: those the player keeps there, the open one, and any
  // with something unread. The others are under "More".
  visible() { const now = this.tab(); return TAB_IDS.filter((t) => t === "all" || t === now || this.unread[t] || Settings.data.chat.pins.includes(t)); },
  others() { const row = this.visible(); menu("Communication", TABS.filter(([t]) => !row.includes(t)).map(([t, n]) => [n, () => this.show(t)]).concat([["Choose the tabs\u2026", () => Prefs.open("chat")]])); },
  // A channel's tab: the player's choice, the game's, or "general".
  tabOf(ch) { const t = Settings.data.chat.tabs[ch] || Settings.welcome.tabs[ch] || "general"; return TAB_IDS.includes(t) ? t : "general"; },

  // Something someone said, as the server's structured message has it.
  said(d) {
    const ch = str(d.channel, 40); const who = str(d.talker, 60); const text = str(d.text, 2000);
    if (!text) return;
    const tab = this.tabOf(ch);
    const mine = who === State.me.name;
    this.put({ tabs: [tab], text, who, ch, mine });
    Logs.add(tab === "roleplay" ? "roleplay" : tab === "system" ? "system" : "communications", text, tab === "system");
    const n = Settings.data.chat.notify;
    if (mine) return;
    if (tab === "tells" && n.tells) Toasts.show({ text, kind: "info", title: `Tell from ${who}` });
    else if (n.mentions && State.me.name && new RegExp(`(^|[^\\p{L}])${State.me.name.replace(/[^\p{L}\p{N}]/gu, "")}($|[^\\p{L}])`, "iu").test(text.replace(who, ""))) Toasts.show({ text, kind: "info", title: "Someone said your name" });
  },

  line(l) {
    if (!l.plain.trim() || l.kind === "chat") return; // (what is said comes by itself)
    if (!State.me.playing) return;
    const own = Object.prototype.hasOwnProperty.call(FEEDS, l.kind) ? FEEDS[l.kind] : "gameplay";
    const tabs = ["combat", "system", "gameplay"].includes(own) ? [own] : [own, "gameplay"];
    this.put({ tabs, text: l.plain, who: "", ch: "", k: l.k, quiet: !apart(l.kind) || l.reply });
    Logs.add(tabs[tabs.length - 1], l.plain, l.staff);
    if (l.k === "telegraph" && Settings.data.chat.notify.warnings) Toasts.show({ text: l.plain, kind: "warn", title: "Warning" });
  },

  put(m) {
    m.id = ++this.seq; m.t = Date.now();
    const now = this.tab();
    for (const t of ["all", ...m.tabs]) {
      // ("All" is all that is said: the game's own text is in the terminal)
      if (t === "all" && (m.quiet || m.tabs.includes("gameplay"))) continue;
      const list = this.lists[t];
      list.push(m);
      if (list.length > this.KEEP) list.splice(0, list.length - this.KEEP);
      if (t === now) this.fresh = (this.fresh || []).concat(m);
      else if (!m.mine && !m.quiet && t !== "all" && t !== "system" && t !== "gameplay") this.unread[t] = (this.unread[t] || 0) + 1;
    }
    Frame.ask("chat", () => { this.append(); this.drawTabs(); });
  },

  matches(m) { return !this.query || `${m.who} ${m.text}`.toLowerCase().includes(this.query); },

  append() {
    const list = this.fresh || []; this.fresh = [];
    if (!list.length) return;
    const empty = this.box.querySelector(":scope > .none"); if (empty) empty.remove();
    const stuck = this.box.scrollHeight - this.box.scrollTop - this.box.clientHeight < 30;
    for (const m of list) if (this.matches(m)) this.box.append(this.row(m));
    while (this.box.childElementCount > this.KEEP) this.box.firstElementChild.remove();
    if (stuck) this.box.scrollTop = this.box.scrollHeight;
  },

  row(m) {
    const el = h("div", { class: `msg${m.k ? ` k-${m.k}` : ""}`, "data-tab": m.tabs[0] });
    if (Settings.data.chat.times) el.append(h("time", { datetime: new Date(m.t).toISOString() }, new Date(m.t).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })), " ");
    el.append(h("span", { class: "said" }, m.text));
    if (m.tabs[0] === "tells" && !m.mine && m.who) el.append(" ", h("button", { class: "mini", "aria-label": `Reply to ${m.who}`, click: () => Bus.emit("compose", `tell ${m.who} `) }, "Reply"));
    return el;
  },

  redraw() {
    if (!this.box) return;
    this.fresh = [];
    clear(this.box);
    const list = this.lists[this.tab()].filter((m) => this.matches(m));
    for (const m of list) this.box.append(this.row(m));
    if (!list.length) this.box.append(h("p", { class: "none" }, this.query ? "Nothing here has those words." : "Nothing yet."));
    this.box.scrollTop = this.box.scrollHeight;
  },

  show(t) {
    Settings.data.chat.tab = t; Settings.save("chat", true);
    this.unread[t] = 0; this.redraw(); this.drawTabs();
  },

  drawTabs() {
    const now = this.tab();
    keyed(this.tabs, this.visible(), (t) => t, (t) => h("button", { role: "tab", id: `tab-${t}`, "aria-controls": "chat-list", click: () => this.show(t) }, h("span", {}, TABS.find((x) => x[0] === t)[1]), h("b", { class: "count" })), (el, t) => {
      setAttr(el, "aria-selected", t === now); el.tabIndex = t === now ? 0 : -1;
      const n = this.unread[t] || 0; const b = el.lastChild;
      setText(b, n ? (n > 99 ? "99+" : n) : ""); setAttr(b, "aria-label", n ? `${n} unread` : null);
    });
    setAttr(this.box, "aria-labelledby", `tab-${now}`);
    const total = Object.values(this.unread).reduce((a, b) => a + b, 0);
    const nav = $("nav-chat-count"); if (nav) setText(nav, total ? Math.min(total, 99) : "");
  }
};

// Short notices at the edge of the screen; also spoken.
const Toasts = {
  show({ text, title, kind }) {
    const box = $("toasts");
    const el = h("div", { class: `toast ${kind || "info"}` }, title ? h("strong", {}, title) : null, h("span", {}, str(text, 300)), h("button", { class: "mini", "aria-label": "Dismiss", click: () => el.remove() }, "\u00d7"));
    box.append(el);
    while (box.childElementCount > 4) box.firstElementChild.remove();
    setTimeout(() => el.remove(), 8000);
    announce(title ? `${title}: ${text}` : text, kind === "bad" || kind === "warn");
    if (Settings.data.chat.notify.desktop && document.hidden && "Notification" in window && Notification.permission === "granted") {
      try { new Notification(title || Settings.welcome.title || "Game", { body: str(text, 200), silent: true }); } catch (e) { /* not on this device */ }
    }
  }
};
Bus.on("toast", (t) => Toasts.show(t));
Bus.on("character", () => { for (const id of ["toasts", "say", "say-now"]) clear($(id)); });

// Logs the player asked for: kept in this browser only, a bounded number of
// lines each, never what staff commands or staff channels say, and nothing
// that was typed while the server had the input hidden.
const Logs = {
  MAX: 4000, SIZE: 400000, held: {}, due: false,
  key(kind) { return `yami.${Settings.game}.${Settings.who || "_"}.log.${kind}`; },
  add(kind, text, staff) {
    if (staff || !Settings.data.logs[kind] || !State.me.playing || Game.masked) return;
    (this.held[kind] = this.held[kind] || []).push(`${new Date().toISOString().slice(0, 19).replace("T", " ")}  ${text}`);
    if (!this.due) { this.due = true; setTimeout(() => this.flush(), 4000); }
  },
  flush() {
    this.due = false;
    for (const [kind, list] of Object.entries(this.held)) {
      if (!list.length) continue;
      let all = arr(Box.get(this.key(kind), []), this.MAX * 2).concat(list).slice(-this.MAX);
      while (all.length > 100 && all.reduce((n, l) => n + l.length + 4, 0) > this.SIZE) all = all.slice(Math.ceil(all.length / 5));
      this.held[kind] = [];
      if (!Box.set(this.key(kind), all)) { Settings.data.logs[kind] = false; Bus.emit("notice", `The ${LOGS[kind].toLowerCase()} log is full or can't be kept in this browser; it has been switched off.`); }
    }
  },
  lines(kind) { this.flush(); return arr(Box.get(this.key(kind), []), this.MAX); },
  wipe(kind) { this.held[kind] = []; Box.drop(this.key(kind)); },
  save(kind) {
    const text = `${this.lines(kind).join("\n")}\n`;
    const url = URL.createObjectURL(new Blob([text], { type: "text/plain" }));
    const a = document.createElement("a");
    a.href = url; a.download = `${Settings.game}-${Settings.who || "log"}-${kind}.txt`;
    document.body.append(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  }
};
window.addEventListener("pagehide", () => Logs.flush());
