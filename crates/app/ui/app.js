"use strict";

const invoke = (command, args) => window.__TAURI_INTERNALS__.invoke(command, args);
const $ = (selector) => document.querySelector(selector);
const POLL_MS = 1000;
const THEMES_EVERY_POLLS = 15;
const FONTS = { sans: '"Mona Sans", system-ui, sans-serif', serif: '"Source Serif 4", Georgia, serif', monospace: '"DM Mono", ui-monospace, monospace' };
const JUSTIFY = { top: "flex-start", middle: "center", bottom: "flex-end" };
const CANVAS_PX_PER_CQW = 19.2;

const app = {
  link: "looking",
  themes: [],
  themeId: null,
  live: null,
  sending: false,
  polling: false,
  themesLoading: false,
  themesFault: null,
  pollsSinceThemes: 0,
  // Bumped by every send, so a poll that started before it can't overwrite its answer.
  epoch: 0,
};

function el(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (key === "style") Object.assign(node.style, value);
    else if (key in node) node[key] = value;
    else node.setAttribute(key, value);
  }
  node.append(...children);
  return node;
}

function themeById(id) {
  return app.themes.find((theme) => theme.id === id) ?? null;
}

// Mirrors the engine's layout: the theme's sizes are pixels on a 1920 x 1080 canvas.
function slide(text, theme, emptyText) {
  const box = el("div", { className: "slide" });
  if (theme) box.style.background = theme.background;
  if (!text) {
    box.append(el("div", { className: "empty" }, emptyText ?? ""));
    return box;
  }
  const style = theme?.text;
  const cqw = (px) => `${px / CANVAS_PX_PER_CQW}cqw`;
  box.append(el("div", {
    className: "txt",
    style: style ? {
      color: style.color,
      fontFamily: FONTS[style.font] ?? FONTS.sans,
      fontSize: cqw(style.size),
      textAlign: style.align,
      justifyContent: JUSTIFY[style.position] ?? "center",
      padding: cqw(style.margin),
    } : { fontSize: cqw(88), textAlign: "center", justifyContent: "center", padding: cqw(120) },
  }, text));
  return box;
}

function describeLive(live) {
  switch (live?.type) {
    case "text": return { text: live.text, theme: live.theme, what: "Words" };
    case "cue": {
      const s = live.slide;
      const what = `${live.cue.kind === "scripture" ? "Scripture" : live.cue.kind === "song" ? "Song" : "Media"} · slide ${live.index + 1}`;
      if (s.kind === "text") return { text: s.text, theme: s.theme, what };
      return { text: s.kind === "page" ? `${s.media} · page ${s.page + 1}` : `${s.media} · video`, theme: null, what };
    }
    default: return null;
  }
}

function renderLink() {
  const states = {
    looking: ["off", "Looking for the engine", "Engine: not found yet"],
    up: ["", "Connected", "Engine: connected"],
    down: ["off", "Engine not running", "Engine: not running. Start it with livepresenterd"],
    refused: ["fail", "Engine refused this app", "Engine: refused the token"],
    badToken: ["fail", "Token isn't valid", "Engine: LIVEPRESENTER_TOKEN isn't a valid token"],
    lost: ["fail", "Can't reach the engine", "Engine: not answering"],
  };
  const [dot, chip, foot] = states[app.link];
  $("#linkDot").className = `dot ${dot}`;
  $("#footDot").className = `dot ${dot}`;
  $("#linkText").textContent = chip;
  $("#footText").textContent = foot;
  $("#link").dataset.state = app.link;
}

function renderThemes() {
  const list = $("#themes");
  const words = $("#words").value.trim();
  list.replaceChildren(...app.themes.map((theme) => {
    const button = el("button", { className: "theme", type: "button", "aria-pressed": String(theme.id === app.themeId) },
      slide(words || theme.name, theme), theme.name);
    button.dataset.theme = theme.id;
    button.addEventListener("click", () => { app.themeId = theme.id; renderThemes(); });
    return button;
  }));
  $("#themesEmpty").hidden = app.themes.length > 0;
  $("#themesWhy").textContent = app.themesFault ? faultText(app.themesFault) : "They appear once the engine answers.";
}

function renderLive() {
  const shown = describeLive(app.live);
  const known = app.live !== null;
  $("#onair").textContent = !known ? "UNKNOWN" : shown ? "LIVE" : "CLEAR";
  $("#onair").className = `onair${shown ? "" : " off"}`;
  $("#program").className = `program${shown ? "" : " clear"}`;
  $("#program").replaceChildren(slide(shown?.text, shown ? themeById(shown.theme) : null, known ? "Nothing on screen" : "Not connected"));
  const theme = shown && themeById(shown.theme);
  $("#whatson").replaceChildren(...(shown
    ? [el("b", {}, shown.what), theme ? ` in ${theme.name}` : ""]
    : [known ? "Clear. Type words and show them." : "Waiting for the engine."]));
  $("#whatson").dataset.live = shown ? "live" : known ? "clear" : "unknown";
  renderButtons();
}

function renderButtons() {
  const up = app.link === "up";
  $("#showBtn").disabled = !up || app.sending || $("#words").value.trim() === "";
  $("#clearAll").disabled = !up || app.sending || !describeLive(app.live);
}

function showError(message) {
  const box = $("#sendErr");
  box.textContent = message ?? "";
  box.hidden = !message;
}

function linkFrom(fault) {
  switch (fault?.kind) {
    case "not_running": case "no_home": return "down";
    case "bad_token": return "badToken";
    case "refused": return fault.status === 401 || fault.status === 403 ? "refused" : "up";
    default: return "lost";
  }
}

function faultText(fault) {
  if (typeof fault === "string") return fault;
  return fault?.detail ?? "The engine couldn't be reached.";
}

// Themes are their own request, so a token without library:read still runs the screens.
async function loadThemes() {
  if (app.themesLoading) return;
  app.themesLoading = true;
  app.pollsSinceThemes = 0;
  try {
    app.themes = (await invoke("themes")).themes;
    app.themesFault = null;
    if (!themeById(app.themeId)) app.themeId = app.themes[0]?.id ?? null;
  } catch (fault) {
    app.themesFault = fault;
  } finally {
    app.themesLoading = false;
  }
  renderThemes();
  renderLive();
}

function themesStale(was) {
  const shown = describeLive(app.live);
  return was !== "up" || app.pollsSinceThemes >= THEMES_EVERY_POLLS || (shown?.theme && !themeById(shown.theme));
}

async function poll() {
  if (app.polling) return;
  app.polling = true;
  const epoch = app.epoch;
  const was = app.link;
  try {
    const state = await invoke("live");
    if (epoch !== app.epoch) return;
    app.link = "up";
    app.live = state.live;
  } catch (fault) {
    if (epoch !== app.epoch) return;
    app.link = linkFrom(fault);
    app.live = null;
  } finally {
    app.polling = false;
  }
  app.pollsSinceThemes += 1;
  renderLink();
  renderLive();
  if (app.link === "up" && themesStale(was)) loadThemes();
}

async function send(command) {
  app.sending = true;
  app.epoch += 1;
  renderButtons();
  showError(null);
  try {
    const state = await invoke("send", { command });
    app.epoch += 1;
    app.live = state.live;
  } catch (fault) {
    showError(faultText(fault));
    if (fault?.kind && fault.kind !== "refused") app.link = linkFrom(fault);
  } finally {
    app.sending = false;
    renderLink();
    renderLive();
  }
}

function showWords() {
  const text = $("#words").value.trim();
  if (!text || $("#showBtn").disabled) return;
  send({ area: "live", type: "show_text", text, ...(app.themeId ? { theme: app.themeId } : {}) });
}

function clearAll() {
  if ($("#clearAll").disabled) return;
  send({ area: "live", type: "clear" });
}

function setAppearance(mode) {
  if (mode) document.documentElement.dataset.theme = mode;
  else delete document.documentElement.dataset.theme;
}

$("#words").addEventListener("input", () => { renderThemes(); renderButtons(); });
$("#words").addEventListener("keydown", (event) => {
  if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) { event.preventDefault(); showWords(); }
});
$("#showBtn").addEventListener("click", showWords);
$("#clearAll").addEventListener("click", clearAll);
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && !event.defaultPrevented) clearAll();
});
$("#themeBtn").addEventListener("click", () => {
  const dark = getComputedStyle(document.documentElement).colorScheme === "dark";
  const mode = dark ? "light" : "dark";
  localStorage.setItem("appearance", mode);
  setAppearance(mode);
});

setAppearance(localStorage.getItem("appearance"));
renderLink();
renderLive();
renderThemes();
poll();
setInterval(poll, POLL_MS);
