// The game's text. Lines are added at the bottom, a frame's worth at a time,
// and the oldest removed beyond the limit, so an evening's play stays as
// light as its first minute.

const Terminal = {
  ansi: new Ansi(), waiting: [], stuck: true, unseen: 0, hits: [],

  start() {
    this.out = $("out");
    this.more = $("newer");
    this.out.addEventListener("scroll", () => {
      // (moved by a change of size, not by the reader: it stays where it was)
      if (this.tall !== this.out.clientHeight) return;
      this.stuck = this.out.scrollHeight - this.out.scrollTop - this.out.clientHeight < 40; if (this.stuck) this.caughtUp();
    }, { passive: true });
    // (another height, a turned phone, a keyboard: still at the newest line)
    if (window.ResizeObserver) new ResizeObserver(() => { this.tall = this.out.clientHeight; if (this.stuck) this.bottom(); Net.resized(); }).observe(this.out); else setInterval(() => { this.tall = this.out.clientHeight; }, 500);
    this.more.addEventListener("click", () => this.bottom());
    // While a lost connection is being taken up again, the greeting and the
    // menu are held back: shown only if it has to be done by hand.
    Bus.on("text", (m) => { if (this.hold) this.hold.push(m); else this.take(m); });
    Bus.on("sent", (m) => { if (Settings.data.play.echo) this.local(`> ${m.shown}`, "sent"); });
    Bus.on("notice", (t) => { this.local(t, "notice"); announce(t); });
    Bus.on("settings", () => { this.out.classList.toggle("marks", Settings.data.play.combatMarks); setAttr(this.out, "aria-live", Settings.data.play.speak === "off" ? "off" : "polite"); toggle($("prompt"), "gone", !Settings.data.play.prompt); });
  },

  // How many characters fit on a line of it (0 while it can't be seen).
  cols() {
    const probe = h("div", { class: "ln", "aria-hidden": "true" }, h("span", {}, "0".repeat(40)));
    this.out.append(probe);
    const one = probe.firstChild.getBoundingClientRect().width / 40; const room = probe.clientWidth;
    probe.remove();
    return one > 0 && room > 0 ? Math.floor(room / one + 0.01) : 0;
  },

  release(show) { const l = this.hold || []; this.hold = null; if (show) for (const m of l) this.take(m); },

  // What the server sent, with what kind of line it said it was. ("ask" is a
  // question that waits for an answer: an ordinary line here, unlike the prompt.)
  take({ text, tag }) {
    const lines = this.ansi.lines(text);
    const kind = tag ? str(tag.c, 20) : "";
    if (kind === "prompt") {
      const last = lines.filter((l) => l.length).pop() || [];
      Ansi.draw(last, clear($("prompt")));
      return;
    }
    if (lines.length > 1 && !lines[lines.length - 1].length) lines.pop();
    const t = Date.now();
    const k = kind === "combat" ? str(tag.k, 20) : "";
    const known = k && Object.prototype.hasOwnProperty.call(COMBAT_KINDS, k) ? k : k === "dmg_out" ? "you_hit" : k === "dmg_in" ? "hit_you" : k === "avoid" ? "dodge" : "";
    for (const pieces of lines) this.waiting.push({ pieces, kind, k: known, crit: !!(tag && tag.crit), ch: tag ? str(tag.ch, 40) : "", staff: kind === "staff" || !!(tag && tag.staff), apart: apart(kind) && !tag.r, t });
    // (a hidden tab with a great deal waiting keeps only what will be shown)
    if (this.waiting.length > Settings.data.play.scrollback + 500) this.waiting.splice(0, this.waiting.length - Settings.data.play.scrollback);
    for (const pieces of lines) Bus.emit("line", { plain: Ansi.plain(pieces), pieces, kind, k: known, ch: tag ? str(tag.ch, 40) : "", staff: kind === "staff" || !!(tag && tag.staff), reply: !!(tag && tag.r), t });
    Frame.ask("terminal", () => this.draw());
  },

  // A line of the client's own.
  local(text, cls) {
    this.waiting.push({ pieces: [{ t: str(text, 1000) }], kind: "local", cls, t: Date.now() });
    Frame.ask("terminal", () => this.draw());
  },

  draw() {
    const list = this.waiting; this.waiting = [];
    if (!list.length) return;
    const box = document.createDocumentFragment();
    let shown = 0;
    for (const l of list) {
      if (l.kind === "chat" && !Settings.data.play.chatInTerminal) continue;
      if (l.apart) continue; // (the player has it in a tab of its own)
      // blank lines never pile up
      if (!l.pieces.length) { if (this.blank) continue; this.blank = true; } else this.blank = false;
      const el = h("div", { class: ["ln", l.kind && `c-${l.kind.replace(/[^a-z]/g, "")}`, l.k && `k-${l.k}`, l.crit && "crit", l.cls].filter(Boolean).join(" ") });
      if (l.k) { el.dataset.mark = l.crit ? "!" : COMBAT_KINDS[l.k][0]; el.style.setProperty("--k", `var(--k-${l.crit ? "critical" : l.k})`); }
      Ansi.draw(l.pieces, el);
      if (!l.pieces.length) el.append("\u00a0");
      if (Settings.data.play.speak === "important" && l.kind === "combat" && !["telegraph", "boss", "defeat", "interrupt", "hit_you"].includes(l.k)) el.setAttribute("aria-hidden", "true");
      box.append(el); shown += 1;
    }
    if (!shown) return;
    const keep = this.out.scrollTop;
    this.out.append(box);
    let extra = this.out.childElementCount - Settings.data.play.scrollback;
    if (extra > 0) {
      let gone = 0;
      if (!this.stuck) { const at = this.out.children[Math.min(extra, this.out.childElementCount - 1)]; gone = at.offsetTop - this.out.firstElementChild.offsetTop; }
      while (extra-- > 0) this.out.firstElementChild.remove();
      if (!this.stuck) this.out.scrollTop = keep - gone;
    }
    if (this.stuck) this.out.scrollTop = this.out.scrollHeight;
    else { this.unseen += shown; this.more.hidden = false; setText(this.more, `${plural(this.unseen, "new line")} \u2193`); }
  },

  caughtUp() { if (this.unseen || !this.more.hidden) { this.unseen = 0; this.more.hidden = true; } },
  bottom() { this.stuck = true; this.out.scrollTop = this.out.scrollHeight; this.caughtUp(); },
  page(dir) { this.out.scrollBy({ top: dir * this.out.clientHeight * 0.85 }); },
  wipe() { clear(this.out); this.waiting = []; this.ansi = new Ansi(); this.blank = false; clear($("prompt")); this.bottom(); }
};
