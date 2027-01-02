// The connection: a WebSocket to the server this page came from, carrying
// text both ways and structured messages (GMCP) beside it.
//
// Coming back after a lost connection signs in again with a one-time key
// held in memory. Nothing the player typed is ever sent a second time: a
// command that may not have arrived is lost, and the player decides.

const Net = {
  ws: null, state: "off", tries: 0, timer: null, resume: null, closed: null, ping: null, pinged: 0, tag: null,
  decoder: new TextDecoder(), tokens: 30, filled: Date.now(), warned: 0, everPlayed: false,

  url() {
    const path = location.pathname.replace(/[^/]*$/, (m) => (m === "index.html" ? "" : m));
    return `${location.protocol === "https:" ? "wss:" : "ws:"}//${location.host}${path || "/"}`;
  },

  set(state, detail) { this.state = state; Bus.emit("connection", { state, detail }); },

  connect() {
    if (this.ws && this.ws.readyState <= 1) return;
    clearTimeout(this.timer);
    this.set(this.tries ? "reconnecting" : "connecting");
    let ws;
    try { ws = new WebSocket(this.url(), ["gmcp.mudstandards.org"]); } catch (e) { this.set("off", "This browser could not open the connection."); return; }
    ws.binaryType = "arraybuffer";
    this.ws = ws; this.closed = null; this.tag = null; this.decoder = new TextDecoder();
    ws.onopen = () => {
      if (ws !== this.ws) return;
      this.set("open");
      this.gmcp("Core.Hello", { client: "YamiMUD Web", version: "2" });
      this.gmcp("Core.Supports.Set", ["Char 1", "Char.Login 1", "Room 1", "Comm 1", "Party 1", "Companion 1", "Achievements 1", "Notes 1", "Property 1", "Yami 1", "Yami.UI 1"]);
      const key = this.resume; this.resume = null;
      this.cols = Terminal.cols();
      this.gmcp("Yami.UI.Hello", { v: 1, ...(key ? { resume: key } : {}), ...(this.cols ? { cols: this.cols } : {}) });
      this.beat();
    };
    ws.onmessage = (e) => {
      if (ws !== this.ws) return;
      if (typeof e.data === "string") return this.structured(e.data);
      const tag = this.tag; this.tag = null;
      Bus.emit("text", { text: this.decoder.decode(e.data, { stream: true }), tag });
    };
    ws.onclose = () => { if (ws === this.ws) this.lost(); };
    ws.onerror = () => {};
  },

  lost() {
    this.ws = null; this.ping = null; clearInterval(this.pinger); Bus.emit("ping", null);
    if (this.closed !== null) { this.resume = null; this.set("closed", this.closed); return; }
    // tries again by itself: soon, then less and less often; the tenth
    // failure leaves it to the player
    if (this.tries >= 10) { this.set("off", "The server can't be reached."); return; }
    const wait = Math.min(30, 1.5 ** this.tries) + Math.random();
    this.tries += 1;
    this.set("waiting", Math.round(wait));
    this.timer = setTimeout(() => this.connect(), wait * 1000);
  },

  // How many characters fit on a line, when that has changed.
  resized() {
    clearTimeout(this.sizing);
    this.sizing = setTimeout(() => { const n = Terminal.cols(); if (n && n !== this.cols && this.state === "open") { this.cols = n; this.gmcp("Yami.UI.Size", { cols: n }); } }, 250);
  },

  again() { this.tries = 0; clearTimeout(this.timer); if (this.ws) { const w = this.ws; this.ws = null; w.close(); } this.connect(); },

  structured(raw) {
    const at = raw.indexOf(" ");
    const name = at < 0 ? raw : raw.slice(0, at);
    if (!/^[A-Za-z][\w.-]{0,63}$/.test(name)) return;
    let data = {};
    if (at >= 0) { try { data = JSON.parse(raw.slice(at + 1)); } catch (e) { return; } }
    if (name === "Yami.UI.Line") { this.tag = obj(data); return; }
    if (name === "Core.Ping") { this.ping = Math.max(0, Math.round(performance.now() - this.pinged)); Bus.emit("ping", this.ping); return; }
    if (name === "Yami.UI.Resume") { this.resume = str(obj(data).key, 128); this.tries = 0; return; }
    if (name === "Yami.UI.Closed") { this.closed = str(obj(data).reason, 200); return; }
    if (Object.prototype.hasOwnProperty.call(Packages, name)) {
      let part;
      try { part = Packages[name](Array.isArray(data) ? data : obj(data), State.me); } catch (e) { console.error(name, e); return; }
      Bus.emit("state", part);
    }
    Bus.emit(name, data);
  },

  beat() {
    clearInterval(this.pinger);
    const go = () => { if (this.state === "open" && !document.hidden) { this.pinged = performance.now(); this.gmcp("Core.Ping"); } };
    go();
    this.pinger = setInterval(go, 15000);
  },

  gmcp(name, data) {
    if (!this.ws || this.ws.readyState !== 1) return false;
    this.ws.send(data === undefined ? name : `${name} ${JSON.stringify(data)}`);
    return true;
  },

  // One line to the server, exactly once, or not at all.
  write(text) {
    if (!this.ws || this.ws.readyState !== 1) return false;
    this.ws.send(new TextEncoder().encode(`${line(text)}\n`));
    return true;
  },

  // A held key or a broken alias can't flood the server: about ten lines a
  // second, thirty at once.
  allowed() {
    const now = Date.now();
    this.tokens = Math.min(30, this.tokens + (now - this.filled) / 100);
    this.filled = now;
    if (this.tokens < 1) {
      if (now - this.warned > 3000) { this.warned = now; Bus.emit("notice", "Too many commands at once: some were not sent."); }
      return false;
    }
    this.tokens -= 1;
    return true;
  }
};

// The one way anything reaches the game: a command line, sent as if typed.
// options: secret (not shown or remembered), label (what to show instead).
const Game = {
  masked: false, listeners: [],

  send(text, options = {}) {
    const cmd = line(text);
    if (Net.state !== "open") { Bus.emit("notice", "Not connected: nothing was sent."); return false; }
    if (!Net.allowed()) return false;
    if (!Net.write(cmd)) return false;
    if (!options.secret && !this.masked) Bus.emit("sent", { cmd, shown: options.label || cmd.replace(/@[0-9a-f]{12,16}\b/g, (r) => State.named(r)), by: options.by || "typed" });
    return true;
  },

  // A control the server offered. One that needs an answer goes to the
  // command line instead of being sent.
  act(cmd, name) {
    const text = cmd.replace("{}", name || "");
    if (/\s$/.test(text) || / {2}/.test(text)) { Bus.emit("compose", text); return; }
    this.send(text, { by: "button" });
  }
};
