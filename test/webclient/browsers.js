// Browsers for the tests that need one (browser.js, studio_map.js,
// studio_environs.js).
"use strict";
// Which browser: YAMIMUD_BROWSER=chromium (the default), firefox or webkit, as
// Playwright has them installed. Two more are Chromium dressed up, for a
// machine without the others: they find what the page asks for in vain, not
// what another engine does differently.
//   duckduckgo    its app on Android and Windows shows pages with Chromium's
//                 engine, but has no notifications and sends Global Privacy Control
//   like-firefox  without what only Chromium has, and buttons cannot be dragged
const KIND = process.env.YAMIMUD_BROWSER || "chromium";
const ENGINE = ["firefox", "webkit"].includes(KIND) ? KIND : "chromium";
const AGENTS = {
  duckduckgo: ["Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$V.0.0.0 Safari/537.36 Ddg/$V.0.0.0", "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/$V.0.0.0 Mobile Safari/537.36 DuckDuckGo/5 Ddg/17.4"],
  "like-firefox": ["Mozilla/5.0 (X11; Linux x86_64; rv:155.0) Gecko/20100101 Firefox/155.0", "Mozilla/5.0 (Android 15; Mobile; rv:155.0) Gecko/155.0 Firefox/155.0"]
};
const DRESS = {
  duckduckgo: () => { delete window.Notification; delete window.chrome; Object.defineProperty(Navigator.prototype, "globalPrivacyControl", { get: () => true }); },
  "like-firefox": () => {
    for (const [o, names] of [[window, ["chrome", "webkitRequestAnimationFrame", "webkitURL", "showOpenFilePicker", "showSaveFilePicker", "documentPictureInPicture", "launchQueue", "navigation", "scheduler", "queryLocalFonts", "getScreenDetails"]], [Document.prototype, ["caretRangeFromPoint", "startViewTransition"]],
      [Element.prototype, ["scrollIntoViewIfNeeded", "webkitRequestFullscreen", "webkitMatchesSelector", "computedStyleMap"]], [Navigator.prototype, ["userAgentData", "deviceMemory", "connection", "virtualKeyboard", "keyboard", "bluetooth", "usb", "hid", "serial", "wakeLock"]], [Performance.prototype, ["memory"]], [KeyboardEvent.prototype, ["keyIdentifier"]]]) for (const n of names) { try { delete o[n]; } catch (e) { /* not there */ } }
    window.addEventListener("mousedown", (e) => { const b = e.target.closest && e.target.closest("button"); if (b) for (let x = b; x; x = x.parentElement) if (x.draggable) { x.draggable = false; setTimeout(() => { x.draggable = true; }, 2000); } }, true);
  }
};

const launch = (pw) => pw[ENGINE].launch(ENGINE === "chromium" ? { args: ["--no-proxy-server"] } : {});

// A context of a browser as it is, or dressed up as `as`.
const context = async (b, options, as = KIND) => {
  const how = { ...options };
  if (AGENTS[as]) { how.userAgent = AGENTS[as][how.isMobile ? 1 : 0].replaceAll("$V", b.version().split(".")[0]); if (as === "duckduckgo") how.extraHTTPHeaders = { "Sec-GPC": "1" }; } else if (ENGINE !== "chromium") delete how.userAgent;
  if (ENGINE === "firefox") delete how.isMobile; // (Playwright's Firefox has no such thing)
  const ctx = await b.newContext(how);
  if (DRESS[as]) await ctx.addInitScript(DRESS[as]);
  return ctx;
};

module.exports = { KIND, ENGINE, launch, context };
