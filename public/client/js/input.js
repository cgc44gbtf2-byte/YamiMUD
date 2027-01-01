// The command line: history, completion, aliases, writing several lines.

// Commands whose words are never remembered, shown or logged.
const SECRET = /^\s*(password|bootstrap)\b/i;

const Input = {
  history: [], at: -1, draft: "", choices: [], pick: -1,

  start() {
    this.box = $("cmd"); this.secret = $("secret"); this.list = $("suggest"); this.form = $("cmdform");
    this.form.addEventListener("submit", (e) => { e.preventDefault(); this.submit(); });
    this.box.addEventListener("keydown", (e) => this.key(e));
    this.box.addEventListener("input", () => { this.size(); this.suggest(); });
    this.box.addEventListener("blur", () => setTimeout(() => this.close(), 150));
    this.secret.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); this.submit(); } });
    $("multi").addEventListener("click", () => this.setMulti(!this.multi));
    $("history-open").addEventListener("click", () => this.search());
    Bus.on("compose", (t) => this.compose(t));
    Bus.on("Yami.Input", (d) => this.mask(!!obj(d).masked));
    Bus.on("connection", ({ state }) => { if (state !== "open") this.mask(false); });
    Bus.on("character", () => { this.history = Settings.who ? arr(Box.get(Settings.key("history"), []), 200).map((x) => str(x, LINE_MAX)) : []; this.at = -1; });
    this.size();
  },

  // While a password is asked for: another field, which the browser hides,
  // and which this file empties and forgets.
  mask(on) {
    Game.masked = on;
    this.secret.hidden = !on; this.box.hidden = on; this.close();
    this.secret.value = "";
    if (on && $("signin").hidden) this.secret.focus();
  },

  compose(text) {
    const gap = text.indexOf("  ");
    this.box.value = gap >= 0 ? text : `${text}`;
    this.size(); Bus.emit("show", "game");
    this.box.focus();
    const at = gap >= 0 ? gap + 1 : text.length;
    this.box.setSelectionRange(at, at);
  },

  focus() { (Game.masked ? this.secret : this.box).focus(); },
  size() { this.box.style.height = "auto"; this.box.style.height = `${Math.min(this.box.scrollHeight + 2, 180)}px`; if (!this.multi && this.box.value.includes("\n")) this.setMulti(true); },

  // Several lines: Enter makes a new one, and only Ctrl+Enter or the Send
  // button sends, so half a description can't go by accident.
  setMulti(on) {
    this.multi = on;
    setAttr($("multi"), "aria-pressed", on); toggle(this.form, "several", on);
    this.box.placeholder = on ? "Several lines: Ctrl+Enter or Send sends them" : "Type a command";
    if (!on && this.box.value.includes("\n")) this.box.value = this.box.value.replace(/\n+/g, " ");
    this.box.focus(); this.box.style.height = "auto"; this.box.style.height = `${Math.min(this.box.scrollHeight + 2, 180)}px`;
  },

  submit() {
    if (Game.masked) { const v = this.secret.value; this.secret.value = ""; Game.send(v, { secret: true }); return; }
    const text = this.box.value;
    this.close();
    if (Net.state !== "open") { Bus.emit("notice", "Not connected: nothing was sent."); return; } // (and what was typed stays)
    this.box.value = ""; this.at = -1;
    if (this.multi) {
      const lines = text.replace(/\n+$/, "").split("\n").slice(0, 60);
      this.setMulti(false);
      // (as the server takes them, not all at once)
      lines.forEach((l, i) => setTimeout(() => Game.send(l, { by: "typed" }), i * 120));
      return;
    }
    this.size();
    Bus.emit("typed");
    if (SECRET.test(text)) { Game.send(text, { secret: true }); return; }
    if (text.trim()) this.remember(text);
    const out = Alias.expand(text);
    if (out.error) { Bus.emit("notice", out.error); return; }
    for (const c of out.lines) Game.send(c);
    Terminal.bottom();
  },

  remember(text) {
    this.history = this.history.filter((x) => x !== text); this.history.push(text);
    if (this.history.length > 200) this.history.shift();
    if (Settings.who) Box.set(Settings.key("history"), this.history);
  },

  key(e) {
    if (e.isComposing) return;
    const open = !this.list.hidden;
    if (e.key === "Enter" && !e.shiftKey) {
      if (this.multi && !(e.ctrlKey || e.metaKey)) return;
      e.preventDefault();
      if (open && this.pick >= 0) { this.take(this.choices[this.pick]); return; }
      this.submit();
    } else if (e.key === "Enter") { this.multi = true; setTimeout(() => this.setMulti(true));
    } else if (e.key === "Tab" && !e.shiftKey && !this.multi) {
      if (!this.box.value.trim()) return; // (an empty line: Tab moves on, as everywhere)
      if (!open) this.suggest(true);
      if (!this.choices.length) return;
      e.preventDefault();
      if (this.choices.length === 1) this.take(this.choices[0]); else this.move(1);
    } else if (open && (e.key === "ArrowDown" || e.key === "ArrowUp") && this.pick >= 0) { e.preventDefault(); this.move(e.key === "ArrowDown" ? 1 : -1);
    } else if (e.key === "ArrowUp" && !this.box.value.slice(0, this.box.selectionStart).includes("\n") && !this.multi) { e.preventDefault(); this.back(1);
    } else if (e.key === "ArrowDown" && !this.multi) { if (open) { e.preventDefault(); this.move(1); } else if (this.at >= 0) { e.preventDefault(); this.back(-1); }
    } else if (e.key === "Escape") { if (open) { e.preventDefault(); e.stopPropagation(); this.close(); }
    } else if (e.key === "r" && e.ctrlKey) { e.preventDefault(); this.search();
    } else if (e.key === "PageUp" || e.key === "PageDown") { e.preventDefault(); Terminal.page(e.key === "PageUp" ? -1 : 1); }
  },

  back(step) {
    if (!this.history.length) return;
    if (this.at < 0) this.draft = this.box.value;
    this.at = clamp(this.at + step, -1, this.history.length - 1);
    this.box.value = this.at < 0 ? this.draft : this.history[this.history.length - 1 - this.at];
    this.close(); this.size();
    this.box.setSelectionRange(this.box.value.length, this.box.value.length);
  },

  search() {
    const field = h("input", { type: "search", "aria-label": "Search earlier commands", placeholder: "Search earlier commands", autocomplete: "off" });
    const list = h("div", { class: "picks", role: "group", "aria-label": "Earlier commands" });
    const draw = () => {
      const q = field.value.toLowerCase();
      const hits = [...this.history].reverse().filter((x) => x.toLowerCase().includes(q)).slice(0, 60);
      clear(list); add(list, hits.length ? hits.map((x) => h("button", { click: () => { d.close(); this.compose(x); } }, x)) : [h("p", { class: "none" }, "No earlier command has those words.")]);
    };
    field.addEventListener("input", draw);
    field.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); const b = list.querySelector("button"); if (b) b.click(); } });
    const d = Dialog.open("Earlier commands", [field, list, h("div", { class: "row" }, h("button", { click: () => { this.history = []; Box.drop(Settings.key("history")); draw(); } }, "Forget them all"))]);
    draw(); field.focus();
  },

  // -- completion ------------------------------------------------------------

  // What could be meant by the word being typed, best first: commands for
  // the first word; then what that command is about.
  options(text) {
    const m = text.match(/^(\s*)(\S*)$/);
    const me = State.me;
    if (m) {
      const w = m[2].toLowerCase();
      if (!w) return [];
      const out = [];
      for (const a of Object.keys(Settings.data.words.aliases)) out.push([a, "your alias"]);
      for (const x of Object.keys(me.info.exits || {})) out.push([DIRS[x] || x, "exit"]);
      for (const c of me.commands) { out.push([c.name, c.usage || c.category]); for (const a of c.aliases) out.push([a, `${c.name}`]); }
      return this.rank(out, w).map(([v, note]) => ({ value: v, note, start: m[1].length }));
    }
    const verb = text.trim().split(/\s+/)[0].toLowerCase();
    const start = text.search(/\S+$/) < 0 ? text.length : text.search(/\S+$/);
    const word = text.slice(start).toLowerCase();
    const cmd = me.commands.find((c) => c.name === verb || c.aliases.includes(verb));
    const name = cmd ? cmd.name : verb;
    const out = [];
    const noun = (n) => n.toLowerCase().replace(/^(an?|the) /, "").split(/\s+/).pop().replace(/[^\p{L}\p{N}'-]/gu, "");
    const things = (kinds) => me.things.filter((t) => !kinds || kinds.includes(t.kind)).forEach((t) => out.push([noun(t.name), t.name]));
    const carried = (test) => [...me.items.values()].filter(test || (() => true)).forEach((i) => out.push([noun(i.name), i.name]));
    if (["perform", "queue", "autotech", "alias"].includes(name)) for (const t of me.techniques) out.push([t.name.toLowerCase(), "technique"]);
    if (["tell", "party", "pay", "duel", "spar", "trade", "assist", "introduce"].includes(name)) { for (const p of me.members) out.push([p.name, "party"]); things(["player"]); }
    if (["wear", "drop", "give", "put", "split", "enhance", "sell", "learn", "socket", "consign", "eat", "drink", "appraise", "salvage"].includes(name)) carried((i) => !i.worn.length);
    if (name === "remove") carried((i) => i.worn.length);
    if (["look", "examine", "inspect", "get", "attack", "target", "consider", "talk", "open", "close", "read", "mount", "board", "pilot", "shoot", "follow", "perform", "aim", "throw", "give", "feed", "capture", "use"].includes(name)) things();
    if (["look", "examine", "inspect", "read", "open", "throw"].includes(name)) carried();
    if (name === "companion" || name === "feed") for (const c of me.companions.values()) out.push([noun(c.name || ""), c.name]);
    if (name === "help") for (const c of me.commands) out.push([c.name, "help"]);
    if (["go", "look", "open", "close", "flee", "fire"].includes(name)) for (const x of Object.keys(me.info.exits || {})) out.push([DIRS[x] || x, "exit"]);
    if (!word && !out.length) return [];
    return this.rank(out, word).map(([v, note]) => ({ value: v, note, start }));
  },

  rank(list, w) {
    const seen = new Set(); const first = []; const later = [];
    for (const [v, note] of list) {
      const s = v.toLowerCase();
      if (!v || seen.has(s) || s === w) continue;
      if (s.startsWith(w)) { seen.add(s); first.push([v, note]); } else if (w.length > 1 && (s.includes(w) || String(note).toLowerCase().includes(w)) && later.length < 8) { seen.add(s); later.push([v, note]); }
    }
    return first.concat(later).slice(0, 8);
  },

  suggest(asked) {
    const at = this.box.selectionStart;
    if (this.multi || at !== this.box.value.length || (!asked && this.box.value.trim().length < 2)) return this.close();
    this.choices = this.options(this.box.value);
    this.pick = -1;
    if (!this.choices.length) return this.close();
    clear(this.list);
    this.choices.forEach((c, i) => this.list.append(h("li", { role: "option", id: `opt-${i}`, "aria-selected": "false", mousedown: (e) => { e.preventDefault(); this.take(c); } }, h("b", {}, c.value), h("span", {}, c.note || ""))));
    this.list.hidden = false; setAttr(this.box, "aria-expanded", "true");
  },
  move(d) {
    this.pick = (this.pick + d + this.choices.length) % this.choices.length;
    [...this.list.children].forEach((li, i) => { setAttr(li, "aria-selected", i === this.pick); if (i === this.pick && li.scrollIntoView) li.scrollIntoView({ block: "nearest" }); });
    setAttr(this.box, "aria-activedescendant", `opt-${this.pick}`);
  },
  take(c) { this.box.value = `${this.box.value.slice(0, c.start)}${c.value} `; this.close(); this.size(); this.box.focus(); },
  close() { this.list.hidden = true; this.choices = []; this.pick = -1; setAttr(this.box, "aria-expanded", "false"); setAttr(this.box, "aria-activedescendant", null); }
};

// The player's own short words: "gg" -> "get all; put all in bag". $1..$9
// are the words typed after it, $* all of them. What an alias becomes is
// sent as it is: aliases inside aliases are not looked up, so one can't run
// into itself.
const Alias = {
  MAX: 10,
  valid(name) { return /^[\p{L}\p{N}_.!-]{1,20}$/u.test(name) && !/^(__proto__|constructor|prototype)$/.test(name); },
  expand(text) {
    const m = text.trim().match(/^(\S+)\s*([\s\S]*)$/);
    const map = Settings.data.words.aliases;
    if (!m || !Object.prototype.hasOwnProperty.call(map, m[1])) return { lines: [line(text)] };
    const args = m[2].split(/\s+/).filter(Boolean);
    const body = String(map[m[1]]);
    const used = /\$[1-9*]/.test(body);
    const lines = body.split(";").map((p) => line(p.replace(/\$([1-9*])/g, (_, d) => (d === "*" ? m[2] : args[d - 1] || "")).trim())).filter(Boolean);
    if (!used && m[2] && lines.length) lines[lines.length - 1] = line(`${lines[lines.length - 1]} ${m[2]}`);
    if (lines.length > this.MAX) return { lines: [], error: `The alias "${m[1]}" has more than ${this.MAX} commands and was not run.` };
    return { lines };
  }
};

const DIRS = { n: "north", s: "south", e: "east", w: "west", ne: "northeast", nw: "northwest", se: "southeast", sw: "southwest", u: "up", d: "down" };
