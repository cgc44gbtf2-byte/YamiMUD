// (1.0.12) Runs public/webclient.html's script under Node with a tiny fake
// DOM, a fake WebSocket and localStorage: GMCP messages given as JSON on
// argv[2] are delivered as the server would send them, and what the combat
// HUD, party panel and output show is printed as JSON. Used by
// test/unit/test_webclient_hud.rb.
"use strict";
const fs = require("fs");
const vm = require("vm");
const path = require("path");

const messages = JSON.parse(process.argv[2] || "[]");
const html = fs.readFileSync(path.join(__dirname, "..", "public", "webclient.html"), "utf8");
const script = html.split("<script>")[1].split("</script>")[0];

const nodes = {};
function node(id) {
  if (!nodes[id]) {
    nodes[id] = { id, innerHTML: "", textContent: "", style: {}, className: "", childNodes: [], children: [], scrollTop: 0, scrollHeight: 0, clientHeight: 0,
                  type: "text", value: "", onclick: null,
                  appendChild(c) { this.childNodes.push(c); return c; }, append(...c) { this.childNodes.push(...c); },
                  removeChild(c) { this.childNodes = this.childNodes.filter((x) => x !== c); }, remove() {},
                  addEventListener() {}, setAttribute(k, v) { this[k] = String(v); }, get firstChild() { return this.childNodes[0]; } };
  }
  return nodes[id];
}
let socket = null;
const sent = [];
class FakeSocket { constructor() { socket = this; this.readyState = 1; } send(m) { sent.push(typeof m === "string" ? m : new TextDecoder().decode(m)); } }
const stored = {};
// (1.0.18) a clock the test moves: argv[3] seconds pass after the messages,
// and the client's one-second timers run
let offset = 0;
const RealDate = Date;
class FakeDate extends RealDate { static now() { return RealDate.now() + offset; } }
const timers = [];
const sandbox = {
  document: { getElementById: node, createElement: (t) => node(`new-${t}-${Math.random()}`), createDocumentFragment: () => node(`frag-${Math.random()}`) },
  location: { protocol: "http:", host: "localhost", pathname: "/" },
  WebSocket: FakeSocket, TextDecoder, TextEncoder, console, Date: FakeDate, Math, JSON, Object, Array, String, Number, Set,
  localStorage: { getItem: (k) => (k in stored ? stored[k] : null), setItem: (k, v) => { stored[k] = String(v); } },
  setInterval: (f) => { timers.push(f); return timers.length; }
};
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
const errors = [];
for (const [pkg, data] of messages) {
  try { socket.onmessage({ data: `${pkg} ${JSON.stringify(data)}` }); } catch (e) { errors.push(String(e && e.stack || e)); }
}
if (Number(process.argv[3] || 0) > 0) { offset += Number(process.argv[3]) * 1000; for (const f of timers) { try { f(); } catch (e) { errors.push(String(e && e.stack || e)); } } }
const strip = (s) => String(s).replace(/<[^>]+>/g, " ").replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/\s+/g, " ").trim();
node("fs+").onclick && node("fs+").onclick();
// (1.0.16) the techniques row: what each button and status says; the first button clicked
const techs = nodes.techs ? nodes.techs.childNodes : [];
const techsText = techs.map((c) => c.textContent).join(" | ");
const before = sent.length;
const firstButton = techs.find((c) => typeof c.onclick === "function");
if (firstButton) firstButton.onclick();
const clicked = sent.slice(before).filter((m) => !m.startsWith("Core.Hello"));
process.stdout.write(JSON.stringify({ combat: nodes.combat ? nodes.combat.innerHTML : "", combat_text: strip(nodes.combat ? nodes.combat.innerHTML : ""),
                                      party_text: strip(nodes.party ? nodes.party.innerHTML : ""), font: nodes.out ? nodes.out.style.fontSize : null,
                                      stored, errors, techs_text: techsText, techs_titles: techs.map((c) => c.title || ""), techs_classes: techs.map((c) => c.className || ""), clicked }));
