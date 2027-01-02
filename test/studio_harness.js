// Runs public/studio/studio.js under Node against a real Studio server, with
// a small fake DOM: enough for the Studio's own helpers (el, clear, $), so the
// tests exercise the real front-end code. Steps come as JSON on argv[2]; the
// result (the text each step left in the page, and any errors) is printed as
// JSON. Used by test/integration/test_appearance_studio.rb.
"use strict";
const fs = require("fs");
const vm = require("vm");

const BASE = process.env.STUDIO_BASE;
const COOKIE = process.env.STUDIO_COOKIE || "";
const CSRF = process.env.STUDIO_CSRF || "";
const steps = JSON.parse(process.argv[2] || "[]");

class FakeNode {
  constructor(tag) {
    this.tagName = String(tag).toLowerCase(); this.children = []; this.attributes = {}; this.listeners = {}; this.parentNode = null;
    this.style = {}; this.dataset = {};
    const self = this;
    const list = () => (self.attributes.class || "").split(/\s+/).filter(Boolean);
    this.classList = {
      add(c) { if (!list().includes(c)) self.attributes.class = [...list(), c].join(" "); },
      remove(c) { self.attributes.class = list().filter((x) => x !== c).join(" "); },
      toggle(c, on) { const has = list().includes(c); if (on === undefined ? !has : on) this.add(c); else this.remove(c); },
      contains(c) { return list().includes(c); }
    };
    this.style.setProperty = (k, v) => { self.style[k] = v; };
  }
  append(...kids) { for (const k of kids) { const n = k instanceof FakeNode ? k : new TextNode(String(k)); n.parentNode = this; this.children.push(n); } }
  appendChild(k) { this.append(k); return k; }
  prepend(...kids) { const before = this.children; this.children = []; this.append(...kids); this.children.push(...before); }
  get firstChild() { return this.children[0] || null; }
  get lastChild() { return this.children[this.children.length - 1] || null; }
  closest(sel) { let n = this; const want = sel.split(".")[1]; while (n) { if (n.classList && n.classList.contains(want)) return n; n = n.parentNode; } return null; }
  removeChild(k) { this.children = this.children.filter((c) => c !== k); return k; }
  remove() { if (this.parentNode) this.parentNode.removeChild(this); }
  replaceChildren(...kids) { this.children = []; this.append(...kids); }
  setAttribute(k, v) { this.attributes[k] = String(v); if (k === "id") byId[String(v)] = this; }
  getAttribute(k) { return k in this.attributes ? this.attributes[k] : null; }
  removeAttribute(k) { delete this.attributes[k]; }
  hasAttribute(k) { return k in this.attributes; }
  addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); }
  removeEventListener() {}
  dispatch(t) { for (const f of this.listeners[t] || []) f({ preventDefault() {}, stopPropagation() {}, target: this }); }
  click() { this.dispatch("click"); }
  focus() {} blur() {} select() {} scrollIntoView() {}
  querySelector() { return null; } querySelectorAll() { return []; }
  getBoundingClientRect() { return { width: 800, height: 600, left: 0, top: 0, right: 800, bottom: 600 }; }
  get textContent() { return this.children.map((c) => c.textContent).join(" "); }
  set textContent(v) { this.children = []; this.append(new TextNode(String(v))); }
  set innerHTML(_v) { throw new Error("the Studio must never insert HTML"); }
  get className() { return this.attributes.class || ""; }
  set className(v) { this.attributes.class = v; }
  get options() { return this.children.filter((c) => c.tagName === "option"); }
  get selectedOptions() { return this.options.filter((o) => "selected" in o.attributes); }
  get value() {
    if (this._value !== undefined) return this._value;
    if (this.tagName === "select") { const o = this.selectedOptions[0] || this.options[0]; return o ? (o._value ?? o.attributes.value ?? o.textContent) : ""; }
    if (this.tagName === "textarea") return this.textContent;
    return this.attributes.value ?? "";
  }
  set value(v) { this._value = String(v); }
  get checked() { return this._checked !== undefined ? this._checked : "checked" in this.attributes; }
  set checked(v) { this._checked = !!v; }
  get disabled() { return "disabled" in this.attributes; }
  set disabled(v) { if (v) this.attributes.disabled = ""; else delete this.attributes.disabled; }
}
class TextNode extends FakeNode {
  constructor(t) { super("#text"); this._t = t; }
  get textContent() { return this._t; }
}

const byId = {};
const document = {
  getElementById(id) { return byId[id] || (byId[id] = new FakeNode("div")); },
  createElement(tag) { return new FakeNode(tag); },
  createElementNS(_ns, tag) { return new FakeNode(tag); },
  addEventListener() {}, removeEventListener() {}, body: new FakeNode("body"), cookie: "",
  documentElement: new FakeNode("html"), activeElement: null, title: ""
};
const requests = [];
const errors = [];
let waiting = 0; // answers the page still waits for
async function fakeFetch(path, init = {}) {
  const headers = Object.assign({}, init.headers || {}, { Cookie: COOKIE });
  if (init.method === "POST") headers["X-CSRF-Token"] = CSRF;
  requests.push({ path, method: init.method || "GET", body: init.body ? JSON.parse(init.body) : undefined });
  waiting += 1;
  try {
    const res = await fetch(BASE + path, Object.assign({}, init, { headers }));
    res.clone().arrayBuffer().catch(() => {}).then(() => { waiting -= 1; });
    return res;
  } catch (e) { waiting -= 1; throw e; }
}
const sandbox = {
  document, fetch: fakeFetch, console, setTimeout, clearTimeout, setInterval: () => 0, clearInterval: () => {},
  confirm: () => true, alert: () => {}, prompt: () => null, requestAnimationFrame: (f) => setTimeout(f, 0),
  localStorage: { getItem: () => null, setItem() {}, removeItem() {} }, navigator: { userAgent: "node" },
  location: { hash: "", search: "", href: BASE + "/", reload() {} }, Node: FakeNode, URLSearchParams, JSON, Promise,
  encodeURIComponent, decodeURIComponent, Error, Set, Map, Object, Array, Number, String, Math, Date, RegExp
};
sandbox.window = { addEventListener() {}, removeEventListener() {}, location: sandbox.location, innerWidth: 1200, innerHeight: 800, devicePixelRatio: 1 };
// Finds a node under `root` (depth first) for steps that fill in and click
// the real form controls.
sandbox.findNode = function findNode(root, pred) {
  if (!root) return null;
  if (pred(root)) return root;
  for (const c of root.children || []) { const hit = findNode(c, pred); if (hit) return hit; }
  return null;
};
vm.createContext(sandbox);
const run = (code) => vm.runInContext(code, sandbox);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// (1.2.0) A step's own pause is for what takes time by itself; what the page
// asked of the server is waited for, however slow the machine is (not for
// ever: an answer that never comes is the test's to find).
const answered = async (most = 30000) => {
  for (let quiet = 0, t = 0; quiet < 5 && t < most; t += 20) { await sleep(20); quiet = waiting ? 0 : quiet + 1; }
};

(async () => {
  const out = { steps: [], requests, errors };
  try {
    // (1.0.0) the shared components load first, as in the page
    run(fs.readFileSync("public/studio/studio-ui.js", "utf8"));
    run(fs.readFileSync(process.argv[3] || "public/studio/studio.js", "utf8"));
    await sleep(300);
    run(`S.csrf = ${JSON.stringify(CSRF)};`);
    out.tabs = run("JSON.stringify(TABS)");
    out.views = run("JSON.stringify(Object.keys(VIEWS))");
    for (const step of steps) {
      requests.length = 0;
      try {
        await run(`(async () => { ${step.code} })()`);
        await sleep(step.wait || 400);
        await answered();
      } catch (e) { errors.push(`${step.name}: ${e && e.stack ? e.stack : e}`); }
      out.steps.push({ name: step.name, view: byId.view ? byId.view.textContent : "", inspector: byId.inspector ? byId.inspector.textContent : "",
                       toast: byId.toast ? byId.toast.textContent : "", requests: requests.slice(),
                       // (1.0.0) the dialog, navigation, breadcrumbs and activity panel too
                       modal: byId["modal-body"] ? byId["modal-body"].textContent : "", nav: byId.nav ? byId.nav.textContent : "",
                       crumbs: byId.crumbs ? byId.crumbs.textContent : "", activity: byId.activity ? byId.activity.textContent : "",
                       result: step.result ? String(run(step.result)) : undefined });
    }
  } catch (e) { errors.push(String(e && e.stack ? e.stack : e)); }
  process.stdout.write(JSON.stringify(out));
})();
