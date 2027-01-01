// Signing in: a form beside the plain way of typing it in the terminal.
// The password goes into one message to the server and is then gone from the
// page; it is never kept, logged or shown.

const GEM = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='-20 -22 421 421'%3E%3Cpath fill='%23ec032c' d='M71 2 118 2 78 106 0 106zM142 2 239 2 276 106 102 106zM263 2 309 2 381 106 303 106zM1 130 78 130 173 363zM105 130 275 130 190 379zM302 130 381 130 208 363z'/%3E%3C/svg%3E";

const SignIn = {
  start() {
    this.box = $("signin"); this.form = $("signin-form"); this.names = $("signin-names"); this.note = $("signin-note");
    this.form.addEventListener("submit", (e) => { e.preventDefault(); this.send(); });
    $("signin-terminal").addEventListener("click", () => this.hide(true));
    $("signin-retry").addEventListener("click", () => Net.again());
    Bus.on("Yami.UI.Welcome", (d) => this.welcome(obj(d)));
    Bus.on("Char.Login.Default", () => { if (!State.me.playing && !State.characters && !this.resuming) this.ask(); });
    Bus.on("Char.Login.Result", (d) => { if (obj(d).success) { this.say("Signed in."); } else { this.say(str(obj(d).message, 200) || "That did not work.", true); this.busy(false); $("si-pass").focus(); } });
    Bus.on("Yami.UI.Resumed", (d) => { if (!obj(d).ok) { this.resuming = false; Terminal.release(true); State.leave(); this.ask(); this.say("Please sign in again.", true); } });
    Bus.on("Yami.UI.Characters", (d) => this.pick(obj(d)));
    Bus.on("Yami.UI.Character", (d) => this.enter(obj(d)));
    Bus.on("connection", ({ state, detail }) => this.connection(state, detail));
  },

  welcome(d) {
    Settings.setWelcome(d);
    const w = Settings.welcome;
    if (!State.me.playing) Settings.load(str(d.key, 40) || "game", "");
    document.title = w.title || "YamiMUD";
    for (const el of document.querySelectorAll("[data-game]")) setText(el, w.title || "YamiMUD");
    setText($("emblem"), w.emblem || "\u25c8");
    // The engine's logo, while it goes by the engine's name; a game has its own.
    const root = document.documentElement; root.dataset.logo = w.logo; root.removeAttribute("data-starting");
    if (w.logo) document.querySelector("link[rel=icon]").setAttribute("href", GEM); setText($("signin-tag"), w.tagline || ""); setText($("signin-welcome"), w.welcome || "");
    $("signin-terminal").textContent = w.newAccounts ? "New here? Create an account" : "Sign in in the terminal instead";
  },

  ask() { this.box.hidden = false; this.form.hidden = false; this.names.hidden = true; $("signin-retry").hidden = true; this.busy(false); if (!this.typed) $("si-name").focus(); },
  hide(terminal) { this.box.hidden = true; if (terminal) { this.typed = true; Input.mask(Game.masked); Input.focus(); announce("Answer the questions in the terminal."); } },
  say(text, bad) { setText(this.note, text); toggle(this.note, "bad", !!bad); announce(text, bad); },
  busy(on) { this.form.querySelector("button[type=submit]").disabled = on; },

  send() {
    const name = $("si-name").value.trim(); const pass = $("si-pass");
    if (!name || !pass.value) { this.say("Give your account name and password.", true); return; }
    this.busy(true); this.say("Signing in\u2026");
    const sent = Net.gmcp("Char.Login.Credentials", { account: name, password: pass.value });
    pass.value = "";
    if (!sent) { this.busy(false); this.say("Not connected.", true); }
  },

  // The account's characters, as buttons (the terminal's menu works too).
  pick(d) {
    if (this.resuming) return; // (on the way back into the game)
    if (State.me.playing) State.leave();
    State.characters = arr(d.names, 50).map((n) => str(n, 40));
    if (this.typed) { this.box.hidden = true; return; }
    this.box.hidden = false; this.form.hidden = true; this.names.hidden = false; $("signin-retry").hidden = true;
    clear(this.names);
    add(this.names, [h("p", {}, State.characters.length ? "Who will you be?" : "You have no characters yet."), State.characters.map((n) => h("button", { type: "button", class: "main", click: () => Game.send(n, { by: "button" }) }, n)),
      h("button", { type: "button", click: () => { this.hide(true); Game.send("new", { by: "button" }); } }, "Make a new character")]);
    this.names.querySelector("button").focus();
  },

  enter(d) {
    const name = str(d.name, 40); const key = str(d.key, 40);
    const same = Settings.who === key && this.last === key;
    this.last = key; this.typed = false; this.resuming = false;
    Terminal.release(false);
    Settings.load(str(d.game, 40) || Settings.game, key);
    if (!same) Terminal.wipe();
    State.fresh(name, key);
    State.characters = null;
    this.box.hidden = true; this.busy(false); this.say("");
    if (!matchMedia("(pointer: coarse)").matches) Input.focus();
  },

  connection(state, detail) {
    if (state === "open") { this.resuming = this.hadKey; this.hadKey = false; Terminal.release(false); if (this.resuming) Terminal.hold = []; return; }
    this.hadKey = !!Net.resume;
    if (state === "closed" || state === "off") {
      this.typed = false; State.leave();
      this.box.hidden = false; this.form.hidden = true; this.names.hidden = true; $("signin-retry").hidden = false;
      this.say(detail || "You have left the game."); $("signin-retry").focus();
    }
  }
};
