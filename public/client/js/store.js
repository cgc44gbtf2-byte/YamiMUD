// What the server has said about the character and the world around it. The
// client keeps no rules and works nothing out: this is a copy of the last
// messages, checked for shape, and emptied when the character changes.

const CALM = () => ({ engaged: false, queue: [], cooldowns: [], reactions: [], states: [], injuries: [], action: null, target: null, boss: null, last: null, round: 0, seconds: 0, since: 0 });
const blank = () => ({
  name: "", key: "", title: "", vitals: {}, resources: [], stats: [], skills: [], techniques: [], extra: {}, combat: CALM(), effects: [],
  slots: [], sets: [], ranks: [], unlocks: [], order: [], items: new Map(), weight: {}, wallet: [], accounts: [],
  room: {}, things: [], dark: false, info: {}, areas: [], here: {}, party: { in_party: false }, members: [], invites: [], companions: new Map(),
  vehicle: null, machine: null, env: null, quests: { active: [], completed: [] }, achievements: {}, titles: { titles: [] }, season: null, unread: 0,
  channels: [], commands: [], controls: {}, property: null, crafting: [], occupants: [], round: null, playing: false
});

// A vessel's hull and what goes on in it, for those aboard ("environment" of Char.Vehicle).
const vessel = (x) => {
  const d = obj(x); if (!Object.keys(d).length) return null;
  const T = (n) => (v) => str(v, n); const o = obj(d.outside); const s = obj(d.life_support);
  return { hull: str(obj(d.hull).name, 40), deepest: num(obj(d.hull).max_depth), outside: { ...row(o, { medium: T(20), depth: num, altitude: num }) }, support: s.state ? row(s, { state: T(20), level: num, reserve: num }) : null,
    flooding: num(d.flooding), list: num(d.list), ballast: num(d.ballast), anchored: !!d.anchored, sunk: !!d.sunk, charging: !!d.charging, heading: str(d.heading, 12), drive: str(d.drive, 40), gravity: num(d.gravity),
    rooms: arr(d.compartments, 20).map((c) => ({ ...row(c, { name: T(60), breach: num, water: num }), pressure: typeof obj(c).pressure === "number" ? c.pressure : null, oxygen: typeof obj(c).oxygen === "number" ? c.oxygen : null })) };
};

const State = {
  me: blank(), account: "", characters: null,

  // Another character (or the same one, come back): nothing of the one
  // before may show.
  fresh(name, key) {
    this.me = blank();
    this.me.name = name; this.me.key = key; this.me.playing = true;
    Bus.emit("character", this.me);
    Bus.emit("state", "all");
  },
  leave() { this.me = blank(); this.characters = null; Bus.emit("character", this.me); Bus.emit("state", "all"); },

  now() { return Date.now() / 1000 + (Settings.welcome.offset || 0); },

  resource(id) { return this.me.resources.find((r) => r.id === id); },
  // Something here or carried by its reference, for what the client echoes.
  named(ref) {
    const t = this.me.things.find((x) => x.ref === ref);
    if (t) return t.name;
    for (const i of this.me.items.values()) if (i.ref === ref) return i.name;
    return "that";
  },
  // The seconds a cooldown still has, counted down here between messages.
  left(until) { return Math.max(0, until - Date.now() / 1000); }
};

const row = (o, fields) => { const s = obj(o); const out = {}; for (const [k, f] of Object.entries(fields)) if (s[k] !== undefined && s[k] !== null) out[k] = f(s[k]); return out; };
const T = (max) => (v) => str(v, max);
const acts = (v) => arr(v, 24).filter((a) => Array.isArray(a) && a.length >= 2).map((a) => [str(a[0], 40), line(str(a[1], 200))].concat(a[2] ? [str(a[2], 20)] : []));
const bars = (v) => arr(v, 40).map((r) => row(r, { id: T(40), name: T(40), abbrev: T(8), color: T(20), value: num, max: num, pct: num }));

const Packages = {
  "Char.Name": (d, me) => { me.title = str(d.fullname, 80); return "who"; },
  "Char.Vitals": (d, me) => {
    for (const r of me.resources) { if (d[r.id] !== undefined) r.value = num(d[r.id]); if (d[`${r.id}_max`] !== undefined) r.max = num(d[`${r.id}_max`]); }
    if (!me.resources.length) me.resources = Object.keys(d).filter((k) => `${k}_max` in d).slice(0, 40).map((k) => ({ id: str(k, 40), name: words(str(k, 40)), value: num(d[k]), max: num(d[`${k}_max`]) }));
    return "resources";
  },
  "Char.Resources": (d, me) => {
    me.resources = arr(d.resources, 40).map((r) => ({ reserved: 0, per_second: 0, ...row(r, { id: T(40), name: T(40), abbrev: T(8), color: T(20), value: num, max: num, min: num, reserved: num, per_second: num, modifiers: num, load: Boolean }), thresholds: arr(obj(r).thresholds, 10).map((x) => str(typeof x === "object" ? obj(x).name : x, 40)).filter(Boolean) }));
    return "resources";
  },
  "Char.Stats": (d, me) => { me.stats = arr(d.stats, 200).map((s) => ({ ...row(s, { id: T(40), name: T(40), abbrev: T(8), category: T(40), natural: num, effective: num, natural_rank: T(20), effective_rank: T(20), progression: num, modifiers: num }), sources: arr(obj(s).sources, 20).map(T(80)) })); return "stats"; },
  "Char.Skills": (d, me) => { me.skills = arr(d.skills, 400).map((s) => row(s, { id: T(40), name: T(60), category: T(40), value: num, rank: T(40), next_at: num, cap: num, percent: num, learned: Boolean })); return "journal"; },
  "Char.Techniques": (d, me) => {
    const t = Date.now() / 1000;
    me.techniques = arr(d.techniques, 600).map((x) => { const r = row(x, { name: T(60), usable: Boolean, ready: Boolean, cooldown: num }); return { ...r, aliases: arr(obj(x).aliases, 10).map(T(30)), until: r.cooldown > 0 ? t + r.cooldown : 0 }; });
    return "techniques";
  },
  "Char.Combat": (d, me) => {
    const t = Date.now() / 1000;
    const was = me.combat;
    const c = { engaged: !!d.engaged, mode: str(d.mode, 20), controlling: str(d.controlling, 60), round: num(d.round), seconds: num(d.round_seconds), stance: str(d.stance, 20), incoming: num(d.incoming),
      states: arr(d.states, 20).map(T(40)), injuries: arr(d.injuries, 20).map((i) => row(i, { type: T(40), part: T(40), severity: T(20) })), queue: arr(d.queue, 10).map(T(60)), reactions: arr(d.reactions, 10).map(T(60)),
      action: d.action ? row(d.action, { name: T(60), phase: T(30), stage: T(30), rounds_left: num, progress: num, rounds: (v) => arr(v, 3).map((n) => num(n)) }) : null,
      last: d.last_action ? row(d.last_action, { name: T(60), result: T(40) }) : null,
      target: d.target ? row(d.target, { name: T(80), distance: T(40), rooms: num, direction: T(20), condition: T(60), health: num }) : null,
      boss: d.boss ? { ...row(d.boss, { name: T(80), rank: T(20), label: T(40), health: num, phase: num, phase_label: T(60), target: T(60) }), notes: arr(obj(d.boss).notes, 3).map(T(100)) } : null,
      cooldowns: Object.entries(obj(d.cooldowns)).slice(0, 60).map(([id, left]) => ({ id: str(id, 60), name: str(obj(d.cooldown_names)[id], 60) || words(str(id, 60)), until: t + num(left) })) };
    // the round began when its number changed, by this clock
    c.since = c.round && was.round === c.round && was.engaged ? was.since : t;
    me.combat = c;
    return "combat";
  },
  "Yami.UI.Effects": (d, me) => { me.effects = arr(d.effects, 40).map((e) => row(e, { name: T(60), kind: T(30), until: num, stacks: num, note: T(100) })); return "effects"; },
  "Yami.UI.Techniques": (d, me) => { me.extra = {}; for (const [n, x] of Object.entries(obj(d.techniques)).slice(0, 600)) me.extra[str(n, 60)] = { ...row(x, { kind: T(20), cooldown: num, why: T(120), learned: Boolean }), costs: Object.fromEntries(Object.entries(obj(obj(x).costs)).slice(0, 10).map(([k, v]) => [str(k, 40), num(v)])) }; return "techniques"; },
  "Char.Equipment": (d, me) => {
    me.slots = arr(d.slots, 60).map((s) => ({ ...row(s, { slot: T(40), name: T(40) }), items: arr(obj(s).items, 8).map((i) => row(i, { id: T(40), name: T(120), active: Boolean })) }));
    me.sets = arr(d.sets, 20).map((s) => row(s, { id: T(40), name: T(60), count: num, max: num, active: num, next: num }));
    me.ranks = Object.values(obj(d.ranks)).slice(0, 10).map((r) => row(r, { name: T(60), rank_name: T(40), next_name: T(40), score: num, next_at: num }));
    return "equipment";
  },
  "Char.Inventory": (d, me) => {
    me.order = arr(d.items, 400).map((i) => row(i, { id: T(40), name: T(120), qty: num, weight: num, category: T(40), condition: T(40) }));
    me.weight = row(d.encumbrance, { weight: num, capacity: num, state_name: T(40), volume: num, volume_capacity: num });
    return "inventory";
  },
  "Yami.UI.Items": (d, me) => {
    for (const id of arr(d.del, 1000)) me.items.delete(str(id, 40));
    for (const x of arr(d.set, 400)) {
      const o = obj(x);
      const i = { ...row(o, { id: T(40), ref: T(20), name: T(120), qty: num, category: T(40), kind: T(40), rarity: T(40), tier: num, quality: T(40), condition: T(40), broken: Boolean, weight: num, bound: Boolean, reserved: Boolean }),
        worn: arr(o.worn, 10).map(T(40)), slots: arr(o.slots, 10).map(T(80)), sets: arr(o.sets, 10).map(T(60)), acts: acts(o.acts), durability: Array.isArray(o.durability) ? o.durability.slice(0, 2).map((n) => num(n)) : null,
        ranks: arr(o.ranks, 6).map((r) => arr(r, 2).map(T(40))), enhancements: arr(o.enhancements, 20).map((r) => [str(arr(r)[0], 60), num(arr(r)[1])]), capacity: Array.isArray(o.capacity) ? o.capacity.slice(0, 2).map((n) => num(n)) : null,
        resonance: arr(o.resonance, 10).map((r) => [str(arr(r)[0], 60), num(arr(r)[1])]), sockets: arr(o.sockets, 8).map((s) => ({ ...row(s, { type: T(30), count: num }), filled: arr(obj(s).filled, 12).map(T(80)) })),
        ascension: o.ascension ? row(o.ascension, { tier: num, name: T(60) }) : null };
      if (i.id) me.items.set(i.id, i);
    }
    return "items";
  },
  "Char.Wallet": (d, me) => { me.wallet = arr(d.currencies, 20).map((c) => row(c, { id: T(40), name: T(40), text: T(100) })); me.accounts = arr(d.accounts, 20).map((c) => ({ name: str(obj(c).name, 60), text: Object.values(obj(obj(c).balances)).slice(0, 6).map((x) => str(obj(x).text, 60)).join(", ") || "empty" })); return "wallet"; },
  "Room.Info": (d, me) => { me.info = { ...row(d, { num, name: T(100), area: T(80), terrain: T(40), environment: T(60) }), exits: Object.fromEntries(Object.entries(obj(d.exits)).slice(0, 40).map(([k, v]) => [str(k, 40), num(v)])) }; return "room"; },
  "Yami.UI.Room": (d, me) => {
    me.dark = !!d.dark;
    me.things = arr(d.things, 200).map((x) => ({ ...row(x, { ref: T(20), kind: T(20), name: T(120), short: T(160), known: Boolean, mine: Boolean, condition: T(60), fighting: Boolean, away: Boolean, count: num }), acts: acts(obj(x).acts) }));
    if (me.selected && !me.things.some((t) => t.ref === me.selected)) me.selected = null;
    return "occupants";
  },
  "Party.Info": (d, me) => { me.party = { in_party: !!d.in_party, ...row(d, { name: T(60), leader: T(40), size: num, max: num, loot: T(40), you: T(20) }), check: d.check ? row(d.check, { label: T(60), kind: T(20), expires: num }) : null }; return "party"; },
  "Party.Members": (d, me) => {
    me.members = arr(d.members, 60).map((m) => ({ ...row(m, { name: T(40), online: Boolean, here: Boolean, fighting: Boolean, ready: Boolean, following: T(40), away: num, position: T(20), role: T(30), location: T(100), mount: T(80) }), resources: bars(obj(m).resources), states: arr(obj(m).states, 12).map(T(40)), companions: arr(obj(m).companions, 6).map(T(60)) }));
    return "party";
  },
  "Party.Invites": (d, me) => { me.invites = arr(d.invites, 20).map((i) => row(i, { party: T(40), name: T(60), by: T(40), expires: num })); return "party"; },
  "Char.Vehicle": (d, me) => {
    me.vehicle = d.id ? { ...row(d, { id: T(40), name: T(100), category: T(40), nature: T(20), state: T(20), movement: T(20), mode: T(20), speed: num, throttle: num, moving: Boolean, position: T(40), controlling: Boolean, cargo: num, combat: Boolean, lock: T(100) }),
      states: arr(d.states, 20).map(T(40)), disabled: arr(d.disabled, 20).map(T(40)), weapons: arr(d.weapons, 20).map(T(80)), resources: Object.entries(obj(d.resources)).slice(0, 20).map(([k, v]) => ({ id: str(k, 40), name: words(str(k, 40)), value: num(arr(v)[0]), max: num(arr(v)[1]) })),
      crew: Object.entries(obj(d.crew)).slice(0, 20).map(([k, v]) => [words(str(k, 40)), arr(v, 20).map(T(60))]), components: arr(d.components, 40).map((c) => row(c, { slot: T(40), name: T(80), kind: T(40), ok: Boolean, condition: num })), env: vessel(d.environment) } : null;
    return "vehicle";
  },
  // What the place around the character is like. A plain place says so, and nothing more is shown.
  "Char.Environment": (d, me) => {
    const pair = (x) => (Array.isArray(x) ? [str(x[0], 20), num(x[1])] : null); const maybe = (x) => (typeof x === "number" ? x : null);
    me.env = d.plain || !d.name ? null : { ...row(d, { type: T(40), name: T(60), medium: T(20), breathing: T(20), gait: T(40), stance: T(20) }), temperature: num(d.temperature),
      ...Object.fromEntries(["pressure", "gravity", "oxygen", "radiation", "toxicity", "corrosion", "depth", "altitude", "waves", "share"].map((k) => [k, maybe(d[k])])), wind: pair(d.wind), current: pair(d.current),
      air: d.supply ? row(d.supply, { name: T(80), seconds: num, of: num }) : null, warnings: arr(d.warnings, 12).map(T(120)),
      exposures: arr(d.exposures, 20).map((x) => row(x, { id: T(40), name: T(60), strength: num, level: num, fading: Boolean })), ways: arr(d.ways, 20).map((x) => row(x, { id: T(40), name: T(60), here: Boolean })) };
    return "environment";
  },
  "Yami.UI.Vehicle": (d, me) => { me.machine = d.id ? { id: str(d.id, 40), mount: !!d.mount, stats: arr(d.stats, 24).map((s) => row(s, { name: T(40), abbrev: T(8), value: num, rank: T(20) })), resources: bars(d.resources) } : null; return "vehicle"; },
  "Yami.UI.Quests": (d, me) => {
    me.quests = { active: arr(d.active, 40).map((q) => ({ ...row(q, { id: T(80), name: T(100), summary: T(600) }), objectives: arr(obj(q).objectives, 20).map((o) => row(o, { text: T(200), done: Boolean, have: num, need: num })) })),
      completed: arr(d.completed, 200).map((q) => row(q, { name: T(100), times: num })) };
    return "journal";
  },
  "Achievements.Summary": (d, me) => { me.achievements = { ...me.achievements, ...row(d, { points: num, earned: num, total: num, title: T(80), name: T(80) }) }; return "journal"; },
  "Achievements.Titles": (d, me) => { me.titles = { equipped: str(d.equipped, 60), titles: arr(d.titles, 200).map((t) => row(t, { id: T(60), name: T(80), text: T(100) })) }; return "journal"; },
  "Achievements.Progress": (d, me) => { me.achievements = { ...me.achievements, last: row(d, { name: T(80), progress: num }) }; return "journal"; },
  "Achievements.Earned": (d) => { Bus.emit("toast", { kind: "good", text: `Achievement: ${str(d.name, 80)}` }); return "journal"; },
  "Notes.Unread": (d, me) => { me.unread = num(d.total !== undefined ? d.total : d.unread); return "who"; },
  "Comm.Channel.List": (d, me) => { me.channels = arr(d, 60).map((c) => row(c, { name: T(40), caption: T(40), command: T(40) })); return "chat"; },
  "Yami.UI.Commands": (d, me) => { me.commands = arr(d.commands, 1000).map((c) => ({ name: str(arr(c)[0], 40), aliases: arr(arr(c)[1], 6).map(T(40)), category: str(arr(c)[2], 40), usage: str(arr(c)[3], 160) })); return "commands"; },
  "Yami.UI.Controls": (d, me) => { me.controls = { detail: arr(d.detail, 6).map(T(20)) }; for (const k of ["companion", "party", "vehicle", "vessel", "mount", "combat"]) me.controls[k] = acts(d[k]); return "all"; }
};
for (const part of ["List", "Status", "Resources", "Stats", "Bond", "Progression", "Abilities", "Equipment", "Appearance"]) {
  Packages[`Companion.${part}`] = (d, me) => {
    const list = arr(d.companions, 60);
    if (part === "List") { const ids = new Set(list.map((c) => str(obj(c).id, 40))); for (const id of me.companions.keys()) if (!ids.has(id)) me.companions.delete(id); }
    for (const x of list) {
      const o = obj(x); const id = str(o.id, 40);
      if (!id || (part !== "List" && !me.companions.has(id))) continue;
      const c = me.companions.get(id) || { id }; me.companions.set(id, c);
      const put = {
        List: () => row(o, { name: T(80), category: T(40), status: T(30), level: num, bond: num, temporary: Boolean }),
        Status: () => ({ ...row(o, { mode: T(30), following: Boolean, health: num, here: Boolean, room: T(80), fighting: Boolean, synchronized: Boolean }), needs: Object.entries(obj(o.needs)).slice(0, 10).map(([k, v]) => [words(str(k, 30)), num(v)]) }),
        Resources: () => ({ resources: bars(o.resources) }),
        Stats: () => ({ stats: Object.entries(obj(o.stats)).slice(0, 40).map(([k, v]) => [str(k, 40), num(v)]) }),
        Bond: () => ({ bond: num(o.bond), bond_max: num(o.max, 100), bond_next: o.next ? row(o.next, { at: num, name: T(40) }) : null }),
        Progression: () => ({ ...row(o, { level: num, max: num, xp: num, next: num, rebirths: num, ascension: num, generation: num }), evolutions: arr(o.evolutions, 10).map((e) => str(typeof e === "object" ? obj(e).name || obj(e).id : e, 60)) }),
        Abilities: () => ({ slots: num(o.slots), used: num(o.used), abilities: arr(o.abilities, 40).map((a) => row(a, { name: T(60), kind: T(20), uses: num })) }),
        Equipment: () => ({ worn: arr(o.worn, 20).map((w) => str(typeof w === "object" ? obj(w).name : w, 100)), carried: num(o.carried) }),
        Appearance: () => row(o, { short: T(160), stage: T(40) })
      }[part]();
      Object.assign(c, put);
    }
    return "companions";
  };
}
