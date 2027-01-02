// How the client looks and behaves for this player: themes, sizes, layout,
// keys, aliases. Kept in the browser, apart for each game and each character.

const PRESETS = {
  // The engine's own: the black, ruby and white of its logo.
  yamimud: {
    name: "YamiMUD", font: "clean", title_font: "angular", text_font: "mono",
    colors: { background: "#050506", surface: "#0b0b0d", panel: "#111114", raised: "#1b1b20", border: "#2c2c33", border_strong: "#5a2430",
      text: "#f2f2f4", muted: "#a2a2ab", accent: "#ff3350", accent_text: "#140004", button: "#d4002a", button_text: "#ffffff", link: "#ff8a9c", good: "#7fd18b", warn: "#ffcf5c", bad: "#ff9466",
      info: "#8fbfe6", terminal: "#000000", terminal_text: "#ececf0", input: "#08080a", focus: "#ffffff" }
  },
  dark_fantasy: {
    name: "Dark Fantasy", font: "clean", text_font: "mono",
    colors: { background: "#121316", surface: "#17191d", panel: "#1b1e23", raised: "#242830", border: "#343a44", border_strong: "#5a5f69",
      text: "#d8d4c9", muted: "#9a9a96", accent: "#c9a961", accent_text: "#17130a", link: "#d9c08a", good: "#8fbf7f", warn: "#e0b45c", bad: "#e07a6c",
      info: "#86b0cc", terminal: "#0e0f12", terminal_text: "#d6d3ca", input: "#101216", focus: "#e6c675" }
  },
  classic_terminal: {
    name: "Classic Terminal", font: "mono", text_font: "mono",
    colors: { background: "#000000", surface: "#050505", panel: "#080808", raised: "#151515", border: "#2f3a2f", border_strong: "#5a7a5a",
      text: "#c8d8c8", muted: "#8fa08f", accent: "#66d17a", accent_text: "#001a06", link: "#8fe39d", good: "#66d17a", warn: "#e3c94f", bad: "#ff7b6b",
      info: "#6cc4d9", terminal: "#000000", terminal_text: "#d0d8d0", input: "#000000", focus: "#a8f0b4" }
  },
  high_contrast: {
    name: "High Contrast", font: "system", text_font: "mono",
    colors: { background: "#000000", surface: "#000000", panel: "#000000", raised: "#1c1c1c", border: "#ffffff", border_strong: "#ffffff",
      text: "#ffffff", muted: "#e0e0e0", accent: "#ffe14d", accent_text: "#000000", link: "#8fd3ff", good: "#7dff8a", warn: "#ffe14d", bad: "#ff9c94",
      info: "#8fd3ff", terminal: "#000000", terminal_text: "#ffffff", input: "#000000", focus: "#ffe14d" }
  },
  science_fiction: {
    name: "Science Fiction", font: "clean", title_font: "angular", text_font: "mono",
    colors: { background: "#0a0f16", surface: "#0d141d", panel: "#101a25", raised: "#182636", border: "#24384c", border_strong: "#3f6b8c",
      text: "#cfe0ec", muted: "#8aa3b5", accent: "#58c4dd", accent_text: "#04161c", link: "#8bd8ea", good: "#6fd3a0", warn: "#e8bd62", bad: "#f07f7f",
      info: "#7fb2ff", terminal: "#070b11", terminal_text: "#cfdde8", input: "#080d14", focus: "#9be7f7" }
  },
  minimalist: {
    name: "Minimalist", font: "clean", text_font: "mono",
    colors: { background: "#1a1a1a", surface: "#1a1a1a", panel: "#1a1a1a", raised: "#262626", border: "#2e2e2e", border_strong: "#4a4a4a",
      text: "#dddddd", muted: "#9c9c9c", accent: "#bdbdbd", accent_text: "#111111", link: "#d0d0d0", good: "#9cc79c", warn: "#d9c089", bad: "#dc9a92",
      info: "#a3bccc", terminal: "#1a1a1a", terminal_text: "#dddddd", input: "#1f1f1f", focus: "#e8e8e8" }
  }
};

// The plain colours of the game's text in each theme: what the server calls
// cyan is a room's name or a heading, and looks as the theme would have it.
// (Classic Terminal keeps the usual sixteen.)
const HUES = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white", "bblack", "bred", "bgreen", "byellow", "bblue", "bmagenta", "bcyan", "bwhite"];
const INKS = {
  yamimud: ["#3a3a42", "#ff7a63", "#86cf95", "#e2c48d", "#86a9dc", "#cfa3e6", "#ff9fae", "#bcbcc6", "#85858f", "#ff6a45", "#a9e5b4", "#ffcf5c", "#a9c6f2", "#e3c2f5", "#ff3b57", "#ffffff"],
  dark_fantasy: ["#3b3d42", "#e07a6c", "#93bf82", "#d8b878", "#8fa3b8", "#c3a0cf", "#cdbb8c", "#bdb8ab", "#8b887f", "#ef6f5e", "#b5d9a3", "#f0cf7a", "#a9bfd6", "#dcbde6", "#e0bd6e", "#f7f1e3"],
  high_contrast: ["#6a6a6a", "#ff9c94", "#7dff8a", "#ffe14d", "#a8c4ff", "#ffa8ff", "#8ff6ff", "#ffffff", "#d0d0d0", "#ff9c94", "#7dff8a", "#ffe14d", "#a8c4ff", "#ffa8ff", "#ffe14d", "#ffffff"],
  science_fiction: ["#35424e", "#f07f7f", "#6fd3a0", "#dfc58a", "#5b86ad", "#b7a2ea", "#8fc3d6", "#c3d2dc", "#7f97a8", "#ff8f8f", "#97e6bf", "#f0cf7c", "#8fb4ea", "#cdbcf5", "#7fe0f5", "#ffffff"],
  minimalist: ["#454545", "#dc9a92", "#a3c4a3", "#d3c3a0", "#8f9dac", "#c4b0c8", "#c8c8c8", "#b4b4b4", "#8f8f8f", "#e8a59c", "#b8d6b8", "#e3cf9f", "#aebccb", "#d6c4da", "#f0f0f0", "#ffffff"],
  classic_terminal: ["#000000", "#cd4a4a", "#5fae5f", "#c8a24a", "#5a86d6", "#b36bc0", "#4fb0b8", "#c8c8c8", "#7a7a7a", "#f07070", "#86d886", "#f0d070", "#86aef5", "#d896e6", "#80dce4", "#ffffff"]
};

// The marks beside lines of a fight and their colours. Each has a sign and a
// word as well: colour is never the only difference.
const COMBAT_KINDS = {
  you_hit: ["\u2192", "Your attack", "#8fc98a"], hit_you: ["\u2190", "Attack on you", "#e88a7d"], companion: ["\u25c6", "Companion", "#7fc4c4"],
  ally: ["+", "Party", "#86b0dd"], hostile: ["\u00d7", "Enemy", "#e0a070"], others: ["\u00b7", "Others", "#a8a8a8"], heal: ["\u271a", "Healing", "#9fdc9a"],
  critical: ["!", "Critical", "#f0cf5e"], miss: ["\u25cb", "Miss", "#8d8d8d"], dodge: ["\u21b7", "Dodge", "#9ad0e0"], parry: ["\u2215", "Parry", "#9ad0e0"],
  block: ["\u25a0", "Block", "#9ab8e0"], absorb: ["\u25a1", "Absorbed", "#a5a5d8"], interrupt: ["\u203c", "Interrupted", "#e8bd62"],
  ability: ["\u2217", "Your ability", "#c9a3e0"], enemy_ability: ["\u2217", "Enemy ability", "#e0b070"], telegraph: ["\u26a0", "Warning", "#f0cf5e"],
  boss: ["\u2666", "Boss", "#ee7f7f"], environment: ["\u2248", "Surroundings", "#d8c070"], vehicle: ["\u25a3", "Machine", "#8aa8d0"],
  status: ["~", "Condition", "#c8a0d0"], transform: ["\u2726", "Transformation", "#d0a0e8"], defeat: ["\u2020", "Defeat", "#ee7f7f"], reward: ["\u2605", "Victory", "#e8c860"]
};
const RARITY = ["#b8b8b8", "#7fc97f", "#74a9e0", "#b98be0", "#e0b45c", "#ee8578", "#6cd0d6"];
const RESOURCES = { health: "#b8483f", stamina: "#b08a35", energy: "#3f86a8", mana: "#4c68c4", hydration: "#3f9ab5", hunger: "#a87a42", hull: "#7f8894", fuel: "#a88a35" };
const NAMED = { red: "#b8483f", green: "#4f9a56", yellow: "#b08a35", blue: "#4c68c4", magenta: "#94569e", cyan: "#3f86a8", white: "#a0a0a0", black: "#606060" };

// Palettes that stay apart for the common kinds of colour blindness: good and
// bad become blue and orange (or teal and pink) instead of green and red.
const VISION = {
  off: null,
  "red-green": { good: "#6cb2eb", warn: "#f2d45c", bad: "#f0954a", you_hit: "#6cb2eb", hit_you: "#f0954a", heal: "#9fd8ff", hostile: "#e8a860", ally: "#8fb4ff", dodge: "#c8e4f0", parry: "#c8e4f0", boss: "#ff9d5c", defeat: "#ff9d5c",
    health: "#c9742f", stamina: "#b8a13a", energy: "#3a7fc4", red: "#f0954a", bred: "#ffab66", green: "#6cb2eb", bgreen: "#9fd0ff" },
  "blue-yellow": { good: "#5cc9b0", warn: "#f2a0b8", bad: "#ee6a6a", you_hit: "#5cc9b0", hit_you: "#ee6a6a", heal: "#90e8d4", hostile: "#f08a8a", ally: "#a0dcd0", dodge: "#c8e0e0", parry: "#c8e0e0", boss: "#ff7f7f", defeat: "#ff7f7f",
    health: "#c44a4a", stamina: "#c47f98", energy: "#3a9c8c", yellow: "#f2a0b8", byellow: "#ffb8cc", blue: "#5cc9b0", bblue: "#90e8d4" }
};

// The first three are the client's own (client/fonts), the same everywhere;
// the others are what the device has.
const FONTS = {
  clean: "\"Instrument Sans\", system-ui, -apple-system, \"Segoe UI\", sans-serif", angular: "Tektur, \"Instrument Sans\", system-ui, sans-serif",
  system: "system-ui, -apple-system, \"Segoe UI\", Roboto, sans-serif", sans: "\"Avenir Next\", \"Segoe UI\", \"Helvetica Neue\", Arial, sans-serif",
  serif: "Georgia, \"Iowan Old Style\", \"Times New Roman\", serif", rounded: "ui-rounded, \"SF Pro Rounded\", \"Nunito\", system-ui, sans-serif",
  mono: "\"JetBrains Mono\", ui-monospace, \"Cascadia Mono\", \"SF Mono\", Menlo, Consolas, \"DejaVu Sans Mono\", monospace"
};

const PANELS = ["resources", "environment", "stats", "effects", "equipment", "inventory", "map", "occupants", "target", "party", "companions", "vehicle", "journal", "techniques", "wallet"];
const DEFAULTS = {
  look: { theme: "", colors: {}, combat: {}, rarity: {}, resources: {}, font: "", title_font: "", text_font: "", size: 15, ui: 14, leading: 1.45, letter: 0, background: "plain", vision: "off", motion: "auto" },
  layout: { left: ["resources", "environment", "effects", "stats", "equipment", "inventory"], right: ["map", "target", "occupants", "party", "companions", "vehicle", "journal"],
    hidden: ["techniques", "wallet"], closed: ["journal"], heights: {}, leftWidth: 256, rightWidth: 288, chatHeight: 148, chat: true, events: false, leftOpen: true, rightOpen: true },
  play: { echo: true, prompt: false, scrollback: 3000, keysWhenEmpty: false, moveKeys: "off", movePad: "auto", combatText: "", combatMarks: true, percent: false, emptySlots: false, warnAt: 25,
    speak: "all", chatInTerminal: true, targetSelected: true },
  chat: { tab: "all", times: true, pins: ["all", "general", "tells", "party"], tabs: {}, routes: {}, notify: { tells: true, party: true, mentions: true, warnings: true, desktop: false } },
  bars: { quick: [], pages: [], page: 0, touched: false, shown: true, keys: {} },
  words: { aliases: {}, shortcuts: {} },
  map: { follow: true, zoom: 1, names: true, legend: false, points: {}, notes: {}, colors: {} },
  logs: { gameplay: false, combat: false, communications: false, roleplay: false, system: false }
};

const Settings = {
  game: "game", who: "", data: JSON.parse(JSON.stringify(DEFAULTS)), welcome: { themes: [], terms: {}, tabs: {} },

  key(section, who = this.who) { return `yami.${this.game}.${who || "_"}.${section}`; },

  // The character's own settings; a new character starts with those last
  // used in this game.
  load(game, who) {
    this.game = game || this.game;
    this.who = who || "";
    for (const section of Object.keys(DEFAULTS)) {
      let saved = Box.get(this.key(section), null);
      if (saved === null && this.who && ["look", "layout", "play", "chat", "words"].includes(section)) saved = Box.get(this.key(section, ""), null);
      this.data[section] = fit(saved, JSON.parse(JSON.stringify(DEFAULTS[section])));
    }
    this.tidy();
    this.apply();
    Bus.emit("settings");
  },

  // Panels known to this version, each in one place.
  tidy() {
    const l = this.data.layout;
    const seen = new Set();
    for (const side of ["left", "right", "hidden"]) l[side] = l[side].filter((p) => PANELS.includes(p) && !seen.has(p) && seen.add(p));
    // (a panel this version has and the saved layout does not know goes where a new character has it)
    for (const p of PANELS) if (!seen.has(p)) { const side = DEFAULTS.layout.left.includes(p) ? "left" : DEFAULTS.layout.right.includes(p) ? "right" : "hidden"; l[side].splice(side === "hidden" ? l.hidden.length : DEFAULTS.layout[side].indexOf(p), 0, p); }
    l.leftWidth = clamp(num(l.leftWidth, 256), 180, 520); l.rightWidth = clamp(num(l.rightWidth, 288), 180, 560); l.chatHeight = clamp(num(l.chatHeight, 148), 80, 600);
    const k = this.data.look;
    k.size = clamp(num(k.size, 15), 10, 32); k.ui = clamp(num(k.ui, 14), 11, 24); k.leading = clamp(num(k.leading, 1.45), 1, 2.4); k.letter = clamp(num(k.letter, 0), 0, 3);
    this.data.play.scrollback = clamp(Math.round(num(this.data.play.scrollback, 3000)), 200, 20000);
  },

  save(section, quiet) {
    Box.set(this.key(section), this.data[section]);
    if (this.who && ["look", "layout", "play", "words"].includes(section)) Box.set(this.key(section, ""), this.data[section]);
    if (section === "look") this.apply();
    if (!quiet) Bus.emit("settings", section);
  },

  reset(section) {
    for (const s of section ? [section] : Object.keys(DEFAULTS)) {
      this.data[s] = JSON.parse(JSON.stringify(DEFAULTS[s]));
      Box.drop(this.key(s)); Box.drop(this.key(s, ""));
    }
    this.apply();
    Bus.emit("settings");
  },

  // This game's word for something ("inventory" -> "Pack").
  term(id, fallback) { return this.welcome.terms[id] || fallback || words(id); },

  setWelcome(w) {
    const themes = arr(w.themes, 24).map((t) => { const o = obj(t); return { id: str(o.id, 40), name: str(o.name, 40) || str(o.id, 40), base: str(o.base, 40), colors: obj(o.colors), combat: obj(o.combat), text: obj(o.text), rarity: arr(o.rarity, 12), resources: obj(o.resources), font: str(o.font, 20), title_font: str(o.title_font, 20), text_font: str(o.text_font, 20) }; }).filter((t) => t.id);
    const terms = {}; for (const [k, v] of Object.entries(obj(w.terms)).slice(0, 60)) terms[k] = str(v, 32);
    const tabs = {}; for (const [k, v] of Object.entries(obj(w.tabs)).slice(0, 200)) tabs[k] = str(v, 20);
    this.welcome = { themes, terms, tabs, theme: str(w.theme, 40), title: str(w.game, 60), logo: str(w.logo, 10), tagline: str(w.tagline, 120), emblem: str(w.emblem, 3), welcome: str(w.welcome, 400), newAccounts: obj(w.login).new !== false, offset: num(w.time) ? num(w.time) - Date.now() / 1000 : 0 };
  },

  themes() {
    const own = this.welcome.themes.map((t) => [t.id, t.name]);
    return [...own, ...Object.entries(PRESETS).map(([id, t]) => [id, t.name])];
  },

  // The theme in force, with everything filled in: the preset it is based
  // on, the game's changes, the player's own.
  theme() {
    const id = this.data.look.theme || this.welcome.theme || "dark_fantasy";
    const pack = this.welcome.themes.find((t) => t.id === id);
    // (buttons are the accent colour unless a theme says otherwise)
    const whole = (c) => ({ ...c, button: c.button || c.accent, button_text: c.button_text || c.accent_text });
    const base = PRESETS[pack ? pack.base : id] || PRESETS.dark_fantasy;
    const mine = this.data.look;
    const v = VISION[mine.vision] || {};
    const pick = (o) => Object.fromEntries(Object.entries(obj(o)).filter(([, c]) => color(c)));
    const known = (o) => Object.fromEntries(Object.entries(v).filter(([k]) => k in o));
    const combat = Object.fromEntries(Object.entries(COMBAT_KINDS).map(([k, x]) => [k, x[2]]));
    const inks = Object.fromEntries(HUES.map((n, i) => [n, (INKS[pack ? pack.base : id] || INKS.dark_fantasy)[i]]));
    return {
      id, inks: { ...inks, ...pick(pack && pack.text), ...known(inks) }, colors: whole({ ...(pack && pack.colors.accent && !pack.colors.button ? { ...base.colors, button: undefined, button_text: undefined } : base.colors), ...pick(pack && pack.colors), ...known(base.colors), ...pick(mine.colors) }),
      combat: { ...combat, ...pick(pack && pack.combat), ...known(combat), ...pick(mine.combat) },
      resources: { ...RESOURCES, ...pick(pack && pack.resources), ...known(RESOURCES), ...pick(mine.resources) },
      rarity: RARITY.map((c, i) => color(mine.rarity[i]) || color(pack && pack.rarity[i]) || c),
      title: FONTS[mine.title_font] || FONTS[pack && pack.title_font] || FONTS[mine.font] || FONTS[pack && pack.font] || FONTS[base.title_font] || FONTS[base.font],
      font: FONTS[mine.font] || FONTS[pack && pack.font] || FONTS[base.font], text: FONTS[mine.text_font] || FONTS[pack && pack.text_font] || FONTS[base.text_font]
    };
  },

  apply() {
    const t = this.theme();
    const s = document.documentElement.style;
    for (const [k, c] of Object.entries(t.colors)) s.setProperty(`--${k.replace(/_/g, "-")}`, c);
    for (const [k, c] of Object.entries(t.combat)) s.setProperty(`--k-${k}`, c);
    // (each readable on this theme's terminal)
    HUES.forEach((n, i) => s.setProperty(`--ink-${i}`, i ? Readable.on(t.inks[n], t.colors.terminal) : t.inks[n]));
    t.rarity.forEach((c, i) => s.setProperty(`--tier-${i}`, c));
    const l = this.data.look;
    s.setProperty("--ui-font", t.font); s.setProperty("--title-font", t.title); s.setProperty("--text-font", t.text);
    s.setProperty("--text-size", `${l.size}px`); s.setProperty("--ui-size", `${l.ui}px`); s.setProperty("--leading", l.leading); s.setProperty("--letter", `${l.letter}px`);
    const root = document.documentElement;
    root.dataset.background = ["plain", "grain", "glow"].includes(l.background) ? l.background : "plain";
    root.dataset.motion = l.motion === "reduce" || (l.motion !== "full" && window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches) ? "reduce" : "full";
    root.dataset.theme = t.id;
    this.resolved = t;
  },

  // A resource's colour: the player's, the theme's, by its name, or the one
  // the server gives it.
  resourceColor(id, given) { return (this.resolved || this.theme()).resources[id] || NAMED[given] || NAMED[String(given || "").replace(/^b/, "")] || "#7f8894"; }
};
