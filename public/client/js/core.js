// Small tools every other file uses. Nothing here or elsewhere in the client
// turns text into markup: elements are made with h(), and whatever the server
// or a player says goes in as text.

const $ = (id) => document.getElementById(id);

const BIDI = /[\u200e\u200f\u202a-\u202e\u2066-\u2069]/g;
const CONTROL = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f]/g;

// What came from the server, as the kind of value it should be.
const str = (v, max = 200) => (v === null || v === undefined || typeof v === "object" ? "" : String(v).replace(CONTROL, "").replace(BIDI, "").slice(0, max));
const num = (v, fallback = 0) => { const n = typeof v === "number" ? v : parseFloat(v); return Number.isFinite(n) ? n : fallback; };
const arr = (v, max = 2000) => (Array.isArray(v) ? v.slice(0, max) : []);
const obj = (v) => (v && typeof v === "object" && !Array.isArray(v) ? v : {});
// A symbol as a letter: Apple's browsers draw some as colored pictures unless
// this invisible mark follows.
const letter = (s) => (s > "\u02ff" ? `${s}\ufe0e` : s);
const clamp = (n, lo, hi) => Math.min(hi, Math.max(lo, n));
const color = (v) => (/^#[0-9a-f]{6}$/i.test(String(v)) ? String(v) : "");
const cap = (s) => (s ? s[0].toUpperCase() + s.slice(1) : s);
const words = (s) => cap(String(s).replace(/_/g, " "));
const short = (n) => { const v = num(n); return Math.abs(v) >= 100000 ? `${Math.round(v / 1000)}k` : String(Math.round(v * 10) / 10); };
const plural = (n, one, many) => `${n} ${n === 1 ? one : many || `${one}s`}`;

// A line a command may be: one line of printable text of a bounded length.
const LINE_MAX = 1000;
const line = (s) => String(s).replace(/[\r\n]+/g, " ").replace(CONTROL, "").slice(0, LINE_MAX);

// h("button", { class: "x", click: fn, "aria-label": "…" }, "text", child…)
function h(tag, props, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (typeof v === "function") el.addEventListener(k, v);
    else if (k === "class") el.className = v;
    else if (k === "text") el.textContent = v;
    else if (k === "value" || k === "checked" || k === "disabled" || k === "draggable" || k === "tabIndex") el[k] = v;
    else if (/^(style|on|src|srcdoc|href)/i.test(k)) throw new Error(`h: ${k} is not set this way`);
    else el.setAttribute(k, v === true ? "" : String(v));
  }
  add(el, children);
  return el;
}
function add(el, children) {
  for (const c of children.flat()) if (c !== null && c !== undefined && c !== false) el.append(c.nodeType ? c : document.createTextNode(String(c)));
  return el;
}
const clear = (el) => { el.textContent = ""; return el; };
// Written only when it differs: an unchanged panel costs nothing to draw.
const setText = (el, t) => { const s = String(t); if (el.textContent !== s) el.textContent = s; };
const setAttr = (el, k, v) => { if (v === null || v === undefined || (v === false && !k.startsWith("aria-"))) { if (el.hasAttribute(k)) el.removeAttribute(k); } else if (el.getAttribute(k) !== String(v)) el.setAttribute(k, v); };
const toggle = (el, c, on) => { if (el.classList.contains(c) !== !!on) el.classList.toggle(c, !!on); };

// Makes the children of `parent` match `items`: an element per key, made
// once, brought up to date, moved only when out of place, removed when gone.
function keyed(parent, items, key, make, update) {
  const have = parent.keyed || (parent.keyed = new Map());
  const seen = new Set();
  let at = parent.firstChild;
  for (const item of items) {
    let k = String(key(item));
    while (seen.has(k)) k += "'";
    seen.add(k);
    let el = have.get(k);
    if (!el) { el = make(item); have.set(k, el); }
    if (update) update(el, item);
    if (el === at) at = at.nextSibling; else parent.insertBefore(el, at);
  }
  for (const [k, el] of have) if (!seen.has(k)) { el.remove(); have.delete(k); }
}

// Messages between the parts of the client.
const Bus = {
  map: new Map(),
  on(name, fn) { if (!this.map.has(name)) this.map.set(name, []); this.map.get(name).push(fn); },
  emit(name, data) { for (const fn of this.map.get(name) || []) { try { fn(data); } catch (e) { console.error(name, e); } } }
};

// Work gathered up and done once per frame, however many messages came.
const Frame = {
  jobs: new Map(), asked: false,
  ask(name, fn) {
    this.jobs.set(name, fn);
    if (this.asked) return;
    this.asked = true;
    // (a hidden tab gets no frames: a timer does then)
    (document.hidden ? (f) => setTimeout(f, 250) : requestAnimationFrame)(() => this.run());
  },
  run() {
    this.asked = false;
    const jobs = [...this.jobs]; this.jobs.clear();
    for (const [name, fn] of jobs) { try { fn(); } catch (e) { console.error(name, e); } }
  }
};

// Things dragged with a mouse or a pen: techniques and items to the hotbar,
// slots, panels. Not with the browsers' own drag and drop, because Firefox
// does not drag buttons (its bug 568313), and buttons are what these are.
//
//   Drag.from(el, start, end)   start() gives {kind, label, ...}, or nothing
//   Drag.onto(el, kind, drop)   drop(what) when it is let go there
//
// A finger scrolls instead; whatever can be dragged can also be done by a
// button or a menu, with the keyboard too.
const Drag = {
  spots: new WeakMap(), what: null, ghost: null, over: null,

  from(el, start, end) {
    el.addEventListener("dragstart", (e) => e.preventDefault());
    el.addEventListener("pointerdown", (e) => {
      if (e.button !== 0 || e.pointerType === "touch" || this.what) return;
      const [x, y] = [e.clientX, e.clientY];
      const move = (m) => {
        if (m.pointerId !== e.pointerId) return;
        if (!this.what) {
          if (Math.hypot(m.clientX - x, m.clientY - y) < 6) return;
          this.what = start(); if (!this.what) { stop(); return; }
          this.ghost = h("div", { class: "ghost", "aria-hidden": "true" }, this.what.label); document.body.append(this.ghost); document.body.classList.add("dragging");
          const s = window.getSelection(); if (s) s.removeAllRanges();
        }
        m.preventDefault(); this.at(m.clientX, m.clientY);
      };
      const up = (m) => { if (m.pointerId === e.pointerId) stop(m.type === "pointerup"); };
      const key = (k) => { if (k.key === "Escape" && this.what) { k.preventDefault(); k.stopPropagation(); stop(); } };
      const stop = (drop) => {
        window.removeEventListener("pointermove", move); window.removeEventListener("pointerup", up); window.removeEventListener("pointercancel", up); window.removeEventListener("keydown", key, true); window.removeEventListener("blur", stop0);
        const { what, over } = this; this.what = null; this.mark(null);
        if (!what) return;
        this.ghost.remove(); this.ghost = null; document.body.classList.remove("dragging");
        // (letting go is not a click on what is there)
        const quiet = (c) => { c.stopPropagation(); c.preventDefault(); }; window.addEventListener("click", quiet, true); setTimeout(() => window.removeEventListener("click", quiet, true), 0);
        if (drop && over) this.spots.get(over)[what.kind](what);
        if (end) end();
      };
      const stop0 = () => stop();
      window.addEventListener("pointermove", move); window.addEventListener("pointerup", up); window.addEventListener("pointercancel", up); window.addEventListener("keydown", key, true); window.addEventListener("blur", stop0);
    });
    return el;
  },

  onto(el, kind, drop) { this.spots.set(el, { ...(this.spots.get(el) || {}), [kind]: drop }); return el; },

  at(x, y) {
    this.ghost.style.transform = `translate(${x + 12}px, ${y + 10}px)`;
    const under = document.elementFromPoint(x, y);
    let el = under;
    while (el && !(this.spots.has(el) && this.spots.get(el)[this.what.kind])) el = el.parentElement;
    this.mark(el);
    // (near the end of a column of panels, on it goes)
    const col = under && under.closest("#left, #right"); if (!col) return;
    const r = col.getBoundingClientRect(); if (y < r.top + 32) col.scrollTop -= 12; else if (y > r.bottom - 32) col.scrollTop += 12;
  },

  mark(el) { if (el === this.over) return; if (this.over) this.over.classList.remove("over"); this.over = el; if (el) el.classList.add("over"); }
};

// What a screen reader is told that is not in the game's own text.
function announce(text, urgent) {
  const el = $(urgent ? "say-now" : "say");
  if (!el) return;
  el.textContent = "";
  setTimeout(() => { el.textContent = text; }, 30);
}

// Browser storage: may be missing, full or forbidden; the client works
// without it and forgets instead.
const Box = {
  get(key, fallback) { try { const v = localStorage.getItem(key); return v === null ? fallback : JSON.parse(v); } catch (e) { return fallback; } },
  set(key, value) { try { localStorage.setItem(key, JSON.stringify(value)); return true; } catch (e) { return false; } },
  drop(key) { try { localStorage.removeItem(key); } catch (e) { /* nothing kept */ } },
  keys(prefix) { try { return Object.keys(localStorage).filter((k) => k.startsWith(prefix)); } catch (e) { return []; } }
};

// The parts of a saved setting that still make sense: values of the same
// kind as the default; anything else is the default.
function fit(saved, base) {
  if (Array.isArray(base)) return Array.isArray(saved) ? saved : base;
  if (base && typeof base === "object") {
    const out = {};
    const s = obj(saved);
    for (const k of Object.keys(base)) out[k] = k in s ? fit(s[k], base[k]) : base[k];
    if (Object.keys(base).length === 0) for (const k of Object.keys(s).slice(0, 200)) if (!/^(__proto__|constructor|prototype)$/.test(k)) out[k] = s[k];
    return out;
  }
  return typeof saved === typeof base ? saved : base;
}
