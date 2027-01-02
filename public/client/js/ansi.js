// Coloured terminal text to elements. Only colours, bold, faint, italic,
// underline and inverse are understood; every other escape sequence is
// dropped, and the characters go in as text.

const BASE16 = ["#000000", "#cd4a4a", "#5fae5f", "#c8a24a", "#5a86d6", "#b36bc0", "#4fb0b8", "#c8c8c8",
  "#7a7a7a", "#f07070", "#86d886", "#f0d070", "#86aef5", "#d896e6", "#80dce4", "#ffffff"];
const CUBE = [0, 95, 135, 175, 215, 255];
function xterm(n) {
  if (n < 16) return BASE16[n];
  const hex = (v) => v.toString(16).padStart(2, "0");
  if (n >= 232) { const g = hex(8 + (n - 232) * 10); return `#${g}${g}${g}`; }
  const c = n - 16;
  return `#${hex(CUBE[Math.floor(c / 36)])}${hex(CUBE[Math.floor(c / 6) % 6])}${hex(CUBE[c % 6])}`;
}
const luminance = (c) => { const f = (i) => { const v = parseInt(c.slice(i, i + 2), 16) / 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; }; return 0.2126 * f(1) + 0.7152 * f(3) + 0.0722 * f(5); };
const contrast = (a, b) => { const [x, y] = [luminance(a), luminance(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
// A colour that can be read on this theme's background: lightened (or
// darkened) until it can.
const Readable = {
  cache: new Map(), against: "",
  on(fg, bg) {
    if (bg !== this.against) { this.cache.clear(); this.against = bg; }
    let out = this.cache.get(fg);
    if (out) return out;
    out = fg;
    const to = luminance(bg) < 0.4 ? 255 : 0;
    for (let i = 0; i < 8 && contrast(out, bg) < 4.5; i++) {
      out = `#${[1, 3, 5].map((p) => { const v = parseInt(out.slice(p, p + 2), 16); return Math.round(v + (to - v) * 0.22).toString(16).padStart(2, "0"); }).join("")}`;
    }
    if (this.cache.size > 2000) this.cache.clear();
    this.cache.set(fg, out);
    return out;
  }
};

// A colour dark enough for white words on it (the labels in the bars).
const Deep = new Map();
function deep(c) {
  if (!color(c)) return c;
  if (!Deep.has(c)) { let out = c; for (let i = 0; i < 12 && contrast(out, "#ffffff") < 4.6; i++) out = `#${[1, 3, 5].map((p) => Math.round(parseInt(out.slice(p, p + 2), 16) * 0.92).toString(16).padStart(2, "0")).join("")}`; if (Deep.size > 500) Deep.clear(); Deep.set(c, out); }
  return Deep.get(c);
}

class Ansi {
  constructor() { this.reset(); this.rest = ""; }
  reset() { this.fg = null; this.bg = null; this.bold = this.dim = this.italic = this.under = this.inverse = false; }

  sgr(codes) {
    const p = codes === "" ? [0] : codes.split(/[;:]/).map((x) => parseInt(x, 10) || 0);
    for (let i = 0; i < p.length; i++) {
      const c = p[i];
      if (c === 0) this.reset();
      else if (c === 1) this.bold = true;
      else if (c === 2) this.dim = true;
      else if (c === 3) this.italic = true;
      else if (c === 4) this.under = true;
      else if (c === 7) this.inverse = true;
      else if (c === 22) this.bold = this.dim = false;
      else if (c === 23) this.italic = false;
      else if (c === 24) this.under = false;
      else if (c === 27) this.inverse = false;
      else if (c >= 30 && c <= 37) this.fg = `var(--ink-${c - 30 + (this.bold && c === 30 ? 8 : 0)})`;
      else if (c === 39) this.fg = null;
      else if (c >= 40 && c <= 47) this.bg = `var(--ink-${c - 40})`;
      else if (c === 49) this.bg = null;
      else if (c >= 90 && c <= 97) this.fg = `var(--ink-${c - 82})`;
      else if (c >= 100 && c <= 107) this.bg = `var(--ink-${c - 92})`;
      else if (c === 38 || c === 48) {
        let v = null;
        if (p[i + 1] === 5) { v = xterm(clamp(p[i + 2] || 0, 0, 255)); i += 2; } else if (p[i + 1] === 2) { v = `#${[2, 3, 4].map((k) => clamp(p[i + k] || 0, 0, 255).toString(16).padStart(2, "0")).join("")}`; i += 4; }
        if (v) { if (c === 38) this.fg = v; else this.bg = v; }
      }
    }
  }

  // Lines of [{t: text, …style}] from a piece of text; a sequence cut in two
  // by the network waits for its other half.
  lines(text) {
    let s = this.rest + text.replace(/\r/g, "");
    this.rest = "";
    const cut = s.match(/\x1b(?:\[[\d;:?]*)?$/);
    if (cut) { this.rest = cut[0]; s = s.slice(0, cut.index); }
    const out = [[]];
    const put = (t) => t.split("\n").forEach((part, i) => { if (i) out.push([]); const c = part.replace(CONTROL, "").replace(BIDI, ""); if (c) out[out.length - 1].push(this.piece(c)); });
    // (sequences: CSI, OSC to its end, and any other two-character escape)
    const re = /\x1b\[([\d;:?]*)([@-~])|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)?|\x1b./g;
    let at = 0; let m;
    while ((m = re.exec(s))) {
      if (m.index > at) put(s.slice(at, m.index));
      at = m.index + m[0].length;
      if (m[2] === "m") this.sgr(m[1]);
    }
    if (at < s.length) put(s.slice(at));
    return out;
  }
  piece(t) { return { t, fg: this.fg, bg: this.bg, bold: this.bold, dim: this.dim, italic: this.italic, under: this.under, inverse: this.inverse }; }

  static draw(pieces, el) {
    const back = (Settings.resolved || Settings.theme()).colors.terminal;
    for (const p of pieces) {
      let { fg, bg } = p;
      if (p.inverse) [fg, bg] = [bg || back, fg || "#c8c8c8"];
      if (!fg && !bg && !p.bold && !p.dim && !p.italic && !p.under) { el.append(document.createTextNode(p.t)); continue; }
      const s = h("span", { class: [p.bold && "b", p.dim && "d", p.italic && "i", p.under && "u"].filter(Boolean).join(" ") || null }, p.t);
      // (the plain colours are the theme's, and change with it)
      if (fg) s.style.color = fg[0] === "#" ? Readable.on(fg, bg && bg[0] === "#" ? bg : back) : fg;
      if (bg) s.style.backgroundColor = bg;
      el.append(s);
    }
    return el;
  }
  static plain(pieces) { return pieces.map((p) => p.t).join(""); }
}
