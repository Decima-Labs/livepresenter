"use strict";

// A loop drives the app headless, so the debug-only drive harness may stand in for the engine.
async function invoke(command, args, options) {
  try {
    return await (window.__drive?.invoke ?? window.__TAURI_INTERNALS__.invoke)(command, args, options);
  } catch (fault) {
    if (fault?.kind === "locked") toast(fault.detail);
    throw fault;
  }
}
const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => [...document.querySelectorAll(selector)];
const POLL_MS = 1000;
const PUT_BACK_DEPTH = 5;
const PUT_BACK_TOAST_MS = 6000;
const SETTLE_RETRY_MS = 100;
const LIBRARY_EVERY_POLLS = 15;
const FONTS = { sans: '"Mona Sans", system-ui, sans-serif', serif: '"Source Serif 4", Georgia, serif', monospace: '"DM Mono", ui-monospace, monospace' };
// The engine refuses a font name holding a quote, so wrapping it in quotes is safe.
const fontFamily = (style) => (style.font_name ? `"${style.font_name}", ` : "") + (FONTS[style.font] ?? FONTS.sans);
const JUSTIFY = { top: "flex-start", middle: "center", bottom: "flex-end" };
const CANVAS_PX_PER_CQW = 19.2;
const SHELVES = ["playlists", "songs", "bibles", "media"];
const SHELF_EMPTY = {
  playlists: ["No playlists yet", "Make one with New playlist below, then open a song, passage or picture and choose Add to playlist."],
  songs: ["No songs yet", "Bring them over from ProPresenter: choose Import at the top, then Bring over from ProPresenter, and pick your ProPresenter folder."],
  bibles: ["No Bibles yet", "Import a translation in Setup, under Bibles."],
  media: ["No media yet", "Bring in pictures, videos or a PowerPoint with Import at the top."],
  audio: ["No audio yet", "Bring in walk-in music or sound effects with Import audio below."],
};
const NO_AUDIO = { playing: null, media: [], crossfade_ms: 0, repeat: false, fading_out: false, paused: false, output_lost: false, video_output_lost: false };
const BOOKS = ("Gen:Genesis Exod:Exodus Lev:Leviticus Num:Numbers Deut:Deuteronomy Josh:Joshua Judg:Judges Ruth 1Sam:1_Samuel 2Sam:2_Samuel "
  + "1Kgs:1_Kings 2Kgs:2_Kings 1Chr:1_Chronicles 2Chr:2_Chronicles Ezra Neh:Nehemiah Esth:Esther Job Ps:Psalms Prov:Proverbs "
  + "Eccl:Ecclesiastes Song:Song_of_Songs Isa:Isaiah Jer:Jeremiah Lam:Lamentations Ezek:Ezekiel Dan:Daniel Hos:Hosea Joel Amos "
  + "Obad:Obadiah Jonah Mic:Micah Nah:Nahum Hab:Habakkuk Zeph:Zephaniah Hag:Haggai Zech:Zechariah Mal:Malachi Matt:Matthew Mark "
  + "Luke John Acts Rom:Romans 1Cor:1_Corinthians 2Cor:2_Corinthians Gal:Galatians Eph:Ephesians Phil:Philippians Col:Colossians "
  + "1Thess:1_Thessalonians 2Thess:2_Thessalonians 1Tim:1_Timothy 2Tim:2_Timothy Titus Phlm:Philemon Heb:Hebrews Jas:James "
  + "1Pet:1_Peter 2Pet:2_Peter 1John:1_John 2John:2_John 3John:3_John Jude Rev:Revelation")
  .split(" ").map((entry) => { const [id, name = id] = entry.split(":"); return { id, name: name.replaceAll("_", " ") }; });

const ALL_LAYERS = { slide: true, media: true, message: true, props: true, lower_third: true };
const PLAIN_SCREENS = { look: { audience: ALL_LAYERS, stream: ALL_LAYERS, stage: "slides" }, frozen: false };

const app = {
  link: "looking",
  volume: { busy: false },
  audio: null,
  props: [],
  upProps: [],
  level: null,
  themes: [],
  themeId: null,
  live: null,
  sending: false,
  polling: false,
  themesLoading: false,
  themesFault: null,
  pollsSinceLibrary: 0,
  // Each shelf is null until it loads, then { list } or { fault }.
  library: { playlists: null, songs: null, bibles: null, media: null },
  // The media ids the library lacks that something still names, or null until the engine answers.
  missingMedia: null,
  timersDrawn: null,
  // The playlist the operator was last told has missing media, so opening it again doesn't repeat it.
  warnedPlaylist: null,
  // The slide a clear took off, which Next goes on from while nothing is live.
  resume: null,
  // The playlist slide a picture, video or live input went up over, which Next goes back to.
  setAside: null,
  background: null,
  libraryLoading: null,
  libraryEdits: 0,
  // Settings writes saveSettings has sent and the engine hasn't answered yet.
  settingsWrites: 0,
  shelf: "playlists",
  // The playlist folders the operator has folded shut, kept between launches.
  folded: new Set(),
  plShut: new Set(),
  shuffle: false,
  newBins: new Set(),
  namingBin: false,
  renaming: null,
  toastUndo: null,
  plUndo: null,
  plSwapOpen: false,
  proFolders: undefined,
  toastDone: null,
  // What the screens show, and what they showed before each of the last changes to them, newest
  // last, for Put back; and what Put back took down, for Shift-Z.
  shown: null,
  history: [],
  future: [],
  restoring: false,
  // Media items deleted while their Undo is still on offer, kept off the shelf until the engine deletes them.
  leaving: new Set(),
  // The PowerPoints last dropped in whose slides lost parts of their design.
  lossy: [],
  draggingMedia: null,
  // A song row or the open passage dragged, which the docked playlist takes.
  draggingCue: null,
  // The playlist docked beside the library while another shelf is up: the one last opened, until it's closed.
  dock: null,
  // Whether the operator narrowed the docked playlist to its item numbers, which nothing else changes.
  dockRail: localStorage.getItem("dockRail") === "1",
  track: null,
  // The playlist being dragged to a folder, or null.
  dragging: null,
  // What the middle column shows: typed words, a cue's slides, a Bible to pick a passage from, or a
  // playlist's run sheet.
  pick: { kind: "words" },
  slides: null,
  // The run sheet's items with their slides, and the items they were loaded for.
  sheet: null,
  sheetFor: null,
  slidesTicket: 0,
  // Bumped when the picked cue's slides arrive, which redraws the picked cue but not the shelf.
  picked: 0,
  refTicket: 0,
  refFault: null,
  refHits: null,
  // Bumped when themes, shelves or slides arrive. Renders skip when nothing they show changed, so a
  // poll never rebuilds a list under the operator's pointer.
  loaded: 0,
  drawn: { shelf: "", pick: "", program: "", bin: "", dock: "" },
  // Words typed in quick edit and not saved, by slide, and songs whose last edit isn't in the engine, by id.
  drafts: new Map(),
  unsaved: new Map(),
  // The live cue's slides, for Back and Next, and the engine's own picture of the screen. Each is
  // fetched when what's live changes, and an answer for something no longer live is dropped.
  // An edit keeps the live cue and so its key: liveSlidesFor is emptied to read the slides again.
  liveSlidesFor: "",
  liveSlidesOf: "",
  liveSlidesTicket: 0,
  liveSlidesRead: 0,
  liveSlidesSaid: "",
  liveSlides: null,
  // Where the live slide is in its song and every slide's words as last known, so it's found again once
  // the song has changed, even when another slide has the words it went up with.
  liveAt: null,
  liveOff: [],
  liveSong: null,
  // What the Next monitor shows Next will reach from the live slide. Only the engine decides where
  // the item ends: Next always asks it, so a stale monitor never clears the screens.
  aheadFor: "",
  ahead: null,
  frameFor: "",
  frameLoading: false,
  frameMoving: false,
  frame: null,
  stageFor: "",
  stage: null,
  wordsFor: "",
  wordsLoading: false,
  words: null,
  video: null,
  videoAt: 0,
  screens: PLAIN_SCREENS,
  // The message over the screens and the started timers, as the last state read them.
  message: null,
  timers: [],
  // The Page a parent and Timers sheets' lists: null until they load, then { list } or { fault }.
  messages: null,
  timerList: null,
  macroList: null,
  macroWrites: 0,
  // The file the operator picked to import: { name, size, kind, bytes, preview, fault, busy }.
  importing: null,
  mode: "run",
  usage: null,
  sync: null,
  pane: "screens",
  msgPick: null,
  msgValues: {},
  msgTimers: [],
  // The playlist place the live cue went up from: { playlist, at, key }, or null.
  liveFrom: null,
  pcoLinks: null,
  soundAt: null,
  // What the playlist sheet adds to a playlist: a cue, or null when it only makes a new playlist.
  plFor: null,
  // What a new timer counts, whether the Messages sheet shows its New message form, and the id
  // being edited in each sheet (null when adding).
  timKind: "countdown",
  timEdit: null,
  msgNew: false,
  msgEdit: null,
  // The Macros sheet's draft: name, steps, and the id being edited (null when adding).
  macDraft: { name: "", steps: [], edit: null },
  // Timers and messages for the draft's step pickers, loaded with the macros list.
  macTimers: null,
  macMessages: null,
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

// The poll redraws every second; a node rewritten with what it already holds is a new node each
// time, which the web view piles up through a long service, so only a change is written.
function put(node, text) {
  const value = text == null ? "" : String(text);
  if (node.textContent !== value) node.textContent = value;
}

// One polite voice for what changes without the operator: the live slide, an unplugged output, a timer. Each kind
// is said only when it changes, never its first reading unless `fresh` (a timer that appears has just started), and
// nothing before the first poll is drawn, so opening the app is quiet. `as` stands for text that moves by itself.
const heard = new Map();
let saying = [];
function announce(kind, text, fresh = false, as = text) {
  if (!text) return;
  const was = heard.get(kind);
  heard.set(kind, as);
  if (!app.hearing || was === as || (was === undefined && !fresh)) return;
  // One redraw can change several things, and a second write would cut off the first.
  if (saying.push(text) > 1) return;
  queueMicrotask(() => {
    put($("#said"), saying.join(". "));
    saying = [];
  });
}

function fill(node, key, parts) {
  if (node.dataset.drawn === key) return;
  node.dataset.drawn = key;
  node.replaceChildren(...parts());
}

function themeById(id) {
  return app.themes.find((theme) => theme.id === id) ?? null;
}

// Mirrors the engine's layout: the theme's sizes are pixels on a 1920 x 1080 canvas.
function slide(text, theme, emptyText, beside) {
  const box = el("div", { className: "slide" });
  if (theme) box.style.background = theme.background;
  if (!text) {
    box.append(el("div", { className: "empty" }, emptyText ?? ""));
    return box;
  }
  const style = theme?.text;
  const cqw = (px) => `${px / CANVAS_PX_PER_CQW}cqw`;
  // The engine sets a second translation in the right column of three equal margins.
  const half = cqw((CANVAS_PX_PER_CQW * 100 + (style?.margin ?? 120)) / 2);
  const column = (words) => fitting(el("div", {
    className: "txt",
    style: style ? {
      color: style.color,
      fontFamily: fontFamily(style),
      fontSize: cqw(style.size),
      textAlign: style.align,
      justifyContent: JUSTIFY[style.position] ?? "center",
      padding: cqw(style.margin),
      textTransform: style.all_caps ? "uppercase" : "",
      fontWeight: style.bold ? "700" : "",
      fontStyle: style.italic ? "italic" : "",
      lineHeight: style.line_spacing ? String(style.line_spacing / 100) : "",
      ...effectStyle(style.effects, cqw),
    } : { fontSize: cqw(88), textAlign: "center", justifyContent: "center", padding: cqw(120) },
  }, words));
  if (beside) {
    const [left, right] = [column(text), column(beside)];
    left.style.paddingRight = right.style.paddingLeft = half;
    box.append(left, right);
  } else box.append(column(text));
  return box;
}

// Mirrors the engine's Scale to fit: words too many for their box shrink together, down to half
// their size (FIT_FLOOR in render/placed.rs). Below that they're cut off, and the node is marked
// "over" so the editor can warn. Needs the node in the page, so a new one is fitted once it's placed.
const FIT_FLOOR = 0.5;

function fitText(node) {
  if (!node?.isConnected) return null;
  node.dataset.size ??= node.style.fontSize;
  const at = (share) => { node.style.fontSize = share === 1 ? node.dataset.size : `calc(${node.dataset.size} * ${share})`; };
  const over = () => node.scrollHeight > node.clientHeight + 1;
  at(1);
  delete node.dataset.fit;
  if (!node.clientHeight || !over()) return null;
  at(FIT_FLOOR);
  if (over()) return (node.dataset.fit = "over");
  let [fits, not] = [FIT_FLOOR, 1];
  for (let step = 0; step < 6; step += 1) {
    const share = (fits + not) / 2;
    at(share);
    if (over()) not = share; else fits = share;
  }
  at(fits);
  return (node.dataset.fit = "shrunk");
}

function fitting(node) {
  queueMicrotask(() => fitText(node));
  return node;
}

// The engine draws effects as copies of the words; the preview comes close with CSS.
function effectStyle(effects, cqw) {
  const { shadow, outline, glow } = effects ?? {};
  const shadows = [
    shadow && `${cqw(shadow.x)} ${cqw(shadow.y)} 0 ${shadow.color}`,
    glow && `0 0 ${cqw(glow.radius)} ${glow.color}`,
  ].filter(Boolean);
  return {
    textShadow: shadows.join(", "),
    webkitTextStroke: outline ? `${cqw(outline.width * 2)} ${outline.color}` : "",
    paintOrder: outline ? "stroke fill" : "",
  };
}

const COPYRIGHT_SAMPLE = "Song title · Author · © Holder · CCLI Song # · CCLI Licence #";

// Each effect's one size, and what turning it on starts with.
const EFFECTS = {
  Shadow: { key: "shadow", start: 4, size: (e) => Math.max(Math.abs(e.x), Math.abs(e.y)), make: (n, color) => ({ color, x: n, y: n }) },
  Outline: { key: "outline", start: 3, size: (e) => e.width, make: (n, color) => ({ color, width: n }) },
  Glow: { key: "glow", start: 12, size: (e) => e.radius, make: (n, color) => ({ color, radius: n }) },
};

function setEffect(theme, name, on, size, color) {
  const { key, make } = EFFECTS[name];
  const effects = { ...theme.text.effects };
  if (on) effects[key] = make(size, color);
  else delete effects[key];
  if (Object.keys(effects).length) theme.text.effects = effects;
  else delete theme.text.effects;
}

function effectSizesFit(theme) {
  return Object.values(EFFECTS).every(({ key, size }) => {
    const effect = theme.text.effects?.[key];
    return !effect || (Number.isInteger(size(effect)) && size(effect) >= 1 && size(effect) <= 40);
  });
}

// Line spacing is kept as a percent of the size, 80 to 300; left out, it's 125.
const SPACING_DEFAULT = 125;

function spacingFits(theme) {
  const spacing = theme.text.line_spacing;
  return spacing === undefined || (Number.isInteger(spacing) && spacing >= 80 && spacing <= 300);
}

function describeLive(live) {
  switch (live?.type) {
    case "text": return { text: live.text, theme: live.theme, what: "Words" };
    case "cue": {
      const s = live.slide;
      const what = s.kind === "video"
        ? `${cueLabel(live.cue)} · video ${app.video?.playing ? "playing" : "paused"}`
        : `${cueLabel(live.cue)} · slide ${live.index + 1}`;
      return { ...slideFace(s), what };
    }
    default: return null;
  }
}

// The frame changes with what's live and with the message over it.
function liveKey() {
  return JSON.stringify([app.live, app.background, app.message?.text ?? null, app.screens, app.upProps.map((prop) => prop.media)]);
}

function wordsOff(screen) {
  const { look } = app.screens;
  return !look[screen].slide || !!look.words_cleared?.[screen];
}

function wordsCleared() {
  return wordsOff("audience") && wordsOff("stream");
}

// The same slide put up again after an edit isn't the next slide, so words that were cleared stay off.
async function showAgain(command) {
  const cleared = app.screens.look.words_cleared;
  const refused = await send(command);
  if (!refused && cleared) await send({ area: "live", type: "set_look", words_cleared: cleared });
  return refused;
}

// Each transition the app offers, as "kind:ms"; Clear is offered a cut or a fade.
const MOVES = [["cut", "Cut"], ["dissolve:500", "Dissolve 0.5 s"], ["dissolve:1000", "Dissolve 1 s"], ["dissolve:2000", "Dissolve 2 s"], ["fade_through_black:1000", "Through black 1 s"], ["fade_through_black:2000", "Through black 2 s"], ["push:500", "Push 0.5 s"], ["push:1000", "Push 1 s"], ["wipe:500", "Wipe 0.5 s"], ["wipe:1000", "Wipe 1 s"]];
// A prop cuts, dissolves or wipes in; any other kind would move the slide under it.
const PROP_MOVES = [["cut", "Cut"], ["dissolve:500", "Dissolve 0.5 s"], ["dissolve:1000", "Dissolve 1 s"], ["wipe:500", "Wipe 0.5 s"], ["wipe:1000", "Wipe 1 s"]];
const CLEAR_MOVES = [["cut", "Cut"], ["dissolve:500", "Fade 0.5 s"], ["dissolve:1000", "Fade 1 s"], ["dissolve:2000", "Fade 2 s"]];
const MOVE_NAMES = { cut: "Cut", dissolve: "Dissolve", fade_through_black: "Through black", push: "Push", wipe: "Wipe" };
const MOVE_SCREENS = { audience: "Audience", stream: "Stream", clear: "Clear" };

function moveValue(move) {
  return move ? (move.kind === "cut" ? "cut" : `${move.kind}:${move.ms}`) : "";
}

function moveText(move) {
  return move.kind === "cut" ? "Cut" : `${MOVE_NAMES[move.kind]} ${move.ms / 1000} s`;
}

// How a group's slides now come up, after "Every Chorus slide now ".
function moveVerb(move) {
  if (!move) return "follows the screen's transition";
  const s = `${move.ms / 1000} s`;
  return { cut: "cuts", dissolve: `dissolves ${s}`, fade_through_black: `goes through black ${s}`, push: `pushes ${s}`, wipe: `wipes ${s}` }[move.kind] ?? moveText(move);
}

function moveOf(value) {
  const [kind, ms] = value.split(":");
  return kind ? { kind, ms: Number(ms ?? 500) } : null;
}

// A picker keeps its options while they hold the value, so an open list isn't rebuilt under the
// pointer; one a song or import brought that isn't offered, such as 1.5 s, is added as it is.
function moveOptions(select, blank, move, choices = MOVES) {
  const value = moveValue(move);
  if (![...select.options].some((o) => o.value === value)) {
    const extra = value && !choices.some(([v]) => v === value) ? [[value, moveText(move)]] : [];
    select.replaceChildren(...[...(blank ? [["", blank]] : []), ...choices, ...extra].map(([v, text]) => el("option", { value: v }, text)));
  }
  select.value = value;
}

// A playing video changes the frame every poll, so its picture is fetched again each time. A
// screen's first picture of what went live is read as it is, so the monitor follows at once; one
// read while the screen dissolves or pushes holds both slides, so the next is asked of the engine
// only once the screen has settled, and the engine alone says when that is.
function frameKey(shows) {
  const settled = shows === liveKey();
  return JSON.stringify([liveKey(), app.video?.playing ? app.video.position_ms : null, settled]);
}

const BLANK = /\{([^{}]*)\}/g;
function blanksOf(text) {
  return [...new Set([...text.matchAll(BLANK)].map((m) => m[1]))];
}

// The engine fills a blank named for a timer with that timer as it counts, so nobody types it.
function blankTimer(name) {
  const lower = name.toLowerCase();
  return app.msgTimers.find((timer) => timer.name.toLowerCase() === lower || timer.id.toLowerCase() === lower) ?? null;
}

function typedBlanks(text) {
  return blanksOf(text).filter((name) => !blankTimer(name));
}

function clockText(seconds) {
  const s = Math.abs(seconds);
  const h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60, pad = (n) => String(n).padStart(2, "0");
  return `${seconds < 0 ? "-" : ""}${h ? `${h}:${pad(m)}` : m}:${pad(s % 60)}`;
}

function timerKind(kind) {
  switch (kind.type) {
    case "countdown": return `Counts down from ${clockText(kind.seconds)}`;
    case "count_up": return "Counts up from zero";
    case "time_of_day": return `Counts down to ${kind.at}`;
    default: return "";
  }
}

function timerLine(timer) {
  const go = timer.at_zero?.go;
  if (timer.at_zero?.next) return `${timerKind(timer.kind)}, then the playlist's next item`;
  return go ? `${timerKind(timer.kind)}, then starts ${named("playlists", go.playlist)?.name ?? go.playlist}` : timerKind(timer.kind);
}

function shelfList(shelf) {
  return app.library[shelf]?.list ?? [];
}

function named(shelf, id) {
  return shelfList(shelf).find((item) => item.id === id);
}

function passageLabel(passage) {
  const book = BOOKS.find((b) => b.id === passage.book)?.name ?? passage.book;
  const part = ({ chapter, verses: v }) => `${chapter}${v ? `:${v.first}${v.last !== v.first ? `-${v.last}` : ""}` : ""}`;
  return `${book} ${[passage, ...(passage.more ?? [])].map(part).join("; ")}`;
}

function cueLabel(cue) {
  switch (cue.kind) {
    case "song": return named("songs", cue.song)?.title ?? cue.song;
    case "media": return named("media", cue.media)?.name ?? cue.media;
    case "scripture": return `${passageLabel(cue.passage)} ${cue.bible.toUpperCase()}`;
    case "input": return app.inputs?.find((i) => i.input === cue.input)?.name ?? "Live input";
    case "placeholder": case "header": return cue.title;
    case "layout": return lay.stored?.list?.find((l) => l.id === cue.layout)?.name ?? cue.layout;
    case "timer": return app.timerNames?.get(cue.timer) ?? app.timers.find((t) => t.timer === cue.timer)?.name ?? "Timer";
    default: return "Cue";
  }
}

function cueKey(cue) {
  if (!cue) return "";
  const v = cue.passage?.verses;
  return [cue.kind, cue.song ?? cue.media ?? cue.input ?? cue.bible ?? cue.title ?? cue.layout ?? cue.timer, cue.passage?.book, cue.passage?.chapter, v?.first, v?.last, JSON.stringify(cue.passage?.more ?? []), cue.verses_per_slide, cue.theme, cue.parallel?.bible, cue.parallel?.layout, cue.color].join("|");
}

// Which slides a cue shows: one song sings other slides in each of its arrangements.
function slidesKey(cue) {
  return cue ? `${cueKey(cue)}|${cue.arrangement ?? ""}` : "";
}

function liveCue() {
  return app.live?.type === "cue" ? app.live : null;
}

// A slide card drawn as the screens show it: a picture or video's first frame, or the background behind
// a song's words. A presentation's later pages keep their name, since the engine has a thumbnail of its first only.
function slideCard(s) {
  const face = slideFace(s);
  const media = s.kind === "text" ? backdrop(s.items) ?? s.background : s.kind === "video" || (s.kind === "page" && s.page === 0) ? s.media : null;
  const box = slide(media && s.kind !== "text" ? null : face.text, themeById(face.theme), undefined, face.beside);
  if (media) {
    const picture = el("img", { className: "pic", alt: "" });
    mediaThumb(media).then((url) => { if (url) picture.src = url; });
    box.prepend(picture);
  }
  return box;
}

function slideFace(s) {
  if (s.kind === "text") return { text: s.text, theme: s.theme, beside: s.beside };
  if (s.kind === "input") return { text: `${cueLabel(s)} · live`, theme: null };
  if (s.kind === "layout") return { text: cueLabel(s), theme: null };
  const name = named("media", s.media)?.name ?? s.media;
  if (s.kind === "page") return { text: s.title ?? `${name} · page ${s.page + 1}`, theme: null };
  return { text: `${name} · video`, theme: null };
}

// What's wrong with a cue before it goes live, as { label, head, why, relink }, or null when nothing is.
function cueWarning(cue) {
  const own = (item) => item.uses.some((use) => use.song === cue?.song && (use.kind === "slide" || (use.kind === "song" && !cue.background)));
  const media = [cue?.media, cue?.background, cue?.track?.media].find((id) => id && app.missingMedia?.has(id))
    ?? (cue?.kind === "song" ? [...(app.missingMedia?.values() ?? [])].find(own)?.media : undefined);
  const what = media === cue?.media ? "file" : media === cue?.background ? "background" : media === cue?.track?.media ? "backing track" : "own background or a picture on one of its slides";
  const shared = media && sharedMedia().find((item) => item.id === media);
  if (shared?.problem) {
    return { label: "Missing", head: "Not on this Mac", why: `Its ${what} is in the shared library but isn't here: ${shared.problem}. Choose Relink… to pick a copy of it yourself, or Find missing files… to pick a folder that holds one.`, relink: media };
  }
  if (shared) {
    return { label: "Arriving", head: "Still arriving", why: "Its file is on its way from the shared library and goes live once it's all here; the rest of the playlist goes live now.", relink: false, arriving: true };
  }
  if (media) {
    return { label: "Missing", head: "File missing", why: `Its ${what} isn't in the library any more. Choose Relink… to pick the file again, or Find missing files… to pick the folder that holds it and every other missing file.`, relink: media };
  }
  const gone = cue?.kind === "song" && app.library.songs?.list && !named("songs", cue.song) ? "song"
    : cue?.kind === "scripture" && app.library.bibles?.list && !named("bibles", cue.bible) ? "Bible"
    : cue?.kind === "layout" && lay.stored?.list && !lay.stored.list.some((layout) => layout.id === cue.layout) ? "layout"
    : cue?.kind === "timer" && app.timerNames && !app.timerNames.has(cue.timer) ? "timer" : null;
  if (gone) return { label: "Missing", head: `The ${gone} is gone`, why: `This ${gone} isn't in the library any more, so Next passes over it. Remove the item, or put another in its place.`, relink: null };
  if (cue?.kind === "input" && app.inputs && !app.inputs.some((input) => input.input === cue.input)) {
    return { label: "Not connected", head: "Not connected", why: "This camera or capture card wasn't connected when the app last looked, so Next passes over it. Plug it in, then choose Playlists to look again.", relink: false };
  }
  if (cue?.kind === "placeholder") {
    return { label: "Not in library", head: "Not in the library", why: "It keeps its place in the playlist, but nothing in the library goes with it yet. Choose Fill with… to put a song, presentation, video or music in its place.", relink: false };
  }
  return null;
}

// The media the shared library is still bringing to this Mac, and what it can't bring, which has a problem.
function sharedMedia() {
  return app.sync?.status?.state === "on" ? app.sync.status.media ?? [] : [];
}

function warnBadge(warning) {
  return el("span", { className: "warn-badge", title: warning.why }, warning.label);
}

function playlistWarnings(playlist) {
  return playlist.items.filter((cue) => cueWarning(cue)).length;
}

// A playlist's badges: files gone from the library apart from placeholders still to fill.
function playlistBadges(playlist) {
  const warnings = playlist.items.map(cueWarning).filter(Boolean);
  const missing = warnings.filter((w) => w.label === "Missing").length;
  const arriving = warnings.filter((w) => w.arriving).length;
  const unplugged = warnings.filter((w) => w.label === "Not connected").length;
  const unfilled = warnings.length - missing - arriving - unplugged;
  return [
    ...(missing ? [warnBadge({ label: `${missing} missing`, why: "Some of what it needs isn't in this Mac's library." })] : []),
    ...(arriving ? [warnBadge({ label: `${arriving} arriving`, why: "Some of its media is still on its way from the shared library; the rest goes live now." })] : []),
    ...(unplugged ? [warnBadge({ label: `${unplugged} not connected`, why: "Some of its cameras or capture cards aren't connected." })] : []),
    ...(unfilled ? [warnBadge({ label: `${unfilled} to fill`, why: "Some of its items have nothing from the library yet. Open each and choose Fill with…" })] : []),
  ];
}

// "John 3:16-18", "Ps 23", "1 John 1:9": a book by its OSIS id, its name or the start of its name.
// A row's marks, whether it's picked and whether it's live, are read again by markShelf, so picking
// or going live re-marks the shelf's rows rather than drawing thousands of them again.
function row(key, title, meta, { current, live, onPick, warning = null }) {
  const button = el("button", { className: "item", type: "button", title },
    el("span", { className: "t" }, title), el("span", { className: "m" }, meta), ...(warning ? [warnBadge(warning)] : []));
  button.dataset.key = key;
  button.marks = () => [current(), live()];
  button.browse = onPick;
  markRow(button);
  button.addEventListener("click", onPick);
  return button;
}

function markRow(button) {
  const [current, live] = button.marks();
  if (button.getAttribute("aria-current") !== String(current)) button.setAttribute("aria-current", String(current));
  if (button.classList.contains("is-live") === live) return;
  button.classList.toggle("is-live", live);
  if (live) button.append(el("span", { className: "sr", "data-says": "live" }, ", live"));
  else button.querySelector("[data-says=live]")?.remove();
}

function markShelf() {
  for (const button of document.querySelectorAll("#shelf .item, #binTiles .item, #plDockRows .item")) if (button.marks) markRow(button);
  $("#run").classList.toggle("words-live", wordsLive());
  for (const again of document.querySelectorAll(".tile .again")) put(again, wordsLive() && again.closest(".tile").pair ? "Click to put behind" : "Click to show");
  put($("#binHelp"), binHelpText());
  const { off, title } = rowAdd();
  for (const add of document.querySelectorAll("#shelf .rowadd")) {
    if (add.disabled !== off) add.disabled = off;
    if (add.title !== title) add.title = title;
  }
}

// What a song row's + Add would do: add after the docked playlist's open item, or why it can't.
function rowAdd() {
  const playlist = dockPlaylist();
  const away = dockedAway();
  if (!playlist) return { off: true, title: away ? `${away.name} is put away at this window size` : "Open a playlist item first" };
  const held = heldAt(playlist);
  return { off: false, title: held < 0 ? `Add at the end of ${playlist.name} (↩)` : `Add after ${cueLabel(playlist.items[held])} in ${playlist.name} (↩)` };
}

// A song row dragged onto the docked playlist goes in where it's dropped, and the + Add beside it, shown on hover,
// adds it after the open item there.
function dragsToDock(button, cue) {
  const add = el("button", { className: "rowadd", type: "button", tabIndex: -1 }, "+ Add");
  add.addEventListener("click", () => {
    const playlist = dockPlaylist();
    if (!playlist || locked() || app.link !== "up") return;
    app.plFor = cue;
    addToPlaylist(playlist, false);
  });
  button.draggable = true;
  button.addEventListener("dragstart", (event) => {
    if (locked() || app.link !== "up") return event.preventDefault();
    app.draggingCue = cue;
    event.dataTransfer?.setData("text/plain", cueLabel(cue));
    if (event.dataTransfer) event.dataTransfer.effectAllowed = "copy";
  });
  button.addEventListener("dragend", endPlaylistDrag);
  return el("div", { className: "rowwrap" }, button, add);
}

const DOCK_FITS = matchMedia("(min-width: 1181px)");

// The docked playlist while it shows: off the Playlists shelf, in a window wide enough to give it a column. Going live
// leaves it as it is, so the slides an operator is clicking through never move under the pointer.
function dockPlaylist() {
  return app.shelf !== "playlists" && app.dock && DOCK_FITS.matches ? named("playlists", app.dock) : null;
}

// The docked playlist the window is too narrow to show.
function dockedAway() {
  return app.shelf !== "playlists" && app.dock && !dockPlaylist() ? named("playlists", app.dock) : null;
}

function dockOn(id) {
  app.dock = id;
  if (id) localStorage.setItem("dock", id);
  else localStorage.removeItem("dock");
}

// The playlist being built stays in sight beside the songs, passages and media it's built from. The operator can
// narrow it to its item numbers and the live item's dot, giving the slides the room, and widen it again.
function renderDock() {
  const playlist = dockPlaylist();
  $("#plDock").hidden = !playlist;
  if (!playlist) return markShelf();
  const rail = app.dockRail;
  $("#plDock").classList.toggle("rail", rail);
  $("#plDockRail").ariaLabel = $("#plDockRail").title = rail ? "Widen the playlist" : "Narrow the playlist to its item numbers";
  const drawn = JSON.stringify([playlist, app.link === "up"]);
  if (app.drawn.dock !== drawn) {
    app.drawn.dock = drawn;
    $("#plDockTitle").textContent = playlist.name;
    $("#plDockTitle").title = playlist.name;
    $("#plDockRows").replaceChildren(...(playlist.items.length ? playlist.items.map((cue, at) => itemRow(playlist, cue, at))
      : [el("div", { className: "empty-state", id: "plDockEmpty" }, "Drag songs, passages and media here, or press Return on a song.")]));
  }
  markDock(playlist, rail);
  markShelf();
}

// The line under the row Return would add a picked song after, the rail's rows named for a screen reader, and the
// arrows that move the open item.
function markDock(playlist, rail) {
  const open = app.pick.from?.playlist === playlist.id ? app.pick.from.at : -1;
  const up = app.link === "up" && !locked();
  $("#plDockUp").disabled = !up || open <= 0;
  $("#plDockDown").disabled = !up || open < 0 || open >= playlist.items.length - 1;
  const rows = $$("#plDockRows .item[data-at]");
  const picked = app.shelf === "songs" && app.pick.kind === "cue" && app.pick.cue?.kind === "song" && !app.pick.from;
  const held = heldAt(playlist);
  const lands = picked ? (held < 0 ? rows.at(-1) : rows.find((row) => Number(row.dataset.at) === held)) : null;
  for (const row of rows) {
    row.classList.toggle("lands-after", row === lands);
    if (row.dataset.run) row.ariaLabel = rail ? `${row.dataset.run}. ${row.querySelector(".t").textContent}` : null;
  }
}

// What a drag from the shelf beside the docked playlist carries, while it's over the docked playlist.
function dockCues(event) {
  if (!event.target.closest?.("#plDock")) return null;
  if (app.draggingCue) return [app.draggingCue];
  return app.draggingMedia ? [{ kind: "media", media: app.draggingMedia }] : null;
}

// A row picked from a playlist remembers its place, so Next runs on into the playlist's next item.
function cueRow(cue, meta, from = null) {
  const key = cueKey(cue);
  const here = (place) => !from || (place?.playlist === from.playlist && place.at === from.at);
  const button = row(key, cueLabel(cue), meta, {
    current: () => app.pick.kind === "cue" && cueKey(app.pick.cue) === key && here(app.pick.from),
    live: () => cueKey(liveCue()?.cue) === key && (!app.liveFrom || here(app.liveFrom)),
    onPick: () => pickCue(cue, from),
    warning: cueWarning(cue),
  });
  if (cue.kind === "media" && named("media", cue.media)?.kind === "audio") soundRow(button, cue.media, () => pickCue(cue, from, null, true));
  button.browse = () => (hintsInstead(cue, from) ? hintRow(from) : pickCue(cue, from));
  button.addEventListener("contextmenu", (event) => {
    const lead = [...cueItems(cue, 0, from), ...(from && libraryReady() ? [{ label: "Remove from playlist", run: () => removeItem(from) }] : [])];
    if (cue.kind !== "song") {
      if (lead.length) openMenu(menuAt(event, button), lead);
      return event.preventDefault();
    }
    event.preventDefault();
    const playlist = from ? named("playlists", from.playlist) : null;
    const targets = [
      { where: "song", song: cue.song, label: cueLabel(cue) },
      ...(playlist ? [playlistTarget(playlist)] : []),
    ];
    if (from || !named("songs", cue.song)) return targetMenu(menuAt(event, button), targets, lead);
    const at = menuAt(event, button);
    libraryMenu(at, "songs", cue.song, [...lead, ...themeItems(at, targets)]);
  });
  return button;
}

// A playlist's empty placeholder reached with the arrow keys while something is on the screens says so in its row,
// so the item open beside what's live stays open. A click opens it, to fill it mid-service.
function hintsInstead(cue, from) {
  return cue.kind === "placeholder" && Boolean(from) && describeLive(app.live) != null;
}

function hintRow(from) {
  app.rowHint = { playlist: from.playlist, at: from.at };
  app.drawn.shelf = null;
  renderShelf();
  clearTimeout(app.rowHintTimer);
  app.rowHintTimer = setTimeout(() => {
    app.rowHint = null;
    app.drawn.shelf = null;
    renderShelf();
  }, 6000);
}

function emptyState(head, why) {
  return el("div", { className: "empty-state" }, el("b", {}, head), el("span", {}, why));
}

// A library with no playlists, songs or media is a first run, so the empty Playlists shelf
// offers a sample to try the app on.
function firstRun() {
  return ["playlists", "songs", "media"].every((shelf) => app.library[shelf]?.list?.length === 0);
}

// ProPresenter's library where it usually keeps it on this Mac, asked of the engine once, so the
// empty Songs shelf can offer to bring it over in one click.
function proFolder() {
  if (app.proFolders === undefined) {
    app.proFolders = null;
    invoke("propresenter_folders").catch(() => []).then((folders) => {
      app.proFolders = folders;
      app.drawn.shelf = null;
      renderShelf();
    });
  }
  return app.proFolders?.[0] ?? null;
}

function proOffer(folder) {
  const button = el("button", { className: "btn primary", type: "button", id: "proOfferBtn" }, "Bring over your ProPresenter library");
  button.addEventListener("click", () => bringFolder(folder, null));
  return [el("div", { className: "empty-state", id: "proOffer" }, el("b", {}, "No songs yet"), button, el("span", {}, `Every song and playlist in ${finderPath(folder)}`))];
}

function sampleOffer() {
  const button = el("button", { className: "btn primary", type: "button", id: "sampleBtn", textContent: app.sampling ? "Making it…" : "Make a sample playlist", disabled: !!app.sampling });
  button.addEventListener("click", buildSample);
  return el("div", { className: "empty-state", id: "sampleOffer" },
    el("span", { textContent: "New here? Try a sample playlist: a song, a Bible passage and an announcement. Click a slide and it goes live." }), button);
}

const SAMPLE_SONG = ["[File]", "Title=Amazing Grace", "Author=John Newton", "Copyright=Public domain", "Fields=Verse 1/tVerse 2/tVerse 3",
  "Words=Amazing grace! How sweet the sound/nThat saved a wretch like me!/nI once was lost, but now am found;/nWas blind, but now I see./t"
  + "'Twas grace that taught my heart to fear,/nAnd grace my fears relieved;/nHow precious did that grace appear/nThe hour I first believed./t"
  + "Through many dangers, toils and snares,/nI have already come;/n'Tis grace hath brought me safe thus far,/nAnd grace will lead me home./t", ""].join("\r\n");

// The sample announcement is drawn here, so the app ships no picture for it.
function sampleAnnouncement() {
  const canvas = el("canvas", { width: 1920, height: 1080 });
  const g = canvas.getContext("2d");
  g.fillStyle = "#1d3557";
  g.fillRect(0, 0, 1920, 1080);
  g.fillStyle = "#ffffff";
  g.textAlign = "center";
  g.font = "bold 150px system-ui, sans-serif";
  g.fillText("Welcome!", 960, 500);
  g.font = "60px system-ui, sans-serif";
  g.fillText("Coffee and tea in the hall after the service", 960, 640);
  return new Promise((done, failed) => canvas.toBlob((blob) => (blob ? done(new File([blob], "Welcome.png")) : failed(new Error("couldn't draw the announcement"))), "image/png"));
}

// Makes the sample playlist, then opens its first item so a click on a slide puts it live.
async function buildSample() {
  app.sampling = true;
  app.drawn.shelf = null;
  renderShelf();
  try {
    const song = await invoke("song_file_import", new TextEncoder().encode(SAMPLE_SONG), { headers: { "x-format": "songselect" } });
    const upload = await sendPicked(await sampleAnnouncement());
    const media = await invoke("media_file_import", new Uint8Array(), { headers: { "x-upload": upload, "x-id": mediaIdFor("welcome"), "x-name": "Welcome" } });
    const bible = defaultBible();
    const items = [{ kind: "song", song: song.id },
      ...(bible ? [{ kind: "scripture", bible, passage: { book: "John", chapter: 3, verses: { first: 16, last: 17 } } }] : []),
      { kind: "media", media: media.id }];
    const playlist = await invoke("playlist_create", { name: "Sample service", items });
    storePlaylist(playlist);
    pickCue(items[0], { playlist: playlist.id, at: 0 });
    toast("Made Sample service. Click a slide to put it live");
  } catch (fault) {
    showError(faultText(fault));
  } finally {
    app.sampling = false;
    app.drawn.shelf = null;
    renderShelf();
  }
}

function unchanged(part, ...inputs) {
  return sameInputs(part, app.loaded, app.link === "up", cueKey(liveCue()?.cue), liveCue()?.index, ...inputs);
}

// For a part with controls in it, which what's live and a library read must not draw again in use.
function sameInputs(part, ...inputs) {
  const key = JSON.stringify(inputs);
  if (app.drawn[part] === key) return true;
  app.drawn[part] = key;
  return false;
}

// Draws a part's controls again with the focus left on the one in use. Lost to the page, the next
// arrow key would step the live slide.
function redraw(part, ...children) {
  const controls = () => [...part.querySelectorAll("button, select, input")];
  const name = (one) => `${one.tagName} ${one.ariaLabel ?? one.textContent} ${one.dataset.fmt ?? one.dataset.frame ?? ""}`;
  const focused = document.activeElement;
  const at = controls().indexOf(focused);
  part.replaceChildren(...children);
  if (at < 0) return;
  const same = controls().filter((one) => name(one) === name(focused));
  const again = same.includes(controls()[at]) ? controls()[at] : same.length === 1 ? same[0] : null;
  again?.focus({ preventScroll: true });
}

// Case and accents don't matter, so "cafe" finds "Café".
function folded(text) {
  return String(text ?? "").normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
}

function matches(...texts) {
  const find = folded($("#find").value.trim());
  return !find || texts.some((text) => folded(text).includes(find));
}

// The engine finds songs by their words too; until it answers, or when it can't, the shelf
// narrows by title, CCLI number and author as before.
function findSongs(words) {
  if (app.shelf !== "songs" || !words) {
    app.findWords = "";
    app.found = null;
    return;
  }
  if (app.findWords === words) return;
  app.findWords = words;
  clearTimeout(app.findTimer);
  app.findTimer = setTimeout(async () => {
    const hits = await invoke("song_find", { find: { words } }).then((body) => body.hits, () => null);
    if (app.findWords !== words) return;
    app.found = hits ? { words, hits } : null;
    app.drawn.shelf = null;
    renderShelf();
  }, 150);
}

// The line of a found slide with the most of the typed words, shown under the song's title.
function foundLine(text, words) {
  const wanted = folded(words).split(/[^\p{L}\p{N}]+/u).filter(Boolean);
  const lines = String(text).split("\n");
  const score = (line) => wanted.filter((w) => folded(line).split(/[^\p{L}\p{N}]+/u).some((x) => x.startsWith(w))).length;
  return lines.reduce((best, line) => (score(line) > score(best) ? line : best), lines[0]);
}

function foundRow(hit) {
  const cue = { kind: "song", song: hit.song };
  const key = cueKey(cue);
  const meta = hit.slide == null ? (hit.ccli ? `CCLI ${hit.ccli}` : "") : `Slide ${hit.slide + 1} · ${foundLine(hit.words, app.found.words)}`;
  return row(key, hit.title, meta, {
    current: () => app.pick.kind === "cue" && cueKey(app.pick.cue) === key && !app.pick.from,
    live: () => cueKey(liveCue()?.cue) === key && !app.liveFrom,
    onPick: () => pickCue(cue, null, hit.slide ?? null),
  });
}

// Cameras and capture cards sit on the Media shelf, since a live input goes on screen like a picture.
function inputRows() {
  return (app.inputs ?? []).filter((input) => matches(input.name)).map((input) => binTile(cueRow({ kind: "input", input: input.input }, "Live input"), "input"));
}

function mediaBin(tiles) {
  return tiles.length ? [el("div", { className: "bin" }, ...tiles)] : [];
}

// Folders on the Media shelf, as a media bin's playlists: each tile drags onto a folder's heading
// or into its grid, and out again onto the loose tiles. A new folder is kept here until the
// first item lands in it, since the engine keeps a folder only while it holds something.
function mediaShelf(items, find) {
  const folders = new Map([...app.newBins].map((name) => [name, []]));
  for (const item of items) if (item.folder) folders.set(item.folder, [...(folders.get(item.folder) ?? []), item]);
  const naming = app.namingBin ? [binNamer()] : [];
  const filed = [...folders.keys()].sort((a, b) => a.localeCompare(b)).flatMap((name) => {
    const inside = folders.get(name);
    if (!inside.length && find) return [];
    const open = !!find || !app.folded.has(`media:${name}`);
    const head = el("button", { className: "fold", type: "button", "aria-expanded": String(open) },
      el("span", { className: "chev", "aria-hidden": "true" }),
      el("span", { className: "grow" }, name),
      el("span", { className: "n" }, `${inside.length} item${inside.length === 1 ? "" : "s"}`));
    head.dataset.bin = name;
    head.addEventListener("click", () => foldFolder(`media:${name}`));
    if (!open) return [head];
    const body = el("div", { className: "bin fold-body" }, ...(inside.length ? inside.map(mediaTile) : [el("div", { className: "small binhint" }, "Drag pictures and videos here")]));
    body.dataset.bin = name;
    return [head, body];
  });
  const loose = el("div", { className: "bin" }, ...inputRows(), ...items.filter((item) => !item.folder).map(mediaTile));
  loose.dataset.bin = "";
  return [...naming, ...filed, ...(loose.children.length || (folders.size && !find) ? [loose] : []), el("div", { className: "dropzone" }, "Drop pictures, videos and sounds from the Finder to add them")];
}

function binNamer() {
  queueMicrotask(() => app.namingBin && document.activeElement !== app.namingBin && app.namingBin.focus());
  if (app.namingBin !== true) return app.namingBin;
  const input = el("input", { className: "input binname", type: "text", placeholder: "Folder name", maxLength: 80, "aria-label": "New folder's name" });
  const done = (keep) => {
    const name = input.value.trim();
    app.namingBin = false;
    if (keep && name) app.newBins.add(name);
    app.drawn.shelf = null;
    renderShelf();
  };
  input.addEventListener("keydown", (event) => {
    if (event.key === "Enter") { event.preventDefault(); done(true); }
    if (event.key === "Escape") { event.preventDefault(); done(false); }
  });
  input.addEventListener("blur", () => { if (app.namingBin && input.isConnected) done(true); });
  app.namingBin = input;
  return input;
}

// Rename and Delete for what the library shelves hold. A rename is typed in place of the row; a
// delete takes the item off its shelf at once and offers Undo, which puts it back with the same id.
// Something on a screen or in a playlist isn't deleted, and the toast says why.
const LIBRARY_KINDS = {
  songs: { one: "song", name: (song) => song.title, remove: "song_delete", rename: "song_replace", restore: (song) => invoke("song_restore", { song }) },
  playlists: { one: "playlist", name: (playlist) => playlist.name, remove: "playlist_delete", rename: "playlist_rename", restore: (playlist) => invoke("playlist_restore", { playlist }) },
  media: { one: "media item", name: (item) => item.name, remove: "media_delete", rename: "media_rename" },
};

function libraryReady() {
  return app.link === "up" && !locked();
}

function libraryMenu(at, shelf, id, lead = []) {
  const kind = LIBRARY_KINDS[shelf];
  const item = named(shelf, id);
  if (!item || !libraryReady()) return lead.length && openMenu(at, lead);
  const name = kind.name(item);
  openMenu(at, [
    ...lead,
    { head: name },
    ...(kind.rename ? [{ label: "Rename…", run: () => startRename(shelf, id) }] : []),
    { label: "Delete", run: () => deleteFromLibrary(shelf, id) },
  ]);
}

// What an item or one of its slides offers on a right-click, wherever its tile or row is: the words
// to edit where it has any, in the song editor, the layout or the timer that holds them, and what can
// be done with a picture, video or sound where it has none.
function cueItems(cue, at, from) {
  if (cue.kind === "song") return [{ label: "Edit words…", run: () => editSong(cue, at, from) }];
  if (cue.kind === "scripture") {
    const plain = { label: "Take the background off", run: async () => { if (await changeItem(({ background: _, ...item }) => item, from) && app.pick.kind === "cue") loadSlides(app.pick.cue); } };
    return libraryReady() ? [{ label: "Edit words…", run: () => editPassage(cue, at, from) }, ...(from && cue.background && !locked() ? [plain] : [])] : [];
  }
  if (cue.kind === "layout") return [{ label: "Edit words…", run: () => openLayouts(cue.layout) }];
  if (cue.kind === "timer") return [{ label: "Edit timer…", run: () => editTimerOf(cue.timer) }];
  if (cue.kind === "header") return from ? [{ label: "Edit header…", run: () => editHeader(cue, from) }] : [];
  if (cue.kind === "placeholder") return from ? [{ label: "Fill with…", run: () => pickCue(cue, from).then(() => $("#fillBtn").click()) }] : [];
  if (cue.kind === "media") return mediaItems(cue.media);
  return [{ label: "Show", run: () => app.link === "up" && !app.sending && showSlide(cue, at, from) }];
}

async function editSong(cue, at, from) {
  if (!(app.pick.kind === "cue" && cueKey(app.pick.cue) === cueKey(cue) && slideEditable(cue))) await pickCue(cue, from);
  quickEdit(at);
}

async function editHeader(cue, from) {
  await pickCue(cue, from);
  $("#headName").focus();
  $("#headName").select();
}

async function editTimerOf(id) {
  await openTimers();
  const timer = app.timerList?.list?.find((t) => t.id === id);
  if (timer) editTimer(timer);
}

async function editPassage(cue, at, from) {
  if (!(app.pick.kind === "cue" && cueKey(app.pick.cue) === cueKey(cue))) await pickCue(cue, from);
  quickEdit(at);
}

// Quick edit changes one slide's words beside its card, and nothing reaches the screens until Save
// and update screen is pressed. A passage's words are the Bible's, so saving them makes the passage a
// song of its own, as ProPresenter does; Cancel leaves the playlist and the Bible as they were.
function quickable(cue) {
  return cue?.kind === "song" ? slideEditable(cue) : cue?.kind === "scripture" && libraryReady();
}

function songSpots(song, cue) {
  return arrangement(song, cue).flatMap((id) => {
    const section = song.sections.find((s) => s.id === id);
    return section ? section.text.split("\n\n").filter((chunk) => chunk.trim()).map((words, slide) => ({ id, slide, words })) : [];
  });
}

// How many of `was` and `now` are the same from the start, and from the end of what is left.
function sameEnds(was, now) {
  const most = Math.min(was.length, now.length);
  let head = 0;
  while (head < most && was[head] === now[head]) head += 1;
  let tail = 0;
  while (tail < most - head && was[was.length - 1 - tail] === now[now.length - 1 - tail]) tail += 1;
  return [head, tail];
}

const withoutChords = (line) => line.replace(/\[[^\]]*\]/g, "");
const chordCount = (sections) => sections.reduce((n, s) => n + (s.chords?.match(/\[/g)?.length ?? 0), 0);

// Which of the lines `now` each of the lines `was` became, as [places in was, places in now]: the pairs that keep the
// most of the words, first of all in lines left as they were, where up to three lines may have become up to three. A
// line mostly changed has no pair.
function pairedLines(was, now) {
  const best = Array.from({ length: was.length + 1 }, () => Array(now.length + 1).fill({ kept: 0, pairs: [] }));
  const places = (from, count) => Array.from({ length: count }, (_, n) => from + n);
  for (let i = was.length - 1; i >= 0; i -= 1) for (let j = now.length - 1; j >= 0; j -= 1) {
    let top = { kept: 0, pairs: [] };
    for (let a = 1; a <= Math.min(3, was.length - i); a += 1) for (let b = 1; b <= Math.min(3, now.length - j); b += 1) {
      const [old, line] = [was.slice(i, i + a).join(" "), now.slice(j, j + b).join(" ")];
      const same = sameEnds(old, line).reduce((x, y) => x + y);
      const rest = best[i + a][j + b];
      const kept = rest.kept + (a === b && a === 1 && old === line ? 2 * same : same);
      if (same * 2 >= old.length && kept > top.kept) top = { kept, pairs: [[places(i, a), places(j, b)], ...rest.pairs] };
    }
    best[i][j] = [best[i + 1][j], best[i][j + 1]].reduce((x, y) => (y.kept > x.kept ? y : x), top);
  }
  return best[0][0].pairs;
}

// The lines `now`, which `was` became, with each chord on the word it was over. One whose word is gone goes with it.
function movedChords(was, now) {
  const wordsOf = (text) => [...text.matchAll(/\S+/g)].map(({ 0: word, index }) => ({ word, from: index }));
  const chorded = was.join(" ");
  const old = wordsOf(withoutChords(chorded));
  const words = wordsOf(now.join(" "));
  const [head, tail] = sameEnds(old.map((w) => w.word), words.map((w) => w.word));
  const more = words.length - old.length;
  const marks = [];
  let at = 0;
  for (const part of chorded.split(/(\[[^\]]*\])/)) {
    if (!part.startsWith("[")) { at += part.length; continue; }
    const n = old.findIndex((w) => w.from + w.word.length >= at);
    const kept = n >= old.length - tail;
    const to = kept ? n + more : n <= head || !more ? n : -1;
    if (n < 0 || to < 0 || (!kept && to >= words.length - tail)) continue;
    const [{ word, from }, next] = [old[n], words[to]];
    const [first, last] = sameEnds(word, next.word);
    const over = Math.max(0, at - from);
    const moved = over >= word.length ? next.word.length : over <= first ? over : over >= word.length - last ? over + next.word.length - word.length : Math.min(over, next.word.length - last);
    marks.push({ part, at: next.from + moved });
  }
  let start = 0;
  return now.map((line) => {
    let out = "";
    let done = 0;
    for (const mark of marks) {
      const to = mark.at - start;
      if (to < 0 || to > line.length) continue;
      out += line.slice(done, to) + mark.part;
      done = to;
    }
    start += line.length + 1;
    return out + line.slice(done);
  });
}

// The chords for `text`, the words the group `id` is to have. A line keeps its chords wherever in the song
// it went, and a changed line keeps those of the line it was, or of the few it was split from or joined
// with. The engine holds chords line for line.
function keptChords(song, id, text) {
  const was = song.sections.find((s) => s.id === id);
  if (was?.text === text) return was.chords;
  if (/[[\]]/.test(text)) return undefined;
  const paired = (s) => s.text.split("\n").map((words, i) => [words, s.chords?.split("\n")[i] ?? words]);
  const own = was ? paired(was) : [];
  const all = [...own, ...song.sections.flatMap(paired)];
  const lines = text.split("\n");
  const chorded = [...lines];
  const worded = (list) => list.flatMap((line, n) => (line.trim() ? [n] : []));
  const elsewhere = (n) => all.find(([words]) => words === lines[n]);
  const left = { olds: new Set(worded(own.map(([words]) => words))), news: new Set(worded(lines)) };
  const pair = () => {
    const [olds, news] = [[...left.olds], [...left.news]];
    for (const [from, to] of pairedLines(olds.map((n) => own[n][0]), news.map((n) => lines[n]))) {
      const moved = movedChords(from.map((n) => own[olds[n]][1]), to.map((n) => lines[news[n]]));
      from.forEach((n) => left.olds.delete(olds[n]));
      const [words, marked] = own[olds[from[0]]];
      to.forEach((n, k) => { chorded[news[n]] = lines[news[n]] === words ? marked : moved[k]; left.news.delete(news[n]); });
    }
  };
  const found = (n) => { chorded[n] = elsewhere(n)[1]; left.news.delete(n); };
  // A line from another group is found first; what's then left was moved within this one, unchanged or not.
  for (const n of left.news) if (elsewhere(n) && !own.some(([words]) => words === lines[n])) found(n);
  pair();
  for (const n of left.news) if (elsewhere(n)) found(n);
  pair();
  return chorded.some((line) => line.includes("[")) ? chorded.join("\n") : undefined;
}

const spotPlaces = (spots, { id, slide }) => spots.flatMap((spot, i) => (spot.id === id && spot.slide === slide ? [i] : []));

function quickTarget(index) {
  const cue = app.pick.kind === "cue" ? app.pick.cue : null;
  if (!quickable(cue)) return null;
  if (cue.kind === "song") {
    const spots = songSpots(app.slides.song, cue);
    const spot = spots[index];
    return spot ? { title: `${sectionLabel(spot.id)}, slide ${spot.slide + 1}`, words: spot.words, spot, round: spotPlaces(spots, spot).indexOf(index) } : null;
  }
  const shown = app.slides?.list?.[index];
  return shown?.kind === "text" ? { title: `${cueLabel(cue)}, slide ${index + 1}`, words: shown.text.replace(/\n\s*\n/g, "\n").trim() } : null;
}

function quickEdit(index) {
  const target = quickTarget(index);
  if (!target || locked()) return;
  closeQuick();
  const cue = app.pick.cue;
  const draft = app.drafts.get(`${cueKey(cue)}#${index}`);
  app.quick = { cue, from: app.pick.from, index, ...target, words: draft?.words ?? target.words };
  $("#quickTitle").textContent = `Edit words: ${target.title}`;
  $("#quickText").value = draft?.text ?? target.words;
  $("#quickErr").hidden = true;
  $("#quickFull").hidden = target.spot === undefined;
  $("#quick").hidden = false;
  placeQuick();
  renderQuick();
  $("#quickText").focus();
}

// It opens to the left of its card and never over the Live column.
function placeQuick() {
  const pop = $("#quick");
  const card = $$("#cueSlides .card")[app.quick.index];
  card?.scrollIntoView({ block: "nearest" });
  const at = (card ?? $("#cuePane")).getBoundingClientRect();
  const wall = $("#run > .livecol").getBoundingClientRect().left - 8;
  const width = Math.max(240, Math.min(360, wall - 16));
  pop.style.width = `${width}px`;
  const left = at.left - 8 - width >= 8 ? at.left - 8 - width : Math.min(at.left, wall - width);
  pop.style.left = `${Math.max(8, left)}px`;
  pop.style.top = `${Math.max(8, Math.min(window.innerHeight - pop.offsetHeight - 8, at.top))}px`;
}

function quickLive() {
  const q = app.quick;
  const live = liveCue();
  return !!q && !!live && cueKey(live.cue) === cueKey(q.cue) && live.index === q.index;
}

function renderQuick() {
  const q = app.quick;
  if (!q) return;
  const live = quickLive();
  $("#quickLive").hidden = !live;
  $("#quickLater").hidden = !live;
  put($("#quickSave"), live ? "Save and update screen" : "Save");
  $("#quickSave").disabled = $("#quickLater").disabled = !$("#quickText").value.trim() || !!q.busy || app.link !== "up";
  $("#quickText").readOnly = !!q.busy;
}

function closeQuick(back = false) {
  const q = app.quick;
  if (!q) return;
  app.quick = null;
  $("#quick").hidden = true;
  if (!back && !q.busy) return keepDraft(q, $("#quickText").value);
  app.drafts.delete(`${cueKey(q.cue)}#${q.index}`);
  if (back) $$("#cueSlides .card")[q.index]?.focus();
  freshSlides();
}

// Words typed and left for another item are there again when that slide's quick edit opens.
function keepDraft(q, text) {
  if (text === q.words) return;
  app.drafts.set(`${cueKey(q.cue)}#${q.index}`, { words: q.words, text });
  toast(`The words typed in ${q.title} aren't saved.`, async () => {
    if (app.mode === "edit" && !closeEditor()) return;
    await pickCue(q.cue, q.from);
    quickEdit(q.index);
  }, null, "Open");
}

async function saveQuick(update) {
  const q = app.quick;
  const text = $("#quickText").value;
  const words = text.trim().replace(/\n\s*\n/g, "\n");
  if (!q || q.busy || !words) return;
  const live = update && quickLive() ? liveCue() : null;
  q.busy = true;
  renderQuick();
  try {
    const cue = q.spot ? await quickSong(q, words) : await passageSong(q, words);
    // Next may have been pressed while this saved, so only a slide still up is shown again.
    const now = live && (await invoke("live").catch(() => app)).live;
    if (now?.type === "cue" && cueKey(now.cue) === cueKey(live.cue) && now.index === live.index) showAgain({ area: "live", type: "show_cue", cue, slide: q.index, ...fromPart(live.from) });
    if (app.quick === q) closeQuick(true);
  } catch (fault) {
    q.busy = false;
    if (app.quick !== q) return keepDraft(q, text);
    $("#quickErr").textContent = faultText(fault);
    $("#quickErr").hidden = false;
    renderQuick();
  }
}

async function quickSong(q, words) {
  const song = await invoke("song", { id: q.cue.song });
  const { id, slide } = q.spot;
  const section = song.sections.find((s) => s.id === id);
  const slides = section?.text.split("\n\n").filter((chunk) => chunk.trim()) ?? [];
  if (slides[slide] !== q.words) throw { detail: "These words were changed somewhere else while this was open, so yours aren't saved. Copy them, then press Cancel and open the slide again." };
  slides[slide] = words;
  const text = slides.join("\n\n");
  const chords = keptChords(song, id, text);
  const next = { ...song, sections: song.sections.map((s) => (s === section ? { ...s, text, chords } : s)) };
  const picked = () => cueKey(app.pick.cue) === cueKey(q.cue);
  if (picked() && cueKey(liveCue()?.cue) === cueKey(q.cue)) noteLive(app.slides?.list);
  await invoke("song_replace", { song: next, opened: song });
  if (chordCount([section]) > chordCount([{ chords }])) toast(`Some chords in ${sectionLabel(id)} went with the words you changed`);
  q.index = spotPlaces(songSpots(next, q.cue), q.spot)[q.round] ?? q.index;
  if (picked()) await loadSlides(app.pick.cue);
  return q.cue;
}

async function passageSong(q, words) {
  const cue = q.cue;
  if (cueKey(app.pick.cue) !== cueKey(cue) || !libraryReady()) throw { detail: "The passage changed since this was opened; open it again." };
  const list = app.slides?.list ?? [];
  const texts = list.flatMap((shown, i) => (shown.kind === "text" ? [i === q.index ? words : shown.text.replace(/\n\s*\n/g, "\n").trim()] : []));
  const title = cueLabel(cue);
  const sections = [];
  for (const text of texts) {
    const last = sections.at(-1);
    if (last && last.text.length + text.length + 2 <= 2000) last.text += `\n\n${text}`;
    else sections.push({ id: sections.length ? `passage-${sections.length + 1}` : "passage", text });
  }
  const id = freeId(title, new Set(shelfList("songs").map((song) => song.id)), 64, "passage");
  const theme = list.find((shown) => shown.kind === "text")?.theme ?? cue.theme ?? "bible-verse";
  const made = await invoke("song_restore", { song: { id, title, theme, sections } });
  const song = { kind: "song", song: made.id };
  for (const key of ["transition", "macro", "advance_s", "background"]) if (cue[key] != null) song[key] = cue[key];
  await loadLibrary();
  if (q.from && !await changeItem(() => song, q.from)) throw { detail: `The playlist wasn't changed, so ${title} is a song of its own in Songs only.` };
  await pickCue(song, q.from);
  toast(`${title} is now a song of its own; the Bible stays as it was`);
  return song;
}

// What can be done with a picture, video or sound from any of its tiles: the logo and props for a
// picture, its name, its file and the library.
function mediaItems(id) {
  if (!libraryReady()) return [];
  const cue = { kind: "media", media: id };
  const relink = cueWarning(cue)?.relink ? [{ label: "Relink…", run: () => pickRelink(cue) }] : [];
  const item = named("media", id);
  if (!item) return relink;
  const picture = item.kind === "image";
  const shown = picture || item.kind === "video";
  return [
    { head: item.name },
    ...(shown ? [
      { label: "Rotate 90° left", run: () => turnMedia(id, "left") },
      { label: "Rotate 90° right", run: () => turnMedia(id, "right") },
      { label: "Flip horizontally", run: () => turnMedia(id, "flip") },
      ...(asItCame(item) ? [] : [{ label: "As it came", run: () => turnMedia(id, "reset") }]),
    ] : []),
    ...(picture && id !== app.logo ? [{ label: "Use as logo", run: () => setLogo(id) }] : []),
    ...(picture ? [{ label: app.props.includes(id) ? "Remove from props" : "Add to props", run: () => shelveProp(id) }] : []),
    { label: "Rename…", run: () => renameMedia(id) },
    ...(item.kind === "audio" ? [] : [{ label: "Replace…", run: () => pickReplace(id) }]),
    ...relink,
    { label: "Delete", run: () => deleteFromLibrary("media", id) },
  ];
}

// The name is typed in the tile or row the menu came from. From anywhere else, such as a slide, the shelf the
// item is listed on opens with its name ready to type.
function renameMedia(id) {
  const item = named("media", id);
  if (!item) return;
  const from = app.menuFrom?.isConnected ? app.menuFrom : null;
  if (from?.closest("#binTiles")) return startRename("media", id, "bin");
  if (from?.closest("#shelf") && from.dataset.at != null) return startRename("media", id, `item:${from.dataset.playlist}:${from.dataset.at}`);
  if (from?.closest("#shelf")) return startRename("media", id);
  $("#find").value = "";
  app.shelf = item.kind === "audio" ? "audio" : "media";
  if (item.folder) app.folded.delete(`media:${item.folder}`);
  startRename("media", id);
}

const TURNS = ["none", "right", "half", "left"];
const turnQueue = [];

function asItCame(item) {
  return (item.rotation ?? "none") === "none" && !item.flip;
}

// How the settings say an item is turned: "As it came", "Turned 90° right", "Flipped and turned upside down".
function turnText(item) {
  const turn = { right: "turned 90° right", left: "turned 90° left", half: "turned upside down" }[item.rotation ?? "none"];
  if (item.flip) return turn ? `Flipped and ${turn}` : "Flipped";
  return turn ? turn[0].toUpperCase() + turn.slice(1) : "As it came";
}

// A turn asked for while another is on its way waits for it rather than being dropped, so two
// quick quarter turns from the menu make a half turn.
async function turnMedia(id, how) {
  turnQueue.push([id, how]);
  if (turnQueue.length > 1) return;
  while (turnQueue.length) {
    await turnOnce(...turnQueue[0]);
    turnQueue.shift();
  }
  renderMediaSet();
}

// The engine mirrors first and turns after, so mirroring what shows turns the other way as well.
// A turn of what's on screen can be taken back with ⌘Z while its toast shows.
async function turnOnce(id, how) {
  while (app.setting) await new Promise((done) => setTimeout(done, 50));
  const item = named("media", id);
  if (!item) return;
  const was = { rotation: item.rotation ?? "none", flip: !!item.flip };
  const at = TURNS.indexOf(was.rotation);
  const to = typeof how === "object" ? how
    : how === "flip" ? { rotation: TURNS[(4 - at) % 4], flip: !was.flip }
    : how === "reset" ? { rotation: "none", flip: false }
    : { rotation: TURNS[(at + (how === "right" ? 1 : 3)) % 4], flip: was.flip };
  if (!(await sendMediaSet(to, id)) || typeof how === "object" || !onScreen("media").includes(id)) return;
  const back = async () => {
    await turnMedia(id, was);
    const now = named("media", id);
    return (now?.rotation ?? "none") === was.rotation && !!now?.flip === was.flip;
  };
  const said = { right: `Turned ${item.name} right.`, left: `Turned ${item.name} left.`, flip: `Flipped ${item.name}.`, reset: `Put ${item.name} back as it came.` }[how];
  offerPlUndo(`${said} ⌘Z ${how === "flip" ? "flips" : "turns"} it back.`, back, asItCame(was) ? `Put ${item.name} back as it came.` : `Put ${item.name} back, ${turnText(was).toLowerCase()}.`);
}

const REPLACE_TAKES = { image: ".png,.jpg,.jpeg,.heic,.heif,.webp,.bmp,.tif,.tiff", video: ".mp4,.mov,.m4v", presentation: ".pptx,.pdf" };
const KIND_WORDS = { image: "a picture", video: "a video", presentation: "a presentation", audio: "a sound" };

function fileKind(name) {
  const kind = importKind(name);
  return kind === "pptx" || kind === "pdf" ? "presentation" : kind;
}

// The file dialog offers only files of the item's own kind.
function pickReplace(id) {
  const item = named("media", id);
  if (!item || !REPLACE_TAKES[item.kind]) return;
  app.replaceFor = id;
  $("#replaceFile").accept = REPLACE_TAKES[item.kind];
  $("#replaceFile").value = "";
  $("#replaceFile").click();
}

// The new file comes in under an id of its own first, so a refused or failed import leaves the item
// as it was. The engine then swaps the two files, so every playlist, layout, prop and the logo that
// names the item shows the new one, and the old file waits under the other id while the toast
// shows: Undo swaps them back, and the old file goes when the toast does. A turn or flip goes with
// its file, so the new one comes in as it came and Undo brings the old one back turned as it was.
async function replaceMedia(id, file) {
  const item = named("media", id);
  if (!file || !item || !libraryReady()) return;
  if (onScreen("media").includes(id)) return toast(`${item.name} is on screen now, so it can't be replaced.`);
  if (fileKind(file.name) !== item.kind) return toast(`${item.name} is ${KIND_WORDS[item.kind]}, so only ${KIND_WORDS[item.kind]} can replace it.`);
  const old = mediaIdFor(`old-${Date.now().toString(36)}-${id}`);
  app.leaving.add(old);
  let brought;
  try {
    const upload = await sendPicked(file);
    brought = await invoke("media_file_import", new Uint8Array(), { headers: { "x-upload": upload, "x-id": old, "x-name": encodeURIComponent(item.name) } });
  } catch (fault) {
    app.leaving.delete(old);
    return showError(`${faultText(fault)}. ${item.name} is as it was.`);
  }
  try {
    await invoke("media_swap", { id, with: old });
  } catch (fault) {
    showError(`${faultText(fault)}. ${item.name} is as it was.`);
    return forgetMedia(old);
  }
  showError(lossesSaid([brought]));
  const turned = asItCame(item) ? "" : turnText(item).toLowerCase();
  offerReplaceUndo(id, old, item.name, turned, turned ? `Replaced ${item.name} and put it as it came. Undo puts the old one back, ${turned}.` : `Replaced ${item.name}`);
  await shownAgain(id);
}

function offerReplaceUndo(id, old, name, turned, text) {
  toast(text, async () => {
    if (onScreen("media").includes(id)) return offerReplaceUndo(id, old, name, turned, `${name} is on screen now, so it can't be put back. Take it off screen, then Undo.`);
    try {
      await invoke("media_swap", { id, with: old });
      toast(turned ? `Put back ${name}, ${turned}` : `Put back ${name}`);
    } catch (fault) {
      return offerReplaceUndo(id, old, name, turned, `${name} wasn't put back: ${faultText(fault)} Undo tries again.`);
    }
    forgetMedia(old);
    await shownAgain(id);
  }, () => forgetMedia(old));
}

// Whether to delete a stored item: asked when something still uses it, saying where, yes when nothing does.
async function mayDelete(shelf, id) {
  const { name, used_by: places } = await invoke("library_uses", { shelf, id });
  if (!places.length) return true;
  const sheet = $("#sheetInUse");
  put($("#inUseWhere"), `${name} is used by ${new Intl.ListFormat("en").format(places)}. Deleting it leaves a gap there.`);
  sheet.returnValue = "";
  sheet.showModal();
  return new Promise((answer) => sheet.addEventListener("close", () => answer(sheet.returnValue === "go"), { once: true }));
}

async function forgetMedia(id) {
  try {
    await invoke("media_delete", { id });
  } catch (fault) {
    showError(faultText(fault));
  }
  app.leaving.delete(id);
}

async function shownAgain(id) {
  mediaThumbs.delete(id);
  app.drawn.pick = "";
  await loadLibrary();
  if (app.pick.cue?.media === id) loadSlides(app.pick.cue);
}

// The file dialog offers only files that can fill every place naming the missing item.
function pickRelink(cue) {
  const kinds = app.missingMedia?.get(cueWarning(cue)?.relink)?.kinds ?? [];
  app.relinkFor = cue;
  $("#relinkFile").accept = Object.keys(IMPORT_KINDS).map((ext) => `.${ext}`).filter((ext) => kinds.includes(fileKind(ext))).join(",");
  $("#relinkFile").value = "";
  $("#relinkFile").click();
}

// The ids of a shelf's items the engine's live state says the audience screens show now: the
// cue's song or media item (the logo is one), the slide's theme, its page or video, the picture
// behind its words, the pictures in its layout's boxes, every prop that's up, the timer item, the layout
// and the message.
function onScreen(shelf) {
  const live = app.live;
  const slide = live?.type === "cue" ? live.slide : null;
  if (shelf === "themes") return [live?.type === "text" ? live.theme : slide?.theme];
  if (shelf === "songs") return [live?.cue?.kind === "song" ? live.cue.song : null];
  if (shelf === "timers") return [live?.cue?.kind === "timer" ? live.cue.timer : null];
  if (shelf === "messages") return [app.message?.message];
  if (shelf === "layouts") return [live?.layout, live?.cue?.layout, slide?.layout];
  if (shelf === "media") {
    const layout = slide?.kind === "layout" ? slide.layout : live?.layout;
    const boxes = [...(slide?.items ?? []), ...(lay.stored?.list?.find((l) => l.id === layout)?.items ?? [])];
    return [live?.cue?.kind === "media" ? live.cue.media : null, slide?.media, app.background ?? slide?.background, ...boxes.map((box) => box.content?.media), ...app.upProps.map((prop) => prop.media)];
  }
  return [];
}

// Why an item can't be deleted now, as the toast says it: it's on a screen, playing, counting, or in a
// playlist. Null when nothing holds it.
function heldBy(shelf, id, name) {
  const kind = { songs: "song", media: "media" }[shelf];
  if (onScreen(shelf).includes(id)) return `${name} is on screen now, so it can't be deleted.`;
  if (shelf === "media" && app.audio?.playing?.media === id) return `${name} is playing now, so it can't be deleted.`;
  if (shelf === "timers" && app.timers.some((timer) => timer.timer === id && timer.running)) return `${name} is running now, so it can't be deleted. Reset it first.`;
  if (shelf === "playlists" && app.liveFrom?.playlist === id) return `What's on screen came from ${name}, so it can't be deleted.`;
  const holder = kind && shelfList("playlists").find((playlist) => playlist.items.some((cue) => (cue.kind === kind && cue[kind] === id) || (shelf === "media" && cue.track?.media === id)));
  return holder ? `${name} is in ${holder.name}, so it can't be deleted. Take it out of ${holder.name} first.` : null;
}

// `where` is the one place the name is typed: "shelf", the media "bin", or a playlist's row as "item:<playlist>:<at>".
function startRename(shelf, id, where = "shelf", placeholder = "") {
  const item = named(shelf, id);
  if (!item || !libraryReady()) return;
  const input = el("input", { className: "input binname renamer", type: "text", value: LIBRARY_KINDS[shelf].name(item), placeholder, maxLength: 80, "aria-label": `New name for ${LIBRARY_KINDS[shelf].name(item)}` });
  app.renaming = { shelf, id, input, where };
  const redraw = () => {
    app.drawn.shelf = null;
    app.drawn.bin = null;
    renderShelf();
    renderBin();
  };
  const done = async (keep) => {
    if (app.renaming?.input !== input) return;
    app.renaming = null;
    const name = input.value.trim();
    if (keep && name && name !== LIBRARY_KINDS[shelf].name(named(shelf, id) ?? item)) await renameInLibrary(shelf, id, name);
    redraw();
  };
  input.addEventListener("keydown", (event) => {
    if (event.key === "Enter") { event.preventDefault(); done(true); }
    if (event.key === "Escape") { event.preventDefault(); done(false); }
  });
  input.addEventListener("blur", () => input.isConnected && done(true));
  redraw();
  if (!input.isConnected) {
    app.renaming = null;
    return;
  }
  input.focus();
  input.select();
}

// The input a row being renamed is drawn as, or null when it isn't being renamed there.
function renamer(shelf, id, where = "shelf") {
  const on = app.renaming;
  const input = on?.shelf === shelf && on.id === id && on.where === where ? on.input : null;
  if (input) queueMicrotask(() => input.isConnected && document.activeElement !== input && input.focus());
  return input;
}

async function renameInLibrary(shelf, id, name) {
  let stored;
  try {
    const song = shelf === "songs" ? await invoke("song", { id }) : null;
    stored = await invoke(LIBRARY_KINDS[shelf].rename, song ? { song: { ...song, title: name }, opened: song } : { id, name });
  } catch (fault) {
    showError(faultText(fault));
    return;
  }
  // Naming a PowerPoint just dropped in must not clear the only word of what its slides lost.
  const lost = lossesSaid(app.lossy);
  if (shelf === "media") app.lossy = app.lossy.map((item) => (item.id === id ? { ...item, name } : item));
  showError(lost && $("#cueErr").textContent === lost ? lossesSaid(app.lossy) : null);
  if (shelf === "playlists") storePlaylist(stored);
  else if (shelf === "songs") {
    app.libraryEdits += 1;
    app.library.songs = { list: shelfList("songs").map((song) => (song.id === id ? { ...song, title: name } : song)) };
    app.loaded += 1;
    if (app.slides?.song?.id === id) loadSlides(app.pick.cue);
    loadLibrary();
  } else {
    storeMedia(stored);
    app.loaded += 1;
  }
  toast(`Renamed to ${name}`);
}

function dropFromShelf(shelf, id) {
  app.libraryEdits += 1;
  app.library[shelf] = { list: shelfList(shelf).filter((item) => item.id !== id) };
  const kind = shelf === "songs" ? "song" : "media";
  if (app.pick.kind === "cue" && app.pick.cue?.kind === kind && app.pick.cue[kind] === id) pickWords();
  if (app.pick.kind === "sheet" && app.pick.playlist === id) pickWords();
  app.loaded += 1;
  app.drawn.shelf = null;
  renderShelf();
  renderPick();
}

async function deleteFromLibrary(shelf, id) {
  const kind = LIBRARY_KINDS[shelf];
  const item = named(shelf, id);
  if (!item || !libraryReady()) return;
  const held = heldBy(shelf, id, kind.name(item));
  if (held) return toast(held);
  let gone;
  try {
    if (!(await mayDelete(shelf, id))) return;
    if (!kind.restore) return deleteLater(shelf, id, kind.name(item));
    gone = await invoke(kind.remove, { id });
  } catch (fault) {
    showError(faultText(fault));
    return;
  }
  showError(null);
  dropFromShelf(shelf, id);
  loadLibrary();
  const name = kind.name(gone);
  toast(`Deleted ${name}`, async () => {
    try {
      await kind.restore(gone);
    } catch (fault) {
      showError(faultText(fault));
      return;
    }
    showError(null);
    toast(`Put back ${name}`);
    app.loaded += 1;
    loadLibrary();
  });
}

// A media item's file can't come back once the engine deletes it, so the item leaves its shelf at
// once and the engine deletes it only when the toast, and its Undo, have gone.
function deleteLater(shelf, id, name) {
  app.leaving.add(id);
  dropFromShelf(shelf, id);
  const back = () => {
    app.leaving.delete(id);
    loadLibrary();
  };
  toast(`Deleted ${name}`, () => {
    back();
    toast(`Put back ${name}`);
  }, async () => {
    try {
      await invoke(LIBRARY_KINDS[shelf].remove, { id });
      showError(null);
    } catch (fault) {
      showError(faultText(fault));
    }
    back();
  });
}

async function deleteTheme(theme) {
  if (!libraryReady()) return;
  if (onScreen("themes").includes(theme.id)) return toast(`${theme.name} is on screen now, so it can't be deleted.`);
  let gone;
  try {
    if (!(await mayDelete("themes", theme.id))) return;
    gone = await invoke("theme_delete", { id: theme.id });
  } catch (fault) {
    showError(faultText(fault));
    return;
  }
  showError(null);
  app.themes = app.themes.filter((t) => t.id !== gone.id);
  app.loaded += 1;
  renderShelf();
  loadThemes();
  toast(`Deleted ${gone.name}`, async () => {
    try {
      await invoke("theme_add", { theme: gone });
    } catch (fault) {
      showError(faultText(fault));
      return;
    }
    showError(null);
    toast(`Put back ${gone.name}`);
    loadThemes();
  });
}

async function mediaDropped(event) {
  const id = app.draggingMedia;
  event.preventDefault();
  endPlaylistDrag();
  const into = event.target.closest?.("[data-bin]");
  const item = named("media", id);
  if (!into || !item) return;
  const folder = into.dataset.bin || null;
  if ((item.folder ?? null) === folder) return;
  let stored;
  try {
    stored = await invoke("media_folder", { id, folder: folder ? { folder } : {} });
  } catch (fault) {
    showError(faultText(fault));
    return;
  }
  showError(null);
  storeMedia(stored);
  if (folder) {
    app.newBins.delete(folder);
    app.folded.delete(`media:${folder}`);
  }
  app.drawn.shelf = null;
  renderShelf();
  toast(folder ? `Moved ${stored.name} into ${folder}` : `Took ${stored.name} out of ${item.folder}`);
}

function renamingTile(item, input) {
  const box = el("div", { className: "item tile renaming" }, el("span", { className: "pic" }), input);
  box.dataset.kind = item.kind;
  box.dataset.media = item.id;
  if (item.kind !== "audio") mediaThumb(item.id).then((url) => url && box.firstChild.prepend(el("img", { src: url, alt: "", draggable: false })));
  return box;
}

const MEDIA_WORD = { image: "picture", video: "video", audio: "sound" };
const NAME_HINT = "Name it, like Welcome loop";
const DOUBLE_CLICK_MS = 350;
const UUID_NAME = /^[0-9a-f]{8}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{12}$/i;

const UNTITLED = new WeakSet();

// A name a machine gave, such as a UUID brought over from another app, reads as Untitled until someone names it, and
// a second of a kind as Untitled picture 2, numbered in shelf order.
function readableMedia(list) {
  if (!list) return list;
  const count = {};
  return list.map((item) => {
    if (!UNTITLED.has(item) && !UUID_NAME.test(item.name?.trim() ?? "")) return item;
    const word = MEDIA_WORD[item.kind] ?? "media";
    count[word] = (count[word] ?? 0) + 1;
    const untitled = { ...item, name: `Untitled ${word}${count[word] > 1 ? ` ${count[word]}` : ""}` };
    UNTITLED.add(untitled);
    return untitled;
  });
}

// "Welcome loop · video · 0:42", the tooltip a media tile shows.
function mediaTip(item) {
  const length = item.duration_ms == null ? [] : [clockText(Math.round(playedMs(item) / 1000))];
  return [item.name, MEDIA_WORD[item.kind] ?? item.kind, ...length].join(" · ");
}

// A tile's name, double-clicked, is typed over in place.
function renameOnName(tile, id, where) {
  tile.title = mediaTip(named("media", id));
  tile.addEventListener("dblclick", (event) => {
    if (event.target.closest(".t")) startRename("media", id, where);
  });
}

function mediaTile(item) {
  const input = renamer("media", item.id);
  if (input) return renamingTile(item, input);
  const cue = { kind: "media", media: item.id };
  const tile = binTile(cueRow(cue, item.kind[0].toUpperCase() + item.kind.slice(1)), item.kind, cue);
  renameOnName(tile, item.id, "shelf");
  tile.dataset.media = item.id;
  tile.draggable = true;
  tile.addEventListener("dragstart", (event) => {
    if (locked() || app.link !== "up") return event.preventDefault();
    app.draggingMedia = item.id;
    event.dataTransfer?.setData("text/plain", item.name);
    $("#shelf").classList.add("dragging");
  });
  tile.addEventListener("dragend", endPlaylistDrag);
  const pic = tile.querySelector(".pic");
  pic.show = () => mediaThumb(item.id).then((url) => url && pic.prepend(el("img", { src: url, alt: "", draggable: false })));
  if (mediaThumbs.has(item.id)) pic.show();
  else thumbsInView($("#shelf").parentElement).observe(pic);
  if (item.duration_ms != null && item.kind === "video") {
    pic.append(el("span", { className: "dur" }, clockText(Math.round(playedMs(item) / 1000))));
  }
  return placed(tile);
}

// A name under a picture keeps to one line, and shows whole on hover when cut short.
function tileName(name) {
  return el("span", { className: "tn", title: name }, name);
}

// With words up, a picture or video goes behind them and the words stay, until it is changed or cleared or another
// item goes up. Its Show button puts it on the screens by itself.
function goesBehind(cue) {
  return wordsLive() && cue.kind === "media" && ["image", "video"].includes(named("media", cue.media)?.kind);
}

function putBehind(media) {
  if (app.link === "up" && !app.sending && app.background !== media) send({ area: "live", type: "set_background", media });
}

function putUp(cue) {
  if (goesBehind(cue)) putBehind(cue.media);
  else showSlide(cue, 0, null);
}

// A first click anywhere on a picture, video or camera picks it and a second puts it live, so a pointer resting on
// the bin never shows something by mistake. A second click on its name waits out a double-click, which renames it.
function binTile(button, kind, cue) {
  button.classList.add("tile");
  button.title = button.querySelector(".t")?.textContent ?? "";
  button.dataset.kind = kind;
  button.prepend(el("span", { className: "pic" }, el("span", { className: "again" }, "Click to show")));
  button.addEventListener("click", () => { button.armed = button.getAttribute("aria-current") === "true"; }, { capture: true });
  const show = () => {
    if (button.getAttribute("aria-current") !== "true" || app.link !== "up" || app.sending) return;
    putUp(app.pick.cue);
  };
  if (kind === "image" || kind === "video") {
    const live = button.marks;
    button.marks = () => { const [picked, up] = live(); return [picked, up || (wordsLive() && app.background === cue.media)]; };
    markRow(button);
    const alone = el("button", { className: "tileshow", type: "button", title: `Show ${button.title} by itself, in place of the words`, "aria-label": `Show ${button.title} by itself` }, "Show");
    alone.addEventListener("click", () => { if (app.link === "up" && !app.sending) showSlide(cue, 0, null); });
    button.pair = el("div", { className: "tilepair" }, button, alone);
  }
  button.addEventListener("click", (event) => {
    if (!button.armed || kind === "audio" || event.detail > 1) return;
    if (!event.target.closest?.(".t")) return show();
    clearTimeout(button.showSoon);
    button.showSoon = setTimeout(show, DOUBLE_CLICK_MS);
  });
  button.addEventListener("dblclick", () => clearTimeout(button.showSoon));
  return button;
}

function binHelpText() {
  const cue = app.pick.kind === "cue" ? app.pick.cue : null;
  const item = cue?.kind === "media" ? named("media", cue.media) : null;
  if (bin.tab === "props" || bin.tab === "timers") return "";
  if (bin.tab === "media" && wordsLive() && bin.chosen.size < 2) return "Click a picture or video to put it behind the words.";
  if (item && (item.kind === "audio") === (bin.tab === "audio") && item.kind !== "audio" && cueKey(liveCue()?.cue) !== cueKey(cue)) return `Click again to show ${item.name} on every screen.`;
  return bin.chosen.size > 1 ? `${bin.chosen.size} chosen. Drag one to bring them all.` : "Drag onto the playlist or a slide.";
}

// The media bin: a tile per picture, video and live input, or per sound, each dragged onto the playlist or a
// slide; Command- or Shift-click chooses several to drag at once. Its Props and Timers tabs hold the props shelf
// and the timers counting, the other tiles an operator presses during a service.
const BIN_TABS = ["media", "audio", "props", "timers"];
const bin = {
  tab: BIN_TABS.includes(localStorage.getItem("binTab")) ? localStorage.getItem("binTab") : "media",
  shut: localStorage.getItem("binShut") === "1",
  height: Number(localStorage.getItem("binHeight")) || Math.min(200, Math.round(innerHeight * 0.25)),
  chosen: new Map(),
};

function renderBin() {
  const drawn = JSON.stringify([app.loaded, app.link === "up", bin.tab, bin.shut, [...bin.chosen.keys()], app.inputs?.length]);
  if (app.drawn.bin === drawn) return;
  app.drawn.bin = drawn;
  $("#mediaBin").classList.toggle("shut", bin.shut);
  $("#binFold").setAttribute("aria-expanded", String(!bin.shut));
  const tiles = bin.tab === "media" || bin.tab === "audio";
  $("#binTiles").hidden = bin.shut || !tiles;
  $("#binProps").hidden = bin.shut || bin.tab !== "props";
  $("#binTimers").hidden = bin.shut || bin.tab !== "timers";
  $("#binSize").hidden = bin.shut;
  for (const button of document.querySelectorAll("#binTabs [data-bintab]")) button.setAttribute("aria-pressed", String(button.dataset.bintab === bin.tab));
  if (!tiles) return markShelf();
  const sound = bin.tab === "audio";
  const inputs = sound ? [] : (app.inputs ?? []).map((input) => binCard({ kind: "input", input: input.input }, "Live input", "input"));
  const media = shelfList("media").filter((item) => (item.kind === "audio") === sound).map((item) => binCard({ kind: "media", media: item.id }, item.kind[0].toUpperCase() + item.kind.slice(1), item.kind, item));
  const cards = [...inputs, ...media];
  const fault = !sound && app.inputsFault ? [el("p", { className: "fault", role: "status" }, faultText(app.inputsFault))] : [];
  $("#binTiles").replaceChildren(...fault, cards.length ? el("div", { className: "bin" }, ...cards)
    : emptyState(sound ? "No sound yet" : "No pictures or video yet", "Drag files here from the Finder to bring them into the library."));
  markShelf();
}

function binCard(cue, meta, kind, item = null) {
  const input = item && renamer("media", item.id, "bin");
  if (input) return renamingTile(item, input);
  const row = cueRow(cue, meta);
  const tile = kind === "audio" ? row : binTile(row, kind, cue);
  if (kind === "audio") {
    tile.classList.add("tile");
    tile.dataset.kind = kind;
    tile.prepend(el("span", { className: "pic" }));
  }
  const key = cueKey(cue);
  tile.classList.toggle("chosen", bin.chosen.has(key));
  if (bin.chosen.has(key)) tile.append(el("span", { className: "sr" }, ", chosen"));
  tile.addEventListener("click", (event) => {
    if (!event.metaKey && !event.shiftKey) {
      bin.chosen.clear();
      if (!goesBehind(cue)) return;
      event.stopImmediatePropagation();
      clearTimeout(tile.showSoon);
      if (event.detail < 2) tile.showSoon = setTimeout(() => goesBehind(cue) && putBehind(cue.media), event.target.closest?.(".t") ? DOUBLE_CLICK_MS : 0);
      return;
    }
    event.stopImmediatePropagation();
    if (bin.chosen.has(key)) bin.chosen.delete(key);
    else bin.chosen.set(key, cue);
    renderBin();
  }, { capture: true });
  tile.draggable = true;
  tile.addEventListener("dragstart", (event) => {
    if (locked() || app.link !== "up") return event.preventDefault();
    if (!bin.chosen.has(key)) bin.chosen.clear();
    app.binDrag = bin.chosen.size ? [...bin.chosen.values()] : [cue];
    event.dataTransfer?.setData("text/plain", app.binDrag.map(cueLabel).join("\n"));
    if (event.dataTransfer) event.dataTransfer.effectAllowed = "copy";
  });
  tile.addEventListener("dragend", endBinDrag);
  if (!item) return tile;
  renameOnName(tile, item.id, "bin");
  const pic = tile.querySelector(".pic");
  if (kind === "audio") return placed(tile);
  pic.show = () => mediaThumb(item.id).then((url) => url && pic.prepend(el("img", { src: url, alt: "", draggable: false })));
  if (mediaThumbs.has(item.id)) pic.show();
  else thumbsInView($("#binTiles")).observe(pic);
  if (item.duration_ms != null && kind === "video") pic.append(el("span", { className: "dur" }, clockText(Math.round(playedMs(item) / 1000))));
  return placed(tile);
}

function sizeBin(height) {
  bin.height = Math.round(Math.min(Math.max(120, height), Math.max(120, innerHeight * 0.45)));
  $("#run").style.setProperty("--bin-h", `${bin.height}px`);
  $("#binSize").setAttribute("aria-valuenow", String(bin.height));
  localStorage.setItem("binHeight", String(bin.height));
}

function endBinDrag() {
  app.binDrag = null;
  markDrop(null);
}

function markDrop(target) {
  for (const was of document.querySelectorAll(".drop-before, .drop-after, .drop-on")) {
    if (was !== target?.over) was.classList.remove("drop-before", "drop-after", "drop-on");
  }
  target?.over.classList.remove("drop-before", "drop-after", "drop-on");
  target?.over.classList.add(target.mark);
}

const PICTURE = /^(image|video)\//;

// Whether what's dragged has a picture or video in it, which a slide or a song can take as its background.
function dragsPicture(event, cues) {
  if (cues) return cues.some((cue) => cue.kind === "media" && ["image", "video"].includes(named("media", cue.media)?.kind));
  return [...(event.dataTransfer?.items ?? [])].some((item) => PICTURE.test(item.type));
}

// Where a drag from the bin or the Finder lands: on the line between two playlist items (a row's top or bottom
// quarter), onto a placeholder it fills or a song or passage it goes behind in this playlist only, at the end of a
// playlist dropped on its heading, or behind one song slide's words.
function binTarget(event, cues) {
  const picture = dragsPicture(event, cues);
  const card = event.target.closest?.("#cueSlides .card[data-index]");
  if (card) return picture && app.pick.kind === "cue" && app.pick.cue?.kind === "song" && app.slides?.song ? { over: card, mark: "drop-on", into: { slide: Number(card.dataset.index) } } : null;
  const head = event.target.closest?.("#shelf .seg[data-playlist]");
  if (head) return { over: head, mark: "drop-on", into: { playlist: head.dataset.playlist, at: null } };
  const row = event.target.closest?.("#shelf .item[data-at], #plDockRows .item[data-at]");
  const playlist = row && named("playlists", row.dataset.playlist);
  if (!playlist) return dockEnd(event);
  const at = Number(row.dataset.at);
  const kind = playlist.items[at]?.kind;
  const onto = kind === "placeholder" || (["song", "scripture"].includes(kind) && picture);
  const box = row.getBoundingClientRect();
  const y = (event.clientY - box.top) / (box.height || 1);
  if (onto && y > 0.25 && y < 0.75) return { over: row, mark: "drop-on", into: { playlist: playlist.id, at, onto: kind } };
  const after = y >= (onto ? 0.75 : 0.5);
  return { over: row, mark: after ? "drop-after" : "drop-before", into: { playlist: playlist.id, at: at + (after ? 1 : 0) } };
}

// Below the docked playlist's last item, a drop goes in at its end.
function dockEnd(event) {
  const playlist = event.target.closest?.("#plDock") && dockPlaylist();
  if (!playlist) return null;
  const last = $$("#plDockRows .item[data-at]").at(-1);
  const into = { playlist: playlist.id, at: playlist.items.length };
  return last ? { over: last, mark: "drop-after", into } : { over: $("#plDockEmpty"), mark: "drop-on", into };
}

// Says which slides of a PowerPoint came in without parts of their design; null when none did.
function lossSaid(item) {
  const runs = [];
  for (const slide of item.lossy_slides ?? []) {
    if (runs.at(-1)?.[1] === slide - 1) runs.at(-1)[1] = slide;
    else runs.push([slide, slide]);
  }
  if (!runs.length) return null;
  const spans = runs.map(([first, last]) => (first === last ? `${first}` : `${first}-${last}`));
  const last = spans.pop();
  const one = item.lossy_slides.length === 1;
  return `Slide${one ? "" : "s"} ${spans.length ? `${spans.join(", ")} and ` : ""}${last} lost parts of ${one ? "its" : "their"} design, such as colors, text styles, tables or logos. For an exact copy, choose File > Export > PDF in PowerPoint and import the PDF.`;
}

// The same for items brought in without a sheet to say it on, each by name.
const lossesSaid = (items) => items.filter(lossSaid).map((item) => `${item.name}: ${lossSaid(item)}`).join(" ") || null;

const DROPPED = ["image", "video", "audio", "pdf", "pptx"];

// Files dragged in from the Finder are copied into the library first, then land where they were dropped. `lost` says
// what any PowerPoint among them lost, for a caller whose own saves clear the error line.
async function importDropped(files) {
  const cues = [];
  const left = [];
  const came = [];
  try {
    app.importLimits ??= await invoke("import_limits");
  } catch (fault) {
    toast(`Nothing was imported: ${faultText(fault)}`);
    return { cues, lost: null };
  }
  for (const file of files) {
    const kind = importKind(file.name);
    try {
      if (!DROPPED.includes(kind)) throw { detail: "Only pictures, video, sound, PDFs and PowerPoint come in this way." };
      if (file.size > importLimit(kind)) throw overLimit(file, kind);
      came.push(await importDeck({ file, name: file.name }));
      cues.push({ kind: "media", media: came.at(-1).id });
    } catch (fault) {
      left.push(`${file.name}: ${faultText(fault)}`);
    }
  }
  app.lossy = came.filter(lossSaid);
  const lost = lossesSaid(came);
  if (lost) showError(lost);
  await loadLibrary();
  if (left.length) toast(`Left out ${left.join(" ")}`);
  return { cues, lost };
}

// A choice of several is spent once dropped, as the next drag is most often of one.
async function binDropped(into, given, files) {
  if (bin.chosen.size) {
    bin.chosen.clear();
    renderBin();
  }
  app.dropping = into;
  const { cues, lost } = files ? await importDropped(files) : { cues: given, lost: null };
  if (into.at < 0) return toast("The item under that drop left the playlist while the files came in, so they're in Media only.");
  if (!cues.length || locked() || app.link !== "up") return;
  const picture = cues.find((cue) => cue.kind === "media" && ["image", "video"].includes(named("media", cue.media)?.kind));
  if ("slide" in into) return picture && slideBackdrop(into.slide, picture.media);
  const playlist = named("playlists", into.playlist);
  if (!playlist) return;
  const from = { playlist: playlist.id, at: into.at };
  if (into.onto === "song" || into.onto === "scripture") {
    if (!picture) return;
    if (!await changeItem((item) => ({ ...item, background: picture.media }), from)) return;
    if (into.onto === "scripture" && app.pick.from?.playlist === from.playlist && app.pick.from.at === from.at) loadSlides(app.pick.cue);
    return toast(`${cueLabel(picture)} is behind ${cueLabel(playlist.items[into.at])} in ${playlist.name}`);
  }
  let rest = cues;
  let at = into.at;
  if (into.onto === "placeholder") {
    if (!await changeItem(() => cues[0], from)) return;
    rest = cues.slice(1);
    at += 1;
  }
  const append = at === null || at >= named("playlists", playlist.id).items.length;
  let stored;
  try {
    for (const [n, cue] of rest.entries()) stored = await invoke("playlist_add", { id: playlist.id, cue, at: append ? null : at + n });
  } catch (fault) {
    showError(faultText(fault));
    loadLibrary();
    return;
  }
  showError(lost);
  if (stored) storePlaylist(stored, append ? undefined : inserted(at, rest.length));
  askForCamera(...cues);
  toast(`Added ${cues.length === 1 ? cueLabel(cues[0]) : `${cues.length} item${cues.length === 1 ? "" : "s"}`} to ${playlist.name}`);
}

// The frame of a picture filling the screen behind a slide's words, which a drop on the slide puts there.
function backdrop(items) {
  const first = items?.[0];
  const { width, height } = canvasShape();
  const whole = first?.frame && first.frame.x === 0 && first.frame.y === 0 && first.frame.width === width && first.frame.height === height;
  return whole && first.content?.kind === "media" ? first.content.media : null;
}

// Whether a slide's first box is a video filling the screen behind the rest, the one place a video plays.
function playsBehind(items) {
  const media = backdrop(items);
  return media !== null && named("media", media)?.kind === "video";
}

// A picture or video dropped on a song's slide fills the screen behind that slide's words, as its own look.
async function slideBackdrop(index, media) {
  const cue = app.pick.cue;
  const place = slidePlaces(app.slides.song, cue)[index];
  if (!place || locked()) return;
  try {
    await loadCanvasShape();
    const { width, height } = canvasShape();
    const fresh = await invoke("song", { id: cue.song });
    const shown = slideItems({ sections: [], at: [0, 0] }, themeById(app.slides.list?.[index]?.theme));
    const back = { frame: { x: 0, y: 0, width, height }, content: { kind: "media", media, fit: "fill" } };
    const sections = fresh.sections.map((s) => {
      if (s.id !== place.id) return s;
      const had = (s.looks ?? []).find((look) => look.slide === place.at)?.items ?? structuredClone(shown);
      const items = [back, ...(backdrop(had) ? had.slice(1) : had)];
      return { ...s, looks: [...(s.looks ?? []).filter((look) => look.slide !== place.at), { slide: place.at, items }].sort((a, b) => a.slide - b.slide) };
    });
    await invoke("song_replace", { song: { ...fresh, sections }, opened: fresh });
  } catch (fault) {
    toast(`The slide's background wasn't set: ${faultText(fault)}`);
    return;
  }
  loadSlides(cue);
  toast(`${named("media", media)?.name ?? media} is behind slide ${index + 1}`);
}

function playlistRows(playlist, find, folderFound) {
  const all = playlist.items.map((cue, at) => ({ cue, at }));
  const items = folderFound || matches(playlist.name) ? all : all.filter(({ cue }) => matches(cueLabel(cue)));
  if (!items.length && find) return [];
  const open = !!find || !app.plShut.has(playlist.id);
  const input = renamer("playlists", playlist.id);
  const head = input ?? el("button", { className: "seg", type: "button", "aria-expanded": String(open), draggable: true, title: `${playlist.name} · drag onto a folder to file it there` },
    el("span", { className: "chev", "aria-hidden": "true" }), el("span", { className: "grow" }, playlist.name), ...playlistBadges(playlist));
  head.dataset.playlist = playlist.id;
  head.addEventListener("dragstart", (event) => {
    if (locked() || app.link !== "up") return event.preventDefault();
    app.dragging = playlist.id;
    event.dataTransfer?.setData("text/plain", playlist.name);
    $("#shelf").classList.add("dragging");
  });
  head.addEventListener("dragend", endPlaylistDrag);
  head.addEventListener("click", () => {
    if (input) return;
    if (app.plShut.has(playlist.id)) dockOn(playlist.id);
    shutPlaylist(playlist.id);
  });
  head.addEventListener("contextmenu", (event) => {
    if (input) return;
    event.preventDefault();
    libraryMenu(menuAt(event, head), "playlists", playlist.id);
  });
  const body = items.length ? items.map(({ cue, at }) => itemRow(playlist, cue, at)) : [el("div", { className: "small seg" }, "Nothing in it yet")];
  const line = pcoLine(playlist);
  return [head, ...(line ? [line] : []), el("div", { className: "pl-body" }, ...(open ? body : []))];
}

// The line under a playlist kept in step with its Planning Center plan: what the plan last
// changed, the live item it couldn't take out yet, or why the last read failed.
function pcoLine(playlist) {
  const link = app.pcoLinks?.find((each) => each.playlist === playlist.id);
  if (!link) return null;
  const at = (time) => new Date(time).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  const change = link.change;
  const parts = change ? [
    change.added.length && `added ${change.added.join(", ")}`,
    change.removed.length && `removed ${change.removed.join(", ")}`,
    change.changed.length && `changed ${change.changed.join(", ")}`,
    change.moved && "reordered",
    change.kept?.length && `kept your own order of ${change.kept.join(", ")}`,
  ].filter(Boolean) : [];
  let text = change ? `Planning Center updated it at ${at(change.at)}${parts.length ? `: ${parts.join("; ")}` : ""}` : "Kept in step with Planning Center";
  if (change?.held) text += `. ${change.held} stays until it's off the screens`;
  if (link.problem) text = `Planning Center couldn't be read, so it's as it was: ${link.problem}`;
  const line = el("div", { className: "small pco-line", title: text }, text);
  if (link.problem) line.classList.add("warn");
  return line;
}

function sameJson(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}

// Where the item at a place is once its playlist's items read otherwise, or -1 when it's gone. What stayed at the
// top, at the end or in a list as long as it was isn't its twin moved there. An item changed where it is keeps
// its place, unless what's there now is another that moved in.
function itemNow(was, now, at) {
  if (at >= was.length) return now.length;
  if (at < 0) return -1;
  const shift = now.length - was.length;
  const least = Math.min(was.length, now.length);
  const same = (i, to) => sameJson(was[i], now[to]);
  let head = 0;
  while (head < least && same(head, head)) head += 1;
  if (at < head) return at;
  let end = was.length;
  while (end > was.length - least && same(end - 1, end - 1 + shift)) end -= 1;
  if (at >= end) return at + shift;
  const still = (i) => !shift && same(i, i);
  if (still(at)) return at;
  const open = now.map((_, i) => i).filter((i) => i >= head && i < end + shift && !still(i)).sort((a, b) => Math.abs(a - at) - Math.abs(b - at));
  const moved = was.filter((_, i) => i >= head && i < end && i !== at && !still(i));
  const free = open.filter((i) => !moved.some((cue) => sameJson(cue, now[i])));
  const alike = (cue) => cue.kind === was[at].kind && (cue.kind === "header" || (cue.song ?? cue.media ?? cueKey(cue)) === (was[at].song ?? was[at].media ?? cueKey(was[at])));
  return open.find((i) => same(at, i)) ?? free.find((i) => !shift && i === at && alike(now[i])) ?? free.find((i) => cueKey(now[i]) === cueKey(was[at])) ?? -1;
}

function inserted(at, count = 1) {
  return (place) => (place < at ? place : place + count);
}

// Every place the app holds in a playlist goes with its item as the running order changes, whether here, on
// another Mac or from Planning Center, so nothing done to the open item lands on its neighbour. `known` says
// where a change made here put each item and `replaced` which it swapped. What reads otherwise than they say
// was changed elsewhere. The live place keeps what its item reads as now, since a theme picked while it's up
// is on the item and not on the live cue.
function followItems(playlist, known, replaced) {
  const was = named("playlists", playlist.id)?.items;
  const now = playlist.items;
  if (was && !known && replaced === undefined && sameJson(was, now)) return;
  const put = known ?? ((at) => at);
  const want = [];
  was?.forEach((cue, at) => { if (put(at) >= 0) want[put(at)] = at === replaced ? now[at] : cue; });
  const here = Array.from(want, (cue, at) => cue ?? now[at]);
  const to = (at) => itemNow(here, now, put(at));
  if (was) {
    const places = [app.pick.from, app.held, app.edit?.svc, app.quick?.from, app.record?.from, app.draggingItem, app.dropping];
    for (const place of new Set(places)) if (place?.playlist === playlist.id && place.at !== null) place.at = to(place.at);
    if (app.pick.from?.at < 0) app.pick = { ...app.pick, from: null };
    if (app.held?.at < 0) app.held = null;
  }
  const live = app.liveFrom;
  if (live?.playlist !== playlist.id) return;
  const item = live.item ?? live.key;
  const at = was && cueKey(was[live.at]) === item ? to(live.at)
    : cueKey(now[live.at]) === item ? live.at : now.findIndex((cue) => cueKey(cue) === item);
  if (at >= 0 && (at !== live.at || cueKey(now[at]) !== item)) keepLiveFrom({ ...live, at, item: cueKey(now[at]) });
}

function shutPlaylist(id) {
  if (app.plShut.has(id)) app.plShut.delete(id);
  else app.plShut.add(id);
  localStorage.setItem("plShut", JSON.stringify([...app.plShut]));
  app.drawn.shelf = null;
  renderShelf();
}

function itemRow(playlist, cue, at) {
  const input = cue.kind === "media" && renamer("media", cue.media, `item:${playlist.id}:${at}`);
  if (input) return input;
  const item = cueRow(cue, cue.kind === "scripture" ? "Scripture" : cue.kind === "song" || cue.kind === "header" ? "" : cue.kind === "input" ? "Live input" : cue.kind === "placeholder" ? "Placeholder" : cue.kind === "layout" ? "Layout" : cue.kind === "timer" ? "Timer" : named("media", cue.media)?.kind === "audio" ? "Audio" : "Media", { playlist: playlist.id, at });
  if (cue.kind === "header") {
    item.classList.add("plhead");
    if (cue.color) item.style.setProperty("--hc", cue.color);
  }
  else item.dataset.run = String(playlist.items.slice(0, at + 1).filter((each) => each.kind !== "header").length);
  Object.assign(item, { draggable: true, title: `${cueLabel(cue)} · drag to move it in the playlist` });
  item.dataset.playlist = playlist.id;
  item.dataset.at = String(at);
  if (cue.macro) item.querySelector(".m").append(macroMark(cue.macro, "as the item goes up"));
  if (app.rowHint?.playlist === playlist.id && app.rowHint.at === at) {
    item.append(el("span", { className: "row-hint", role: "status" }, "Nothing to show yet, so Next skips it. Fill it when nothing's live."));
  }
  const missed = cue.kind === "placeholder" && app.pcoLinks?.find((link) => link.playlist === playlist.id)?.files.find((file) => file.title === cue.title);
  if (missed) item.append(el("span", { className: "file-why" }, `The file attached in Planning Center didn't come in: ${missed.problem}`));
  item.addEventListener("dragstart", (event) => {
    if (locked() || app.link !== "up") return event.preventDefault();
    app.draggingItem = { playlist: playlist.id, at };
    event.dataTransfer?.setData("text/plain", cueLabel(cue));
  });
  item.addEventListener("dragend", endPlaylistDrag);
  return placed(item);
}

function itemTarget(event) {
  const over = event.target.closest?.("#shelf .item[data-at], #plDockRows .item[data-at]");
  return over?.dataset.playlist === app.draggingItem?.playlist ? over : null;
}

async function itemDropped(event) {
  const { playlist, at: from } = app.draggingItem;
  const over = itemTarget(event);
  event.preventDefault();
  endPlaylistDrag();
  const to = over ? Number(over.dataset.at) : from;
  if (to !== from) await moveItem(playlist, from, to);
}

// Up and down a step, from the arrows or Option-arrow, act on the playlist item that's open.
function stepItem(delta) {
  const from = app.pick.from;
  const items = from && named("playlists", from.playlist)?.items;
  if (!items || app.link !== "up" || from.at + delta < 0 || from.at + delta >= items.length) return;
  moveItem(from.playlist, from.at, from.at + delta);
}

// The open, live and last-opened places follow their items to where the move leaves them, and
// the toast's Undo or Command-Z puts the item back while it's still where the move left it.
async function moveItem(playlist, from, to, undoable = true) {
  const cue = named("playlists", playlist)?.items[from];
  if (!cue) return;
  let stored;
  try {
    stored = await invoke("playlist_move", { id: playlist, from, to, was: cue });
  } catch (fault) {
    showError(faultText(fault));
    loadLibrary();
    return;
  }
  showError(null);
  storePlaylist(stored, (at) => (at === from ? to : from < at && at <= to ? at - 1 : to <= at && at < from ? at + 1 : at));
  if (undoable) {
    const key = cueKey(cue);
    const back = async () => cueKey(named("playlists", playlist)?.items[to]) === key && moveItem(playlist, to, from, false);
    offerPlUndo(`Moved ${cueLabel(cue)} ${to < from ? "up" : "down"}. ⌘Z moves it back.`, back, `Moved ${cueLabel(cue)} back`);
  }
  return true;
}

// A playlist add, replace, move or removal, a group's transition or a turn of what's on screen can be taken back only while
// its toast shows, and only until something goes live. `back` says whether it put things back, and a toast
// then names what it reversed. Only this and dropPlUndo set app.plUndo (scripts/check/repo_rules.py), so
// every undo ends with its toast; `ms` is how long its toast stays. Z is Put back's alone (see putBack).
function offerPlUndo(text, back, undone, { ms } = {}) {
  const run = async () => {
    app.plUndo = null;
    if (await back()) toast(undone);
  };
  app.plUndo = run;
  toast(text, run, () => {
    if (app.plUndo === run) app.plUndo = null;
  }, "Undo", ms);
}

function dropPlUndo() {
  if (app.plUndo && app.toastUndo === app.plUndo) hideToast();
  app.plUndo = null;
}

function undoMove() {
  const back = app.plUndo;
  hideToast();
  back?.();
}

// Folders come first, by name, each a heading that folds its playlists away; the playlists in
// none follow. A search opens every folder, so nothing it finds stays hidden.
function playlistShelf(list, find) {
  const folders = new Map();
  for (const playlist of list) if (playlist.folder) folders.set(playlist.folder, [...(folders.get(playlist.folder) ?? []), playlist]);
  const filed = [...folders.keys()].sort((a, b) => a.localeCompare(b)).flatMap((name) => {
    const inside = folders.get(name).flatMap((playlist) => playlistRows(playlist, find, !!find && matches(name)));
    if (!inside.length && find) return [];
    const open = !!find || !app.folded.has(name);
    const count = folders.get(name).length;
    const head = el("button", { className: "fold", type: "button", "aria-expanded": String(open) },
      el("span", { className: "chev", "aria-hidden": "true" }),
      el("span", { className: "grow" }, name),
      el("span", { className: "n" }, `${count} playlist${count === 1 ? "" : "s"}`));
    head.dataset.folder = name;
    head.addEventListener("click", () => foldFolder(name));
    const body = el("div", { className: "fold-body" }, ...(open ? inside : []));
    body.dataset.folder = name;
    return [head, body];
  });
  const loose = list.filter((playlist) => !playlist.folder).flatMap((playlist) => playlistRows(playlist, find, false));
  return [...filed, ...loose, ...(folders.size ? [el("div", { className: "unfold" }, "Drop here to take it out of its folder")] : [])];
}

function storedNames(saved) {
  try {
    const names = JSON.parse(saved ?? "[]");
    return Array.isArray(names) ? names.filter((name) => typeof name === "string") : [];
  } catch {
    return [];
  }
}

function foldFolder(name) {
  if (app.folded.has(name)) app.folded.delete(name);
  else app.folded.add(name);
  localStorage.setItem("folded", JSON.stringify([...app.folded]));
  app.drawn.shelf = null;
  renderShelf();
}

function endPlaylistDrag() {
  app.dragging = null;
  app.draggingItem = null;
  app.draggingMedia = null;
  app.draggingCue = null;
  $("#shelf").classList.remove("dragging");
  for (const over of document.querySelectorAll("#shelf .is-over, #plDockRows .is-over")) over.classList.remove("is-over");
  markDrop(null);
}

// A playlist dropped on a folder, or among a folder's playlists, goes in that folder; dropped
// among the playlists in none, it comes out of the one it was in.
function dropTarget(event) {
  const into = event.target.closest?.("[data-folder]");
  if (into) return { folder: into.dataset.folder, over: into.classList.contains("fold") ? into : into.previousElementSibling };
  return { folder: null, over: event.target.closest?.(".unfold") ?? null };
}

async function fileDropped(event) {
  const id = app.dragging;
  if (!id || app.shelf !== "playlists") return;
  event.preventDefault();
  endPlaylistDrag();
  const playlist = named("playlists", id);
  const folder = dropTarget(event).folder;
  if (!playlist || (playlist.folder ?? null) === folder) return;
  let stored;
  try {
    stored = await invoke("playlist_folder", { id, folder });
  } catch (fault) {
    showError(faultText(fault));
    return;
  }
  showError(null);
  if (folder) app.folded.delete(folder);
  storePlaylist(stored);
  toast(folder ? `Moved ${stored.name} into ${folder}` : `Took ${stored.name} out of ${playlist.folder}`);
}

function renderShelf() {
  renderDock();
  const find = $("#find").value.trim();
  findSongs(find);
  renderBin();
  $("#wordsBtn").setAttribute("aria-pressed", String(app.pick.kind === "words"));
  // What's picked and what's live only re-mark the rows, so a library of thousands isn't drawn
  // again on every click and every slide.
  const drawn = JSON.stringify([app.loaded, app.link === "up", app.shelf, find, app.shelf === "audio" && app.audio?.playing?.media, [...(app.macroNames ?? [])]]);
  if (app.drawn.shelf === drawn) {
    markShelf();
    return renderAudioBar();
  }
  app.drawn.shelf = drawn;
  for (const button of document.querySelectorAll("#shelves [data-shelf]")) button.setAttribute("aria-pressed", String(button.dataset.shelf === app.shelf));
  $("#newSongBtn").hidden = app.shelf !== "songs";
  $("#dupesBtn").hidden = app.shelf !== "songs";
  $("#newPlBtn").hidden = app.shelf !== "playlists";
  $("#newBinBtn").hidden = app.shelf !== "media";
  $("#importSndBtn").hidden = app.shelf !== "audio";
  $("#newSvcBtn").hidden = app.shelf !== "playlists" || !shelfList("playlists").length;
  if (app.shelf === "themes") {
    $("#shelf").replaceChildren(themeShelf());
    return;
  }
  const shelf = app.library[app.shelf === "audio" ? "media" : app.shelf];
  const list = app.shelf === "audio" ? shelf?.list?.filter((item) => item.kind === "audio")
    : app.shelf === "media" ? shelf?.list?.filter((item) => item.kind !== "audio") : shelf?.list;
  let rows;
  if (!shelf) rows = [emptyState(app.link === "up" ? "Loading" : "Not connected", app.link === "up" ? "" : "The library appears once the engine answers.")];
  else if (shelf.fault) rows = [emptyState("Can't read the library", faultText(shelf.fault))];
  else if (!list.length) rows = app.shelf === "songs" && proFolder() ? proOffer(proFolder())
    : [...(app.shelf === "media" ? mediaBin(inputRows()) : []), emptyState(...SHELF_EMPTY[app.shelf]), ...(app.shelf === "playlists" && firstRun() ? [sampleOffer()] : [])];
  else if (app.shelf === "playlists") rows = playlistShelf(list, find);
  else if (app.shelf === "songs") {
    const found = find && app.found?.words === find ? app.found.hits : null;
    rows = found ? found.map((hit) => renamer("songs", hit.song) ?? dragsToDock(foundRow(hit), { kind: "song", song: hit.song })) : list.filter((song) => matches(song.title, song.ccli, song.author))
      .map((song) => renamer("songs", song.id) ?? dragsToDock(cueRow({ kind: "song", song: song.id }, song.ccli ? `CCLI ${song.ccli}` : ""), { kind: "song", song: song.id }));
  } else if (app.shelf === "media") {
    rows = mediaShelf(list.filter((item) => matches(item.name, item.folder)), find);
  } else if (app.shelf === "audio") {
    const tracks = list.filter((item) => matches(item.name)).map(trackRow);
    rows = tracks.length ? [audioBar(), el("div", { className: "tracks" }, ...tracks)] : [];
  } else {
    rows = list.filter((bible) => matches(bible.name, bible.id)).map((bible) => row(`bible|${bible.id}`, bible.name, bible.license, {
      current: () => app.pick.kind === "bible" && app.pick.bible === bible.id,
      live: () => liveCue()?.cue.kind === "scripture" && liveCue().cue.bible === bible.id,
      onPick: () => pickBible(bible.id),
    }));
    if (find && !rows.length) rows = list.map((bible) => row(`find|${bible.id}`, find, `Open in ${bible.name}`, { current: () => false, live: () => false, onPick: () => findPassage(bible.id, find) }));
  }
  if (list?.length && !rows.length) rows = [emptyState("Nothing matches", `Nothing on this shelf has \u201c${find}\u201d in it.`)];
  $("#shelf").replaceChildren(...rows);
  renderAudioBar();
}

function audioOrder() {
  return shelfList("media").filter((item) => item.kind === "audio").map((item) => item.id);
}

// A track plays and the bin plays on through from it, round to the top, as walk-in music runs.
function playFrom(id) {
  const order = audioOrder();
  const at = Math.max(0, order.indexOf(id));
  soundCommand("audio_play", { play: { media: [...order.slice(at), ...order.slice(0, at)], repeat: true, shuffle: app.shuffle } });
}

function playSound(media) {
  soundCommand("audio_play", { play: { media: [media], repeat: true, crossfade_ms: 0 } });
}

// A sound plays the same way wherever it sits: a click only picks it, and its play button, or Return on the row,
// plays it, so a stray click never cuts into the music that's on. The button stops it while it plays. The row and
// its play button are sibling buttons in one pair, so each takes focus and is announced on its own.
function soundRow(button, media, play) {
  button.dataset.sound = media;
  const glyph = el("button", { className: "rowplay", type: "button" });
  glyph.addEventListener("click", () => {
    if (app.link !== "up" || app.audio === undefined) return;
    if (soundOn(media)) fadeSound();
    else play();
  });
  button.playButton = glyph;
  button.pair = el("div", { className: "soundrow" }, button, glyph);
  button.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    event.preventDefault();
    if (app.link === "up" && app.audio !== undefined && !soundOn(media)) play();
  });
  markSound(button);
}

function soundOn(media) {
  return app.audio?.playing?.media === media && !app.audio.fading_out;
}

function markSound(button) {
  const on = soundOn(button.dataset.sound);
  button.classList.toggle("is-playing", on);
  button.pair.classList.toggle("is-playing", on);
  const glyph = button.playButton;
  const label = on ? "Stop" : "Play";
  if (glyph.ariaLabel === label) return;
  glyph.ariaLabel = label;
  glyph.title = on ? "Fade it out" : "Play it (Return)";
  glyph.textContent = on ? "■︎" : "▶︎";
}

function markSounds() {
  for (const button of document.querySelectorAll("#shelf [data-sound], #binTiles [data-sound]")) markSound(button);
}

// A row as it goes into a list: a sound's row with its play button beside it, any other row alone.
function placed(button) {
  return button.pair ?? button;
}

function trackRow(item) {
  const input = renamer("media", item.id);
  if (input) return input;
  const button = el("button", { className: "item track", type: "button", "aria-current": String(app.track === item.id), title: item.name },
    el("span", { className: "t" }, item.name),
    el("span", { className: "m" }, item.duration_ms == null ? "" : clockText(Math.round(item.duration_ms / 1000))));
  button.dataset.media = item.id;
  // A picked track opens as the cue too, so the header's Add to playlist adds it, not the cue open before.
  const pick = () => {
    app.track = item.id;
    for (const row of $$("#shelf .track")) row.setAttribute("aria-current", String(row.dataset.media === item.id));
    renderAudioBar();
    const cue = { kind: "media", media: item.id };
    app.pick = { kind: "cue", cue, from: null, at: null };
    loadSlides(cue);
  };
  button.addEventListener("click", pick);
  soundRow(button, item.id, () => { pick(); playFrom(item.id); });
  button.addEventListener("contextmenu", (event) => {
    event.preventDefault();
    const items = mediaItems(item.id);
    if (items.length) openMenu(menuAt(event, button), items);
  });
  return placed(button);
}

function pickedTrack() {
  return named("media", app.track) ? app.track : null;
}

function audioBar() {
  const play = el("button", { className: "btn primary", type: "button", id: "audioPlay" }, "Play");
  const fade = el("button", { className: "btn", type: "button", id: "audioFade" }, "Fade out");
  const add = el("button", { className: "btn", type: "button", id: "audioAdd" }, "Add to playlist");
  const shuffle = el("button", { className: "btn", type: "button", id: "audioShuffle", title: "From the next Play, the tracks after the first play in a random order" }, el("span", { className: "lamp", ariaHidden: "true" }), "Shuffle");
  shuffle.addEventListener("click", () => {
    app.shuffle = !app.shuffle;
    localStorage.setItem("shuffle", String(app.shuffle));
    renderAudioBar();
  });
  // Play goes on with a held track unless another has been picked since, which then plays instead.
  play.addEventListener("click", () => {
    const audio = app.audio;
    const held = audio?.playing;
    const picked = pickedTrack();
    if (held && (!audio.paused || !picked || picked === held.media)) soundCommand("audio_pause", { pause: { paused: !audio.paused } });
    else if (audioOrder().length) playFrom(picked ?? audioOrder()[0]);
  });
  fade.addEventListener("click", fadeSound);
  add.addEventListener("click", () => { if (pickedTrack()) openPlaylistSheet({ kind: "media", media: pickedTrack() }); });
  return el("div", { className: "audiobar", id: "audioBar" },
    el("span", { className: "now", id: "audioNow" }), el("span", { className: "left", id: "audioLeft" }),
    el("div", { className: "prog" }, el("i", { id: "audioProg" })), el("div", { className: "ctl" }, play, shuffle, fade, add));
}

function renderAudioBar() {
  if (!$("#audioBar")) return;
  const up = app.link === "up";
  const audio = app.audio;
  const playing = audio?.playing;
  const item = playing ? named("media", playing.media) : null;
  put($("#audioPlay"), playing && !audio.paused ? "Pause" : "Play");
  $("#audioPlay").disabled = !up || audio === undefined || !!audio?.fading_out;
  $("#audioFade").disabled = !up || !playing || !!audio.fading_out;
  $("#audioAdd").disabled = !up || !pickedTrack() || locked();
  $("#audioShuffle").setAttribute("aria-pressed", String(app.shuffle));
  const state = !playing ? "" : audio.fading_out ? " \u00b7 Fading out" : audio.paused ? " \u00b7 Paused" : "";
  const now = !playing ? "Not playing"
    : `${item?.name ?? playing.media}${audio.media.length > 1 ? ` \u00b7 ${playing.index + 1} of ${audio.media.length}` : ""}${state}`;
  put($("#audioNow"), now);
  $("#audioNow").title = now;
  const left = playing && item?.duration_ms != null ? Math.max(0, Math.ceil((item.duration_ms - playing.position_ms) / 1000)) : null;
  put($("#audioLeft"), left === null ? "" : `\u2212${clockText(left)}`);
  const done = playing && item?.duration_ms ? Math.min(1, playing.position_ms / item.duration_ms) : 0;
  $("#audioProg").style.width = `${(done * 100).toFixed(1)}%`;
  $("#audioBar").classList.toggle("is-paused", !!audio?.paused);
}

// What plays under the slides, video and music, with how far each has got and how long is left,
// so the operator sees when the walk-in ends without leaving the Live column.
function nowPlaying() {
  const rows = [];
  const live = liveCue();
  if (live?.slide.kind === "video" && app.video) {
    const item = named("media", live.cue.media);
    const length = item?.end_ms ?? item?.duration_ms;
    // A video that has run out stops a frame or so short of its length and holds there.
    const ended = !app.video.playing && length != null && length - app.video.position_ms < 250;
    const state = app.video.looping ? "Looping" : ended ? "Ended" : app.video.playing ? "" : "Paused";
    rows.push({ kind: "video", name: item?.name ?? live.cue.media, state, at: ended ? length : app.video.position_ms, length, held: !app.video.playing });
  }
  const playing = app.audio?.playing;
  if (playing) {
    const item = named("media", playing.media);
    const state = app.audio.fading_out ? "Fading out" : app.audio.paused ? "Paused" : "";
    rows.push({ kind: "audio", name: item?.name ?? playing.media, state, at: playing.position_ms, length: item?.duration_ms, held: !!app.audio.paused });
  }
  return rows;
}

function renderNowPlaying() {
  const rows = nowPlaying();
  const box = $("#nowPlaying");
  box.hidden = rows.length === 0;
  fill(box, JSON.stringify(rows.map((row) => [row.kind, row.name])), () => rows.map((row) =>
    el("div", { className: "np", "data-kind": row.kind },
      el("span", { className: "k" }, row.kind === "video" ? "Video" : "Audio"),
      el("span", { className: "n" }), el("span", { className: "left" }),
      el("div", { className: "prog" }, el("i")))));
  rows.forEach((row, i) => {
    const line = box.children[i];
    const left = row.length != null ? Math.max(0, Math.ceil((row.length - row.at) / 1000)) : null;
    const name = row.state ? `${row.name} \u00b7 ${row.state}` : row.name;
    put(line.querySelector(".n"), name);
    line.querySelector(".n").title = name;
    put(line.querySelector(".left"), left === null ? "" : `\u2212${clockText(left)}`);
    line.querySelector(".prog i").style.width = `${row.length ? Math.min(100, (row.at / row.length) * 100).toFixed(1) : 0}%`;
    line.classList.toggle("is-held", row.held);
  });
  renderOnAir();
}

// Every layer up besides the slide, one chip each, so a message or lower third left up is seen
// without scrolling; each chip's × takes its layer down. A running timer has no ×: it opens Timers.
function onAirChips() {
  const chips = [];
  if (app.message) chips.push({ kind: "message", k: "Message", n: app.message.text, x: "Clear the message (F6)", run: () => send({ area: "live", type: "clear_message" }) });
  if (app.lowerThird) chips.push({ kind: "lower", k: "Lower third", n: [app.lowerThird.name, app.lowerThird.second].filter(Boolean).join(", "), x: "Clear the lower third (F8)", run: clearLower });
  const props = app.upProps.map((prop) => named("media", prop.media)?.name ?? prop.media);
  if (props.length) chips.push({ kind: "props", k: props.length > 1 ? "Props" : "Prop", n: props.join(", "), x: "Clear the props (F4)", run: () => send({ area: "live", type: "clear_prop" }) });
  for (const timer of app.timers.filter((t) => t.running)) chips.push({ kind: `timer ${timer.timer}`, k: "Timer", n: timer.name, timer });
  const playing = app.audio?.playing;
  if (playing && !app.audio.fading_out) chips.push({ kind: "sound", k: app.audio.paused ? "Paused" : "Playing", n: named("media", playing.media)?.name ?? playing.media, x: "Fade the sound out (F5)", run: fadeSound });
  if (logoLive()) chips.push({ kind: "logo", k: "Logo", n: "", x: "Take the logo off (F12)", run: toggleLogo });
  return chips;
}

// The timers and the live slide, which the logo is, are said where they are drawn.
const SAID_LAYERS = { message: "Message", lower: "Lower third", props: "Props", sound: "Sound" };

function renderOnAir() {
  const chips = onAirChips();
  for (const [kind, name] of Object.entries(app.live === null ? {} : SAID_LAYERS)) {
    const up = chips.find((chip) => chip.kind === kind);
    const text = up ? `${up.k}: ${up.n}` : `${name} off`;
    announce(`layer ${kind}`, text, false, up && kind === "message" ? shownAs(app.message) : text);
  }
  const strip = $("#onAirStrip");
  fill(strip, JSON.stringify([chips.map((chip) => [chip.kind, chip.k]), !!describeLive(app.live)]), () => (chips.length
    ? chips.map((chip) => {
      const box = el("span", { className: "onchip", "data-chip": chip.kind },
        el("span", { className: "k" }, chip.k), el("span", { className: "n" }));
      if (chip.timer) {
        box.append(el("span", { className: "clock" }));
        box.addEventListener("click", openTimers);
      }
      if (chip.run) {
        const x = el("button", { className: "x", type: "button", title: chip.x, "aria-label": chip.x }, "\u00d7");
        x.addEventListener("click", chip.run);
        box.append(x);
      }
      return box;
    })
    : [el("span", { className: "none" }, describeLive(app.live) ? "Only the slide is up" : "Nothing on air")]));
  chips.forEach((chip, i) => {
    const box = strip.children[i];
    put(box.querySelector(".n"), chip.n);
    box.title = chip.n ? `${chip.k}: ${chip.n}` : chip.k;
    if (chip.timer) putClock(box.querySelector(".clock"), chip.timer);
    const x = box.querySelector(".x");
    if (x) x.disabled = app.link !== "up" || app.sending;
  });
}

function renderPick() {
  renderOpNote();
  renderPlayer();
  renderSoundCue();
  renderTrack();
  drawPick();
  syncItemOpts();
}

// The song's notes for whoever runs it, such as "Slower this week", above its slides each time
// it's picked, as ProPresenter shows its operator notes.
function renderOpNote() {
  const words = app.pick.kind === "cue" && app.pick.cue?.kind === "song" && app.slides?.song?.id === app.pick.cue.song ? app.slides.song.notes ?? "" : "";
  $("#opNote").hidden = !words;
  put($("#opNoteText"), words);
}

// Next and Back only move the live and next marks and lock the cards while they send, so those are
// set on the cards in place: rebuilding the slides on every press grew the web view by about 300 MB
// an hour of a service.
function drawPick() {
  const key = JSON.stringify([app.loaded, app.link === "up", app.picked, app.pick.kind, app.pick.bible, app.pick.playlist, cueKey(app.pick.cue), app.pick.from, app.pick.at, app.logo, app.props.join("|"), $("#ref").value.trim() !== "", faultText(app.refFault)]);
  if (app.drawn.pick !== key) {
    app.drawn.pick = key;
    buildPick();
  }
  markPick();
}

// Which card is live and which is next, in the picked item or across the run sheet, and the cards
// locked while the engine isn't there or a command is on its way.
function markPick() {
  if (app.pick.kind !== "cue" && app.pick.kind !== "bible" && app.pick.kind !== "sheet") return;
  const live = liveCue();
  const locked = app.link !== "up" || app.sending;
  const sheet = app.pick.kind === "sheet";
  const aimed = sheet ? -1 : aimedSlide();
  for (const card of $("#cueSlides").querySelectorAll(".card")) {
    const i = Number(card.dataset.index);
    const at = sheet ? Number(card.dataset.at) : null;
    const item = sheet ? app.sheet?.[at] : { cue: app.pick.cue, off: app.slides?.off };
    const here = !!live && !!item?.cue && slidesKey(live.cue) === slidesKey(item.cue)
      && (!sheet || !app.liveFrom || (app.liveFrom.playlist === app.pick.playlist && app.liveFrom.at === at));
    const up = here && i === live.index;
    card.classList.toggle("is-live", up);
    if (up) card.setAttribute("aria-current", "true");
    else card.removeAttribute("aria-current");
    card.classList.toggle("is-next", aimed >= 0 ? i === aimed : here && i !== live.index && i === nextOn(item.off ?? [], live.index));
    card.disabled = locked;
  }
  for (const jump of $("#cueArr").querySelectorAll(".jump")) jump.disabled = jump.dataset.none === "1";
  // Only the chip jumped to shows its play glyph, so a long arrangement stays on one line.
  for (const go of $("#cueArr").querySelectorAll(".go")) {
    go.disabled = locked || go.dataset.none === "1";
    go.hidden = Number(go.dataset.first) !== aimed;
  }
}

function buildPick() {
  if (app.quick && (app.pick.kind !== "cue" || cueKey(app.quick.cue) !== cueKey(app.pick.cue))) closeQuick();
  const words = app.pick.kind === "words";
  $("#wordsPane").hidden = !words;
  $("#cuePane").hidden = words;
  if (words) return;
  $("#sheetBtn").hidden = !app.pick.from;
  if (app.pick.kind === "sheet") return renderSheet();
  const bible = app.pick.kind === "bible";
  const cue = app.pick.cue;
  $("#refField").hidden = $("#perField").hidden = !bible;
  $("#cueTitle").textContent = $("#cueTitle").title = bible ? (named("bibles", app.pick.bible)?.name ?? app.pick.bible) : cueLabel(cue);
  $("#cueTitle").draggable = bible && !!cue;
  if (bible && cue) $("#cueTitle").title = "Drag into the playlist";
  const list = app.slides?.list;
  const header = cue?.kind === "header";
  $("#cueMeta").textContent = header ? "Header" : bible && cue ? `${cueLabel(cue)} · ${list ? `${list.length} slide${list.length === 1 ? "" : "s"}` : "loading"}` : list ? (pickedVideo() ? "Video" : pickedSound() ? "Audio" : `${list.length} slide${list.length === 1 ? "" : "s"}`) : "";
  $("#headField").hidden = !header;
  if (header) {
    if (document.activeElement !== $("#headName")) $("#headName").value = cue.title;
    $("#headColor").value = cue.color ?? "#8a8f98";
    $("#headName").disabled = $("#headColor").disabled = $("#headRemove").disabled = app.link !== "up";
  }
  const up = app.link === "up";
  const groups = slideGroups(app.slides?.song, list, cue);
  const labels = groups ? slideLabels(app.slides.song, cue) : [];
  const fires = groups ? slideFires(app.slides.song, cue) : [];
  const ownMoves = groups ? slideOwnMoves(app.slides.song, cue) : [];
  const off = app.slides?.off ?? [];
  $("#cueArr").hidden = $("#jumpTo").hidden = !groups;
  $("#editBtn").hidden = !app.slides?.song;
  $("#addToBtn").hidden = !cue || header;
  const picture = cue?.kind === "media" && named("media", cue.media)?.kind === "image";
  $("#logoSet").hidden = !picture;
  $("#logoSet").disabled = picture && cue.media === app.logo;
  $("#logoSet").textContent = picture && cue.media === app.logo ? "This is the logo" : "Use as logo";
  $("#propSet").hidden = !picture;
  $("#propCorner").hidden = !picture;
  $("#propMove").hidden = !picture;
  if (picture) moveOptions($("#propMove"), "Prop moves as the screen does", moveOf(propMoves()[cue.media] ?? ""), PROP_MOVES);
  if (picture) $("#propMove").value = propMoves()[cue.media] ?? "";
  const shelved = picture && app.props.includes(cue.media);
  $("#propSet").textContent = shelved ? "Remove from props" : "Add to props";
  $("#propSet").title = shelved ? "Take this picture off the media bin's Props tab" : "Put this picture on the media bin's Props tab, to show above the slides";
  const from = app.pick.from;
  const count = from ? named("playlists", from.playlist)?.items.length ?? 0 : 0;
  $("#plItemCtl").hidden = !from;
  $("#plUp").disabled = !up || !from || from.at === 0;
  $("#plDown").disabled = !up || !from || from.at >= count - 1;
  $("#plRemove").hidden = $("#plTransition").hidden = !from || header;
  $("#plHeadAdd").disabled = !up || !from;
  $("#plRemove").disabled = !up || !from;
  const item = from ? named("playlists", from.playlist)?.items[from.at] : null;
  $("#advSel").hidden = !item || header;
  $("#advSel").value = String(item?.advance_s ?? "");
  $("#plMacro").hidden = !item || header || item.kind === "placeholder";
  macroOptions($("#plMacro"), item?.macro);
  $("#plMacro").disabled = !up;
  const shown = item?.transition;
  moveOptions($("#plTransition"), "Screen's transition", shown);
  $("#plTransition").disabled = !up || !from;
  let next = 0;
  const marked = new Set();
  // A song from the Songs shelf is picked in an arrangement before it goes in a playlist, and
  // Add to playlist takes it in that one.
  const sung = from ? item : cue;
  const arrs = sung?.kind === "song" ? app.slides?.song?.arrangements ?? [] : [];
  $("#arrPick").hidden = !arrs.length;
  $("#plArr").replaceChildren(el("option", { value: "" }, "Song's order"), ...arrs.map((named) => el("option", { value: named.name }, named.name)));
  $("#plArr").value = arrs.some((named) => named.name === sung.arrangement) ? sung.arrangement : "";
  $("#plArr").disabled = !up || (!!from && locked());
  $("#plArr").title = from ? "The song's arrangement this playlist item is sung in" : "The arrangement to show the song in and add it to a playlist in";
  $("#cueArr").replaceChildren(...(groups ? arrangement(app.slides.song, cue) : []).map((id) => {
    const at = next;
    const count = sectionSlides(app.slides.song, id);
    next += count;
    // A group's transition mark and key cap show on its first chip only, both named in its tooltip, so a long
    // arrangement stays on one line.
    const again = marked.has(id);
    const move = again ? null : app.slides.song.sections.find((s) => s.id === id)?.transition;
    marked.add(id);
    return jumpChip(id, nextOn(off, at - 1), at + count, cue, move, again);
  }));
  $("#cueSlides").replaceChildren(...(list ?? []).map((s, i) => {
    const face = slideFace(s);
    const mark = (i === app.pick.at ? " is-found" : "") + (off.includes(i) ? " is-off" : "");
    const chip = groups ? groupChip(groups[i], "grp", "span", app.slides.song.sections) : null;
    const card = el("button", { className: `card${mark}`, type: "button" },
      slideCard(s),
      el("span", { className: "cap" }, el("span", { className: "n" }, String(i + 1)), ...(chip ? [chip] : []), ...(labels[i] ? [el("span", { className: "lbl" }, labels[i])] : []), ...(ownMoves[i] ? [el("span", { className: "mv", title: `Its own transition, in place of every ${sectionLabel(groups[i])} slide's` }, moveText(ownMoves[i]))] : []), ...(fires[i] ? [macroMark(fires[i], "as the slide goes up")] : []), el("span", { className: "tx" }, (face.text ?? "").split("\n")[0])));
    if (chip) for (const part of ["--gc", "--gi"]) card.style.setProperty(part, chip.style.getPropertyValue(part));
    card.dataset.index = String(i);
    if (app.pick.kind === "cue" && quickable(cue)) card.append(editPencil(i));
    offCard(card, off.includes(i));
    card.addEventListener("click", () => off.includes(i) || showSlide(cue, i, app.pick.from));
    card.addEventListener("contextmenu", (event) => {
      event.preventDefault();
      const at = menuAt(event, card);
      const own = slideEditable(cue) && groups ? [
        { label: off.includes(i) ? "Enable slide" : "Disable slide", run: () => switchSlide(cue, i) },
        { label: `Transition for every ${sectionLabel(groups[i])} slide…`, run: () => cueGroupMenu(at, cue, groups[i]) },
      ] : [];
      targetMenu(at, slideTargets(cue, groups?.[i]), [...cueItems(cue, i, app.pick.from), ...own]);
    });
    return card;
  }));
  $("#cueSlides .card.is-found")?.scrollIntoView({ block: "nearest" });
  let empty = null;
  if (bible && !cue) empty = !$("#ref").value.trim() ? ["Type a reference", "Like John 3:16-18, jn 3 16 or Ps 23."] : refEmpty(app.refFault);
  else if (cueWarning(cue)) empty = [cueWarning(cue).head, cueWarning(cue).why];
  else if (app.slides?.fault) empty = ["Can't open it", faultText(app.slides.fault)];
  else if (list && !list.length && !pickedSound() && !header) empty = ["No slides", "There's nothing in it to show."];
  else if (!list) empty = ["Opening", ""];
  $("#cueEmpty").hidden = !empty;
  $("#relinkBtn").hidden = !cueWarning(cue)?.relink;
  $("#relinkBtn").disabled = !up;
  $("#relinkAllBtn").hidden = $("#relinkBtn").hidden;
  $("#relinkAllBtn").disabled = !up;
  const fillable = cue?.kind === "placeholder" && Boolean(app.pick.from);
  if (!fillable) $("#fillPick").hidden = true;
  $("#fillBtn").hidden = !fillable || !$("#fillPick").hidden;
  $("#fillBtn").disabled = !up || locked();
  if (empty) { $("#cueEmptyHead").textContent = empty[0]; $("#cueEmptyWhy").textContent = empty[1]; }
}

// The library's songs, presentations, pictures and layouts that could fill a placeholder, those whose names come
// closest to its title first, so an imported Sermon.pptx leads for a Sermon placeholder.
function fillChoices(title, find) {
  const plain = (name) => name.toLowerCase().replace(/\.[a-z0-9]{2,4}$/, "").replace(/[^\p{L}\p{N}]+/gu, " ").trim();
  const want = plain(title);
  const words = new Set(want.split(" ").filter(Boolean));
  const near = (name) => {
    const n = plain(name);
    if (n === want) return 3;
    if (n && want && (n.includes(want) || want.includes(n))) return 2;
    return n.split(" ").some((w) => words.has(w)) ? 1 : 0;
  };
  const looking = plain(find);
  return [
    ...shelfList("songs").map((s) => ({ name: s.title, kind: "Song", cue: { kind: "song", song: s.id } })),
    ...shelfList("media").map((m) => ({ name: m.name, kind: m.kind === "audio" ? "Audio" : "Media", cue: { kind: "media", media: m.id } })),
    ...(lay.stored?.list ?? []).map((l) => ({ name: l.name, kind: "Layout", cue: { kind: "layout", layout: l.id } })),
  ]
    .filter((choice) => !looking || plain(choice.name).includes(looking))
    .map((choice) => ({ ...choice, near: near(choice.name) }))
    .sort((a, b) => b.near - a.near || a.name.localeCompare(b.name))
    .slice(0, 8);
}

function renderFill() {
  const cue = app.pick.cue;
  if (cue?.kind !== "placeholder") return;
  const choices = fillChoices(cue.title, $("#fillFind").value);
  $("#fillList").replaceChildren(...(choices.length
    ? choices.map((choice) => {
      const button = el("button", { className: "btn sm", type: "button", role: "listitem", disabled: app.link !== "up" }, `${choice.name} · ${choice.kind}`);
      button.addEventListener("click", () => fillPlaceholder(choice.cue));
      return button;
    })
    : [el("span", { className: "small" }, "Nothing in the library has that name")]));
}

// The playlist item becomes the chosen song, presentation, picture or layout where the placeholder stood.
async function fillPlaceholder(cue) {
  const from = app.pick.from;
  const title = app.pick.cue?.title;
  if (!from || locked()) return;
  await changeItem(() => cue, from);
  if (cueKey(app.pick.cue) !== cueKey(cue)) return;
  $("#fillPick").hidden = true;
  pickCue(cue, from);
  toast(`Filled ${title} with ${cueLabel(cue)}`);
}

// Answers for a cue the operator has since moved on from are dropped.
async function loadSlides(cue) {
  const ticket = ++app.slidesTicket;
  app.liveSlidesFor = "";
  app.slides = null;
  app.picked += 1;
  renderPick();
  if (!cue) return;
  const slides = await readSlides(cue);
  if (ticket !== app.slidesTicket) return;
  app.slides = slides;
  app.picked += 1;
  renderPick();
}

async function readSlides(cue) {
  // A sound has no picture, so the engine has no slides to give for it.
  if (pickedSound() || cue.kind === "header") return { list: [] };
  try {
    // The song only labels the slides by group, so a song that can't be read still opens.
    const [list, song] = await Promise.all([
      invoke("slides", { cue }),
      cue.kind === "song" ? invoke("song", { id: cue.song }).catch(() => null) : null,
    ]);
    return { list: list.slides, off: list.off ?? [], song };
  } catch (fault) {
    return { fault };
  }
}

// Another person, the phone or an assistant can change what's open, so its cards are read again with the library.
async function freshSlides() {
  const { pick, slidesTicket: ticket } = app;
  const [part, was] = pick.kind === "sheet" ? ["sheet", app.sheet] : ["slides", pick.kind === "cue" ? app.slides : null];
  const busy = () => app.mode === "edit" || app.quick;
  if (!was || busy()) return;
  // What had slides and can't be read now keeps those it had; a sound or a placeholder in a sheet never has any.
  const known = (one, old) => (one.fault && !old.fault ? old : one);
  const now = part === "sheet"
    ? (await readSheet(was.map((item) => item.cue))).map((one, i) => known(one, was[i]))
    : known(await readSlides(pick.cue), was);
  if (ticket !== app.slidesTicket || app.pick !== pick || busy() || JSON.stringify(now) === JSON.stringify(was)) return;
  if (part === "slides" && cueKey(liveCue()?.cue) === cueKey(pick.cue)) noteLive(was.list);
  app[part] = now;
  app.liveSlidesFor = "";
  app.picked += 1;
  renderPick();
}

// A sound cued from a playlist plays at once, as a playlist's audio cue does in ProPresenter.
function pickCue(cue, from = null, at = null, plays = false) {
  app.pick = { kind: "cue", cue, from, at };
  if (from) {
    app.held = from;
    playlistOpened(from.playlist);
    dockOn(from.playlist);
  }
  if (pickedSound() && plays && app.link === "up") playSound(cue.media);
  else if (pickedSound()) soundCommand("audio_status");
  warnPlaylist(from?.playlist ?? null);
  renderShelf();
  return loadSlides(cue);
}

// Opening a playlist with missing media says so once, before the service reaches the gap.
function warnPlaylist(id) {
  const playlist = id ? named("playlists", id) : null;
  const count = playlist ? playlistWarnings(playlist) : 0;
  if (!count) {
    if (app.warnedPlaylist === id) app.warnedPlaylist = null;
    return;
  }
  if (app.warnedPlaylist === id) return;
  app.warnedPlaylist = id;
  const relinks = playlist.items.every((cue) => !cueWarning(cue) || cueWarning(cue).relink);
  toast(relinks
    ? `${playlist.name} has ${count} item${count === 1 ? "" : "s"} whose file is missing. ${count === 1 ? "Open it to relink it." : "Open one to find them all in a folder."}`
    : `${playlist.name} has ${count} item${count === 1 ? "" : "s"} that can't be shown yet. Open ${count === 1 ? "it" : "each"} to see what it needs.`);
}

// The run sheet: every item's slides in a playlist in one scroll, each under its item's name, so the
// whole service can be run from one place.
function pickSheet(playlist) {
  app.pick = { kind: "sheet", playlist };
  app.sheet = null;
  app.sheetFor = null;
  renderShelf();
  renderPick();
}

// Answers for a playlist the operator has since moved on from, or one that has changed, are dropped.
async function loadSheet(items) {
  const ticket = ++app.slidesTicket;
  const sheet = await readSheet(items);
  if (ticket !== app.slidesTicket) return;
  app.sheet = sheet;
  app.picked += 1;
  renderPick();
}

function readSheet(items) {
  return Promise.all(items.map((cue) => cue.kind === "header" ? { cue, list: [] } : invoke("slides", { cue })
    .then((answer) => ({ cue, list: answer.slides, off: answer.off ?? [] }), (fault) => ({ cue, fault }))));
}

function renderSheet() {
  const playlist = named("playlists", app.pick.playlist);
  const items = playlist?.items ?? [];
  const keys = JSON.stringify(items.map(cueKey));
  if (playlist && app.sheetFor !== keys) {
    app.sheetFor = keys;
    app.sheet = null;
    loadSheet(items);
  }
  for (const id of ["#headField", "#refField", "#perField", "#cueArr", "#arrPick", "#editBtn", "#addToBtn", "#logoSet", "#propSet", "#propCorner", "#propMove", "#plItemCtl", "#relinkBtn", "#fillBtn", "#fillPick"]) $(id).hidden = true;
  const sheet = app.sheet;
  const slides = sheet?.reduce((n, item) => n + (item.list?.length ?? 0), 0) ?? 0;
  $("#cueTitle").textContent = $("#cueTitle").title = playlist?.name ?? "Playlist";
  $("#cueMeta").textContent = sheet ? `Run sheet · ${items.length} item${items.length === 1 ? "" : "s"} · ${slides} slide${slides === 1 ? "" : "s"}` : "Run sheet";
  $("#cueSlides").replaceChildren(...(sheet ?? []).flatMap(({ cue, list, off, fault }, at) => {
    const header = cue.kind === "header";
    const head = el("button", { className: `sheethead${header ? " plhead" : ""}`, type: "button", title: "Open this item on its own" },
      el("span", { className: "t" }, cueLabel(cue)),
      el("span", { className: "m" }, header ? "" : fault ? (cue.kind === "media" && cueWarning(cue)?.head) || faultText(fault) : `${list.length} slide${list.length === 1 ? "" : "s"}`));
    if (header && cue.color) head.style.setProperty("--hc", cue.color);
    head.dataset.at = String(at);
    head.addEventListener("click", () => pickCue(cue, { playlist: playlist.id, at }));
    sheetMenu(head, cue, 0, { playlist: playlist.id, at });
    return [head, ...(list ?? []).map((s, i) => {
      const face = slideFace(s);
      const card = el("button", { className: `card${off?.includes(i) ? " is-off" : ""}`, type: "button" },
        slideCard(s),
        el("span", { className: "cap" }, el("span", { className: "n" }, String(i + 1)), el("span", { className: "tx" }, (face.text ?? "").split("\n")[0])));
      card.dataset.at = String(at);
      card.dataset.index = String(i);
      offCard(card, off?.includes(i));
      card.addEventListener("click", () => off?.includes(i) || showSlide(cue, i, { playlist: playlist.id, at }));
      sheetMenu(card, cue, i, { playlist: playlist.id, at });
      return card;
    })];
  }));
  const empty = !playlist ? ["Not found", "This playlist isn't in the library any more."]
    : !items.length ? ["Nothing in it yet", "Add songs, passages or media to it from their own pages."]
    : !sheet ? ["Opening", ""] : null;
  $("#cueEmpty").hidden = !empty;
  if (empty) { $("#cueEmptyHead").textContent = empty[0]; $("#cueEmptyWhy").textContent = empty[1]; }
}

function sheetMenu(button, cue, at, from) {
  button.addEventListener("contextmenu", (event) => {
    event.preventDefault();
    const items = cueItems(cue, at, from);
    if (items.length) openMenu(menuAt(event, button), items);
  });
}

// The translation picked last, on this Mac or in the engine's settings, else the King James as the best known.
function defaultBible() {
  const held = shelfList("bibles").map((bible) => bible.id);
  return [app.lastBible, app.settings?.bible, "kjv"].find((id) => held.includes(id)) ?? held[0];
}

function pickBible(bible) {
  // Going from one translation to another keeps the typed passage and opens it in the new one.
  if (app.pick.kind !== "bible") $("#ref").value = "";
  app.pick = { kind: "bible", bible, cue: null };
  if (bible !== defaultBible()) {
    app.lastBible = bible;
    if (app.settings) saveSettings({ bible }).catch((fault) => console.warn("The translation wasn't kept", fault));
  }
  fillSecond();
  app.refTicket += 1;
  app.refFault = null;
  showHits(null);
  renderShelf();
  if ($("#ref").value.trim()) pickPassage();
  else loadSlides(null);
  $("#ref").focus();
}

// A reference typed into the Bible shelf's search box opens in the translation picked.
function findPassage(bible, reference) {
  $("#find").value = "";
  app.pick = { kind: "bible", bible, cue: null };
  $("#ref").value = reference;
  pickBible(bible);
}

// Enter in the Bible shelf's search box: a translation's name opens that translation, and anything else is a
// reference opened in the last translation picked, so "John 3:16" then Enter shows its slides.
function openTyped() {
  const find = $("#find").value.trim();
  const bibles = shelfList("bibles");
  const named = bibles.find((bible) => folded(bible.name).includes(folded(find)) || folded(bible.id) === folded(find));
  if (named) return pickBible(named.id);
  const bible = defaultBible();
  if (bible) findPassage(bible, find);
}

function pickWords() {
  app.pick = { kind: "words" };
  app.slidesTicket += 1;
  renderShelf();
  renderPick();
}

// Read apart from the library: listing the Mac's cameras asks FFmpeg, too slow to hold up every shelf.
async function loadInputs() {
  const read = await invoke("inputs").catch((fault) => ({ fault }));
  app.inputs = read.inputs ?? app.inputs;
  app.inputsFault = read.fault;
  app.loaded += 1;
  renderShelf();
}

function usesInputs() {
  return shelfList("playlists").some((playlist) => playlist.items.some((cue) => cue.kind === "input"));
}

// Every settings write goes through here. A library read under way while the engine keeps one may hold the
// settings from before it, and drawing those undoes it, such as Per slide going back to Whole passage, so
// loadLibrary drops that read and this reads the library again once the write is answered.
async function saveSettings(change) {
  app.settingsWrites += 1;
  try {
    app.settings = await invoke("settings_change", { change });
    return app.settings;
  } finally {
    app.settingsWrites -= 1;
    app.libraryEdits += 1;
    loadLibrary();
  }
}

function loadLibrary() {
  return (app.libraryLoading ??= readLibrary());
}

async function readLibrary() {
  const edits = app.libraryEdits;
  const [answers, missing] = await Promise.all([
    Promise.all(SHELVES.map((shelf) => invoke(shelf).then((body) => ({ list: (shelf === "media" ? readableMedia : (list) => list)(body[shelf]?.filter((item) => !app.leaving.has(item.id))) }), (fault) => ({ fault })))),
    invoke("missing_media").then((body) => new Map(body.missing.map((item) => [item.media, item])), () => null),
  ]);
  const settings = await invoke("settings").catch(() => null);
  const timers = await invoke("timers").catch(() => null);
  // Only what a playlist shows of its plan is compared, so a check that found nothing new
  // doesn't draw every shelf again.
  const links = await invoke("planning_center_links").then((body) => body.links.map(({ playlist, change, problem, files }) => ({ playlist, change, problem, files: files ?? [] })), () => app.pcoLinks);
  if (timers) app.timerNames = new Map(timers.timers.map((timer) => [timer.id, timer.name]));
  const macros = await invoke("macros").catch(() => null);
  if (macros) app.macroNames = new Map(macros.macros.map((made) => [made.id, made.name]));
  // The library is read again every 15 polls; drawing every shelf afresh each time when nothing
  // changed grew the web view by about 300 MB an hour with 200 songs.
  const held = (list, gone, kept) => JSON.stringify([list, gone && [...gone], kept]);
  const layouts = (await invoke("layouts").catch(() => null))?.layouts;
  if (layouts && !sameJson(layouts, lay.stored?.list)) {
    lay.stored = { list: layouts };
    fillLayoutPick();
  }
  const timersNow = JSON.stringify([[...(app.timerNames ?? [])], lay.stored?.list?.map((layout) => layout.id)]);
  const same = held(answers, missing, [settings ?? app.settings, links]) === held(SHELVES.map((shelf) => app.library[shelf]), app.missingMedia, [app.settings, app.pcoLinks])
    && app.timersDrawn === timersNow;
  app.libraryLoading = null;
  // A rename or delete that landed while the shelves were being read is newer than what they said,
  // so that answer is dropped and the shelves read again.
  if (app.libraryEdits !== edits) return loadLibrary();
  if (app.settingsWrites) return;
  if (same) {
    freshSlides();
    if (settings) offerWelcome();
    return;
  }
  const wasEmpty = firstRun();
  for (const playlist of answers[SHELVES.indexOf("playlists")].list ?? []) followItems(playlist);
  SHELVES.forEach((shelf, i) => { app.library[shelf] = answers[i]; });
  app.pcoLinks = links;
  // Songs brought in some other way while the card still offers ways in answer it, so it goes on
  // to the screens, as each of its own ways does.
  if (wasEmpty && !firstRun() && app.welcome?.step === "start") welcomeScreens();
  app.findWords = "";
  app.missingMedia = missing;
  app.timersDrawn = timersNow;
  if (settings) {
    app.settings = settings;
    app.logo = settings.logo ?? null;
    // Before the engine kept the logo, the app kept it on this Mac; it moves over once.
    const kept = localStorage.getItem("logo");
    if (kept && !settings.logo && named("media", kept)) setLogo(kept);
    localStorage.removeItem("logo");
    const per = $(`#perSlide [data-per="${settings.verses_per_slide ?? ""}"]`) ?? $('#perSlide [data-per=""]');
    $$("#perSlide button").forEach((b) => b.setAttribute("aria-pressed", String(b === per)));
    renderBrightness();
  }
  app.loaded += 1;
  renderShelf();
  renderPick();
  renderPlaylistSheet();
  renderLive();
  renderBiblePane();
  freshSlides();
  if (settings) offerWelcome();
  if (!app.inputs && usesInputs()) loadInputs();
}

// The first launch offers three ways in, then where each screen goes. It's a card, not a sheet,
// so the keys and the live controls work while it's up, and Help brings it back.
function offerWelcome() {
  if (app.welcomeOffered || app.settings.welcomed || locked() || !firstRun()) return;
  app.welcomeOffered = true;
  openWelcome();
}

async function openWelcome() {
  if (heldByLock()) return;
  if ($("#sheetKeys").open) $("#sheetKeys").close();
  const welcome = { step: "start", folders: null, then: null, picks: null, picked: {}, busy: false };
  app.welcome = welcome;
  tuckWelcome(false);
  $("#welcome").hidden = false;
  renderWelcome();
  welcome.folders = await invoke("propresenter_folders").catch(() => []);
  renderWelcome();
}

function welcomeWay(id, head, why, label, run, primary = false) {
  const button = el("button", { className: `btn sm${primary ? " primary" : ""}`, type: "button", textContent: label });
  button.dataset.way = id;
  button.addEventListener("click", run);
  return el("div", {}, el("span", { className: "grow" }, el("span", { className: "k" }, head), el("br", {}), el("span", { className: "v" }, why)), button);
}

// A folder as Finder names it, from the home folder down: Documents › ProPresenter.
const finderPath = (path) => path.replace(/^\/Users\/[^/]+\/?/, "").split("/").filter(Boolean).join(" › ") || "your home folder";

function welcomeWays(folders) {
  const pro = !folders ? [welcomeWay("pro", "Bring over from ProPresenter", "Looking for its library…", "Bring over", () => {})]
    : folders.length ? folders.map((folder) => welcomeWay("pro", "Bring over from ProPresenter", `Every song and playlist in ${finderPath(folder)}`, "Bring over", () => welcomeBring(folder), true))
      : [welcomeWay("pro", "Bring over from ProPresenter", "Its library isn't in Documents › ProPresenter on this Mac. Choose the folder it's in.", "Choose folder…", welcomeChoose)];
  if (!folders) pro[0].querySelector("button").disabled = true;
  return [...pro,
    welcomeWay("pco", "Connect Planning Center", "Pull each week's service plan into a playlist, its songs matched to the library.", "Connect…", () => welcomeScreens("pco")),
    welcomeWay("sample", "Start empty with a sample service", "A song, a Bible passage and an announcement to try. Click a slide and it goes live.", "Start", () => { welcomeScreens(); buildSample(); })];
}

function welcomeBring(folder) {
  welcomeScreens();
  bringFolder(folder, null);
}

async function welcomeChoose() {
  const [folder, fault] = await pickProFolder();
  if (!folder && !fault) return;
  welcomeScreens();
  bringFolder(folder, fault);
}

const chosenFor = (screen) => app.displays?.screens?.find((s) => s.screen === screen)?.chosen;

function placeOf(screen) {
  const chosen = chosenFor(screen);
  return !chosen ? null : chosen.to === "display" ? `display:${chosen.display}` : chosen.to;
}

// macOS lists one display for all that show the same picture, so a projector mirroring this Mac isn't in the list.
const MIRRORING = "macOS is mirroring this Mac's screen on another display. Turn mirroring off in System Settings › Displays.";
const mirroring = () => Boolean(app.displays?.displays?.some((d) => d.mirrored));

// The displays a screen can go on: those connected, and the one it waits for while that's unplugged.
const displayOptions = (chosen) => [
  ...(app.displays?.displays ?? []).map((d) => el("option", { value: `display:${d.id}` }, d.main ? `${d.name} (this Mac's screen)` : d.name)),
  ...(chosen?.to === "display" && !chosen.connected ? [el("option", { value: `display:${chosen.display}` }, `${chosen.name} (not connected)`)] : []),
];

// This Mac's own display is the operator's, so the first other display gets the room's slides
// and a second the stage; a screen with no display to suggest stays where it is.
function suggestScreens() {
  const others = (app.displays?.displays ?? []).filter((d) => !d.main);
  return {
    audience: others[0] ? `display:${others[0].id}` : placeOf("audience"),
    stage: others[1] ? `display:${others[1].id}` : placeOf("stage"),
  };
}

const connected = (place) => app.displays?.displays?.some((d) => `display:${d.id}` === place);

// A projector plugged in while the card is open is suggested at once, beside what was picked by hand.
function welcomeDisplays() {
  const welcome = app.welcome;
  if (welcome?.step !== "screens" || welcome.busy || app.displays.fault) return;
  const seen = JSON.stringify([app.displays.displays, app.displays.screens]);
  if (welcome.seen === seen) return;
  const picked = Object.entries(welcome.picked).filter(([, place]) => !place.startsWith("display:") || connected(place));
  Object.assign(welcome, { seen, picks: { ...suggestScreens(), ...Object.fromEntries(picked) } });
  renderWelcome();
}

async function welcomeScreens(then = null) {
  const welcome = app.welcome;
  if (!welcome) return;
  Object.assign(welcome, { step: "screens", then });
  renderWelcome();
  await loadDisplays();
  if (app.welcome !== welcome) return;
  welcome.picks ??= suggestScreens();
  renderWelcome();
}

function welcomeScreenRow(screen, label) {
  const select = el("select", { className: "input sm", ariaLabel: `The ${screen} screen shows on` },
    ...displayOptions(chosenFor(screen)),
    el("option", { value: "window" }, "A window"),
    el("option", { value: "off" }, "Not shown"));
  select.dataset.welcomeScreen = screen;
  select.value = app.welcome.picks[screen] ?? "off";
  select.addEventListener("change", () => { app.welcome.picks[screen] = app.welcome.picked[screen] = select.value; });
  return el("div", {}, el("span", { className: "k grow" }, label), select);
}

function renderWelcome() {
  const welcome = app.welcome;
  if (!welcome) return;
  const screens = welcome.step === "screens";
  $("#welcomeH").textContent = screens ? "Your screens" : "Welcome to LivePresenter";
  $("#welcomeStart").hidden = screens;
  $("#welcomeScreens").hidden = !screens;
  $("#welcomeUse").hidden = !screens;
  $("#welcomeUse").disabled = welcome.busy || !welcome.picks;
  $("#welcomeSkip").textContent = screens ? "Skip" : "Skip for now";
  if (!screens) $("#welcomeWays").replaceChildren(...welcomeWays(welcome.folders));
  const fault = screens ? app.displayRefused?.fault ?? app.displays?.fault : null;
  $("#welcomeErr").hidden = !fault;
  $("#welcomeErr").textContent = fault ? faultText(fault) : "";
  if (!screens) return;
  const others = (app.displays?.displays ?? []).filter((d) => !d.main);
  $("#welcomeScreensWhy").textContent = !welcome.picks ? "Looking for screens…"
    : !others.length && mirroring() ? `${MIRRORING} The projector then shows here.`
    : !others.length ? "Only this Mac's screen is connected. Plug in the projector and it shows here."
      : `Found ${others.map((d) => d.name).join(" and ")}. Change any before you use them.`;
  const rows = welcome.picks ? [["audience", "Audience screen"], ["stage", "Stage screen"]].filter(([screen]) => placeOf(screen) !== null) : [];
  $("#welcomeScreenList").replaceChildren(...rows.map(([screen, label]) => welcomeScreenRow(screen, label)));
}

async function welcomeUse() {
  const welcome = app.welcome;
  if (!welcome?.picks || welcome.busy) return;
  welcome.busy = true;
  renderWelcome();
  // A display picked is kept by name even when it's where the screen already is, so unplugging
  // it later says so instead of moving the screen onto whatever display is left. One unplugged
  // since can't be chosen, so a screen already waiting for it goes on waiting.
  await loadDisplays();
  for (const [screen, pick] of Object.entries(welcome.picks)) {
    // A screen nobody picked for, with no display suggested, stays wherever the engine has it by now.
    const value = welcome.picked[screen] || pick?.startsWith("display:") ? pick : placeOf(screen);
    if (!value || (value === placeOf(screen) && !connected(value))) continue;
    await displayChoose(screen, value.startsWith("display:") ? { to: "display", display: value.slice("display:".length), full_screen: true } : { to: value });
    if (app.displayRefused) {
      welcome.busy = false;
      renderWelcome();
      return;
    }
  }
  closeWelcome();
}

function tuckWelcome(tucked) {
  $("#welcome").classList.toggle("tucked", tucked);
  $("#welcomeOpen").hidden = !tucked;
}

// Skipping counts as having seen it, so it doesn't come back on its own.
async function closeWelcome() {
  const then = app.welcome?.step === "screens" ? app.welcome.then : null;
  app.welcome = null;
  $("#welcome").hidden = true;
  if (then === "pco") {
    setMode("setup");
    app.pcoFocus = true;
    showPane("pco");
  }
  if (!app.settings || app.settings.welcomed) return;
  try {
    await saveSettings({ welcomed: true });
  } catch (fault) {
    showError(faultText(fault));
  }
}

// The Live column says it scrolls by fading its bottom edge while more of it is below.
function markMore() {
  const col = $(".livecol");
  col.classList.toggle("more", col.scrollHeight - col.clientHeight - col.scrollTop > 1);
}
$(".livecol").addEventListener("scroll", markMore, { passive: true });
new ResizeObserver(markMore).observe($(".livecol"));
for (const child of $(".livecol").children) new ResizeObserver(markMore).observe(child);

function renderLink() {
  const why = app.link === "down" ? app.notice?.trouble : "";
  const old = app.link === "up" && app.notice?.old;
  const states = {
    looking: ["off", "Starting", "Starting the screens"],
    up: ["", "Connected", old ? "Screens still run the version before. The new one takes over once nothing is live and the outputs are off" : "Screens running"],
    down: why ? ["fail", "Screens can't start", `Screens can't start: ${why}`] : ["off", "Screens stopped", app.restarts ? "Screens stopped. Starting them again" : "Screens stopped. Quit LivePresenter and open it again"],
    refused: ["fail", "Not allowed", "This window isn't allowed to run the screens"],
    badToken: ["fail", "Key isn't valid", "The access key LivePresenter started with isn't valid"],
    lost: ["fail", "Not answering", app.restarts ? "Screens not answering" : "Screens not answering. Quit LivePresenter and open it again"],
    otherVersion: ["fail", "Different version", `Screens run another LivePresenter version. ${app.restarts ? "Restart them between services" : "Update the older one"}`],
  };
  $("#restartEngine").hidden = !app.restarts || (!["down", "lost", "otherVersion"].includes(app.link) && !old);
  $("#troubleShow").hidden = !why;
  if (why) app.hearing = true;
  if (why) announce("trouble", `The screens can't start: ${why}`, true);
  else heard.delete("trouble");
  const [dot, chip, foot] = states[app.link];
  $("#linkDot").className = `dot ${dot}`;
  $("#footDot").className = `dot ${dot}`;
  put($("#linkText"), chip);
  put($("#footText"), foot);
  $("#footText").title = foot;
  $("#link").dataset.state = app.link;
  renderSyncFoot();
  renderOutputs();
}

function renderThemes() {
  const list = $("#themes");
  const words = $("#words").value.trim();
  list.replaceChildren(...app.themes.map((theme) => {
    const button = el("button", { className: "theme", type: "button", "aria-pressed": String(theme.id === app.themeId) },
      slide(words || theme.name, theme), tileName(theme.name));
    button.dataset.theme = theme.id;
    button.addEventListener("click", () => { app.themeId = theme.id; renderThemes(); });
    return button;
  }));
  $("#themesEmpty").hidden = app.themes.length > 0;
  $("#themesWhy").textContent = app.themesFault ? faultText(app.themesFault) : "They appear once the engine answers.";
}

function livePicture(shown, frame) {
  const words = shown && (app.live.type === "text" || app.live.slide?.kind === "text") ? shown.text : "";
  const picture = slide(words, shown ? themeById(shown.theme) : null, shown ? "" : app.live !== null ? "Nothing on screen\nClick a slide to put it up" : app.link === "otherVersion" ? "Can't read the screens\nThey run another LivePresenter version" : app.notice?.trouble ? `The screens can't start\n${app.notice.trouble}` : "Not connected\nThe engine isn't answering");
  if (frame) picture.append(frameCanvas(frame));
  return picture;
}

function renderLive() {
  const logo = logoLive();
  const under = describeLive(app.live);
  const shown = under ? { ...under, what: logo ? `Logo over ${under.what}` : under.what } : logo ? { what: "Logo" } : null;
  const known = app.live !== null;
  // Once a slide goes live the service has started, so the card tucks into a corner, off the slides.
  if (shown && !app.wasShown && app.welcome) tuckWelcome(true);
  app.wasShown = Boolean(shown);
  const frozen = known && app.screens.frozen;
  put($("#onair"), !known ? "UNKNOWN" : frozen ? "FROZEN" : logo ? "LOGO" : shown ? "LIVE" : "CLEAR");
  $("#onair").className = `onair${shown || frozen ? "" : " off"}`;
  $("#program").className = `program${shown ? "" : " clear"}`;
  const frame = shown && app.frame?.key === liveKey() ? app.frame.url : null;
  // Until the engine's picture of the new slide is decoded, the monitor keeps the one before, as the
  // screens do. A picture's name is never drawn in its place: the screens never show it.
  const held = shown && !frame && $("#program canvas.frame");
  if (!held && !unchanged("program", liveKey() + (app.notice?.trouble ?? ""), frame, app.link)) $("#program").replaceChildren(livePicture(shown, frame));
  const theme = shown && themeById(shown.theme);
  fill($("#whatson"), JSON.stringify([frozen, shown?.what, theme?.name, wordsOff("audience"), known, app.link]), () => (frozen
    ? [el("b", {}, "Frozen."), " Turn Freeze off to send changes."]
    : shown
    ? [el("b", {}, shown.what), theme ? ` in ${theme.name}` : "", ...(wordsOff("audience") ? [" · ", el("b", {}, "words cleared")] : [])]
    : [known ? "Clear. Type words and show them." : app.link === "otherVersion" ? "The screens run another LivePresenter version." : "Waiting for the engine."]));
  $("#whatson").dataset.live = shown ? "live" : known ? "clear" : "unknown";
  announce("live", !known ? "" : frozen ? "Screens frozen" : shown ? `Live: ${shown.what}` : "Screens clear");
  renderSource();
  renderNowPlaying();
  renderButtons();
  renderShelf();
  renderMessage();
  renderTimers();
  renderMacros();
  renderPageFill();
  renderStage();
  renderWordsMini();
}

const SOURCE_SHELF = { song: "Songs", media: "Media", scripture: "the Bible" };

// Where the live slide came from: its place in a playlist, or the shelf it was clicked on, which
// is why Next stops at its last slide.
function liveSource() {
  const live = app.live;
  if (live?.type === "text") return { text: "Typed words, not in a playlist" };
  if (live?.type !== "cue") return null;
  const playlist = live.from && named("playlists", live.from.playlist);
  if (playlist) {
    const counted = (items) => items.filter((item) => item.kind !== "header").length;
    return { text: `From ${playlist.name} · item ${counted(playlist.items.slice(0, live.from.at + 1))} of ${counted(playlist.items)}` };
  }
  const shelf = SOURCE_SHELF[live.cue.kind];
  return { text: shelf ? `From ${shelf}, not in a playlist` : "Not in a playlist", run: playlistHolding(live.cue) };
}

// The open playlist that holds this cue, the picked item's playlist first, for Run from.
function playlistHolding(cue) {
  const key = cueKey(cue);
  const lists = shelfList("playlists");
  const first = app.pick.from?.playlist ?? app.held?.playlist;
  const open = [...lists.filter((list) => list.id === first), ...lists.filter((list) => list.id !== first && !app.plShut.has(list.id))];
  for (const list of open) {
    const at = list.items.findIndex((item) => cueKey(item) === key);
    if (at >= 0) return { playlist: list.id, at, name: list.name };
  }
  return null;
}

function renderSource() {
  const source = app.link === "up" ? liveSource() : null;
  $("#liveSource").hidden = !source;
  put($("#liveSourceText"), source?.text ?? "");
  $("#liveSourceText").title = source?.text ?? "";
  const run = source?.run;
  $("#runFromBtn").hidden = !run;
  put($("#runFromText"), run ? `Run from ${run.name}` : "");
  $("#runFromBtn").title = run ? `Keep this slide up and let Next go on through ${run.name}` : "";
}

// Run from puts the same slide up again with the playlist's place, so the wall doesn't change and
// Next goes on into the playlist's next item.
async function runFromPlaylist() {
  const live = liveCue();
  const run = live && !live.from ? playlistHolding(live.cue) : null;
  if (!run) return;
  const refused = await showAgain({ area: "live", type: "show_cue", cue: live.cue, slide: live.index, from: { playlist: run.playlist, at: run.at } });
  if (!refused) {
    keepLiveFrom({ playlist: run.playlist, at: run.at, key: cueKey(live.cue) });
    toast(`Running from ${run.name}. Next goes on to its next item.`);
  }
}

function renderScreenControls() {
  const ready = app.link === "up" && !app.sending && app.live !== null;
  $("#freezeTog").setAttribute("aria-pressed", String(app.screens.frozen));
  $("#freezeTog").disabled = !ready;
  for (const id of ["#frozenChip", "#frozenBanner"]) $(id).hidden = !app.screens.frozen;
  $("#frozenChipX").disabled = $("#unfreezeBtn").disabled = !ready;
  $("#allTog").setAttribute("aria-pressed", String(app.screens.look.stage === "audience"));
  $("#allTog").disabled = !ready;
  renderPropShelf(ready);
  if (typeof renderStagePick === "function") renderStagePick(ready);
  if (typeof renderLookRow === "function") renderLookRow(ready);
}

function sameLayers(one, other) {
  return Object.keys(LAYER_NAMES).every((layer) => one[layer] === other[layer]);
}

// Each picture on the props shelf is a tile, with every one up pressed. A prop put up from
// elsewhere, such as the CLI, gets a tile too, so the shelf always shows what F4 takes down.
function renderPropShelf(ready) {
  const up = app.upProps.map((prop) => prop.media);
  const props = [...app.props, ...up.filter((id) => !app.props.includes(id))].map((id) => named("media", id)).filter(Boolean);
  const shelf = $("#propShelf");
  const ids = props.map((media) => `${media.id}:${media.name}`).join("|");
  if (shelf.dataset.ids !== ids) {
    shelf.dataset.ids = ids;
    shelf.replaceChildren(...props.map((media) => {
      const picture = el("img", { alt: "" });
      mediaThumb(media.id).then((url) => { if (url) picture.src = url; });
      const tile = el("button", { type: "button", className: "prop", ariaLabel: media.name }, picture);
      tile.dataset.prop = media.id;
      return tile;
    }));
  }
  for (const tile of shelf.children) {
    const shown = up.includes(tile.dataset.prop);
    tile.disabled = !ready;
    tile.setAttribute("aria-pressed", String(shown));
    const title = `${shown ? "Take" : "Show"} ${tile.ariaLabel} ${shown ? "down" : "above the slides"}`;
    if (tile.title !== title) tile.title = title;
  }
  const names = up.map((id) => named("media", id)?.name ?? id);
  const list = names.length > 1 ? `${names.slice(0, -1).join(", ")} and ${names.at(-1)}` : names[0];
  put($("#propWhat"), names.length === 1 ? `${list} is up. Click it or press F4 to take it down.`
    : names.length ? `${list} are up. Click one to take it down, or press F4 for all.`
      : props.length ? "Click a prop to show it above the slides." : "Pick a picture in Media and choose Add to props.");
  const clear = names.length === 1 ? `Take ${list} off` : names.length ? `Take all ${names.length} props off` : "Take the props off";
  if ($("#clearPropBtn").title !== clear) $("#clearPropBtn").title = clear;
}

// A click puts the prop up above any others, or takes that one down.
function pressProp(event) {
  const tile = event.target.closest("#propShelf .prop");
  if (!tile || tile.disabled) return;
  const media = tile.dataset.prop;
  if (app.upProps.some((prop) => prop.media === media)) send({ area: "live", type: "clear_prop", media });
  else showProp(media);
}

function propMoves() {
  try {
    return JSON.parse(localStorage.getItem("propMoves") ?? "{}") ?? {};
  } catch {
    return {};
  }
}

// Where a prop sits and how it moves, as the item options set them.
function propShow(media) {
  const corner = $("#propCorner").value;
  const transition = moveOf(propMoves()[media] ?? "");
  return { media, ...(corner ? { place: { corner } } : {}), ...(transition ? { transition } : {}) };
}

function showProp(media) {
  send({ area: "live", type: "show_prop", ...propShow(media) });
}

// The picked picture's own transition; one that is up shows it at once.
function setPropMove() {
  const media = app.pick.cue?.media;
  if (!media) return;
  const moves = propMoves();
  if ($("#propMove").value) moves[media] = $("#propMove").value;
  else delete moves[media];
  localStorage.setItem("propMoves", JSON.stringify(moves));
  if (app.upProps.some((prop) => prop.media === media)) showProp(media);
}

// A new place moves a prop that is up at once, so the operator sees where it lands.
async function setItemTransition() {
  const transition = moveOf($("#plTransition").value);
  await changeItem(({ transition: _, ...bare }) => (transition ? { ...bare, transition } : bare));
}

// The item's slides, or the shelf song's, are laid out in the arrangement it picks, so they open
// again in the new order.
async function setItemArrangement() {
  const name = $("#plArr").value;
  if (!app.pick.from) {
    const { arrangement: _, ...bare } = app.pick.cue;
    app.pick.cue = name ? { ...bare, arrangement: name } : bare;
    loadSlides(app.pick.cue);
    return;
  }
  await changeItem(({ arrangement: _, ...bare }) => (name ? { ...bare, arrangement: name } : bare));
  if (app.pick.kind === "cue") loadSlides(app.pick.cue);
}

// Next as a video's end is kept on its playlist item, so the engine runs on at its end with the
// app closed too; it plays as it goes up, as the item before it ends or a clicker reaches it.
async function setItemEnd(next) {
  await changeItem(({ play: _, then_next: __, ...bare }) => (next ? { ...bare, play: true, then_next: true } : bare));
}

// A playlist song's backing track, and Record to time its slides to it: the track plays with the
// song up from its place, and each Next while it plays keeps how far into the track it was pressed.
function renderTrack() {
  const from = app.pick.kind === "cue" ? app.pick.from : null;
  const item = from ? named("playlists", from.playlist)?.items[from.at] : null;
  const song = item?.kind === "song";
  $("#plTrack").hidden = $("#plRecord").hidden = !song;
  if (!song) return;
  const up = app.link === "up";
  const sounds = shelfList("media").filter((media) => media.kind === "audio");
  const select = $("#plTrack");
  const ids = sounds.map((media) => media.id).join("|");
  if (select.dataset.ids !== ids) {
    select.dataset.ids = ids;
    select.replaceChildren(el("option", { value: "" }, "No backing track"), ...sounds.map((media) => el("option", { value: media.id }, media.name ?? media.id)));
  }
  select.value = item.track?.media ?? "";
  const record = app.record;
  select.disabled = !up || !!record;
  const button = $("#plRecord");
  const kept = item.track?.slides_ms.length ?? 0;
  // A song already up with its track has its slides following the old times, so it comes off first.
  const following = !!item.track && cueKey(liveCue()?.cue) === cueKey(item);
  button.disabled = !up || (!record && (!item.track || following));
  button.setAttribute("aria-pressed", String(!!record));
  button.textContent = record ? `Save ${record.times.length} time${record.times.length === 1 ? "" : "s"}` : kept ? `Record times again (${kept} kept)` : "Record times";
}

async function setItemTrack() {
  const media = $("#plTrack").value;
  await changeItem(({ track, ...bare }) => (media ? { ...bare, track: { media, slides_ms: track?.media === media ? track.slides_ms : [] } } : bare));
}

// The song goes up without its track, so the old times don't move its slides while new ones are kept.
async function recordTimes() {
  if (app.record) return saveTimes();
  const from = app.pick.from;
  const item = from && named("playlists", from.playlist)?.items[from.at];
  if (item?.kind !== "song" || !item.track) return;
  const { track, ...bare } = item;
  app.record = { from: { playlist: from.playlist, at: from.at }, key: cueKey(item), media: track.media, times: [] };
  renderTrack();
  try {
    await invoke("audio_play", { play: { media: [track.media], repeat: false, crossfade_ms: 0 } });
  } catch (fault) {
    app.record = null;
    showError(faultText(fault));
    renderTrack();
    return;
  }
  await showSlide(bare, 0, from);
}

async function saveTimes() {
  const record = app.record;
  const { from, media, times } = record;
  app.record = null;
  invoke("audio_stop", { stop: { fade_ms: 1000 } }).catch(() => {});
  const saved = await changeItem(({ track: _, ...bare }) => ({ ...bare, track: { media, slides_ms: times } }), from);
  if (!saved && from.at >= 0) app.record = record;
  renderTrack();
}

// How far into the track being recorded it is, read as Next is pressed rather than after the slide moves.
async function trackTime() {
  const status = await invoke("audio_status").catch(() => null);
  return status?.playing?.media === app.record?.media ? status.playing.position_ms : null;
}

// Each time belongs to the slide it brought up, so going back takes off the times past that slide, and a switched-off
// slide Next steps over goes by a moment before the one it lands on.
function keepTime(was, live, at) {
  const record = app.record;
  if (!record || cueKey(was.cue) !== record.key || cueKey(live?.cue) !== record.key) return;
  const { times } = record;
  const past = at !== null && live.index > was.index;
  times.splice(past ? live.index - 1 : live.index);
  if (past) while (times.length < live.index) times.push(Math.max(0, at - (live.index - 1 - times.length)));
  renderTrack();
}

async function changeItem(change, from = app.pick.from) {
  const item = from && named("playlists", from.playlist)?.items[from.at];
  if (!item || app.link !== "up") return;
  const cue = change(item);
  const { at } = from;
  let stored;
  try {
    stored = await invoke("playlist_replace", { id: from.playlist, at, cue, was: item });
  } catch (fault) {
    showError(faultText(fault));
    loadLibrary();
    return;
  }
  showError(null);
  if (app.pick.from?.playlist === from.playlist && app.pick.from?.at === from.at) app.pick = { ...app.pick, cue };
  storePlaylist(stored, undefined, at);
  return true;
}

// A new header goes in above the picked item and opens with its name ready to type.
async function addHeader() {
  const from = app.pick.from;
  if (!from || app.link !== "up") return;
  const { playlist, at } = from;
  const cue = { kind: "header", title: "New header" };
  let stored;
  try {
    stored = await invoke("playlist_add", { id: playlist, cue, at });
  } catch (fault) {
    showError(faultText(fault));
    return;
  }
  showError(null);
  storePlaylist(stored, inserted(at));
  pickCue(cue, { playlist, at });
  $("#headName").focus();
  $("#headName").select();
}

function moveProp() {
  localStorage.setItem("propCorner", $("#propCorner").value);
  const media = app.pick.cue?.media;
  const up = app.upProps.find((prop) => prop.media === media) ?? app.prop;
  if (up) showProp(up.media);
}

function shelveProp(media) {
  if (!media) return;
  app.props = app.props.includes(media) ? app.props.filter((id) => id !== media) : [...app.props, media];
  localStorage.setItem("props", JSON.stringify(app.props));
  renderPick();
  renderButtons();
}

// Words live: what F2 would take off the screens.
function wordsLive(live = app.live) {
  return live?.type === "text" || (live?.type === "cue" && ["text", "layout"].includes(live.slide?.kind));
}

// F2 only clears, so a nervous second press leaves the words off; Z or the next slide brings them back.
async function clearWords() {
  if ($("#clearWords").disabled) return;
  if (wordsCleared()) return toast("Words cleared. Z brings them back.", true);
  if (!wordsLive()) return toast("No words are up.");
  if (!await send({ area: "live", type: "set_look", words_cleared: { audience: true, stream: true } })) toast("Words cleared. Z brings them back.", true);
}

function renderMessage() {
  $("#pageBtn").disabled = app.link !== "up";
  $("#lowerBtn").disabled = app.link !== "up";
  $("#timersBtn").disabled = app.link !== "up";
  $("#macrosBtn").disabled = app.link !== "up";
  $("#importBtn").disabled = app.link !== "up";
  $("#newSongBtn").disabled = app.link !== "up";
  $("#dupesBtn").disabled = app.link !== "up";
  $("#newPlBtn").disabled = app.link !== "up";
  $("#newSvcBtn").disabled = app.link !== "up";
  renderImport();
}

// Companion and a Stream Deck name a message, timer or macro by its id, so each sheet shows it where a volunteer can copy it.
function idTag(id) {
  const tag = el("button", { type: "button", className: "idtag", title: "Copy this id for a Companion or Stream Deck button", "aria-label": `Copy the id ${id}` }, el("code", {}, id));
  tag.addEventListener("click", () => navigator.clipboard.writeText(id).then(() => {
    tag.textContent = "Copied";
    setTimeout(() => { tag.replaceChildren(el("code", {}, id)); }, 1200);
  }, () => {}));
  return tag;
}

function emptyInto(prefix, empty) {
  $(`#${prefix}Empty`).hidden = !empty;
  if (empty) { $(`#${prefix}EmptyHead`).textContent = empty[0]; $(`#${prefix}EmptyWhy`).textContent = empty[1]; }
}

// Puts a playlist the engine answered with on the shelf at once, then reads the shelf again.
function storePlaylist(playlist, known, replaced) {
  followItems(playlist, known, replaced);
  app.libraryEdits += 1;
  const list = shelfList("playlists");
  app.library.playlists = { list: list.some((p) => p.id === playlist.id) ? list.map((p) => (p.id === playlist.id ? playlist : p)) : [...list, playlist] };
  app.loaded += 1;
  renderShelf();
  renderPick();
  renderPlaylistSheet();
  renderServiceSheet();
  loadLibrary();
}

function openNewSong() {
  if (locked() || app.link !== "up") return;
  $("#newSongForm").reset();
  $("#newSongMake").disabled = true;
  sheetError($("#newSongErr"), null);
  $("#sheetNewSong").showModal();
  $("#newSongTitle").focus();
}

const newSongText = () => $("#newSongWords").value.replace(/\r/g, "").replace(/\t/g, " ").trim();

async function addNewSong(event) {
  event.preventDefault();
  const title = $("#newSongTitle").value.trim();
  const text = newSongText();
  if (!title || !text || $("#newSongMake").disabled) return;
  $("#newSongMake").disabled = true;
  const id = freeId(title, new Set(shelfList("songs").map((song) => song.id)), 64, "song");
  let made;
  try {
    made = await invoke("song_new", { song: { id, title, words: text } });
  } catch (fault) {
    sheetError($("#newSongErr"), fault);
    $("#newSongMake").disabled = false;
    return;
  }
  $("#sheetNewSong").close();
  await loadLibrary();
  pickCue({ kind: "song", song: made.id });
  toast(`Added ${made.title} to Songs`);
}


// The first Sunday from today, today included, with no playlist named for it yet, so next week's copy of
// this Sunday's playlist starts named for next week.
function nextSundayName(now = new Date()) {
  const taken = new Set(shelfList("playlists").map((playlist) => playlist.name));
  for (let week = 0; ; week += 1) {
    const day = new Date(now.getFullYear(), now.getMonth(), now.getDate() + ((7 - now.getDay()) % 7) + 7 * week);
    const name = day.toLocaleDateString(undefined, { weekday: "long", year: "numeric", month: "long", day: "numeric" });
    if (!taken.has(name)) return name;
  }
}

function openServiceSheet() {
  if (locked() || app.link !== "up") return;
  $("#svcName").value = nextSundayName();
  sheetError($("#svcErr"), null);
  $("#sheetService").showModal();
  renderServiceSheet();
}

function renderServiceSheet() {
  if (!$("#sheetService").open) return;
  const up = app.link === "up";
  const hasName = $("#svcName").value.trim() !== "";
  $("#svcList").replaceChildren(...shelfList("playlists").map((playlist) => {
    const copy = el("button", { className: "btn sm", type: "button", disabled: !up || !hasName }, "Copy");
    copy.addEventListener("click", () => copyPlaylist(playlist));
    const n = playlist.items.length;
    const line = el("div", {},
      el("div", { className: "grow" }, el("div", { className: "k" }, playlist.name), el("div", { className: "v" }, `${n} item${n === 1 ? "" : "s"}`)),
      copy);
    line.dataset.playlist = playlist.id;
    return line;
  }));
}

async function copyPlaylist(playlist) {
  const name = $("#svcName").value.trim();
  if (!name) return;
  let made;
  try {
    made = await invoke("playlist_create", { name, items: playlist.items, folder: playlist.folder ?? null });
  } catch (fault) {
    sheetError($("#svcErr"), fault);
    return;
  }
  $("#sheetService").close();
  storePlaylist(made);
  toast(`Made ${made.name} from ${playlist.name}`);
}

// A new playlist goes where the volunteer is working: the folder of the playlist last open, or the one folder
// a library brought over from ProPresenter keeps its services in.
function newPlaylistFolder() {
  const held = app.held ? named("playlists", app.held.playlist) : null;
  if (held) return held.folder ?? "";
  const folders = new Set(shelfList("playlists").map((playlist) => playlist.folder).filter(Boolean));
  return folders.size === 1 ? [...folders][0] : "";
}

// The playlists the operator opened an item from lately, latest first, for Add to playlist to lead with.
const RECENT_PLAYLISTS = 5;
function recentPlaylists() {
  try {
    const ids = JSON.parse(localStorage.getItem("plOpened") ?? "[]");
    return Array.isArray(ids) ? ids.filter((id) => typeof id === "string") : [];
  } catch {
    return [];
  }
}

function playlistOpened(id) {
  localStorage.setItem("plOpened", JSON.stringify([id, ...recentPlaylists().filter((each) => each !== id)].slice(0, 20)));
}

// Add to playlist leads with the playlists opened lately, then the rest, narrowed by the words typed.
function playlistChoices() {
  const lists = shelfList("playlists");
  const recent = recentPlaylists().map((id) => lists.find((playlist) => playlist.id === id)).filter(Boolean).slice(0, RECENT_PLAYLISTS);
  const words = $("#plFind").value.trim().toLowerCase();
  return [...recent, ...lists.filter((playlist) => !recent.includes(playlist))].filter((playlist) => playlist.name.toLowerCase().includes(words));
}

// Add to playlist offers every playlist and a new one; New playlist only makes one.
function openPlaylistSheet(cue) {
  if (locked()) return;
  if (app.link !== "up") return;
  app.plFor = cue;
  app.plSwapOpen = false;
  app.drawn.plBgs = null;
  $("#plFind").value = "";
  $("#plH").textContent = cue ? `Add ${cueLabel(cue)} to a playlist` : "New playlist";
  $("#plNameLab").textContent = cue ? "Or make a new playlist with it" : "Name";
  $("#plName").value = cue ? "" : nextSundayName();
  $("#plFolder").value = newPlaylistFolder();
  $("#plFolders").replaceChildren(...[...new Set(shelfList("playlists").map((p) => p.folder).filter(Boolean))].sort().map((name) => el("option", { value: name })));
  sheetError($("#plErr"), null);
  $("#sheetPlaylist").showModal();
  renderPlaylistSheet();
  if (cue) $("#plFind").focus();
  else $("#plName").select();
}

function renderPlaylistSheet() {
  if (!$("#sheetPlaylist").open) return;
  const cue = app.plFor;
  renderPlaylistBackground(cue);
  const lists = cue ? playlistChoices() : [];
  const up = app.link === "up";
  const swappable = (playlist) => heldAt(playlist) >= 0 && playlist.items[heldAt(playlist)].kind !== "header";
  $("#plFind").hidden = !cue || !shelfList("playlists").length;
  $("#plList").hidden = !lists.length;
  const focus = document.activeElement?.closest("#plList button");
  const at = focus?.closest("[data-playlist]").dataset.playlist;
  $("#plSwapRow").hidden = !lists.some(swappable);
  $("#plSwapShow").setAttribute("aria-expanded", String(app.plSwapOpen));
  $("#plList").replaceChildren(...lists.map((playlist) => {
    const has = playlist.items.some((item) => cueKey(item) === cueKey(cue));
    const add = el("button", { className: "btn sm", type: "button", disabled: !up }, has ? "Add again" : "Add");
    add.addEventListener("click", () => addToPlaylist(playlist, false));
    const held = heldAt(playlist);
    const swap = app.plSwapOpen && swappable(playlist) ? [el("button", { className: "btn sm", type: "button", disabled: !up, "data-replace": "" }, `Replace ${cueLabel(playlist.items[held])}`)] : [];
    swap[0]?.addEventListener("click", () => addToPlaylist(playlist, true));
    const n = playlist.items.length;
    const line = el("div", {},
      el("div", { className: "grow" }, el("div", { className: "k" }, playlist.name), el("div", { className: "v" }, `${n} item${n === 1 ? "" : "s"}${has ? ", already has it" : ""}`)),
      ...swap, add);
    line.dataset.playlist = playlist.id;
    return line;
  }));
  if (focus) $(`#plList [data-playlist="${at}"] ${"replace" in focus.dataset ? "[data-replace]" : "button:last-child"}`)?.focus();
  $("#plCreate").textContent = "Make and add";
  $("#plCreate").disabled = !up || !$("#plName").value.trim();
  $("#plCreate").hidden = !cue;
  $("#plCancel").hidden = Boolean(cue);
  $("#plDone").textContent = cue ? "Done" : "Make playlist";
  $("#plDone").disabled = !cue && $("#plCreate").disabled;
}

// The playlist item last opened from this playlist, if it's still there: a song added to the
// playlist goes in after it, or replaces it, as a last-minute swap does.
function heldAt(playlist) {
  const held = app.held;
  return held?.playlist === playlist.id && playlist.items[held.at] ? held.at : -1;
}

// A countdown or a passage going into a playlist can have a picture or video from Media behind it.
function renderPlaylistBackground(cue) {
  const behind = { timer: "countdown", scripture: "verses" }[cue?.kind];
  $("#plBgField").hidden = !behind;
  if (!behind) return;
  put($("#plBgLab"), `Behind the ${behind}`);
  const pictures = shelfList("media").filter((item) => item.kind === "image" || item.kind === "video");
  if (sameInputs("plBgs", cue, pictures.map((item) => [item.id, item.name]))) return;
  $("#plBgs").replaceChildren(...[{ id: null, name: "None" }, ...pictures].map((item) => {
    const button = el("button", { className: "gbtn", type: "button", "aria-pressed": String(item.id === (cue.background ?? null)) }, item.name);
    if (item.id) {
      button.dataset.media = item.id;
      if (item.kind === "video") button.title = `Plays on a loop behind the ${behind}`;
      const picture = el("img", { alt: "" });
      mediaThumb(item.id).then((url) => { if (url) picture.src = url; });
      button.prepend(picture);
    }
    button.addEventListener("click", () => {
      const { background: _, ...rest } = cue;
      app.plFor = item.id ? { ...rest, background: item.id } : rest;
      renderPlaylistSheet();
    });
    return button;
  }));
}

async function addToPlaylist(playlist, replace, after = heldAt(playlist), unlive = false) {
  const held = heldAt(playlist);
  const was = playlist.items[held];
  const old = held < 0 ? null : cueLabel(was);
  const at = replace ? (held < 0 ? null : held) : after < 0 ? null : after + 1;
  const cue = app.plFor;
  const landed = at ?? playlist.items.length;
  const before = playlist.items[landed - 1];
  let stored;
  try {
    stored = replace && was ? await invoke("playlist_replace", { id: playlist.id, at: held, cue, was }) : await invoke("playlist_add", { id: playlist.id, cue, at });
  } catch (fault) {
    if ($("#sheetPlaylist").open) sheetError($("#plErr"), fault);
    else showError(faultText(fault));
    loadLibrary();
    return;
  }
  $("#sheetPlaylist").close();
  storePlaylist(stored, replace ? undefined : inserted(landed), replace ? landed : undefined);
  askForCamera(cue);
  if (at !== null) app.held = { playlist: playlist.id, at };
  if (replace) {
    const putBack = async () => cueKey(named("playlists", playlist.id)?.items[held]) === cueKey(cue) && swapItem(playlist.id, held, was);
    offerPlUndo(`Put ${cueLabel(cue)} in place of ${old} in ${stored.name}. ⌘Z puts ${old} back.`, putBack, `Put ${old} back in ${stored.name}`);
    return;
  }
  const back = async () => cueKey(named("playlists", playlist.id)?.items[landed]) === cueKey(cue) && takeOut(playlist.id, landed);
  const went = before ? `after ${cueLabel(before)}` : "in first";
  offerPlUndo(unlive ? `Nothing from ${stored.name} is live, so ${cueLabel(cue)} went ${went}. ⌘Z removes it.`
    : `Added ${cueLabel(cue)}${before ? ` after ${cueLabel(before)}` : ""} in ${stored.name}. ⌘Z removes it.`, back,
  `Took ${cueLabel(cue)} back out of ${stored.name}`);
}

// Return on a song picked from the Songs shelf adds the song to the docked playlist.
function canAddPicked() {
  const focus = document.activeElement;
  return app.mode === "run" && app.shelf === "songs" && app.link === "up" && !locked() && app.pick.kind === "cue"
    && app.pick.cue?.kind === "song" && !app.pick.from && (focus === document.body || !!focus?.closest("#shelf .item"));
}

// Return adds the picked song after the docked playlist's open item; Shift+Return adds it after the item
// that's live from that playlist, so it runs next. With no playlist docked, it says why nothing was added.
function addPicked(next) {
  const playlist = dockPlaylist();
  if (!playlist) {
    const away = dockedAway();
    toast(away ? `${away.name} is put away at this window size, so Return added nothing. Widen the window to add to it.`
      : "Return adds to the playlist beside the library. Open a playlist item to bring it back.");
    return;
  }
  const live = app.liveFrom?.playlist === playlist.id && playlist.items[app.liveFrom.at] ? app.liveFrom.at : -1;
  app.plFor = app.pick.cue;
  addToPlaylist(playlist, false, next && live >= 0 ? live : heldAt(playlist), next && live < 0);
}

// Undo of an add takes the item out again, leaving the open and live places where they were.
// Undo of a Replace puts the old item back where it was, the way Replace put the new one there.
async function swapItem(playlist, at, cue) {
  if (!await changeItem(() => cue, { playlist, at })) return false;
  if (app.pick.from?.playlist === playlist && app.pick.from.at === at) loadSlides(cue);
  return true;
}

async function takeOut(playlist, at) {
  let stored;
  try {
    stored = await invoke("playlist_remove", { id: playlist, at, was: named("playlists", playlist)?.items[at] });
  } catch (fault) {
    showError(faultText(fault));
    loadLibrary();
    return;
  }
  showError(null);
  if (app.liveFrom?.playlist === playlist && app.liveFrom.at === at) keepLiveFrom(null);
  storePlaylist(stored, (place) => (place === at ? -1 : place > at ? place - 1 : place));
  return true;
}

async function createPlaylist() {
  const name = $("#plName").value.trim();
  if (!name || $("#plCreate").disabled) return;
  const cue = app.plFor;
  let made;
  try {
    made = await invoke("playlist_create", { name, items: cue ? [cue] : [], folder: $("#plFolder").value.trim() || null });
  } catch (fault) {
    sheetError($("#plErr"), fault);
    return;
  }
  $("#sheetPlaylist").close();
  dockOn(made.id);
  storePlaylist(made);
  toast(cue ? `Made ${made.name} with ${cueLabel(cue)} in it` : `Made ${made.name}`);
}

// Undo puts the item back whole, open and live again if it still was.
async function removeItem(from = app.pick.from) {
  const list = from && named("playlists", from.playlist);
  const cue = list?.items[from.at];
  if (!cue || app.link !== "up") return;
  const { playlist, at } = from;
  const open = app.pick.from?.playlist === playlist && app.pick.from.at === at ? app.pick.cue : null;
  const live = app.liveFrom?.playlist === playlist && app.liveFrom.at === at ? app.liveFrom : null;
  if (!await takeOut(playlist, at)) return;
  const back = async () => {
    let stored;
    try {
      stored = await invoke("playlist_add", { id: playlist, cue, at });
    } catch (fault) {
      showError(faultText(fault));
      return false;
    }
    storePlaylist(stored, inserted(at));
    if (live && !app.liveFrom && cueKey(liveCue()?.cue) === live.key) keepLiveFrom(live);
    if (open && app.pick.cue === open && !app.pick.from) pickCue(cue, { playlist, at });
    return true;
  };
  offerPlUndo(`Removed ${cueLabel(cue)} from ${list.name}. ⌘Z puts it back.`, back, `Put ${cueLabel(cue)} back in ${list.name}`);
}

function sheetError(box, fault) {
  box.textContent = fault ? faultText(fault) : "";
  box.hidden = !fault;
}

// A clock past zero reads red, as ProPresenter's do.
function putClock(clock, reading) {
  put(clock, reading?.text ?? "");
  clock.classList.toggle("over", (reading?.seconds ?? 0) < 0);
}

// The media bin's Timers tab has a row per started timer; clicking one opens the Timers sheet.
function renderLiveTimers() {
  const ids = app.timers.map((t) => `${t.timer}:${t.name}`).join("|");
  $("#liveTimers").hidden = !app.timers.length;
  $("#timersNone").hidden = !!app.timers.length;
  if ($("#liveTimerRows").dataset.ids !== ids) {
    $("#liveTimerRows").dataset.ids = ids;
    $("#liveTimerRows").replaceChildren(...app.timers.map((t) => {
      const row = el("button", { className: "timrow", type: "button", title: "Open Timers" },
        el("span", { className: "name" }, t.name), el("span", { className: "clock" }));
      row.dataset.timer = t.timer;
      row.addEventListener("click", openTimers);
      return row;
    }));
  }
  for (const row of $("#liveTimerRows").children) {
    const reading = app.timers.find((t) => t.timer === row.dataset.timer);
    putClock(row.querySelector(".clock"), reading);
    row.classList.toggle("paused", !reading?.running);
    if (reading) announce(`timer ${reading.timer}`, `${reading.name}: ${!reading.running ? "stopped" : reading.seconds < 0 ? "past zero" : "running"}`, true);
  }
  renderOnAir();
}

// The blank a timer's Show on screens message holds, so the engine fills it in as the timer counts.
function timerBlank(timer) {
  const fits = (name) => /^\p{L}[\p{L}\p{N} _]*$/u.test(name) && [...name].length <= 32 && name === name.trimEnd();
  return fits(timer.name) ? timer.name : fits(timer.id) ? timer.id : null;
}

async function showTimer(timer) {
  try {
    const message = await invoke("timer_message", { timer: timer.id });
    sheetError($("#timerErr"), await send({ area: "live", type: "show_message", message: message.id, values: {} }));
  } catch (fault) {
    sheetError($("#timerErr"), fault);
  }
}

function renderTimers() {
  renderLiveTimers();
  if (!$("#sheetTimers").open) return;
  const list = app.timerList;
  const timers = list?.list ?? [];
  emptyInto("timer", !list ? ["Loading", ""] : list.fault ? ["Can't read the timers", faultText(list.fault)]
    : !timers.length ? ["No timers yet", "Make one below, like a countdown from 5:00 before the service starts."] : null);
  renderTimerNew();
  $("#timStarter").hidden = !list || !!list.fault || !!timers.length || !!app.timEdit;
  $("#timStarter").disabled = app.link !== "up";
  const reading = (id) => app.timers.find((t) => t.timer === id);
  const busy = app.link !== "up" || app.sending;
  const key = JSON.stringify([timers, timers.map((t) => reading(t.id)?.running ?? null), busy, locked(), app.timEdit]);
  if (app.drawn.timers !== key) {
    app.drawn.timers = key;
    $("#timerList").replaceChildren(...timers.map((timer) => {
      const r = reading(timer.id);
      const act = (label, type, off) => {
        const button = el("button", { className: "btn sm", type: "button", disabled: busy || off }, label);
        button.dataset.act = type;
        button.addEventListener("click", () => timerSend(type, timer.id));
        return button;
      };
      const counts = timer.kind.type !== "count_up";
      const blank = timerBlank(timer);
      const show = el("button", { className: "btn sm", type: "button", disabled: busy || !blank,
        title: blank ? "Show this countdown on the audience screens" : "Rename this timer with letters, digits and spaces to show it on screens" }, "Show on screens");
      show.dataset.act = "show";
      show.addEventListener("click", () => showTimer(timer));
      const add = el("button", { className: "btn sm", type: "button", disabled: busy, title: "Put this countdown in a playlist, as an item that counts on the screens" }, "Add to playlist");
      add.dataset.to = "playlist";
      add.addEventListener("click", () => { $("#sheetTimers").close(); openPlaylistSheet({ kind: "timer", timer: timer.id }); });
      const del = el("button", { className: "btn sm danger", type: "button", disabled: busy || locked(), title: "Take this timer out of the Timers list" }, "Delete");
      del.dataset.act = "delete";
      del.addEventListener("click", () => deleteTimer(timer));
      const edit = el("button", { className: "btn sm", type: "button", disabled: busy || locked(), title: "Change this timer's name or setting" }, "Edit");
      edit.dataset.act = "edit";
      edit.addEventListener("click", () => editTimer(timer));
      const line = el("div", {},
        el("div", { className: "grow" }, el("div", { className: "k" }, timer.name), el("div", { className: "v" }, timerLine(timer))),
        idTag(timer.id),
        el("span", { className: "clock" }),
        el("div", { className: "timacts" },
          act(r && !r.running && (r.seconds > 0 || timer.kind.type !== "countdown") ? "Carry on" : "Start", "start_timer", r?.running),
          act("Stop", "stop_timer", !r?.running),
          act("Reset", "reset_timer", !r),
          ...(counts ? [el("span", { className: "spacer" }), add, show] : []),
          edit,
          del));
      line.dataset.timer = timer.id;
      return line;
    }));
  }
  for (const line of $("#timerList").children) putClock(line.querySelector(".clock"), reading(line.dataset.timer));
}

const TIMER_VALUE = { countdown: ["How long", "5:00"], time_of_day: ["What time", "10:30"], count_up: null };

// At zero's choice for a countdown that is a playlist item; no playlist id starts with a dash.
const NEXT_ITEM = "-next";

function renderTimerNew() {
  const editing = !!app.timEdit;
  $("#timNewLab").textContent = editing ? "Edit timer" : "New timer";
  $("#timCancel").hidden = !editing;
  $("#timAdd").textContent = editing ? "Save changes" : "Add timer";
  for (const button of $$("#timKinds button")) button.setAttribute("aria-pressed", String(button.dataset.kind === app.timKind));
  const value = TIMER_VALUE[app.timKind];
  $("#timValueField").hidden = !value;
  $("#timZeroRow").hidden = !value;
  const then = $("#timNewThen").value;
  const playlists = shelfList("playlists");
  const options = [["", "Nothing else happens"], [NEXT_ITEM, "Puts the playlist's next item up, as a playlist item"], ...playlists.map((p) => [p.id, `Fades the music and starts ${p.name}`])];
  if (app.drawn.timThen !== JSON.stringify(options)) {
    app.drawn.timThen = JSON.stringify(options);
    $("#timNewThen").replaceChildren(...options.map(([id, label]) => el("option", { value: id }, label)));
    $("#timNewThen").value = then === NEXT_ITEM || playlists.some((p) => p.id === then) ? then : "";
  }
  if (value) {
    $("#timValueLab").textContent = value[0];
    $("#timNewValue").placeholder = value[1];
  }
  $("#timAdd").disabled = app.link !== "up" || !$("#timNewName").value.trim() || (value && !$("#timNewValue").value.trim());
}

// "5:00", "1:30:00" or "5" (minutes) as seconds; "10:30", "6:15pm" or "6pm" as a 24-hour HH:MM.
function timerKindTyped() {
  const typed = $("#timNewValue").value.trim().toLowerCase();
  if (app.timKind === "count_up") return { type: "count_up" };
  if (app.timKind === "countdown") {
    const parts = typed.split(":").map((part) => (/^\d+$/.test(part) ? Number(part) : NaN));
    if (parts.length > 3 || parts.some(Number.isNaN)) throw { detail: "Write how long as minutes:seconds, like 5:00" };
    return { type: "countdown", seconds: parts.length === 1 ? parts[0] * 60 : parts.reduce((total, part) => total * 60 + part, 0) };
  }
  const time = /^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$/.exec(typed);
  let hour = time ? Number(time[1]) : NaN;
  const minute = time ? Number(time[2] ?? 0) : NaN;
  if (time?.[3]) hour = hour === 12 ? (time[3] === "am" ? 0 : 12) : hour + (time[3] === "pm" ? 12 : 0);
  if (!(hour < 24 && minute < 60) || (time?.[3] && Number(time[1]) > 12)) throw { detail: "Write the time like 10:30 or 6:15pm" };
  return { type: "time_of_day", at: `${String(hour).padStart(2, "0")}:${String(minute).padStart(2, "0")}` };
}

async function addTimer() {
  if ($("#timAdd").disabled) return;
  let kind;
  try {
    kind = timerKindTyped();
  } catch (fault) {
    sheetError($("#timNewErr"), fault);
    return;
  }
  const go = kind.type === "count_up" ? "" : $("#timNewThen").value;
  // The form shows only which playlist, so one left as it was keeps its item and its fade.
  const stored = app.timerList?.list?.find((timer) => timer.id === app.timEdit);
  const atZero = stored && kind.type !== "count_up" && go === app.timThen ? stored.at_zero ?? null
    : go === NEXT_ITEM ? { next: true } : go ? { go: { playlist: go, at: 0 }, fade_music_ms: 3000 } : null;
  const overrun = kind.type === "count_up" ? null : $("#timNewOverrun").value;
  await storeTimer($("#timNewName").value.trim(), kind, atZero, overrun);
}

// The timer most churches run first, so an empty Timers sheet is one click from a sermon clock.
function addSermonTimer() {
  storeTimer("Sermon", { type: "countdown", seconds: 30 * 60 });
}

function clearTimerForm() {
  app.timEdit = null;
  app.timKind = "countdown";
  $("#timNewName").value = "";
  $("#timNewValue").value = "";
  $("#timNewOverrun").value = "count_on";
  $("#timNewThen").value = "";
  sheetError($("#timNewErr"), null);
  app.drawn.timers = "";
  renderTimers();
}

function editTimer(timer) {
  if (locked() || app.link !== "up") return;
  app.timEdit = timer.id;
  app.timKind = timer.kind.type;
  $("#timNewName").value = timer.name;
  $("#timNewValue").value = timer.kind.type === "countdown" ? clockText(timer.kind.seconds)
    : timer.kind.type === "time_of_day" ? timer.kind.at : "";
  $("#timNewOverrun").value = timer.overrun === "stop" ? "stop" : "count_on";
  const then = timer.at_zero?.next ? NEXT_ITEM : (timer.at_zero?.go?.playlist ?? "");
  sheetError($("#timNewErr"), null);
  app.drawn.timers = "";
  renderTimers();
  $("#timNewThen").value = then === NEXT_ITEM || shelfList("playlists").some((p) => p.id === then) ? then : "";
  app.timThen = $("#timNewThen").value;
  $("#timNewName").focus();
}

async function storeTimer(name, kind, atZero = null, overrun = null) {
  let made;
  try {
    made = app.timEdit
      ? await invoke("timer_update", { id: app.timEdit, name, kind, atZero, overrun })
      : await invoke("timer_add", { name, kind, atZero, overrun });
  } catch (fault) {
    sheetError($("#timNewErr"), fault);
    return false;
  }
  sheetError($("#timNewErr"), null);
  const rest = (app.timerList?.list ?? []).filter((timer) => timer.id !== made.id);
  app.timerList = { list: [...rest, made].sort((a, b) => a.id.localeCompare(b.id)) };
  app.timerNames = new Map(app.timerNames ?? []).set(made.id, made.name);
  app.timEdit = null;
  app.timKind = "countdown";
  $("#timNewName").value = "";
  $("#timNewValue").value = "";
  $("#timNewOverrun").value = "count_on";
  $("#timNewThen").value = "";
  app.drawn.timers = "";
  renderTimers();
  return true;
}

async function timerSend(type, timer) {
  sheetError($("#timerErr"), await send({ area: "live", type, timer }));
}

async function deleteTimer(timer) {
  if (locked() || app.link !== "up") return;
  await deleteOffered("timers", timer, $("#timerErr"), () => invoke("timer_delete", { id: timer.id }), (gone) => invoke("timer_restore", { gone }), async () => {
    const list = (await invoke("timers")).timers;
    app.timerList = { list };
    app.timerNames = new Map(list.map((one) => [one.id, one.name]));
    app.drawn.timers = "";
    renderTimers();
  });
}

// Deletes an item that isn't on screen or running, once asked when something still uses it, then offers it back
// with Undo. `reload` reads its list again after either; a delete that's refused says why in `box`, and one that
// didn't happen answers false.
async function deleteOffered(shelf, { id, name }, box, remove, restore, reload) {
  const held = heldBy(shelf, id, name);
  sheetError(box, held);
  if (held) return false;
  let gone;
  try {
    if (!(await mayDelete(shelf, id))) return false;
    gone = await remove();
    await reload();
  } catch (fault) {
    sheetError(box, fault);
    return false;
  }
  toast(`Deleted ${name}`, async () => {
    try {
      await restore(gone);
      await reload();
    } catch (fault) {
      return toast(faultText(fault));
    }
    toast(`Put back ${name}`);
  });
  return true;
}

// Keeps an edit that's replaced or closed unsaved a click away; `from` is the draft as it began, as JSON.
function offerDraft(draft, from, sheet, again) {
  if (!draft || JSON.stringify(draft) === from) return;
  toast(`${draft.name.trim() || "What you were making"} wasn't saved`, () => {
    if (heldByLock()) return;
    if (!sheet.open) sheet.showModal();
    again();
  }, null, "Keep editing");
}

async function openTimers() {
  if (app.link !== "up") return;
  app.timerList = null;
  app.timEdit = null;
  sheetError($("#timerErr"), null);
  sheetError($("#timNewErr"), null);
  $("#sheetTimers").showModal();
  renderTimers();
  try {
    app.timerList = { list: (await invoke("timers")).timers };
  } catch (fault) {
    app.timerList = { fault };
  }
  renderTimers();
}

// A macro step in a few words, from its command type, like "start timer".
// A saved macro's steps in the words the step picker uses for them.
function stepWords(command) {
  if (command?.type === "set_loop") {
    return !command.on ? "stop looping" : command.soft ? "soft loop" : "loop";
  }
  const words = macroStepKind(String(command?.type ?? "step")).label.toLowerCase();
  let what = command?.timer ?? command?.message ?? command?.look ?? command?.layout ?? command?.media
    ?? command?.text ?? command?.name;
  if (command?.type === "show_cue" && command.cue) {
    what = [named("playlists", command.from?.playlist)?.name, cueLabel(command.cue)].filter(Boolean).join(" · ");
  }
  if (what == null && command?.type === "seek" && command.position_ms != null) what = `${command.position_ms} ms`;
  if (what == null && command?.type === "set_transition" && command.screen) {
    const move = command.kind ? { kind: command.kind, ms: command.ms ?? 500 } : null;
    what = move ? `${command.screen} ${moveText(move)}` : command.screen;
  }
  if (command?.type === "clear") what = layersCleared(command.layers);
  return typeof what === "string" ? `${words} ${what.length > 24 ? `${what.slice(0, 24)}…` : what}${stepGone(command) ? " (deleted)" : ""}` : words;
}

// What a clear takes off; one that names no layers leaves messages, props and lower thirds up.
function layersCleared(layers) {
  return layers == null ? "slide and media" : Array.isArray(layers) ? layers.join(", ").replaceAll("_", " ") : layers;
}

// The id a macro's step names that's no longer stored; none while its list still loads.
function stepGone(step) {
  const lists = {
    timer: app.macTimers, message: app.macMessages, look: own.stored?.list && everyLook(),
    layout: (step.type === "show_text" ? lay : stl).stored?.list, media: app.library.media?.list,
  };
  return Object.entries(lists).find(([field, list]) => step[field] && list && !list.some(({ id }) => id === step[field]))?.[0] ?? null;
}

// What a step holds that its picker doesn't list, as an option of its own, so opening a macro never changes it.
function stepHeld(step, picked) {
  if (step.show) return `${cueLabel(step.show.cue)}${step.show.from ? " (not in the playlist now)" : ""}`;
  if (step.layers === "stored") return layersCleared(step.stored.layers);
  return stepGone(step) ? `${picked} (deleted)` : named("media", picked)?.name ?? picked;
}

// Freeze and All screens are pinned at the top: they are the switches in the live column.
const PINNED_MACROS = [
  { id: "freeze", name: "Freeze", what: "Screens hold what they show", on: () => app.screens.frozen, tog: "#freezeTog" },
  { id: "all-screens", name: "All screens", what: "Slides go to Stage as well", on: () => app.screens.look.stage === "audience", tog: "#allTog" },
];

// Hard / soft / off choices for a set_loop step; soft dissolves across the loop point.
const LOOP_PICKS = [
  { id: "on", name: "Loop" },
  { id: "soft", name: "Soft loop" },
  { id: "off", name: "Stop looping" },
];

// Clear's layer picker: All as ProPresenter's Clear All, or F2 / F3 / F5 as ClearLayers Some.
const MACRO_CLEAR_LAYERS = [
  { id: "all", name: "All" },
  { id: "slide", name: "Slide" },
  { id: "media", name: "Media" },
  { id: "audio", name: "Audio" },
];

// Steps a volunteer can stack when making a macro in the sheet.
const MACRO_STEP_KINDS = [
  { type: "clear", label: "Clear", needs: "layer" },
  { type: "clear_message", label: "Clear message" },
  { type: "clear_stage_note", label: "Clear stage note" },
  { type: "clear_prop", label: "Clear prop", may: "prop" },
  { type: "clear_lower_third", label: "Clear lower third" },
  { type: "show_prop", label: "Show prop", needs: "prop" },
  { type: "show_cue", label: "Show cue", needs: "playlist item" },
  { type: "next", label: "Next" },
  { type: "back", label: "Back" },
  { type: "freeze", label: "Freeze" },
  { type: "unfreeze", label: "Unfreeze" },
  { type: "play", label: "Play" },
  { type: "pause", label: "Pause" },
  { type: "stop", label: "Stop" },
  { type: "seek", label: "Seek", needs: "position" },
  { type: "start_timer", label: "Start timer", needs: "timer" },
  { type: "stop_timer", label: "Stop timer", needs: "timer" },
  { type: "reset_timer", label: "Reset timer", needs: "timer" },
  { type: "show_message", label: "Show message", needs: "message" },
  { type: "show_text", label: "Show words", needs: "text" },
  { type: "show_lower_third", label: "Show lower third", needs: "name" },
  { type: "start_recording", label: "Start recording" },
  { type: "stop_recording", label: "Stop recording" },
  { type: "start_stream", label: "Start streaming" },
  { type: "stop_stream", label: "Stop streaming" },
  { type: "stage_note", label: "Stage note", needs: "text" },
  { type: "use_look", label: "Use look", needs: "look" },
  { type: "set_stage_layout", label: "Set stage layout", needs: "layout" },
  { type: "set_loop", label: "Set loop", needs: "loop" },
  { type: "set_look", label: "Set look", needs: "layers" },
  // Screen + cut/dissolve (and the other Live column styles), as Screens' Transition popover sends.
  { type: "set_transition", label: "Set transition", needs: "screen" },
  { type: "send_midi", label: "Send MIDI", needs: "midi" },
  { type: "send_dmx", label: "Send DMX", needs: "dmx" },
  { type: "recall_look", label: "Recall lighting look", needs: "dmxlook" },
];

function macroStepKind(type) {
  return MACRO_STEP_KINDS.find((kind) => kind.type === type) ?? { type, label: type.replaceAll("_", " ") };
}

// Where a show_cue's item is in its playlist now, as the step picker's option value.
function cuePlaceId(command) {
  const same = macroPicks("playlist item").filter((one) => one.playlist === command?.from?.playlist && cueKey(one.cue) === cueKey(command.cue));
  return (same.find((one) => one.at === command.from.at) ?? same[0])?.id ?? "stored";
}

// What a pick in a Show cue step puts up. The step holds the cue, not its place, so a playlist put in a new
// order never swaps it, and the item it already shows keeps its slide.
function cuePicked(step, place) {
  const kept = [step.show, step.stored].find((one) => one && cuePlaceId(one) === place);
  const pick = macroPicks("playlist item").find((one) => one.id === place);
  return kept ?? (pick && { cue: pick.cue, slide: 0, from: { playlist: pick.playlist, at: pick.at } });
}

function stepCommand(step) {
  // The sheet edits a few fields; the rest of a stored step is saved back as it was.
  const command = { ...step.stored, area: step.stored?.area ?? "live", type: step.type };
  // A message's filled-in words belong to that message.
  if (step.message !== step.stored?.message) delete command.values;
  if (step.timer) command.timer = step.timer;
  if (step.message) command.message = step.message;
  if (step.look) command.look = step.look;
  if (step.layout) command.layout = step.layout;
  if (step.text != null) command.text = step.text;
  const kind = macroStepKind(step.type);
  if (kind.needs === "name") {
    command.name = (step.name ?? "").trim();
    const second = (step.second ?? "").trim();
    if (second) command.second = second;
    else delete command.second;
  }
  if (kind.needs === "loop") {
    const mode = step.loop || "off";
    command.on = mode !== "off";
    if (mode === "soft") command.soft = true;
    else delete command.soft;
  }
  if (kind.needs === "position") {
    command.position_ms = Math.max(0, Math.round(Number(step.position_ms) || 0));
    delete command.look;
    delete command.audience;
    delete command.stream;
  }
  if (kind.needs === "layers") {
    command.audience = { ...(step.audience ?? ALL_LAYERS) };
    command.stream = { ...(step.stream ?? ALL_LAYERS) };
    delete command.look;
    delete command.position_ms;
  }
  // Same shape as the Live column: { area, type, screen, ...moveOf(style) }.
  if (kind.needs === "screen") {
    command.screen = step.screen;
    Object.assign(command, moveOf(step.move) ?? {});
  }
  if (kind.needs === "midi") {
    command.kind = step.kind ?? "note_on";
    command.channel = step.channel ?? 1;
    if (command.kind === "mmc") command.mmc = step.mmc ?? "play";
    else command.number = step.number ?? 0;
    if (command.kind === "note_on" || command.kind === "control") command.value = step.value ?? 127;
    if (step.device) command.device = step.device;
  }
  if (kind.needs === "dmx") command.channels = step.channels ?? [{ channel: 1, value: 255 }];
  if (kind.needs === "dmxlook") command.look = step.look ?? "";
  if (kind.needs === "layer") {
    // Match LiveCmd ClearLayers: `"all"`, or a one-layer list for slide / media / audio.
    if (step.layers !== "stored") command.layers = step.layers === "all" ? "all" : [step.layers];
  }
  if (kind.needs === "prop" && step.media !== step.stored?.media) Object.assign(command, propShow(step.media));
  else if (kind.may === "prop" && step.media) command.media = step.media;
  else if (kind.may === "prop") delete command.media;
  else if (kind.needs === "playlist item") {
    const now = macroPicks("playlist item").find((one) => one.id === cuePlaceId(step.show));
    Object.assign(command, step.show, now && { from: { playlist: now.playlist, at: now.at } });
  }
  return command;
}

function resetMacDraft() {
  app.macDraft = { name: "", steps: [], edit: null };
  app.macFrom = JSON.stringify(app.macDraft);
  $("#macNewName").value = "";
  sheetError($("#macNewErr"), null);
}

function leaveMacDraft() {
  const { macDraft, macFrom } = app;
  offerDraft(macDraft, macFrom, $("#sheetMacros"), () => {
    Object.assign(app, { macDraft, macFrom });
    app.drawn.macros = "";
    renderMacros();
  });
}

function macroDraftReady() {
  const draft = app.macDraft;
  return !!draft.name.trim() && draft.steps.length > 0
    && draft.steps.every((step) => {
      // Show words has no menu to pick another layout from, so a deleted one doesn't hold Save.
      if (stepGone(step) && step.type !== "show_text") return false;
      const needs = macroStepKind(step.type).needs;
      if (needs === "timer") return !!step.timer;
      if (needs === "message") return !!step.message;
      if (needs === "look") return !!step.look;
      if (needs === "layout") return !!step.layout;
      if (needs === "prop") return !!step.media;
      if (needs === "text") return !!(step.text && step.text.trim());
      if (needs === "playlist item") return !!step.show;
      if (needs === "name") return !!(step.name && step.name.trim());
      if (needs === "loop") return !!step.loop;
      if (needs === "position") return Number.isFinite(step.position_ms) && step.position_ms >= 0;
      if (needs === "layers") return !!step.audience && !!step.stream;
      if (needs === "screen") return !!step.screen && !!step.move;
      if (needs === "layer") return !!step.layers;
      return true;
    });
}

function renderMacroDraft() {
  const draft = app.macDraft;
  const editing = !!draft.edit;
  $("#macNewLab").textContent = editing ? "Edit macro" : "New macro";
  $("#macCancel").hidden = !editing;
  $("#macSave").textContent = editing ? "Save changes" : "Save macro";
  const kind = $("#macStepKind");
  if (kind.options.length !== MACRO_STEP_KINDS.length) {
    kind.replaceChildren(...MACRO_STEP_KINDS.map((k) => el("option", { value: k.type }, k.label)));
  }
  const busy = app.link !== "up";
  $("#macSave").disabled = busy || !macroDraftReady();
  $("#macStepAdd").disabled = busy;
  $("#macSteps").replaceChildren(...draft.steps.map((step, index) => {
    const kindInfo = macroStepKind(step.type);
    const remove = el("button", { className: "btn sm", type: "button", disabled: busy }, "Remove");
    remove.addEventListener("click", () => {
      app.macDraft.steps = draft.steps.filter((_, i) => i !== index);
      app.drawn.macros = "";
      renderMacros();
    });
    const row = el("div", {},
      el("div", { className: "grow" }, el("div", { className: "k" }, `${index + 1}. ${kindInfo.label}`)),
      remove);
    row.dataset.step = String(index);
    const picks = kindInfo.needs ?? kindInfo.may;
    if (picks === "position") {
      const field = el("input", { className: "input", type: "number", min: "0", step: "1",
        value: step.position_ms ?? 0, placeholder: "Position (ms)", autocomplete: "off" });
      field.dataset.position = "";
      field.addEventListener("input", () => {
        const ms = Number(field.value);
        step.position_ms = Number.isFinite(ms) ? Math.max(0, Math.round(ms)) : undefined;
        $("#macSave").disabled = app.link !== "up" || !macroDraftReady();
      });
      field.addEventListener("change", () => field.dispatchEvent(new Event("input")));
      row.append(field);
    } else if (picks === "layers") {
      const layersFor = (screen) => el("div", { className: "checks", role: "group", ariaLabel: `${screen} shows` },
        ...Object.entries(LAYER_NAMES).map(([layer, label]) => {
          const button = el("button", { type: "button", className: "check", disabled: busy }, label);
          button.dataset.screen = screen;
          button.dataset.layer = layer;
          button.setAttribute("aria-pressed", String(!!step[screen]?.[layer]));
          button.addEventListener("click", () => {
            step[screen] = { ...step[screen], [layer]: !step[screen][layer] };
            app.drawn.macros = "";
            renderMacros();
          });
          return button;
        }));
      row.append(
        el("div", { className: "grow" }, el("div", { className: "small" }, "Audience"), layersFor("audience")),
        el("div", { className: "grow" }, el("div", { className: "small" }, "Stream"), layersFor("stream")));
    } else if (picks === "midi") {
      const kind = el("select", { className: "input" },
        ...[["note_on", "Note on"], ["note_off", "Note off"], ["program", "Program change"], ["control", "Control change"], ["mmc", "MMC"]].map(([value, label]) => {
          const option = el("option", { value }, label);
          if ((step.kind ?? "note_on") === value) option.selected = true;
          return option;
        }));
      const number = el("input", { className: "input", type: "number", min: "0", max: "127", value: step.number ?? 60 });
      kind.addEventListener("change", () => { step.kind = kind.value; $("#macSave").disabled = app.link !== "up" || !macroDraftReady(); });
      number.addEventListener("input", () => { step.number = Number(number.value); $("#macSave").disabled = app.link !== "up" || !macroDraftReady(); });
      row.append(kind, number);
    } else if (picks) {
      const picked = step.timer ?? step.message ?? step.look ?? step.layout ?? step.media ?? (step.show && cuePlaceId(step.show)) ?? step.loop ?? step.screen ?? step.layers;
      const listed = macroPicks(picks);
      if (picked && !listed.some(({ id }) => id === picked)) listed.push({ id: picked, name: stepHeld(step, picked) });
      const field = picks === "text" || picks === "name"
        ? el("input", { className: "input", type: "text", value: picks === "name" ? (step.name ?? "") : (step.text ?? ""),
          placeholder: picks === "name" ? "Name" : step.type === "stage_note" ? "Wrap up in 5" : "The words to show",
          autocomplete: "off", spellcheck: "false" })
        : el("select", { className: "input" },
          el("option", { value: "" }, kindInfo.may ? `Every ${picks}` : `Pick a ${picks}`),
          ...listed.map((item) => {
            const option = el("option", { value: item.id }, item.name);
            if (item.id === picked) option.selected = true;
            return option;
          }));
      field.addEventListener("input", () => {
        if (picks === "text") step.text = field.value;
        else if (picks === "name") step.name = field.value;
        else if (picks === "timer") step.timer = field.value || undefined;
        else if (picks === "look") step.look = field.value || undefined;
        else if (picks === "layout") step.layout = field.value || undefined;
        else if (picks === "prop") step.media = field.value || undefined;
        else if (picks === "playlist item") step.show = cuePicked(step, field.value);
        else if (picks === "loop") step.loop = field.value || undefined;
        else if (picks === "screen") {
          step.screen = field.value || undefined;
          const styles = step.screen === "clear" ? CLEAR_MOVES : MOVES;
          if (!styles.some(([value]) => value === step.move)) step.move = styles[0]?.[0];
          app.drawn.macros = "";
          renderMacros();
          return;
        }
        else if (picks === "layer") step.layers = field.value || undefined;
        else step.message = field.value || undefined;
        $("#macSave").disabled = app.link !== "up" || !macroDraftReady();
      });
      field.addEventListener("change", () => field.dispatchEvent(new Event("input")));
      row.append(field);
      if (picks === "name") {
        const second = el("input", { className: "input", type: "text", value: step.second ?? "",
          placeholder: "Second line (optional)", autocomplete: "off", spellcheck: "false" });
        second.addEventListener("input", () => {
          step.second = second.value;
          $("#macSave").disabled = app.link !== "up" || !macroDraftReady();
        });
        row.append(second);
      }
      // Style beside the screen, as the Live column's Transition popover pairs them.
      if (picks === "screen") {
        const styles = step.screen === "clear" ? CLEAR_MOVES : MOVES;
        const style = el("select", { className: "input", "aria-label": "Transition style" },
          ...styles.map(([value, label]) => {
            const option = el("option", { value }, label);
            if (value === step.move) option.selected = true;
            return option;
          }));
        style.addEventListener("input", () => {
          step.move = style.value || undefined;
          $("#macSave").disabled = app.link !== "up" || !macroDraftReady();
        });
        style.addEventListener("change", () => style.dispatchEvent(new Event("input")));
        row.append(style);
      }
    }
    return row;
  }));
}

// What a step that needs a timer, a message, a look, a stage layout, a playlist item, a loop mode,
// a screen or a clear layer can pick from.
function macroPicks(needs) {
  if (needs === "timer") return [...app.macTimers ?? []];
  if (needs === "look") return everyLook();
  if (needs === "layout") return (stl.stored?.list ?? []).map(({ id, name }) => ({ id, name }));
  if (needs === "prop") return [...new Set([...app.props, ...app.upProps.map((prop) => prop.media)])].map((id) => named("media", id)).filter(Boolean);
  if (needs === "playlist item") {
    return shelfList("playlists").flatMap((playlist) => playlist.items
      .map((cue, at) => ({ cue, at }))
      .filter(({ cue }) => cue.kind !== "header" && cue.kind !== "placeholder")
      .map(({ cue, at }) => ({
        id: `${playlist.id}@${at}`,
        name: `${playlist.name} · ${cueLabel(cue)}`,
        playlist: playlist.id,
        at,
        cue,
      })));
  }
  if (needs === "loop") return [...LOOP_PICKS];
  if (needs === "screen") return Object.entries(MOVE_SCREENS).map(([id, name]) => ({ id, name }));
  if (needs === "layer") return [...MACRO_CLEAR_LAYERS];
  return [...app.macMessages ?? []];
}

function renderMacros() {
  if (!$("#sheetMacros").open) return;
  const list = app.macroList;
  const macros = list?.list ?? [];
  emptyInto("macro", !list ? ["Loading", ""] : list.fault ? ["Can't read the macros", faultText(list.fault)]
    : !macros.length ? ["No macros of your own yet", "Make one below, like Clear all then start the sermon timer."] : null);
  const busy = app.link !== "up" || app.sending || app.live === null;
  // What's typed or picked in a step stays out of the key: drawing the steps again would take the focus out of them.
  const { edit, steps } = app.macDraft;
  const draftKey = JSON.stringify([edit, steps.length, steps.map(stepGone), ...["timer", "message", "look", "layout", "prop", "playlist item"]
    .map((needs) => macroPicks(needs).map((one) => [one.id, one.name]))]);
  const key = JSON.stringify([macros, macros.map((m) => m.commands.map(stepWords)), PINNED_MACROS.map((m) => m.on()), busy, draftKey]);
  if (app.drawn.macros === key) return;
  app.drawn.macros = key;
  const line = (id, name, what, run, note, stored) => {
    const runBtn = el("button", { className: "btn sm", type: "button", disabled: busy }, "Run");
    runBtn.dataset.act = "run";
    runBtn.addEventListener("click", run);
    const kids = [
      el("div", { className: "grow" }, el("div", { className: "k" }, name, ...(note ? [el("span", { className: "small" }, ` · ${note}`)] : [])), el("div", { className: "v" }, what)),
      ...(stored ? [idTag(id)] : []),
      runBtn,
    ];
    if (stored) {
      const edit = el("button", { className: "btn sm", type: "button", disabled: app.link !== "up" }, "Edit");
      edit.dataset.act = "edit";
      edit.addEventListener("click", () => {
        leaveMacDraft();
        editMacro(stored);
      });
      const del = el("button", { className: "btn sm", type: "button", disabled: app.link !== "up" }, "Delete");
      del.dataset.act = "delete";
      del.addEventListener("click", () => deleteMacro(stored));
      kids.push(edit, del);
    }
    const row = el("div", {}, ...kids);
    row.dataset.macro = id;
    return row;
  };
  $("#macroList").replaceChildren(
    ...PINNED_MACROS.map((m) => line(m.id, m.name, m.what, () => { $(m.tog).click(); $("#sheetMacros").close(); }, m.on() ? "pinned · on" : "pinned")),
    ...macros.map((m) => line(m.id, m.name, m.commands.map(stepWords).join(", "), () => runMacro(m.id), null, m)));
  if ($("#macNewName").value !== app.macDraft.name) $("#macNewName").value = app.macDraft.name;
  renderMacroDraft();
}

function editMacro(stored) {
  app.macDraft = {
    name: stored.name,
    edit: stored.id,
    steps: stored.commands.map((command) => {
      const step = { type: command.type, stored: command };
      if (command.timer) step.timer = command.timer;
      if (command.message) step.message = command.message;
      if (command.look) step.look = command.look;
      if (command.layout) step.layout = command.layout;
      if (command.media) step.media = command.media;
      if (command.text != null) step.text = command.text;
      if (command.type === "show_cue") step.show = command;
      if (command.name != null) step.name = command.name;
      if (command.second != null) step.second = command.second;
      if (command.type === "set_loop") step.loop = !command.on ? "off" : command.soft ? "soft" : "on";
      if (command.position_ms != null) step.position_ms = command.position_ms;
      if (command.type === "set_look") {
        step.audience = { ...(command.audience ?? ALL_LAYERS) };
        step.stream = { ...(command.stream ?? ALL_LAYERS) };
      }
      if (command.type === "set_transition") {
        step.screen = command.screen;
        step.move = moveValue({ kind: command.kind, ms: command.ms ?? 500 });
      }
      if (command.type === "clear") {
        const layers = [command.layers].flat();
        step.layers = layers.length === 1 && MACRO_CLEAR_LAYERS.some((one) => one.id === layers[0]) ? layers[0] : "stored";
      }
      return step;
    }),
  };
  app.macFrom = JSON.stringify(app.macDraft);
  $("#macNewName").value = stored.name;
  sheetError($("#macNewErr"), null);
  app.drawn.macros = "";
  renderMacros();
  $("#macNewName").focus();
}

async function addMacroStep() {
  const type = $("#macStepKind").value;
  const kind = macroStepKind(type);
  const step = { type };
  if (kind.needs === "timer") step.timer = app.macTimers?.[0]?.id;
  if (kind.needs === "message") step.message = app.macMessages?.[0]?.id;
  if (kind.needs === "look") step.look = macroPicks("look")[0]?.id;
  if (kind.needs === "layout") step.layout = macroPicks("layout")[0]?.id;
  if (kind.needs === "prop") step.media = macroPicks("prop")[0]?.id;
  if (kind.needs === "playlist item") step.show = cuePicked(step, macroPicks("playlist item")[0]?.id);
  if (kind.needs === "layer") step.layers = "all";
  if (kind.needs === "text") step.text = "";
  if (kind.needs === "name") step.name = "";
  if (kind.needs === "loop") step.loop = LOOP_PICKS[0]?.id;
  if (kind.needs === "position") step.position_ms = 0;
  if (kind.needs === "layers") {
    step.audience = { ...ALL_LAYERS };
    step.stream = { ...ALL_LAYERS };
  }
  // Audience dissolve 0.5 s, as the engine starts each moving screen.
  if (kind.needs === "screen") {
    step.screen = "audience";
    step.move = "dissolve:500";
  }
  if (kind.needs === "midi") {
    step.kind = "note_on";
    step.channel = 1;
    step.number = 60;
    step.value = 127;
  }
  if (kind.needs === "dmx") {
    step.channels = [{ channel: 1, value: 255 }];
  }
  if (kind.needs === "dmxlook") {
    step.look = "";
  }
  app.macDraft.steps = [...app.macDraft.steps, step];
  app.drawn.macros = "";
  renderMacros();
}

async function saveMacro() {
  if ($("#macSave").disabled) return;
  const name = $("#macNewName").value.trim();
  const commands = app.macDraft.steps.map(stepCommand);
  let made;
  try {
    made = app.macDraft.edit
      ? await invoke("macro_update", { id: app.macDraft.edit, name, commands })
      : await invoke("macro_add", { name, commands });
  } catch (fault) {
    sheetError($("#macNewErr"), fault);
    return;
  }
  sheetError($("#macNewErr"), null);
  app.macroWrites += 1;
  if (app.macroList?.list) {
    const rest = app.macroList.list.filter((m) => m.id !== made.id);
    app.macroList = { list: [...rest, made].sort((a, b) => a.id.localeCompare(b.id)) };
    app.macroNames = new Map(app.macroList.list.map((one) => [one.id, one.name]));
  }
  resetMacDraft();
  app.drawn.macros = "";
  renderMacros();
}

async function deleteMacro({ id, name }) {
  await deleteOffered("macros", { id, name }, $("#macroErr"), () => invoke("macro_delete", { id }), (gone) => invoke("macro_restore", { gone }), async () => {
    app.macroWrites += 1;
    await readMacroList();
    const list = app.macroList.list ?? [];
    app.macroNames = new Map(list.map((one) => [one.id, one.name]));
    if (app.macDraft.edit === id && !list.some((one) => one.id === id)) resetMacDraft();
    app.drawn.macros = "";
    renderMacros();
  });
}

async function runMacro(id) {
  const fault = await send({ area: "live", type: "run_macro", macro: id });
  sheetError($("#macroErr"), fault);
  if (!fault) $("#sheetMacros").close();
}

// The sheet's list of macros, read again when a save or delete lands while it reads, since a save made while the
// list was still loading has no list to add to and the read that crossed it doesn't hold it.
async function readMacroList() {
  const writes = app.macroWrites;
  let read;
  try {
    read = { list: (await invoke("macros")).macros };
  } catch (fault) {
    read = { fault };
  }
  if (app.macroWrites !== writes) return readMacroList();
  app.macroList = read;
}

async function openMacros() {
  if (app.link !== "up") return;
  app.macroList = null;
  app.macTimers = null;
  app.macMessages = null;
  app.drawn.macros = "";
  resetMacDraft();
  sheetError($("#macroErr"), null);
  $("#sheetMacros").showModal();
  renderMacros();
  await readMacroList();
  app.macTimers = await invoke("timers").then((read) => read.timers, () => null);
  app.macMessages = await invoke("messages").then((read) => read.messages, () => null);
  await Promise.all([loadStageLayouts(), loadLayouts()]);
  renderMacros();
}

const IMPORT_KINDS = {
  usr: "songselect", txt: "songselect", cho: "songselect", chordpro: "songselect", chopro: "songselect", crd: "songselect", xml: "songselect",
  pro: "propresenter", pro6: "propresenter", pptx: "pptx", pdf: "pdf",
  png: "image", jpg: "image", jpeg: "image", heic: "image", heif: "image", webp: "image", bmp: "image", tif: "image", tiff: "image",
  mp4: "video", mov: "video", m4v: "video", lpbundle: "bundle", key: "keynote",
  mp3: "audio", m4a: "audio", wav: "audio", aac: "audio", flac: "audio", ogg: "audio", aif: "audio", aiff: "audio",
};
const KEYNOTE_REFUSAL = "LivePresenter can't open Keynote files directly. In Keynote, choose File > Export To > PowerPoint and import that file. Your presenter notes come along. (PDF works too, without notes.)";
// What each choice under Import lets the file picker show.
const IMPORT_ACCEPT = {
  pro: ".pro,.pro6",
  songselect: ".usr,.txt,.cho,.chordpro,.chopro,.crd,.xml",
  pptx: ".pptx,.key",
  pdf: ".pdf",
  bundle: ".lpbundle",
  media: Object.keys(IMPORT_KINDS).filter((ext) => ["image", "video"].includes(IMPORT_KINDS[ext])).map((ext) => `.${ext}`).join(","),
  audio: Object.keys(IMPORT_KINDS).filter((ext) => IMPORT_KINDS[ext] === "audio").map((ext) => `.${ext}`).join(","),
};
$("#edBgFile").accept = IMPORT_ACCEPT.media;
$("#edBgs").addEventListener("click", (event) => { if (event.target.closest("#edBgPick")) $("#edBgFile").click(); });
$("#edBgFile").addEventListener("change", async () => {
  const file = $("#edBgFile").files[0];
  $("#edBgFile").value = "";
  const e = app.edit;
  if (!file || !e) return;
  try {
    const item = await importPictureFile(file);
    if (app.edit !== e) return;
    e.background = item.id;
    renderEditor();
    lookPicked(e);
  } catch (fault) {
    showError(faultText(fault));
  }
});
const MEDIA_SHEET = {
  pptx: ["Import a PowerPoint", "PowerPoint presentation", "Each slide comes in as a picture, with its speaker notes for the stage screen. Theme colors, tables, charts and fonts can come out different from PowerPoint. For an exact copy, choose File > Export > PDF in PowerPoint and import the PDF."],
  keynote: ["Import a Keynote presentation", "Keynote presentation", "Keynote's own files can't be read, so it comes in by way of PowerPoint."],
  pdf: ["Import a PDF", "PDF", "Each page comes in as a picture, fitted to the screen, with any comments on it as speaker notes for the stage screen. It goes in Media, ready to add to a playlist."],
  image: ["Import a picture", "Picture", "It goes in Media, ready to show or add to a playlist."],
  video: ["Import a video", "Video", "It goes in Media, ready to play or add to a playlist."],
  audio: ["Import audio", "Audio", "It goes in Audio, ready to play or add to a playlist."],
  pictures: ["Import a folder of pictures", "Pictures", "Each picture becomes a slide, in name order, fitted to the screen. It goes in Media, ready to add to a playlist."],
};

function mediaShelfFor(kind) {
  return kind === "audio" ? "audio" : "media";
}

function importKind(name) {
  const ext = name.includes(".") ? name.split(".").pop().toLowerCase() : "";
  return IMPORT_KINDS[ext] ?? "songselect";
}

// Pictures and video share the media limit a PowerPoint has.
function importLimit(kind) {
  return app.importLimits[kind] ?? app.importLimits.pptx;
}

function overLimit(file, kind) {
  return { detail: `It's ${megabytes(file.size)}, and the most this kind of file can be is ${megabytes(importLimit(kind))}` };
}

// "verse-1" reads as "Verse 1".
// A cue naming an arrangement the song lacks gets the song's own order, as the engine gives it.
function arrangement(song, cue) {
  const order = song.arrangements?.find((named) => named.name === cue?.arrangement)?.order ?? song.arrangement;
  return order?.length ? order : song.sections.map((s) => s.id);
}

// Each slide's group, the way the engine lays a song out: its arrangement, each section split at
// blank lines. Null when that doesn't account for every slide, so no slide is mislabelled.
function slideGroups(song, list, cue) {
  if (!song || !list) return null;
  const groups = arrangement(song, cue).flatMap((id) => Array(sectionSlides(song, id)).fill(id));
  return groups.length === list.length ? groups : null;
}

// Each shown slide's own label, or null, in the order the cue sings the song.
function slideLabels(song, cue) {
  return arrangement(song, cue).flatMap((id) => {
    const section = song.sections.find((s) => s.id === id);
    return section ? slideSlots(section, "labels", "label") : [];
  });
}

// Each shown slide's own transition where it differs from its group's, or null, in the order the cue
// sings the song.
function slideOwnMoves(song, cue) {
  return arrangement(song, cue).flatMap((id) => {
    const section = song.sections.find((s) => s.id === id);
    if (!section) return [];
    return slideSlots(section, "transitions", "transition").map((own) => own && moveValue(own) !== moveValue(section.transition) ? own : null);
  });
}

// Each shown slide's macro, in the order the cue sings the song.
function slideFires(song, cue) {
  return arrangement(song, cue).flatMap((id) => {
    const section = song.sections.find((s) => s.id === id);
    return section ? slideSlots(section, "macros", "macro") : [];
  });
}

// A mark naming the macro a slide or playlist item runs, so the operator knows before it fires.
function macroMark(id, when) {
  const name = app.macroNames?.get(id) ?? `${id} (deleted)`;
  return el("span", { className: "mac", title: `Runs the macro ${name} ${when}` }, name);
}

// Each shown slide's group and its place in that group, in the order the cue sings the song.
function slidePlaces(song, cue) {
  return arrangement(song, cue).flatMap((id) => Array.from({ length: sectionSlides(song, id) }, (_, at) => ({ id, at })));
}

// The first slide after `index` that isn't disabled, as Next finds it.
function nextOn(off, index) {
  let at = index + 1;
  while (off?.includes(at)) at += 1;
  return at;
}

// A disabled slide stays in the grid, dimmed, and a click leaves it off the screens.
function offCard(card, off) {
  if (!off) return;
  card.setAttribute("aria-disabled", "true");
  card.title = "Disabled: Next and Back skip it. Right-click to enable it.";
}

// Disabling a slide keeps it in the song; Next, Back and an advancing item step over it.
async function switchSlide(cue, i) {
  const place = slidePlaces(app.slides.song, cue)[i];
  if (!place || locked()) return;
  const was = (app.slides.off ?? []).includes(i);
  try {
    const fresh = await invoke("song", { id: cue.song });
    const sections = fresh.sections.map((s) => {
      if (s.id !== place.id) return s;
      const off = was ? (s.off ?? []).filter((n) => n !== place.at) : [...new Set([...(s.off ?? []), place.at])].sort((a, b) => a - b);
      return { ...s, off: off.length ? off : undefined };
    });
    await invoke("song_replace", { song: { ...fresh, sections }, opened: fresh });
  } catch (fault) {
    toast(`The slide wasn't ${was ? "enabled" : "disabled"}: ${faultText(fault)}`);
    return;
  }
  if (app.pick.kind === "cue") loadSlides(app.pick.cue);
}

// A group's list ticks the transition its slides take; when some slide has one of its own, a
// disabled line says how many, or which on a group of one slide, and nothing is ticked.
function groupMoveMenu(at, id, group, moves, apply) {
  const own = moves.filter((move) => moveValue(move) !== moveValue(group));
  const mixed = own.length > 0;
  const said = moves.length === 1 ? `This slide has its own: ${own[0] ? moveText(own[0]) : "Screen's transition"}` : `${own.length} slide${own.length === 1 ? " has its" : "s have their"} own`;
  openMenu(at, [
    { head: `Transition for every ${sectionLabel(id)} slide` },
    ...(mixed ? [{ label: said, disabled: true }] : []),
    ...[["", "Screen's transition"], ...MOVES].map(([value, label]) => ({ label, checked: !mixed && value === moveValue(group), run: () => apply(moveOf(value)) })),
  ]);
}

function groupMoves(section) {
  return slideSlots(section, "transitions", "transition").map((own) => own ?? section.transition ?? null);
}

function cueGroupMenu(at, cue, id) {
  const section = app.slides?.song?.sections.find((s) => s.id === id);
  if (!section) return;
  if (locked()) return openMenu(at, [{ head: `Transition for every ${sectionLabel(id)} slide` }, { label: "The app is locked; unlock it to change transitions", disabled: true }]);
  groupMoveMenu(at, id, section.transition ?? null, groupMoves(section), (move) => setGroupMove(cue, id, move));
}

// The group's transition goes on its section, so slides added to it later take it too, and every
// slide of its own in it gives way. Undo puts back the section's transitions as they were.
async function setGroupMove(cue, id, move) {
  let was;
  try {
    const fresh = await invoke("song", { id: cue.song });
    was = fresh.sections.find((s) => s.id === id);
    await putGroupMoves(fresh, id, move ?? undefined, undefined);
  } catch (fault) {
    toast(`The group's transition wasn't set: ${faultText(fault)}`);
    return;
  }
  if (app.pick.kind === "cue") loadSlides(app.pick.cue);
  const back = async () => {
    try {
      await putGroupMoves(await invoke("song", { id: cue.song }), id, was?.transition, was?.transitions);
    } catch (fault) {
      toast(`The group's transition wasn't put back: ${faultText(fault)}`);
      return false;
    }
    if (app.pick.kind === "cue") loadSlides(app.pick.cue);
    return true;
  };
  offerPlUndo(`Every ${sectionLabel(id)} slide now ${moveVerb(move)}. ⌘Z puts it back.`, back, `Put ${sectionLabel(id)} back to ${movesText(was)}.`);
}

// A section's transitions as an undo names them: "Dissolve 1 s and one slide's own".
function movesText(section) {
  const own = (section?.transitions ?? []).length;
  const base = section?.transition ? moveText(section.transition) : "the screen's transition";
  return own ? `${base} and ${own === 1 ? "one slide's" : `${own} of its slides'`} own` : base;
}

function putGroupMoves(song, id, transition, transitions) {
  const sections = song.sections.map((s) => s.id !== id ? s : { ...s, transition, transitions });
  return invoke("song_replace", { song: { ...song, sections }, opened: song });
}

function editGroupMenu(at, id) {
  const e = app.edit;
  const section = e?.sections.find((s) => s.id === id);
  if (!section) return;
  groupMoveMenu(at, id, section.move, section.slides.map((_, i) => section.moves?.[i] ?? section.move ?? null), (move) => setEditGroupMove(e, section, move));
}

function setEditGroupMove(e, section, move) {
  remember(e);
  section.move = move;
  section.moves = section.slides.map(() => null);
  renderEditor();
  saveEdit();
}

function sectionSlides(song, id) {
  const text = song.sections.find((s) => s.id === id)?.text ?? "";
  return text.split("\n\n").filter((chunk) => chunk.trim()).length;
}

// The keys that go to a group: its first letter, and a verse's number too, so V steps through the
// verses and 2 goes straight to Verse 2.
function groupKeys(id) {
  const label = sectionLabel(id).toLowerCase();
  return [label.charAt(0), /^verse ([1-9])$/.exec(label)?.[1]].filter(Boolean);
}

// The slide a group key goes to in the song on show: where the next group with that key starts
// after the live slide, else the first one; -1 when no group has the key.
function groupSlide(key) {
  const groups = app.mode === "run" && app.pick.kind === "cue" ? slideGroups(app.slides?.song, app.slides?.list, app.pick.cue) : null;
  if (!groups) return -1;
  const live = liveCue();
  const at = live && cueKey(live.cue) === cueKey(app.pick.cue) ? live.index : -1;
  const starts = groups.flatMap((id, i) => (i === 0 || groups[i - 1] !== id) && groupKeys(id).includes(key) ? [i] : []);
  return starts.find((i) => i > at) ?? starts[0] ?? -1;
}

// A slide's number typed in Run, such as 12, waiting for Return; dropped after a pause, as a
// typo shouldn't linger to catch the next Return.
const SLIDE_NUMBER_MS = 3000;
function slideNumberKey(event) {
  if (app.mode !== "run" || app.pick.kind !== "cue" || !(app.slides?.list?.length > 1)) return false;
  if (event.key === "Enter") return Boolean(app.slideNo);
  return /^[0-9]$/.test(event.key) && groupSlide(event.key) < 0;
}

function slideNumber(event) {
  clearTimeout(app.slideNoTimer);
  if (event.key !== "Enter") {
    app.slideNo = `${app.slideNo ?? ""}${event.key}`.slice(-4);
    app.slideNoTimer = setTimeout(() => { app.slideNo = null; renderSlideNo(); }, SLIDE_NUMBER_MS);
    return renderSlideNo();
  }
  const number = Number(app.slideNo);
  const count = app.slides?.list?.length ?? 0;
  app.slideNo = null;
  renderSlideNo();
  if (number < 1 || number > count) return toast(`There's no slide ${number}. This item has ${count}.`);
  if (app.link === "up" && !app.sending) showSlide(app.pick.cue, number - 1, app.pick.from);
}

function renderSlideNo() {
  $("#slideNo").hidden = !app.slideNo;
  put($("#slideNo"), app.slideNo ? `Slide ${app.slideNo} ↩` : "");
}

function showGroup(event) {
  const at = groupSlide(event.key.toLowerCase());
  if (at >= 0 && app.link === "up" && !app.sending) showSlide(app.pick.cue, at, app.pick.from);
}

// Letter and number keys act only where the operator was last working the slides: the item, the Live column or the
// list it came from. A key that misses a text box anywhere else changes nothing on the screens.
const SLIDE_KEY_ZONE = "#cuePane, .livecol, #shelf";
function slideKeysHere() {
  const on = document.activeElement;
  return on && on !== document.body ? !!on.closest(SLIDE_KEY_ZONE) : app.pressedIn !== "elsewhere";
}

for (const type of ["pointerdown", "click"]) {
  document.addEventListener(type, (event) => {
    const at = event.target instanceof Element ? event.target : null;
    app.pressedIn = at?.closest(SLIDE_KEY_ZONE) ? "slides" : "elsewhere";
    app.pressedTile = !!at?.closest(".tile:not([data-kind=audio])");
  }, true);
}

// The key cap a group's chip shows: its verse number, else its first letter.
function groupCap(id) {
  const keys = groupKeys(id);
  return (keys[1] ?? keys[0] ?? "").toUpperCase();
}

// A Jump to chip outlines its group's first slide as next and scrolls to it; Return, Next or its play glyph shows it.
function jumpChip(id, first, end, cue, move, again) {
  const label = sectionLabel(id);
  const cap = groupCap(id);
  const none = !(first < end);
  const jump = groupChip(id, "jump", "button", app.slides.song.sections);
  jump.type = "button";
  jump.title = `Jump to ${label}${cap ? ` (${cap})` : ""}. Return shows it.${move ? ` Every ${label} slide ${moveVerb(move)}.` : ""}`;
  if (move) jump.append(el("span", { className: "mv", role: "img", "aria-label": moveText(move), "data-move": moveText(move) }));
  if (cap && !again) jump.append(el("kbd", { className: "kc" }, cap));
  jump.addEventListener("click", () => aimAt(first));
  jump.addEventListener("contextmenu", (event) => {
    event.preventDefault();
    cueGroupMenu(menuAt(event, jump), cue, id);
  });
  const go = el("button", { className: "go", type: "button", title: `Show ${label} now`, ariaLabel: `Show ${label} now` }, "▶");
  go.dataset.first = String(first);
  go.hidden = first !== aimedSlide();
  go.addEventListener("click", () => { if (app.link === "up" && !app.sending) showSlide(cue, first, app.pick.from); });
  if (none) jump.dataset.none = go.dataset.none = "1";
  return el("span", { className: "ach" }, jump, go);
}

// The slide picked with Jump to in the item on show, or -1.
function aimedSlide() {
  const aim = app.aim;
  return aim && app.pick.kind === "cue" && aim.key === cueKey(app.pick.cue) && aim.from?.playlist === app.pick.from?.playlist && aim.from?.at === app.pick.from?.at ? aim.index : -1;
}

function aimAt(index) {
  app.aim = { key: cueKey(app.pick.cue), from: app.pick.from, index };
  markPick();
  renderButtons();
  $(`#cueSlides .card[data-index="${index}"]`)?.scrollIntoView({ block: "nearest" });
}

// Return shows the slide picked with Jump to, or does what a second click on the picked tile does.
function showPicked() {
  if (app.link !== "up" || app.sending) return;
  const at = aimedSlide();
  if (at >= 0) return showSlide(app.pick.cue, at, app.pick.from);
  putUp(app.pick.cue);
}

function tilePicked() {
  const cue = app.pick.kind === "cue" ? app.pick.cue : null;
  const kind = cue?.kind === "media" ? named("media", cue.media)?.kind : cue?.kind === "input" ? "input" : null;
  return app.pressedTile && !!kind && kind !== "audio" && cueKey(liveCue()?.cue) !== cueKey(cue);
}

// On a focused chip or tile that isn't the pick, Return is its own click, which picks it.
function returnShows() {
  const button = document.activeElement?.closest("button");
  const aimed = slideKeysHere() && aimedSlide() >= 0;
  if (button?.matches(".jump")) return aimed && button.nextElementSibling.dataset.first === String(aimedSlide());
  return button ? button.matches(".tile[aria-current=true]") && tilePicked() : aimed || tilePicked();
}

function editPencil(index) {
  const pen = el("span", { className: "pen", role: "button", title: "Edit words (⌘E)", ariaLabel: "Edit words" }, "✎");
  pen.addEventListener("click", (event) => {
    event.stopPropagation();
    quickEdit(index);
  });
  return pen;
}

function groupKind(id) {
  const label = sectionLabel(id);
  return /^verse/i.test(label) ? "verse" : /^(chorus|bridge|tag)/i.exec(label)?.[1].toLowerCase() ?? "other";
}

// A group the song gives a colour of its own shows in it; the rest take their kind's.
function groupChip(id, className = "", tag = "span", sections = null) {
  const chip = el(tag, { className }, sectionLabel(id));
  const own = sections?.find((s) => s.id === id)?.color;
  chip.style.setProperty("--gc", own ?? `var(--g-${groupKind(id)})`);
  if (own) chip.style.setProperty("--gi", inkOn(own));
  return chip;
}

// The caption ink that reads best on a colour, black or white: they contrast alike at a luminance of 0.18.
function inkOn(colour) {
  const [r, g, b] = colour.match(/[\da-f]{2}/gi).map((part) => (parseInt(part, 16) / 255) ** 2.2);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.18 ? "var(--screen-ink)" : "var(--group-ink)";
}

const EDIT_SCREENS = {
  audience: "The slide as the room sees it. Drag a box to move it or a handle to size it; click it again to type. Style a picked box from the bar above the slide.",
  words: "Words only, for the stream's key and fill, shown over a checkerboard where it's clear.",
  stage: "What the people on stage see on this slide, with the next one, drawn by the engine. Switch to Audience to type.",
};
const CHECKERBOARD = "repeating-conic-gradient(#3a3d45 0 25%, #24262d 0 50%) 0 0 / 24px 24px";

// The engine always sets the words overlay in the stream lower-third theme's text, over nothing.
function editLook(e) {
  if (e.screen !== "words") return themeById(shownTheme(e));
  const lower = themeById("lower-third");
  return lower ? { ...lower, background: CHECKERBOARD } : { background: CHECKERBOARD };
}

const GROUPS = ["verse-1", "verse-2", "verse-3", "verse-4", "chorus", "bridge", "tag"];

// The editor works on each section's slides as a list, so an emptied slide keeps its place while typing.
// It opens on the slide `shown` (its place among the picked song's slides in Run), else the live one.
// A song's slide opens in the editor when the song itself is what's shown.
const slideEditable = (cue) => cue?.kind === "song" && app.slides?.song?.id === cue.song;

function openEditor(shown) {
  if (locked()) return;
  closeQuick();
  app.drawn.edProgram = null;
  const song = structuredClone(app.slides.song);
  // Edits the engine doesn't have yet are taken up where they were left.
  const left = app.unsaved.get(song.id);
  app.edit = left ?? {
    song,
    stored: app.slides.song,
    theme: song.theme ?? null,
    background: song.background ?? null,
    transpose: song.transpose ?? 0,
    follow: !song.unfollowed,
    sections: song.sections.map((s) => ({ id: s.id, slides: s.text.split("\n\n").filter((chunk) => chunk.trim()), translation: s.translation ?? "", looks: slideSlots(s, "looks", "items"), labels: slideSlots(s, "labels", "label"), notes: slideSlots(s, "notes", "note"), fires: slideSlots(s, "macros", "macro"), midi: slideSlots(s, "midi", "send"), move: s.transition ?? null, moves: slideSlots(s, "transitions", "transition"), offs: s.text.split("\n\n").filter((chunk) => chunk.trim()).map((_, i) => (s.off ?? []).includes(i) || null), color: s.color ?? null })),
    arrangement: song.arrangement ?? null,
    arrangements: (song.arrangements ?? []).map((named) => ({ name: named.name, order: [...named.order] })),
    arrEdit: null,
    at: [0, 0],
    saved: "",
    saving: null,
    screen: "audience",
    box: null,
    undo: [],
    redo: [],
    typing: null,
  };
  loadCanvasShape();
  const cue = app.pick.cue;
  const from = app.pick.from;
  if (!left && from && cue?.kind === "song" && cue.song === song.id) {
    const e = app.edit;
    e.own = { theme: e.theme, background: e.background };
    e.svc = { playlist: from.playlist, at: from.at, on: Boolean(cue.theme || cue.background) };
    if (e.svc.on) Object.assign(e, { theme: cue.theme ?? e.theme, background: cue.background ?? e.background });
  }
  if (left) left.leaving = false;
  else {
    Object.assign(app.edit, editKept());
    const chords = song.sections.flatMap((s) => (s.chords ?? s.text).split("\n\n").filter((chunk) => chunk.trim()));
    app.edit.chorded = new Map(editRows().map((r, i) => [r.key, chordCount([{ chords: chords[i] }])]));
  }
  const picked = (app.edit.sung[cue?.arrangement] ?? app.edit.sung[""])[shown] ?? editLive()?.key;
  app.edit.at = editRows().find((r) => r.key === picked)?.at ?? app.edit.at;
  editAsText(false);
  setMode("edit");
  typeOnSlide(app.edit);
}

// A song left without a theme of its own follows the church's song theme, so a typo fix doesn't pin
// today's theme onto it; "lyrics" is the engine's starter.
function shownTheme(e) {
  return e.theme ?? app.settings?.song_theme ?? "lyrics";
}

// Each slide's own boxes, label or transition, or null, beside its words.
function slideSlots(section, list, field) {
  const slots = [];
  for (const own of section[list] ?? []) slots[own.slide] = own[field];
  return Array.from(section.text.split("\n\n").filter((chunk) => chunk.trim()), (_, i) => slots[i] ?? null);
}

// What each slide has of its own besides its words, kept in step with them as slides come and go.
const SLIDE_OWN = ["looks", "labels", "moves", "offs", "notes", "fires", "midi", "keys"];

// A slide's key names it while the editor is open, however slides move around it; a copy gets its own.
let slideKeys = 0;

function editRows(e = app.edit) {
  return e.sections.flatMap((s, si) => s.slides.map((text, i) => ({ id: s.id, at: [si, i], text, label: s.labels?.[i] ?? null, note: s.notes?.[i] ?? null, fire: s.fires?.[i] ?? null, midi: s.midi?.[i] ?? null, off: Boolean(s.offs?.[i]), key: s.keys?.[i] })));
}

function editedSong(e) {
  // A blank line would split a slide in two, so one slide's words never hold one.
  const sections = e.sections
    .map((s) => {
      // Each slide keeps its own boxes, label and transition as emptied slides drop out before it.
      const kept = s.slides.map((t, i) => ({ text: t.trim().replace(/\n\s*\n/g, "\n"), items: s.looks?.[i], label: s.labels?.[i], note: s.notes?.[i], macro: s.fires?.[i], send: s.midi?.[i], transition: s.moves?.[i], off: s.offs?.[i] })).filter((k) => k.text);
      const own = (field) => {
        const list = kept.flatMap((k, slide) => (k[field] ? [{ slide, [field]: k[field] }] : []));
        return list.length ? list : undefined;
      };
      const off = kept.flatMap((k, slide) => (k.off ? [slide] : []));
      return { id: s.id, text: kept.map((k) => k.text).join("\n\n"), translation: s.translation?.trim() || undefined, looks: own("items"), labels: own("label"), notes: own("note"), macros: own("macro"), midi: own("send"), transition: s.move || undefined, transitions: own("transition"), off: off.length ? off : undefined, color: s.color || undefined };
    })
    .filter((s) => s.text)
    .map((s) => ({ ...s, theme: e.song.sections.find((o) => o.id === s.id)?.theme, chords: keptChords(e.song, s.id, s.text) }));
  const kept = new Set(sections.map((s) => s.id));
  const look = e.svc?.on ? e.own : e;
  const song = { ...e.song, sections, theme: look.theme ?? undefined, background: look.background ?? undefined, transpose: e.transpose || undefined, unfollowed: e.follow ? undefined : true };
  if (e.arrangement) song.arrangement = e.arrangement.filter((id) => kept.has(id));
  const arrangements = e.arrangements.map((named) => ({ ...named, order: named.order.filter((id) => kept.has(id)) })).filter((named) => named.order.length);
  song.arrangements = arrangements.length ? arrangements : undefined;
  return song;
}

// A theme or background picked while "only in this playlist" is on goes on the playlist item,
// leaving the song as every other service has it.
function lookPicked(e) {
  if (e.svc?.on) saveServiceLook(e);
  else saveEdit(e);
}

async function saveServiceLook(e) {
  const s = e.svc;
  const { at } = s;
  const item = named("playlists", s.playlist)?.items[at];
  e.saved = "Saving";
  $("#edSaved").textContent = e.saved;
  try {
    if (item?.kind !== "song" || item.song !== e.song.id) throw { detail: "The playlist changed since this song was opened from it; open the song from the playlist again." };
    const { theme: _, background: __, ...bare } = item;
    const cue = { ...bare, ...(s.on && e.theme ? { theme: e.theme } : {}), ...(s.on && e.background ? { background: e.background } : {}) };
    const stored = await invoke("playlist_replace", { id: s.playlist, at, cue, was: item });
    storePlaylist(stored, undefined, at);
    if (app.pick.kind === "cue" && app.pick.from?.playlist === s.playlist && app.pick.from.at === s.at) {
      app.pick = { ...app.pick, cue };
      loadSlides(cue);
    }
    e.saved = s.on ? `Saved for ${stored.name} only` : "Saved";
  } catch (fault) {
    e.saved = faultText(fault);
    loadLibrary();
  }
  if (app.edit === e) $("#edSaved").textContent = e.saved;
}

$("#edSvc").addEventListener("change", () => {
  const e = app.edit;
  if (!e?.svc) return;
  e.svc.on = $("#edSvc").checked;
  if (e.svc.on) e.own = { theme: e.theme, background: e.background };
  else {
    Object.assign(e, e.own);
    saveServiceLook(e);
  }
  renderEditor();
});

// Each change is saved at once, so words typed just before the app or the screens stop are kept.
// Saves run one at a time, and typing during a save queues one more with the latest words. One the
// engine never got goes again once the screens answer (see poll).
function saveEdit(e = app.edit) {
  app.unsaved.set(e.song.id, e);
  e.saved = "Saving";
  showSaved(e);
  if (e.saving) { e.again = true; return; }
  e.again = e.unsent = false;
  const kept = editKept(e);
  const song = editedSong(e);
  const back = Boolean(e.back);
  e.back = false;
  // A slide deleted takes its chords with it, which needs no saying.
  const had = editRows(e).reduce((n, r) => n + (e.chorded.get(r.key) ?? 0), 0);
  const saved = had > chordCount(song.sections) ? "Saved. Some chords went with the words you changed" : "Saved";
  e.saving = invoke("song_replace", { song, opened: e.stored, back })
    .then((stored) => { app.liveSlidesFor = ""; Object.assign(e, kept, { stored, fault: null }); editLive(e.sung, e); return saved; },
      (fault) => { e.back ||= back; e.unsent = fault?.kind !== "refused"; e.fault = e.unsent ? null : fault; return faultText(fault); })
    .then((said) => { e.saving = null; if (e.again) saveEdit(e); else editSettled(e, said); });
}

function editSettled(e, said) {
  e.saved = said;
  if (!e.fault && !e.unsent && app.unsaved.get(e.song.id) === e) app.unsaved.delete(e.song.id);
  showSaved(e);
  if (app.mode === "edit" && app.edit === e) return;
  if (app.pick.cue?.song === e.song.id && !app.quick) loadSlides(app.pick.cue);
  tellUnsaved(e);
}

function tellUnsaved(e) {
  if (!e.fault || app.unsaved.get(e.song.id) !== e) return;
  toast(`Your last change to ${e.song.title} isn't saved: ${faultText(e.fault)}`, async () => {
    if (app.mode === "edit" && !closeEditor()) return;
    if (app.pick.cue?.song !== e.song.id) await pickCue({ kind: "song", song: e.song.id });
    if (app.slides?.song?.id === e.song.id) openEditor();
  }, null, "Open", 30000);
}

// A save refused because the song changed elsewhere asks which to keep; one refused for another reason
// says so once the operator goes to leave.
function showSaved(e) {
  if (app.edit !== e) return;
  const clash = e.fault?.code === "song_changed";
  $("#edSaved").textContent = clash ? "Not saved" : e.saved;
  $("#edFault").hidden = !clash && !(e.fault && e.leaving);
  $("#edFaultText").textContent = clash ? "This song was changed somewhere else while you had it open. Your words are here but not saved." : `Your last change isn't saved: ${faultText(e.fault)}`;
  $("#edKeep").hidden = !clash;
  put($("#edTheirs"), clash ? "Use the other version" : "Leave without saving");
}

async function keepMine() {
  const e = app.edit;
  try {
    e.stored = await invoke("song", { id: e.song.id });
    saveEdit(e);
  } catch (fault) {
    showError(faultText(fault));
  }
}

async function dropMine() {
  const e = app.edit;
  e.again = false;
  app.unsaved.delete(e.song.id);
  setMode("run");
  if (app.pick.kind === "cue") await loadSlides(app.pick.cue);
  if (e.fault?.code === "song_changed" && app.slides?.song?.id === e.song.id) openEditor();
}

// Waits until the words typed last are saved, trying once more any the engine never got; the first song whose
// words still aren't, or undefined.
async function settleEdits() {
  for (const e of [...app.unsaved.values()]) {
    if (e.unsent && !e.saving) saveEdit(e);
    while (e.saving) await e.saving;
  }
  return app.unsaved.values().next().value;
}

// The key of each slide the engine shows for the song, in sung order, for its own order under "" and
// for each named arrangement under its name, as a live item may sing either.
function editSung(e = app.edit) {
  const own = e.arrangement?.length ? e.arrangement : e.sections.map((s) => s.id);
  const keys = new Map(e.sections.map((s) => [s.id, s.slides.flatMap((text, i) => {
    const key = ((s.keys ??= [])[i] ??= ++slideKeys);
    return text.trim() ? [key] : [];
  })]));
  const laid = (order) => order.flatMap((id) => keys.get(id) ?? []);
  return Object.fromEntries([["", laid(own)], ...e.arrangements.map((named) => [named.name, laid(named.order)])]);
}

// The song's sung order and each slide's words by its key, as they are when it's saved.
function editKept(e = app.edit) {
  const sung = editSung(e);
  return { sung, said: new Map(editRows(e).map((r) => [r.key, r.text.trim().replace(/\n\s*\n/g, "\n")])) };
}

// The order the editor's chips show and change: the picked named arrangement, else the song's own.
function editOrder(e) {
  return e.arrangements.find((named) => named.name === e.arrEdit)?.order ?? (e.arrangement?.length ? e.arrangement : e.sections.map((s) => s.id));
}

function setEditOrder(e, order) {
  remember(e);
  const named = e.arrangements.find((one) => one.name === e.arrEdit);
  if (named) named.order = order;
  else e.arrangement = order;
  renderEditor();
  saveEdit();
}

let edDrag = null;
function arrChip(e, id, at, order) {
  const chip = groupChip(id, "", "button", e.sections);
  Object.assign(chip, { type: "button", draggable: true, title: "Drag to move it; Delete takes it out" });
  chip.setAttribute("aria-label", `${sectionLabel(id)}, ${at + 1} of ${order.length}`);
  chip.addEventListener("dragstart", (event) => { edDrag = at; event.dataTransfer?.setData("text/plain", sectionLabel(id)); });
  chip.addEventListener("dragend", () => { edDrag = null; });
  chip.addEventListener("dragover", (event) => { if (edDrag !== null) event.preventDefault(); });
  chip.addEventListener("drop", (event) => {
    event.preventDefault();
    const from = edDrag;
    edDrag = null;
    if (from !== null && from !== at) setEditOrder(e, reordered(order, from, at));
  });
  chip.addEventListener("keydown", (event) => {
    const step = event.altKey ? { ArrowLeft: -1, ArrowRight: 1 }[event.key] : 0;
    if (step && order[at + step]) {
      event.preventDefault();
      event.stopPropagation();
      setEditOrder(e, reordered(order, at, at + step));
      $$("#edArr button:not(.x)")[at + step]?.focus();
    } else if ((event.key === "Delete" || event.key === "Backspace") && order.length > 1) {
      event.preventDefault();
      event.stopPropagation();
      setEditOrder(e, order.filter((_, i) => i !== at));
    }
  });
  const remove = el("button", { className: "x", type: "button", title: "Take it out of the arrangement", disabled: order.length < 2 }, "✕");
  remove.setAttribute("aria-label", `Remove ${sectionLabel(id)}, ${at + 1} of ${order.length}`);
  remove.addEventListener("click", () => setEditOrder(e, order.filter((_, i) => i !== at)));
  return el("span", { className: "ach" }, chip, remove);
}

function reordered(list, from, to) {
  const out = [...list];
  out.splice(to, 0, ...out.splice(from, 1));
  return out;
}

function newArrangement() {
  const e = app.edit;
  const name = $("#edArrName").value.trim();
  const fault = !name ? "Type a name for the arrangement." : e.arrangements.some((named) => named.name.toLowerCase() === name.toLowerCase()) ? "This song already has an arrangement of that name." : e.arrangements.length >= 20 ? "A song keeps at most 20 named arrangements." : null;
  $("#edArrErr").hidden = !fault;
  $("#edArrErr").textContent = fault ?? "";
  if (fault) return;
  remember(e);
  e.arrangements.push({ name, order: [...editOrder(e)] });
  e.arrEdit = name;
  $("#edArrName").value = "";
  renderEditor();
  saveEdit();
}

const liveShown = (live) => [cueKey(live.cue), live.cue.arrangement, live.index].join("#");
const liveKnown = (live) => app.liveAt?.shown === liveShown(live) && app.liveAt.text === live.slide.text;

// Keeps the live slide's place among `list`, its song's slides, as it goes up. The editor keeps it while open.
function noteLive(list) {
  const live = liveCue();
  if (live?.cue.kind !== "song" || (app.mode === "edit" && app.edit.song.id === live.cue.song) || liveKnown(live)) return;
  if (list?.[live.index]?.text === live.slide.text) app.liveAt = { shown: liveShown(live), text: live.slide.text, at: live.index, words: list.map((s) => s.text) };
}

// Where the slide at `at` in the words `was` is in the words `now`, or -1 if it can't be told. Between the
// slides that are the same at either end, it's the one with its words if as many have them as did; with
// fewer, its own words were changed, so it's still in its place if no slide came or went.
function slideNow(was, at, now) {
  const [head, tail] = sameEnds(was, now);
  if (at < head) return at;
  if (at >= was.length - tail) return at + now.length - was.length;
  const alike = (list) => list.flatMap((words, i) => (i >= head && i < list.length - tail && words === was[at] ? [i] : []));
  const had = alike(was);
  const has = alike(now);
  if (has.length >= had.length) return has[had.indexOf(at)];
  return was.length === now.length ? at : -1;
}

// The edited slide that is on screen, and its place in `sung`, or null there once it's gone. It's
// found once each time what's live changes: from where it was last known to be or, if that isn't known, by
// its place in the song as the engine last had it, or by its words where a save has moved it since it went
// up. Its key and which time round it is then hold it.
function editLive(sung, e = app.edit) {
  const live = liveCue();
  if (!e || live?.cue.kind !== "song" || live.cue.song !== e.song.id) return null;
  const order = (by) => by[live.cue.arrangement] ?? by[""];
  const shown = liveShown(live);
  const had = order(e.sung);
  const words = had.map((key) => e.said.get(key));
  if (e.liveShown !== shown) {
    const same = words.flatMap((text, i) => (text === live.slide.text ? [i] : [])).sort((x, y) => Math.abs(x - live.index) - Math.abs(y - live.index));
    const at = liveKnown(live) ? slideNow(app.liveAt.words, app.liveAt.at, words) : same[0] ?? live.index;
    Object.assign(e, { liveShown: shown, liveSlide: had[at], liveRound: had.slice(0, Math.max(at, 0)).filter((key) => key === had[at]).length });
  }
  const place = (keys) => {
    const places = keys.flatMap((key, i) => (key === e.liveSlide ? [i] : []));
    return places[Math.min(e.liveRound, places.length - 1)] ?? null;
  };
  app.liveAt = { shown, text: live.slide.text, at: place(had) ?? -1, words };
  return { key: e.liveSlide, slide: place(order(sung ?? editSung(e))) };
}

// The engine keeps showing a slide as it was put live, so saved words reach the screens only when
// Update screen is pressed, on the live slide where a save moved it.
async function updateScreen() {
  const e = app.edit;
  if (!editLive()) return;
  while (e.saving) await e.saving;
  const slide = app.edit === e ? editLive(e.sung)?.slide ?? null : null;
  if (slide === null) return;
  const live = liveCue();
  showAgain({ area: "live", type: "show_cue", cue: live.cue, slide, ...fromPart(live.from) });
}

// The engine draws the stage screen, so its view is a picture and not typed on. The engine draws one
// preview at a time, so a click while one is drawing waits for it, and only the latest is kept.
let stageTicket = 0;
function stageView(here, next) {
  const picture = el("img", { className: "stageview", alt: "The stage screen for this slide" });
  const preview = { current: here?.text || undefined, next: next?.text || undefined };
  const ticket = ++stageTicket;
  const draw = async () => {
    try {
      const url = await pngUrl("stage_preview", { preview });
      if (ticket !== stageTicket) return drop(url);
      const done = () => drop(url);
      picture.addEventListener("load", done, { once: true });
      picture.addEventListener("error", done, { once: true });
      picture.src = url;
    } catch (fault) {
      if (fault?.code === "preview_busy" && ticket === stageTicket) return void setTimeout(draw, 150);
      if (ticket === stageTicket) showError(faultText(fault));
    }
  };
  draw();
  return picture;
}

function renderEditLive() {
  const e = app.edit;
  if (!e || app.mode !== "edit") return;
  const shown = describeLive(app.live);
  const frame = shown && app.frame?.key === liveKey() ? app.frame.url : null;
  const held = shown && !frame && $("#edProgram canvas.frame");
  $("#edProgram").className = `program${shown ? "" : " clear"}`;
  if (!held && !unchanged("edProgram", frame)) $("#edProgram").replaceChildren(livePicture(shown, frame));
  const live = editLive();
  $("#edLiveSay").hidden = !live || live.key !== e.sections[e.at[0]]?.keys[e.at[1]];
  $("#edUpdate").disabled = (live?.slide ?? null) === null || app.link !== "up" || app.sending;
  $("#edBack").disabled = $("#backBtn").disabled;
  $("#edNext").disabled = $("#nextBtn").disabled;
  $("#edClear").disabled = $("#clearAll").disabled;
}

// The words overlay shows the words alone in the stream's lower-third style, typed as on the slide.
function wordsView(e, here, theme, cur) {
  const face = slide(here?.text || " ", editLook(e));
  const words = face.querySelector(".txt");
  Object.assign(words, { contentEditable: "plaintext-only", spellcheck: true });
  words.setAttribute("aria-label", "Slide words");
  words.textContent = here?.text ?? "";
  words.addEventListener("input", () => {
    if (e.typing !== `words:${e.at}`) remember(e, `words:${e.at}`);
    const text = words.innerText.replace(/\n+$/, "");
    e.sections[e.at[0]].slides[e.at[1]] = text;
    const row = $$("#elist .erow")[cur];
    row.querySelector(".t").textContent = text;
    row.querySelector(".slide").replaceWith(slide(text, theme));
    saveEdit();
  });
  return face;
}

function renderEditor() {
  const e = app.edit;
  const rows = editRows();
  const theme = themeById(shownTheme(e));
  const cur = rows.findIndex((r) => r.at[0] === e.at[0] && r.at[1] === e.at[1]);
  $("#edTitle").textContent = e.song.title;
  $("#edSub").textContent = `Song · ${rows.length} slide${rows.length === 1 ? "" : "s"}`;
  $("#elist").replaceChildren(...rows.map((r, i) => {
    const row = el("button", { className: `erow${r.off ? " is-off" : ""}`, type: "button", "aria-current": String(i === cur) },
      slide(r.text, theme), el("span", {}, groupChip(r.id, "grp", "span", e.sections), ...(r.label ? [el("span", { className: "lbl" }, r.label)] : []), el("span", { className: "t" }, r.text)));
    if (e.sel?.has(`${r.at}`)) row.dataset.sel = "";
    Object.assign(row, { draggable: true, title: "Cmd-click or Shift-click to pick several; drag to move them" });
    row.addEventListener("click", (event) => { clickRow(e, rows, r, event); e.box = null; renderEditor(); });
    row.addEventListener("dragstart", (event) => { slideDrag = r.at; event.dataTransfer?.setData("text/plain", r.text); });
    row.addEventListener("dragend", () => { slideDrag = null; });
    row.addEventListener("dragover", (event) => { if (slideDrag) event.preventDefault(); });
    row.addEventListener("drop", (event) => { event.preventDefault(); dropSlides(r.at); });
    row.addEventListener("contextmenu", (event) => {
      event.preventDefault();
      editGroupMenu(menuAt(event, row), r.id);
    });
    return row;
  }));
  const here = rows[cur];
  markTooLong();
  $("#edScreenNote").textContent = EDIT_SCREENS[e.screen];
  $$("#edScreens [data-ls]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.ls === e.screen)));
  redraw($("#canvas"), e.screen === "stage" ? stageView(here, rows[cur + 1]) : e.screen === "words" ? wordsView(e, here, theme, cur) : slideCanvas(e, here));
  $("#edGroups").replaceChildren(...[...new Set([...e.sections.map((s) => s.id), ...GROUPS])].map((id) => {
    const button = el("button", { className: "gbtn", type: "button", "aria-pressed": String(here?.id === id) }, sectionLabel(id));
    button.style.setProperty("--gc", groupChip(id, "", "span", e.sections).style.getPropertyValue("--gc"));
    button.addEventListener("click", () => moveSlides(id));
    button.addEventListener("contextmenu", (event) => {
      event.preventDefault();
      editGroupMenu(menuAt(event, button), id);
    });
    return button;
  }), ...(here ? groupColour(e, here.id) : []));
  $("#edUndo").disabled = !e.undo.length;
  $("#edRedo").disabled = !e.redo.length;
  if (!sameInputs("edThemes", app.loaded, shownTheme(e), here?.text)) $("#edThemes").replaceChildren(...app.themes.map((t) => {
    const button = el("button", { className: "theme", type: "button", "aria-pressed": String(t.id === shownTheme(e)) }, slide(here?.text || t.name, t), tileName(t.name));
    button.dataset.theme = t.id;
    button.addEventListener("click", () => { app.edit.theme = t.id; renderEditor(); lookPicked(app.edit); });
    return button;
  }));
  const pictures = (app.library.media?.list ?? []).filter((item) => item.kind === "image" || item.kind === "video");
  $("#edSvcBox").hidden = !e.svc;
  if (e.svc) {
    $("#edSvc").checked = e.svc.on;
    $("#edSvcName").textContent = named("playlists", e.svc.playlist)?.name ?? e.svc.playlist;
  }
  // A playlist item can only add a background, so None is the song's own choice.
  if (!sameInputs("edBgs", app.loaded, e.background, e.svc?.on)) $("#edBgs").replaceChildren(...[...(e.svc?.on ? [] : [{ id: null, name: "None" }]), ...pictures].map((item) => {
    const button = el("button", { className: "gbtn", type: "button", "aria-pressed": String(item.id === e.background) }, item.name);
    if (item.id) {
      button.dataset.media = item.id;
      if (item.kind === "video") button.title = "Plays on a loop behind the words";
      const picture = el("img", { alt: "" });
      mediaThumb(item.id).then((url) => { if (url) picture.src = url; });
      button.prepend(picture);
    }
    button.addEventListener("click", () => { app.edit.background = item.id; renderEditor(); lookPicked(app.edit); });
    return button;
  }), el("button", { className: "btn sm", type: "button", id: "edBgPick" }, "From a file…"));
  $("#edKeyBox").hidden = !e.song.sections.some((s) => s.chords);
  $("#edKey").textContent = e.transpose ? `${e.transpose > 0 ? "+" : "\u2212"}${Math.abs(e.transpose)} semitone${Math.abs(e.transpose) === 1 ? "" : "s"}` : "As written";
  $("#edKeyDown").disabled = e.transpose <= -11;
  $("#edKeyUp").disabled = e.transpose >= 11;
  $("#edFollow").checked = e.follow;
  if (!e.arrangements.some((named) => named.name === e.arrEdit)) e.arrEdit = null;
  $("#edArrPick").replaceChildren(el("option", { value: "" }, "Song's order"), ...e.arrangements.map((named) => el("option", { value: named.name }, named.name)));
  $("#edArrPick").value = e.arrEdit ?? "";
  const order = editOrder(e);
  $("#edArr").replaceChildren(...order.map((id, at) => arrChip(e, id, at, order)));
  $("#edArrAdd").replaceChildren(...e.sections.map((s) => {
    const button = el("button", { className: "gbtn", type: "button", title: "Sing this group next in the arrangement" }, `+ ${sectionLabel(s.id)}`);
    button.style.setProperty("--gc", groupChip(s.id, "", "span", e.sections).style.getPropertyValue("--gc"));
    button.addEventListener("click", () => { if (order.length < 100) setEditOrder(e, [...order, s.id]); });
    return button;
  }));
  if (e.asText && document.activeElement !== $("#edText")) $("#edText").value = songText(e);
  $("#edTrLabel").textContent = here ? `${sectionLabel(here.id)} in a second language` : "Second language";
  $("#edTr").disabled = !here;
  if (document.activeElement !== $("#edTr")) $("#edTr").value = here ? e.sections[here.at[0]].translation ?? "" : "";
  $("#addSlide").disabled = $("#dupSlide").disabled = $("#edLabel").disabled = $("#edNote").disabled = $("#edMacro").disabled = $("#edOff").disabled = !here;
  $("#edOff").checked = Boolean(here?.off);
  if (document.activeElement !== $("#edLabel")) $("#edLabel").value = here?.label ?? "";
  if (document.activeElement !== $("#edNote")) $("#edNote").value = here?.note ?? "";
  if (document.activeElement !== $("#edOpNote")) $("#edOpNote").value = e.song.notes ?? "";
  macroOptions($("#edMacro"), here?.fire);
  const midi = here?.midi;
  if (document.activeElement !== $("#edMidiKind")) $("#edMidiKind").value = midi?.kind ?? "";
  if (document.activeElement !== $("#edMidiNumber")) $("#edMidiNumber").value = midi?.number ?? "";
  if (document.activeElement !== $("#edMidiChannel")) $("#edMidiChannel").value = midi?.channel ?? "";
  if (document.activeElement !== $("#edMidiValue")) $("#edMidiValue").value = midi?.value ?? "";
  if (document.activeElement !== $("#edMidiMmc")) $("#edMidiMmc").value = midi?.mmc ?? "play";
  $("#edMidiKind").disabled = $("#edMidiNumber").disabled = $("#edMidiChannel").disabled = $("#edMidiValue").disabled = $("#edMidiMmc").disabled = !here;
  const hereSection = here ? e.sections[here.at[0]] : null;
  const own = hereSection?.moves?.[here.at[1]] ?? null;
  $("#edGroupMoveHead").textContent = here ? `Transition for every ${sectionLabel(here.id)} slide` : "Transition";
  moveOptions($("#edGroupMove"), "Screen's transition", hereSection?.move ?? null);
  moveOptions($("#edMove"), here ? `As every ${sectionLabel(here.id)} slide` : "As its group", own);
  $("#edGroupMove").disabled = $("#edMove").disabled = !here;
  if (own) $("#edOwnMove").open = true;
  showSaved(e);
  renderEditLive();
}

// A slide whose words don't fit even at the smallest size gets "Too long" on its row, and the
// open one a note over the canvas saying how to fix it.
function markTooLong() {
  let shown = false;
  for (const row of $$("#elist .erow")) {
    const over = fitText(row.querySelector(".slide .txt")) === "over";
    const badge = row.querySelector(".warn-badge");
    if (over && !badge) row.lastChild.append(warnBadge({ label: "Too long", why: TOO_LONG }));
    if (!over) badge?.remove();
    if (over && row.getAttribute("aria-current") === "true") shown = true;
  }
  $("#edFitText").textContent = TOO_LONG;
  $("#edFitNote").hidden = !shown;
}

const TOO_LONG = "Even at half size these words don't fit, so the screens cut off the last lines. Add a blank line to split the slide, or shorten it.";

// A file's slides join the group of the same name, skipping words that group already has, so
// importing the same lyrics twice adds nothing.
async function importIntoSong(file) {
  const e = app.edit;
  const kind = importKind(file.name);
  $("#edImportErr").hidden = true;
  try {
    if (kind in MEDIA_SHEET) throw { detail: "A PowerPoint, picture, video or sound goes into Media or Audio; this takes a SongSelect, ChordPro, OpenLyrics or ProPresenter song file" };
    app.importLimits ??= await invoke("import_limits");
    if (file.size > app.importLimits[kind]) throw { detail: `${file.name} is ${megabytes(file.size)}, and the most this kind of file can be is ${megabytes(app.importLimits[kind])}` };
    const { song } = await invoke("song_file", new Uint8Array(await file.arrayBuffer()), { headers: { "x-format": kind } });
    if (app.edit !== e) return;
    remember(e);
    for (const from of song.sections) {
      let into = e.sections.find((s) => s.id === from.id);
      if (!into) {
        into = { id: from.id, slides: [] };
        e.sections.push(into);
        if (e.arrangement?.length) e.arrangement = [...e.arrangement, from.id];
      }
      for (const text of from.text.split("\n\n").filter((chunk) => chunk.trim())) {
        if (!into.slides.includes(text)) into.slides.push(text);
      }
    }
    renderEditor();
    saveEdit();
  } catch (fault) {
    $("#edImportErr").textContent = faultText(fault);
    $("#edImportErr").hidden = false;
  }
}

function addSlide(copy) {
  const e = app.edit;
  remember(e);
  const [si, i] = e.at;
  const section = e.sections[si];
  section.slides.splice(i + 1, 0, copy ? section.slides[i] : "");
  for (const list of SLIDE_OWN) section[list]?.splice(i + 1, 0, copy && list !== "keys" && section[list][i] ? structuredClone(section[list][i]) : null);
  e.at = [si, i + 1];
  typeOnSlide(e);
  saveEdit();
}

// A plain click picks one slide, Cmd-click adds or drops one, and Shift-click picks the run of
// slides from the last one clicked.
function clickRow(e, rows, r, event) {
  const key = `${r.at}`;
  if (event.shiftKey) {
    const ends = [rows.findIndex((o) => `${o.at}` === `${e.anchor ?? e.at}`), rows.indexOf(r)].sort((x, y) => x - y);
    e.sel = new Set(rows.slice(Math.max(ends[0], 0), ends[1] + 1).map((o) => `${o.at}`));
    e.at = r.at;
  } else if (event.metaKey || event.ctrlKey) {
    e.sel ??= new Set([`${e.at}`]);
    if (!e.sel.has(key)) e.sel.add(key);
    else if (e.sel.size > 1) e.sel.delete(key);
    e.at = e.sel.has(key) ? r.at : [...e.sel].at(-1).split(",").map(Number);
    e.anchor = r.at;
  } else {
    e.sel = null;
    e.at = r.at;
    e.anchor = r.at;
  }
  if (e.sel?.size === 1) e.sel = null;
}

// The picked slides in the list's order.
function pickedSlides(e) {
  return e.sel ? editRows().filter((r) => e.sel.has(`${r.at}`)).map((r) => r.at) : [e.at];
}

// Takes these slides out, each with its own boxes, label and transition, and drops a group left with none.
function takeSlides(e, ats) {
  const taken = ats.map(([si, i]) => ({ text: e.sections[si].slides[i], own: SLIDE_OWN.map((list) => e.sections[si][list]?.[i] ?? null) }));
  for (const [si, i] of [...ats].sort((x, y) => y[0] - x[0] || y[1] - x[1])) {
    for (const list of ["slides", ...SLIDE_OWN]) e.sections[si][list]?.splice(i, 1);
  }
  for (let si = e.sections.length - 1; si >= 0; si -= 1) if (!e.sections[si].slides.length) e.sections.splice(si, 1);
  if (e.arrangement) e.arrangement = e.arrangement.filter((a) => e.sections.some((s) => s.id === a));
  return taken;
}

// Puts slides into a group from its slide `at` on, and picks them.
function putSlides(e, section, at, slides) {
  section.slides.splice(at, 0, ...slides.map((one) => one.text));
  SLIDE_OWN.forEach((list, n) => {
    const own = (section[list] ??= []);
    while (own.length < at) own.push(null);
    own.splice(at, 0, ...slides.map((one) => structuredClone(one.own[n])));
  });
  const si = e.sections.indexOf(section);
  e.at = [si, at];
  e.anchor = e.at;
  e.sel = slides.length > 1 ? new Set(slides.map((_, n) => `${si},${at + n}`)) : null;
  renderEditor();
  saveEdit();
}

// Slides moved to a group the song doesn't have yet start that group, and it plays at the end.
function moveSlides(id) {
  const e = app.edit;
  const ats = pickedSlides(e).filter(([si]) => e.sections[si].id !== id);
  if (!ats.length) return;
  remember(e);
  let to = e.sections.find((s) => s.id === id);
  const taken = takeSlides(e, ats);
  if (!to) {
    to = { id, slides: [], looks: [], labels: [], moves: [], offs: [], notes: [], fires: [], midi: [] };
    e.sections.push(to);
    if (e.arrangement?.length) e.arrangement = [...e.arrangement, id];
  }
  putSlides(e, to, to.slides.length, taken);
}

// Slides dragged onto a slide go just before it, in its group.
let slideDrag = null;
function dropSlides(onto) {
  const e = app.edit;
  const from = slideDrag;
  slideDrag = null;
  if (!from) return;
  const ats = e.sel?.has(`${from}`) ? pickedSlides(e) : [from];
  if (ats.some((at) => `${at}` === `${onto}`)) return;
  remember(e);
  const to = e.sections[onto[0]];
  const before = ats.filter(([si, i]) => si === onto[0] && i < onto[1]).length;
  putSlides(e, to, onto[1] - before, takeSlides(e, ats));
}

// A picked shape, picture or text box goes on its own; the words box stays, as without it the slide has none.
function deletePicked() {
  const e = app.edit;
  if (e.box === null || e.box === undefined) return deleteSlides();
  const theme = themeById(shownTheme(e));
  if (slideItems(e, theme)[e.box]?.content.kind !== "words") slideRemove(e, theme);
}

// A song keeps at least one slide.
function deleteSlides() {
  const e = app.edit;
  const ats = pickedSlides(e);
  const rows = editRows();
  if (ats.length >= rows.length) return;
  remember(e);
  const first = rows.findIndex((r) => `${r.at}` === `${ats[0]}`);
  takeSlides(e, ats);
  const left = editRows();
  e.at = left[Math.min(first, left.length - 1)].at;
  e.sel = null;
  e.anchor = e.at;
  e.box = null;
  renderEditor();
  saveEdit();
}

// Copied slides stay on the app, not the song, so they paste into another song too.
function copySlides() {
  const e = app.edit;
  app.slideClip = pickedSlides(e).map(([si, i]) => ({ text: e.sections[si].slides[i], own: SLIDE_OWN.map((list) => (list === "keys" ? null : structuredClone(e.sections[si][list]?.[i] ?? null))) }));
  toast(`Copied ${app.slideClip.length} slide${app.slideClip.length === 1 ? "" : "s"}`);
}

function pasteSlides() {
  const e = app.edit;
  remember(e);
  e.box = null;
  putSlides(e, e.sections[e.at[0]], e.at[1] + 1, app.slideClip);
}

// The song as one text: each group under its [Label] line, a blank line between slides.
function songText(e) {
  return e.sections.map((s) => `[${sectionLabel(s.id)}]\n${s.slides.map((t) => t.trim()).filter(Boolean).join("\n\n")}`).join("\n\n");
}

// Reads the text back into groups. A line that is only [Label] starts a group, a repeated label
// adds to its group, and words before any label join the first group.
function textSections(text, first) {
  const sections = [];
  let current = null;
  let slide = [];
  const end = () => {
    if (slide.length) {
      current ??= sections.find((s) => s.id === first) ?? (sections.push({ id: first, slides: [] }), sections.at(-1));
      current.slides.push(slide.join("\n"));
    }
    slide = [];
  };
  for (const line of text.split("\n")) {
    const head = /^\s*\[([^\]]+)\]\s*$/.exec(line);
    const id = head?.[1].trim().toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 24);
    if (id) {
      end();
      current = sections.find((s) => s.id === id) ?? (sections.push({ id, slides: [] }), sections.at(-1));
    } else if (line.trim()) {
      slide.push(line.trimEnd());
    } else {
      end();
    }
  }
  end();
  return sections.filter((s) => s.slides.length);
}

function editAsText(on) {
  const e = app.edit;
  e.asText = on;
  $("#edAsText").setAttribute("aria-pressed", String(on));
  $("#canvas").hidden = on;
  $("#edText").hidden = !on;
  if (on) $("#edText").value = songText(e);
}

// Slides typed as text keep the key of the slide with their words, in their group or any other, else of
// the one in their place. A group cut to paste elsewhere is still found in the song as typing began.
function carryKeys(e, sections) {
  const had = [e, JSON.parse(e.undo.at(-1))].flatMap((one) => one.sections.flatMap((s) => s.slides.map((text, i) => ({ id: s.id, i, text: text.trim(), key: s.keys?.[i] }))));
  const rules = [(o, id, i, text) => o.id === id && o.text === text, (o, id, i, text) => o.text === text, (o, id, i) => o.id === id && o.i === i];
  const used = new Set();
  for (const s of sections) s.keys = [];
  for (const rule of rules) {
    for (const s of sections) {
      s.slides.forEach((text, i) => {
        s.keys[i] ??= had.find((o) => o.key && !used.has(o.key) && rule(o, s.id, i, text.trim()))?.key;
        used.add(s.keys[i]);
      });
    }
  }
}

function textTyped() {
  const e = app.edit;
  if (e.typing !== "text") remember(e, "text");
  const sections = textSections($("#edText").value, e.sections[0]?.id ?? "verse-1");
  const ids = sections.map((s) => s.id);
  carryKeys(e, sections);
  // What a slide or group has besides its words is taken from the song as this typing began, so one cut to
  // paste elsewhere has it again.
  const start = JSON.parse(e.undo.at(-1));
  if (start.arrangement) e.arrangement = [...start.arrangement.filter((id) => ids.includes(id)), ...ids.filter((id) => !start.sections.some((s) => s.id === id))];
  const own = new Map(start.sections.flatMap((s) => s.slides.flatMap((_, i) => (s.keys?.[i] ? [[s.keys[i], SLIDE_OWN.map((list) => s[list]?.[i] ?? null)]] : []))));
  e.sections = sections.map((s) => ({
    ...start.sections.find((o) => o.id === s.id), ...s,
    ...Object.fromEntries(SLIDE_OWN.map((list, at) => [list, s.keys.map((key) => own.get(key)?.[at] ?? null)])), keys: s.keys,
  }));
  e.at = [0, 0];
  renderEditor();
  saveEdit();
}

// True once it has left. A change the engine refused holds the editor open, except when the app is locked.
function closeEditor() {
  const e = app.edit;
  if (e.fault && !locked()) {
    e.leaving = true;
    showSaved(e);
    $("#edTheirs").focus();
    return false;
  }
  setMode("run");
  if (app.pick.kind === "cue") loadSlides(app.pick.cue);
  return true;
}

// The colour of the picked slide's group, for its label here and on the operator's slides.
function groupColour(e, id) {
  const section = e.sections.find((s) => s.id === id);
  const shown = section.color ?? getComputedStyle(document.documentElement).getPropertyValue(`--g-${groupKind(id)}`).trim();
  const pick = el("input", { className: "input", type: "color", value: shown, id: "edGroupColor", "aria-label": `${sectionLabel(id)}'s colour` });
  const set = (color) => {
    remember(e);
    section.color = color;
    renderEditor();
    saveEdit();
  };
  pick.addEventListener("change", () => set(pick.value));
  const reset = el("button", { className: "btn sm", type: "button", id: "edGroupDefault", disabled: !section.color, title: "Back to the colour every song gives this kind of group" }, "Default colour");
  reset.addEventListener("click", () => set(null));
  return [el("div", { className: "row" }, pick, reset)];
}

function sectionLabel(id) {
  const words = id.replaceAll("-", " ");
  return words.charAt(0).toUpperCase() + words.slice(1);
}

function megabytes(size) {
  return size < 1e6 ? `${Math.max(1, Math.round(size / 1e3))} KB` : `${(size / 1e6).toFixed(1)} MB`;
}

// A media id from the file's name that no media item has yet, like "advent-week-2".
// A file name as a library name: one line of visible text the engine takes, never empty.
function labelFor(stem) {
  const clean = stem.replace(/[\p{Cc}\p{Cf}\p{Co}\p{Cn}\p{Zl}\p{Zp}]/gu, "").replace(/\s+/g, " ").trim();
  return Array.from(clean).slice(0, 200).join("").trim() || "Presentation";
}

const UPLOAD_CHUNK = 8 << 20;

// Sends a picked file to the app in pieces, so a large deck is never read whole into memory.
let uploads = 0;

// Sends a picked file in pieces under a name of its own, so several can go at once, and gives
// the name for the call that imports it.
async function sendPicked(file) {
  const upload = `u${(uploads += 1)}`;
  let offset = 0;
  do {
    const piece = new Uint8Array(await file.slice(offset, offset + UPLOAD_CHUNK).arrayBuffer());
    await invoke("media_file_chunk", piece, { headers: { "x-upload": upload, "x-offset": String(offset) } });
    offset += UPLOAD_CHUNK;
  } while (offset < file.size);
  return upload;
}

// Adds the picked deck under a free id, reloading the library and trying the next id when
// something else took it meanwhile.
async function importDeck(imp) {
  const upload = imp.folder ? null : await sendPicked(imp.file);
  const stem = imp.folder ? imp.name : imp.name.replace(/\.[^.]*$/, "");
  const name = labelFor(stem);
  for (let tries = 1; ; tries += 1) {
    try {
      const item = imp.folder ? await invoke("media_folder_import", { id: mediaIdFor(stem), name, folder: imp.folder })
        : await invoke("media_file_import", new Uint8Array(), { headers: { "x-upload": upload, "x-id": mediaIdFor(stem), "x-name": encodeURIComponent(name) } });
      app.libraryEdits += 1;
      return item;
    } catch (fault) {
      if (fault?.code !== "media_exists" || tries >= 5) throw fault;
      await loadLibrary();
    }
  }
}

// Brings one picked picture or video into Media where it is needed, so nobody has to leave a
// sheet to import it first.
async function importPictureFile(file) {
  const item = await importDeck({ file, name: file.name });
  await loadLibrary();
  return item;
}

// Imports the picked file under the missing item's own id, so every playlist, layout and macro
// naming it finds it again.
async function relinkPicked(cue, file) {
  const id = cueWarning(cue)?.relink;
  const kinds = app.missingMedia?.get(id)?.kinds;
  if (!file || !kinds) return;
  if (!kinds.includes(fileKind(file.name))) {
    const fits = new Intl.ListFormat("en", { type: "disjunction" }).format(kinds.map((kind) => KIND_WORDS[kind]));
    return showError(`${file.name} can't go there${fits ? `; pick ${fits}` : ""}.`);
  }
  const name = labelFor(file.name.replace(/\.[^.]*$/, ""));
  $("#relinkBtn").disabled = true;
  let item;
  try {
    const upload = await sendPicked(file);
    item = await invoke("media_file_import", new Uint8Array(), { headers: { "x-upload": upload, "x-id": id, "x-name": encodeURIComponent(name) } });
  } catch (fault) {
    showError(faultText(fault));
    $("#relinkBtn").disabled = false;
    return;
  }
  showError(lossesSaid([item]));
  await loadLibrary();
  if (cueKey(app.pick.cue) === cueKey(cue)) loadSlides(cue);
  toast(`Relinked ${item.name}`);
}

// Every missing item a file in the picked folder, or a folder in it, is named for comes back under
// its own id, as Relink… brings one back; after a move to another Mac or drive one folder usually
// holds them all. Only a file of the kind the item was comes back; when the engine doesn't know that,
// one of a kind that fits does, unless files of two kinds share the name.
async function relinkFolder(files) {
  const arriving = new Set(sharedMedia().filter((item) => !item.problem).map((item) => item.id));
  const missing = [...(app.missingMedia?.values() ?? [])].filter((item) => !arriving.has(item.media));
  if (!files.length || !missing.length) return;
  const byId = new Map();
  for (const file of files) {
    if (!KIND_WORDS[fileKind(file.name)] || file.name.startsWith(".")) continue;
    const id = mediaSlug(file.name.replace(/\.[^.]*$/, ""));
    byId.set(id, [...(byId.get(id) ?? []), file]);
  }
  $("#relinkAllBtn").disabled = true;
  let found = 0;
  const refused = [];
  const came = [];
  for (const { media: id, kinds, was } of missing) {
    const wanted = kinds.includes(was) ? [was] : kinds;
    const fits = (byId.get(id) ?? []).filter((one) => wanted.includes(fileKind(one.name)));
    const file = fits[0];
    if (!file) continue;
    if (fits.some((one) => fileKind(one.name) !== fileKind(file.name))) {
      refused.push(`${new Intl.ListFormat("en").format(fits.map((one) => one.name))} have the same name, so pick the right one with Relink….`);
      continue;
    }
    try {
      const upload = await sendPicked(file);
      came.push(await invoke("media_file_import", new Uint8Array(), { headers: { "x-upload": upload, "x-id": id, "x-name": encodeURIComponent(labelFor(file.name.replace(/\.[^.]*$/, ""))) } }));
      found += 1;
    } catch (fault) {
      refused.push(`${file.name}: ${faultText(fault)}`);
    }
  }
  showError([...refused, lossesSaid(came)].filter(Boolean).join(" ") || null);
  await loadLibrary();
  if (app.pick.cue) loadSlides(app.pick.cue);
  const left = missing.length - found;
  toast(`Relinked ${found} of ${missing.length} missing file${missing.length === 1 ? "" : "s"}${left ? `; ${left} still missing` : ""}.`);
}

// A file's name as a media id, the way the engine and Bring from ProPresenter make one.
function mediaSlug(stem) {
  return stem.normalize("NFKD").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 56);
}

function mediaIdFor(stem) {
  const base = mediaSlug(stem) || "presentation";
  const taken = new Set((app.library.media?.list ?? []).map((item) => item.id));
  let id = base;
  for (let n = 2; taken.has(id); n += 1) id = `${base}-${n}`;
  return id;
}

async function importPicked(file) {
  const kind = importKind(file.name);
  if (kind === "bundle") return importBatch([file]);
  app.importLimits ??= await invoke("import_limits");
  const limit = importLimit(kind);
  const tooBig = kind === "keynote"
    ? { kind: "unreadable", detail: KEYNOTE_REFUSAL }
    : file.size > limit
      ? { kind: "unreadable", detail: `${file.name} is ${megabytes(file.size)}, and the most this kind of file can be is ${megabytes(limit)}` }
      : null;
  const media = kind in MEDIA_SHEET;
  const read = !tooBig && !media;
  app.importing = { name: file.name, size: file.size, kind, file: tooBig ? null : file, bytes: read ? new Uint8Array(await file.arrayBuffer()) : null, preview: null, fault: tooBig, busy: false };
  if (media) {
    sheetError($("#pptxErr"), tooBig);
    $("#sheetPptx").showModal();
    renderImport();
    return;
  }
  sheetError($("#songErr"), null);
  $("#sheetSong").showModal();
  renderImport();
  const picked = app.importing;
  if (tooBig) return;
  try {
    picked.preview = await invoke("song_file", picked.bytes, { headers: { "x-format": kind } });
  } catch (fault) {
    picked.fault = fault;
  }
  renderImport();
}

function renderImport() {
  const imp = app.importing;
  if (!imp) return;
  const ready = app.link === "up" && !imp.busy;
  if ($("#sheetPptx").open) {
    $("#pptxFileName").textContent = imp.name;
    const [head, what, why] = MEDIA_SHEET[imp.kind];
    $("#pptxH").textContent = head;
    $("#pptxWhy").textContent = why;
    const count = imp.pictures === undefined ? what : `${imp.pictures} picture${imp.pictures === 1 ? "" : "s"}`;
    $("#pptxFileSize").textContent = `${count} · ${megabytes(imp.size)}${imp.left ? ` · ${imp.left} other file${imp.left === 1 ? "" : "s"} left out` : ""}`;
    $("#pptxImport").disabled = !ready || !imp.file;
    $("#pptxImport").textContent = imp.busy ? "Adding…" : `Add to ${mediaShelfFor(imp.kind) === "audio" ? "Audio" : "Media"}`;
  }
  if (!$("#sheetSong").open) return;
  const pro = imp.kind === "propresenter";
  const chordpro = !pro && /\.(cho|chordpro|chopro|crd)$/i.test(imp.name);
  const openlyrics = !pro && /\.xml$/i.test(imp.name);
  const song = imp.preview?.song;
  $("#songH").textContent = pro ? "Import a ProPresenter file" : chordpro ? "Import a ChordPro song" : openlyrics ? "Import an OpenLyrics song" : "Import a SongSelect file";
  $("#songFileName").textContent = imp.name;
  $("#songFileKind").textContent = [pro ? "ProPresenter 7 presentation" : chordpro ? "ChordPro song, chords kept off the slides" : openlyrics ? "OpenLyrics song, chords kept off the slides" : "SongSelect lyrics file", song?.ccli ? `CCLI ${song.ccli}` : ""].filter(Boolean).join(" · ");
  emptyInto("song", imp.fault ? ["Can't import it", faultText(imp.fault)] : !song ? ["Reading the file", ""] : null);
  const fact = (k, ...v) => el("div", {}, el("span", { className: "k grow" }, k), el("span", { className: "v" }, ...v));
  const order = song ? (song.arrangement?.length ? song.arrangement : song.sections.map((s) => s.id)) : [];
  $("#songFacts").replaceChildren(...(song ? [
    fact("Title", song.title),
    fact("Groups found", el("span", { className: "groups" }, ...order.map((id) => el("span", {}, sectionLabel(id))))),
    fact("Slides", `${imp.preview.slides} slide${imp.preview.slides === 1 ? "" : "s"}`),
    fact("Already in library?", imp.preview.exists ? "Yes. Importing replaces the stored words." : "No. It comes in as a new song."),
  ] : []));
  $("#songImport").disabled = !ready || !song;
  $("#songImport").textContent = imp.busy ? "Importing…" : imp.preview?.exists ? "Replace song" : "Import song";
}

// A folder's pictures come in as one presentation. A loop drives the app headless, so the
// debug-only drive harness may stand in for the picker.
async function importFolder() {
  $("#sheetImportPick").close();
  let folder = null;
  let fault = null;
  try {
    folder = await (window.__drive?.pickFolder ?? (() => invoke("pick_picture_folder")))();
  } catch (error) {
    fault = error;
  }
  if (!folder && !fault) return;
  const name = folder?.replace(/\/+$/, "").split("/").pop() || "Pictures";
  app.importing = { name, size: 0, kind: "pictures", folder, file: null, bytes: null, preview: null, fault, busy: false };
  sheetError($("#pptxErr"), fault);
  $("#sheetPptx").showModal();
  renderImport();
  if (fault) return;
  const picked = app.importing;
  try {
    const found = await invoke("picture_folder", { folder });
    Object.assign(picked, { size: found.bytes, pictures: found.pictures, left: found.left_out, file: folder });
  } catch (error) {
    sheetError($("#pptxErr"), error);
  }
  renderImport();
}

// Imports the picked file, then shows what it became in the library.
async function importNow(store, sheet, err, shelf, cueFor) {
  const imp = app.importing;
  imp.busy = true;
  sheetError($(err), null);
  renderImport();
  try {
    const stored = await store(imp);
    $(sheet).close();
    app.shelf = shelf;
    if (store === importDeck) $("#find").value = "";
    await loadLibrary();
    pickCue(cueFor(stored));
    if (store !== importDeck) return;
    const name = () => nameFresh(stored.id, "shelf", cueLabel(cueFor(stored)));
    const lost = lossSaid(stored);
    if (!lost) return name();
    app.batch = { rows: [{ name: imp.name, said: `Added to Media. ${lost}`, ok: shelf }], running: false };
    $("#sheetBatch").showModal();
    renderBatch();
    $("#sheetBatch").addEventListener("close", name, { once: true });
  } catch (fault) {
    sheetError($(err), fault);
  } finally {
    imp.busy = false;
    renderImport();
  }
}

// Pictures, video and sound picked together go to the engine this many at a time; it reads as
// many at once as the Mac's cores allow.
const MEDIA_AT_ONCE = 8;

// Several files picked at once go in, each saying how it went: media several at a time, songs
// and bundles one after another. A song that's already in the library is left as it is, so
// importing a whole folder twice changes nothing.
async function importBatch(files) {
  const rows = files.map((file) => ({ file, name: file.name, kind: importKind(file.name), said: "Waiting", ok: null }));
  app.batch = { rows, running: true };
  $("#sheetBatch").showModal();
  renderBatch();
  try {
    app.importLimits ??= await invoke("import_limits");
  } catch (fault) {
    for (const row of rows) Object.assign(row, { said: faultText(fault), ok: false });
  }
  const waiting = rows.filter((r) => r.ok === null);
  const media = waiting.filter((r) => r.kind in MEDIA_SHEET);
  const inTurn = async (queue) => {
    for (let row = queue.shift(); row; row = queue.shift()) await importRow(row);
  };
  await Promise.all([inTurn(waiting.filter((r) => !(r.kind in MEDIA_SHEET))),
    ...Array.from({ length: MEDIA_AT_ONCE }, () => inTurn(media))]);
  app.batch.running = false;
  const landed = rows.find((r) => r.ok)?.ok;
  if (landed) app.shelf = landed;
  await loadLibrary();
  await findBatchDupes(landed === "songs");
}

async function importRow(row) {
  row.said = "Importing…";
  redrawBatchRow(row);
  try {
    if (row.file.size > importLimit(row.kind)) throw overLimit(row.file, row.kind);
    if (row.kind in MEDIA_SHEET) {
      const lost = lossSaid(await importDeck(row));
      const shelf = mediaShelfFor(row.kind);
      Object.assign(row, { said: `Added to ${shelf === "audio" ? "Audio" : "Media"}${lost ? `. ${lost}` : ""}`, ok: shelf });
    } else if (row.kind === "bundle") {
      const upload = await sendPicked(row.file);
      Object.assign(row, { said: bundleSaid(await invoke("bundle_import", new Uint8Array(), { headers: { "x-upload": upload } })), ok: "playlists" });
    } else {
      const bytes = new Uint8Array(await row.file.arrayBuffer());
      const headers = { headers: { "x-format": row.kind } };
      const { song, exists, left_out } = await invoke("song_file", bytes, headers);
      if (exists) Object.assign(row, { said: `${song.title} is already in Songs, so it was left as it is`, ok: "songs" });
      else {
        const added = `Added ${(await invoke("song_file_import", bytes, headers)).title} to Songs`;
        Object.assign(row, { said: left_out.length ? `${added}. Left out ${left_out.join("; ")}.` : added, ok: "songs" });
      }
    }
  } catch (fault) {
    Object.assign(row, { said: faultText(fault), ok: false });
  }
  redrawBatchRow(row);
}

function redrawBatchRow(row) {
  $("#batchList").children[app.batch.rows.indexOf(row)]?.replaceWith(batchLine(row));
  renderBatch(false);
}

function batchLine(row) {
  const said = el("div", {}, el("span", { className: "grow" }, el("span", { className: "k" }, row.name), el("br"), el("span", { className: row.ok === false ? "v err" : "v" }, row.said)));
  said.dataset.state = row.ok === null ? "waiting" : row.ok ? "done" : "failed";
  return said;
}

// A whole ProPresenter folder comes over at once: its songs, then its playlists, each row saying
// what it left out. A loop drives the app headless, so the drive harness may stand in for the picker.
async function bringOver() {
  $("#sheetImportPick").close();
  await bringFolder(...await pickProFolder());
}

async function pickProFolder() {
  try {
    return [await (window.__drive?.pickFolder ?? (() => invoke("pick_propresenter_folder")))(), null];
  } catch (error) {
    return [null, error];
  }
}

async function bringFolder(folder, fault) {
  if (!folder && !fault) return;
  app.batch = { rows: [], running: !fault, bringing: true, songs: null, progress: null, stopping: false, folder };
  $("#batchNote").textContent = "";
  if (fault) app.batch.rows = [{ name: "ProPresenter", said: faultText(fault), ok: false }];
  if (!$("#sheetBatch").open) $("#sheetBatch").showModal();
  renderBatch();
  if (fault) return;
  const batch = app.batch;
  try {
    const bringing = invoke("propresenter_bring", { folder });
    countBrought(batch);
    const brought = await bringing;
    batch.songs = (await invoke("propresenter_bring_progress").catch(() => null)) ?? batch.progress;
    app.batch.rows = brought.map(broughtRow);
  } catch (error) {
    batch.failed = true;
    app.batch.rows = [{ name: folder.replace(/\/+$/, "").split("/").pop() || "ProPresenter", said: faultText(error), ok: false }];
  }
  app.batch.running = false;
  app.batch.stopping = false;
  const landed = app.batch.rows.find((r) => r.ok)?.ok;
  if (landed) app.shelf = landed;
  await loadLibrary();
  await findBatchDupes(!!landed);
}

function broughtRow(row) {
  return { name: row.file, said: row.said, left: row.left_out, opens: row.opens, already: row.already, ok: row.ok && (row.file.includes(" › ") ? "playlists" : "songs") };
}

// Bringing the folder over again lands only what's still missing, so every row that failed gets a fresh try at once,
// counted on the bar with Cancel and Esc as the bring itself is. Whatever it brings that the stopped bring never
// reached joins the report too, which is how Bring over the rest finishes a stopped bring without losing its report.
async function retryBring(rest = false) {
  const batch = app.batch;
  if (!batch?.folder || batch.running || batch.retrying) return;
  batch.retrying = true;
  batch.rest = rest;
  batch.progress = null;
  $("#batchNote").textContent = "";
  renderBatch();
  countBrought(batch);
  try {
    const again = (await invoke("propresenter_bring", { folder: batch.folder })).map(broughtRow);
    const songs = await invoke("propresenter_bring_progress").catch(() => null);
    const fresh = new Map(again.map((row) => [row.name, row]));
    const had = new Set(batch.rows.map((row) => row.name));
    batch.rows = batch.failed ? again : [...batch.rows.map((row) => (row.ok === false && fresh.has(row.name) ? fresh.get(row.name) : row)), ...again.filter((row) => !had.has(row.name))];
    // A retry stopped short leaves a bring that went through the whole library as whole.
    if (songs && (songs.whole || !batch.songs?.whole)) batch.songs = songs;
    batch.failed = false;
  } catch (fault) {
    $("#batchNote").textContent = faultText(fault);
  }
  batch.retrying = false;
  batch.rest = false;
  batch.stopping = false;
  await loadLibrary();
  if (rest) await findBatchDupes(true);
  else renderBatch();
}

// What a row came over as, by name: the song's file name, or the playlist's.
function rowTitle(row) {
  return isPlaylistRow(row) ? row.name.split(" › ").pop() : row.name.split("/").pop().replace(/\.pro$/i, "");
}

// A song that lost something on the way opens in the editor, to put back what it needs, with the
// way back to the report beside Done.
async function editBrought(id) {
  $("#sheetBatch").close();
  app.shelf = "songs";
  await pickCue({ kind: "song", song: id });
  if (app.slides?.song?.id !== id || locked()) return reopenReport();
  openEditor();
  app.reportBack = app.batch;
  $("#edReport").hidden = false;
}

function reopenReport() {
  if (!app.batch || $("#sheetBatch").open) return;
  $("#sheetBatch").showModal();
  renderBatch();
}

// A playlist that lost something opens on its shelf, and a presentation that brought only pictures
// and videos opens Media, where they went. Either leaves the way back to the report at the shelf's foot.
function openBroughtPlaylist(id) {
  $("#sheetBatch").close();
  showPlaylist(id);
  $("#shelfReport").hidden = false;
}

function showBroughtMedia() {
  $("#sheetBatch").close();
  setMode("run");
  app.shelf = "media";
  app.drawn.shelf = null;
  renderShelf();
  $("#shelfReport").hidden = false;
}

// What each row that came over with changes offers, named for the row it acts on.
function broughtAction(row) {
  const title = rowTitle(row);
  switch (row.opens?.kind) {
    case "song": return el("button", { className: "btn", type: "button", "aria-label": `Open ${title} in the editor`, onclick: () => editBrought(row.opens.song) }, "Open in editor");
    case "playlist": return el("button", { className: "btn", type: "button", "aria-label": `Open the playlist ${title}`, onclick: () => openBroughtPlaylist(row.opens.playlist) }, "Open playlist");
    case "media": return el("button", { className: "btn", type: "button", "aria-label": `Show what ${title} brought in Media`, onclick: showBroughtMedia }, "Show in Media");
    default: return null;
  }
}

// The app counts the songs and playlists as they land, so a library of a thousand shows how far it's got.
// A retry redraws only the heading and bar, leaving the report under them as it is.
async function countBrought(batch) {
  const busy = () => batch.running || batch.retrying;
  while (busy()) {
    const songs = await invoke("propresenter_bring_progress").catch(() => null);
    if (!busy()) return;
    if (songs?.total || songs?.playlists) batch.progress = songs;
    renderBatch(!batch.retrying);
    await new Promise((done) => setTimeout(done, 250));
  }
}

async function cancelBring() {
  const batch = app.batch;
  if (!(batch?.running || batch?.retrying) || batch.stopping) return;
  batch.stopping = true;
  renderBatch(false);
  try {
    await invoke("propresenter_bring_cancel");
  } catch (fault) {
    batch.stopping = false;
    $("#batchNote").textContent = faultText(fault);
    renderBatch(false);
  }
}

// A bring stopped short when it never went through the whole library: the songs it didn't reach,
// or the playlists after them, are missing from the report.
function stoppedShort(batch) {
  return batch.bringing && !batch.running && !batch.retrying && !batch.failed && !!batch.songs && !batch.songs.whole;
}

// A finished bring sorts its rows, so the few that need a look aren't lost among a thousand that came over cleanly.
const BRING_GROUPS = [
  { id: "failed", name: "Needs a look", holds: (row) => row.ok === false },
  { id: "changed", name: "Came over with changes", holds: (row) => !!row.ok && row.left?.length > 0 },
  { id: "clean", name: "Came over cleanly", holds: (row) => !!row.ok && !row.left?.length && !row.already },
  { id: "already", name: "Already here", holds: (row) => !!row.ok && !!row.already },
];

// The groups a saved report keeps: what needs a look, and what changed on the way.
const REPORTED = new Set(["failed", "changed"]);

function bringGroups(batch) {
  return BRING_GROUPS.map((group) => ({ ...group, rows: batch.rows.filter(group.holds) }));
}

// Each group folds, and only the first with rows starts open, unless the filter shows one group alone.
function renderReport(batch, line) {
  const groups = bringGroups(batch);
  const show = batch.show ?? "all";
  const first = groups.find((group) => group.rows.length)?.id;
  for (const button of $$("#batchShow button")) button.ariaPressed = String(button.dataset.show === show);
  $("#batchList").replaceChildren(...groups.filter((group) => group.rows.length && (show === "all" || show === group.id)).map((group) => {
    const open = show !== "all" || (batch.opened?.[group.id] ?? group.id === first);
    const fold = el("details", { className: "bringgroup", open }, el("summary", {}, `${group.name} (${group.rows.length.toLocaleString("en-US")})`),
      ...groupTools(batch, group), el("div", { className: "kvlist" }, ...group.rows.map(line)));
    fold.dataset.group = group.id;
    fold.addEventListener("toggle", () => {
      if (show === "all") batch.opened = { ...batch.opened, [group.id]: fold.open };
    });
    return fold;
  }));
}

// Every row that needs a look gets one fresh try from the group's heading.
function groupTools(batch, group) {
  if (group.id !== "failed" || !batch.folder) return [];
  const n = group.rows.length;
  const label = batch.retrying ? "Trying again…" : n === 1 ? "Try it again" : `Try the ${n.toLocaleString("en-US")} again`;
  return [el("div", { className: "row bringtools" }, el("button", { className: "btn", type: "button", id: "batchRetry", disabled: !!batch.retrying, onclick: () => retryBring() }, label))];
}

// The rows that need a look or changed on the way, as plain text the operator can keep or send on.
async function saveBringReport() {
  const batch = app.batch;
  const kept = bringGroups(batch).filter((group) => REPORTED.has(group.id) && group.rows.length);
  const text = [$("#batchH").textContent, ...kept.map((group) => [`${group.name} (${group.rows.length})`, ...group.rows.map((row) => `${row.name}: ${row.said}`)].join("\n"))].join("\n\n");
  try {
    $("#batchNote").textContent = await saveReport("bring-over", "bring-over-report.txt", `${text}\n`) ? "Saved" : "";
  } catch (fault) {
    $("#batchNote").textContent = faultText(fault);
  }
}

// What a bring is on: its songs, then its playlists once every song has landed.
function bringCount(songs) {
  if (songs?.playlists && songs.done === songs.total) return { done: songs.playlists_done, total: songs.playlists, noun: "playlist" };
  return { done: songs?.done ?? 0, total: songs?.total ?? 0, noun: "song" };
}

// What the bring brought, leaving out what was already here: "Brought over 40 of 41 songs and 3 playlists".
function bringHeading(batch) {
  const { done, total, noun } = bringCount(stoppedShort(batch) ? batch.songs : batch.progress);
  const of = total ? ` ${done.toLocaleString("en-US")} of ${counted(total, noun)}` : "";
  if (batch.stopping && (batch.running || batch.retrying)) return `Stopping…${of}`;
  if (batch.running) return of ? `Bringing over…${of}` : "Bringing over from ProPresenter…";
  if (batch.retrying) return `${batch.rest ? "Bringing over the rest…" : "Trying again…"}${of}`;
  if (stoppedShort(batch)) return `Stopped after${of}`;
  const fresh = batch.rows.filter((row) => !row.already);
  const [lists, songs] = [fresh.filter(isPlaylistRow), fresh.filter((row) => !isPlaylistRow(row))];
  const landed = lists.filter((row) => row.ok).length;
  const said = [
    songs.length ? `${songs.filter((row) => row.ok).length.toLocaleString("en-US")} of ${counted(songs.length, "song")}` : "",
    !lists.length ? "" : landed === lists.length ? counted(landed, "playlist") : `${landed.toLocaleString("en-US")} of ${counted(lists.length, "playlist")}`,
  ].filter(Boolean);
  if (said.length) return `Brought over ${said.join(" and ")}`;
  return fresh.length < batch.rows.length ? "Everything in it is already here" : "Found nothing to bring over";
}

function counted(n, noun) {
  return `${n.toLocaleString("en-US")} ${noun}${n === 1 ? "" : "s"}`;
}

function isPlaylistRow(row) {
  return row.name.includes(" › ");
}

// A bring stopped before the playlists, or among them, says so beside the button that brings the rest.
function stoppedNote(batch) {
  if (!stoppedShort(batch) || !batch.songs.playlists) return "";
  return `It stopped before the ${batch.songs.playlists_done ? "other " : ""}playlists. Bring over the rest to add them.`;
}

// Years of files brought over at once often hold the same song twice, so the report offers to tidy them.
async function findBatchDupes(songsCame) {
  const batch = app.batch;
  const groups = songsCame ? await invoke("song_duplicates").then((body) => body.groups, () => []) : [];
  if (app.batch === batch) batch.dupes = groups.reduce((copies, group) => copies + group.songs.length - 1, 0);
  renderBatch();
}

async function openDuplicates() {
  if (heldByLock()) return;
  if (!$("#sheetDupes").open) $("#sheetDupes").showModal();
  $("#dupesSaid").textContent = "Looking for songs that came in more than once…";
  $("#dupesList").replaceChildren();
  renderDupesUndo();
  try {
    app.dupes = (await invoke("song_duplicates")).groups;
  } catch (fault) {
    app.dupes = [];
    $("#dupesSaid").textContent = faultText(fault);
    return;
  }
  renderDupes();
}

function renderDupes() {
  const groups = app.dupes ?? [];
  const many = (n, one, more = `${one}s`) => `${n} ${n === 1 ? one : more}`;
  $("#dupesSaid").textContent = groups.length
    ? `${many(groups.length, "song")} came in more than once. Pick the copy to keep in each, then Merge: playlists and macros move over to it, and it gains the others' arrangements and translations.`
    : "No song in the library came in more than once.";
  $("#dupesList").replaceChildren(...groups.map((group, g) => {
    const rows = group.songs.map((song, n) => {
      const said = [song.ccli ? `CCLI ${song.ccli}` : null, song.cued ? `in ${many(song.cued, "playlist item")}` : "in no playlist", n ? `${song.alike}% alike` : null];
      return el("label", {}, el("input", { type: "radio", name: `dupe-${g}`, value: song.song, checked: song.song === (group.keep ?? group.songs[0].song), onchange: () => { group.keep = song.song; } }),
        el("span", { className: "grow" }, el("span", { className: "k" }, song.title), el("br"), el("span", { className: "v" }, said.filter(Boolean).join(" · "))));
    });
    const merge = el("button", { className: "btn", type: "button" }, "Merge");
    merge.addEventListener("click", () => mergeDupes(group, merge));
    return el("div", { className: "dupes" }, el("span", { className: "v" }, group.why === "ccli" ? "Same CCLI number" : "Same title and words"), ...rows, merge);
  }));
}

async function mergeDupes(group, button) {
  if (!app.dupes?.includes(group)) return;
  const keep = group.keep ?? group.songs[0].song;
  const merge = group.songs.map((song) => song.song).filter((id) => id !== keep);
  button.disabled = true;
  let merged;
  try {
    merged = await invoke("song_merge", { merge: { keep, merge } });
  } catch (fault) {
    button.disabled = false;
    $("#dupesSaid").textContent = faultText(fault);
    return;
  }
  (app.mergeUndos ??= []).push(merged.undo);
  app.dupes = app.dupes.filter((other) => other !== group);
  renderDupes();
  const moved = [[merged.moved, "playlist item"], [merged.macro_steps, "macro step"]].filter(([n]) => n).map(([n, noun]) => counted(n, noun)).join(" and ");
  $("#dupesSaid").textContent = `Merged ${merge.length === 1 ? "a copy" : `${merge.length} copies`} into ${merged.song.title}${moved && `, moving ${moved} to it`}.`;
  renderDupesUndo();
  await loadLibrary();
}

// Undo takes back the latest merge first, as the engine refuses one a later merge built on.
async function undoMerge() {
  const undo = app.mergeUndos?.at(-1);
  if (!undo) return;
  $("#dupesUndo").disabled = true;
  try {
    const back = await invoke("song_merge_undo", { undo: { undo } });
    app.mergeUndos.pop();
    await openDuplicates();
    $("#dupesSaid").textContent = `Took the merge back: ${back.song.title} ${back.edited ? "was edited since, so it stays as it is now; its copies, playlist items and macro steps are back" : "is as it was, with its copies, playlist items and macro steps"}.`;
  } catch (fault) {
    $("#dupesSaid").textContent = `The merge wasn't taken back: ${faultText(fault)}`;
  }
  renderDupesUndo();
  await loadLibrary();
}

function renderDupesUndo() {
  $("#dupesUndo").hidden = !app.mergeUndos?.length;
  $("#dupesUndo").disabled = false;
}

// "Added playlist Sunday with 3 songs, 2 media items. Already here, so kept as they were: 1 song."
function bundleSaid({ playlist, added, kept, lacks = [] }) {
  const count = (items) => [["song", items.songs], ["theme", items.themes], ["layout", items.layouts ?? []], ["media item", items.media]]
    .filter(([, ids]) => ids.length).map(([what, ids]) => `${ids.length} ${what}${ids.length === 1 ? "" : "s"}`).join(", ");
  const brought = count(added);
  const had = count(kept);
  return `Added playlist ${playlist.name}${brought ? ` with ${brought}` : ""}.${had ? ` Already here, so kept as they were: ${had}.` : ""}${lacks.length ? ` This Mac lacks what it uses: ${leftOut(lacks)}. Set up each here before the service.` : ""}`;
}

// "timer Countdown, macro Camera 1, Bible Made", for what a bundle or the shared folder doesn't carry.
const leftOut = (items) => items.map((item) => `${item.kind === "bible" ? "Bible" : item.kind} ${item.name}`).join(", ");

// The heading, bar and buttons follow every count; the rows are drawn again only when `rows` says so.
function renderBatch(rows = true) {
  const batch = app.batch;
  if (!batch || !$("#sheetBatch").open) return;
  $("#shelfReport").hidden = true;
  const done = batch.rows.filter((r) => r.ok !== null);
  const good = done.filter((r) => r.ok).length;
  const n = batch.rows.length;
  const busy = batch.bringing && (batch.running || !!batch.retrying);
  if (batch.bringing) $("#batchH").textContent = bringHeading(batch);
  else $("#batchH").textContent = batch.running ? `Importing… ${done.length} of ${n} done` : `Imported ${good} of ${n} file${n === 1 ? "" : "s"}`;
  const songs = busy && batch.progress ? bringCount(batch.progress) : null;
  $("#batchBar").hidden = !songs;
  if (songs) {
    $("#batchFill").style.width = `${(100 * songs.done) / songs.total}%`;
    $("#batchRail").setAttribute("aria-valuemax", String(songs.total));
    $("#batchRail").setAttribute("aria-valuenow", String(songs.done));
  }
  $("#batchSkipped").textContent = stoppedNote(batch);
  $("#batchSkipped").hidden = !$("#batchSkipped").textContent;
  $("#batchRest").hidden = !stoppedShort(batch);
  $("#batchCancel").hidden = !busy;
  $("#batchCancel").disabled = !!batch.stopping;
  $("#batchDone").disabled = batch.running || !!batch.retrying;
  $("#batchDupes").hidden = !batch.dupes;
  $("#batchDupes").textContent = batch.dupes ? `Tidy ${batch.dupes} duplicate song${batch.dupes === 1 ? "" : "s"}…` : "";
  if (!rows) return;
  const report = batch.bringing && !batch.running && batch.rows.length > 0;
  const line = (row) => {
    const said = batchLine(row);
    const action = report && row.ok && row.left?.length ? broughtAction(row) : null;
    if (action) said.append(action);
    return said;
  };
  $("#batchShow").hidden = !report;
  $("#batchSave").hidden = !report || bringGroups(batch).every((group) => !REPORTED.has(group.id) || !group.rows.length);
  if (report) renderReport(batch, line);
  else $("#batchList").replaceChildren(...batch.rows.map(line));
}

const THEME_SAMPLE = "Holy, holy, holy\nLord God Almighty";
const TRANSLATION_SAMPLE = "Santo, santo, santo\nSeñor omnipotente";

// An id the engine takes, from a name, that nothing in `taken` has yet, like "evening-2".
function freeId(name, taken, max, fallback) {
  const base = name.normalize("NFKD").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, max - 4).replace(/-+$/, "") || fallback;
  let id = base;
  for (let n = 2; taken.has(id); n += 1) id = `${base}-${n}`;
  return id;
}

function renderThemePane() {
  emptyInto("themePane", app.themes.length ? null : app.themesFault ? ["Can't read the themes", faultText(app.themesFault)] : ["Reading the themes", ""]);
  const songTheme = app.settings?.song_theme ?? "";
  $("#songTheme").replaceChildren(el("option", { value: "" }, "Lyrics (the starter)"),
    ...app.themes.filter((t) => t.id !== "lyrics").map((t) => el("option", { value: t.id }, t.name)));
  $("#songTheme").value = songTheme;
  $("#themeGrid").replaceChildren(...app.themes.map((theme) => {
    const starter = app.starters?.includes(theme.id);
    const button = el("button", { className: "theme", type: "button", "aria-pressed": String(app.themeUse === theme.id) }, slide(THEME_SAMPLE, theme), tileName(starter ? `${theme.name} · starter` : theme.name));
    button.dataset.theme = theme.id;
    button.addEventListener("click", () => { app.themeUse = theme.id; renderThemePane(); });
    button.addEventListener("dblclick", () => editTheme(theme));
    return button;
  }));
  renderThemeUse();
}

// What a theme can be used for: the song open in the library, and the playlist it was opened from.
function themeTargets() {
  const cue = app.pick.kind === "cue" ? app.pick.cue : null;
  const song = cue?.kind === "song" && app.slides?.song?.id === cue.song ? app.slides.song : null;
  const playlist = app.pick.kind === "sheet" ? app.pick.playlist : app.pick.from?.playlist ?? null;
  return { song, playlist: playlist ? named("playlists", playlist) : null };
}

function renderThemeUse() {
  const theme = app.themes.find((t) => t.id === app.themeUse);
  $("#themeUse").hidden = !theme;
  if (!theme) return;
  const { song, playlist } = themeTargets();
  $("#themeUseName").textContent = theme.name;
  const section = $("#themeUseSection").value;
  $("#themeUseSection").replaceChildren(...(song?.sections ?? []).map((s) => el("option", { value: s.id }, sectionLabel(s.id))));
  if (song?.sections.some((s) => s.id === section)) $("#themeUseSection").value = section;
  $("#themeUseSection").disabled = $("#themeUseSectionBtn").disabled = $("#themeUseSong").disabled = !song;
  $("#themeUseSong").textContent = song ? `Song: ${song.title}` : "The open song";
  $("#themeUsePlaylist").disabled = !playlist;
  $("#themeUsePlaylist").textContent = playlist ? `Playlist: ${playlist.name}` : "The open playlist";
  $("#themeUseWhy").textContent = song || playlist ? "" : "Open a song or a playlist in the library to use this theme for it, one of its sections or every song and passage in it.";
}

function useTheme(where) {
  const theme = themeById(app.themeUse);
  const { song, playlist } = themeTargets();
  if (!theme || (where === "playlist" ? !playlist : !song)) return;
  if (where === "playlist") applyTheme(theme, playlistTarget(playlist));
  else if (where === "song") applyTheme(theme, { where, song: song.id, label: song.title });
  else applyTheme(theme, sectionTarget(song, $("#themeUseSection").value));
}

// A target is where a theme goes: { where: "section", song, section }, { where: "song", song }
// or { where: "playlist", playlist }, each with the label the operator reads.
function sectionTarget(song, section) {
  return { where: "section", song: song.id, section, label: `${sectionLabel(section)} of ${song.title}` };
}

function playlistTarget(playlist) {
  return { where: "playlist", playlist: playlist.id, label: `Every song and passage in ${playlist.name}` };
}

async function applyTheme(theme, target) {
  try {
    if (target.where === "playlist") storePlaylist(await invoke("playlist_theme", { id: target.playlist, theme: theme.id }));
    else {
      const fresh = await invoke("song", { id: target.song });
      await invoke("song_replace", { opened: fresh, song: target.where === "song"
        ? { ...fresh, theme: theme.id }
        : { ...fresh, sections: fresh.sections.map((s) => (s.id === target.section ? { ...s, theme: theme.id } : s)) } });
    }
  } catch (fault) {
    toast(`${theme.name} wasn't used: ${faultText(fault)}`);
    return;
  }
  toast(`${target.label} shows in ${theme.name}`);
  if (app.pick.kind === "cue") loadSlides(app.pick.cue);
}

// Where a slide's theme can go: its group, its song and the playlist it was opened from.
function slideTargets(cue, section) {
  const song = cue.kind === "song" && app.slides?.song?.id === cue.song ? app.slides.song : null;
  const playlist = app.pick.from ? named("playlists", app.pick.from.playlist) : null;
  return [
    ...(song && section ? [sectionTarget(song, section)] : []),
    ...(song ? [{ where: "song", song: song.id, label: song.title }] : []),
    ...(playlist ? [playlistTarget(playlist)] : []),
  ];
}

// The Themes shelf: each theme as a picture of words in it; clicking one offers it for the open
// song, each of its groups and the playlist it came from.
function themeShelf() {
  if (!app.themes.length) return emptyState(...(app.themesFault ? ["Can't read the themes", faultText(app.themesFault)] : ["Reading the themes", ""]));
  const shown = app.themes.filter((theme) => matches(theme.name, theme.id));
  if (!shown.length) return emptyState("Nothing matches", `No theme has \u201c${$("#find").value.trim()}\u201d in its name.`);
  return el("div", { className: "themes shelf-themes" }, ...shown.map((theme) => {
    const button = el("button", { className: "theme", type: "button", "aria-haspopup": "menu" }, slide(THEME_SAMPLE, theme), tileName(theme.name));
    button.dataset.theme = theme.id;
    const open = async (event) => {
      event.preventDefault();
      app.starters ??= await invoke("theme_starters").catch(() => undefined);
      const { song, playlist } = libraryReady() ? themeTargets() : {};
      const targets = [
        ...(song ? song.sections.map((s) => sectionTarget(song, s.id)) : []),
        ...(song ? [{ where: "song", song: song.id, label: song.title }] : []),
        ...(playlist ? [playlistTarget(playlist)] : []),
      ];
      openMenu(menuAt(event, button), [
        { head: targets.length ? `Use ${theme.name} for` : "Open a song or a playlist to use this theme for it" },
        ...targets.map((target) => ({ label: target.label, run: () => applyTheme(theme, target) })),
        ...(libraryReady() ? [{ label: "Edit theme…", run: () => editTheme(theme) }] : []),
        ...(app.starters?.includes(theme.id) || !libraryReady() ? [] : [{ label: "Delete", run: () => deleteTheme(theme) }]),
      ]);
    };
    button.addEventListener("click", open);
    button.addEventListener("contextmenu", open);
    return button;
  }));
}

function targetMenu(at, targets, lead = []) {
  const themes = themeItems(at, targets);
  if (lead.length || themes.length) openMenu(at, [...lead, ...themes]);
}

function themeItems(at, targets) {
  return targets.length && app.themes.length && libraryReady() ? [
    { head: "Apply theme to" },
    ...targets.map((target) => ({ label: `${target.label}…`, run: () => openMenu(at, [
      { head: `Apply to ${target.label}` },
      ...app.themes.map((theme) => ({ theme, label: theme.name, run: () => applyTheme(theme, target) })),
    ]) })),
  ] : [];
}

// Where a menu opens: at the pointer, or under the element when the keyboard asked for it.
function menuAt(event, anchor) {
  if (event.clientX || event.clientY) return { x: event.clientX, y: event.clientY, anchor };
  const box = anchor.getBoundingClientRect();
  return { x: box.left, y: box.bottom + 4, anchor };
}

function openMenu(at, items) {
  const menu = $("#themeMenu");
  menu.replaceChildren(...items.map((item) => {
    if (item.head) return el("div", { className: "menu-head", role: "presentation" }, item.head);
    const button = el("button", { className: "menu-item", type: "button", disabled: !!item.disabled, role: "checked" in item ? "menuitemradio" : "menuitem", ...("checked" in item ? { "aria-checked": String(item.checked) } : {}) },
      ...(item.theme ? [slide(THEME_SAMPLE, item.theme)] : []), el("span", { title: item.label }, item.label));
    if (item.run) button.addEventListener("click", () => { closeMenu(false); item.run(); });
    return button;
  }));
  menu.hidden = false;
  app.menuFrom = at.anchor;
  const box = menu.getBoundingClientRect();
  menu.style.left = `${Math.max(8, Math.min(window.innerWidth - box.width - 8, at.x))}px`;
  menu.style.top = `${Math.max(8, Math.min(window.innerHeight - box.height - 8, at.y))}px`;
  menu.querySelector(".menu-item:enabled")?.focus();
}

function closeMenu(refocus) {
  if ($("#themeMenu").hidden) return;
  $("#themeMenu").hidden = true;
  if (refocus && app.menuFrom?.isConnected) app.menuFrom.focus();
}

$("#themeMenu").addEventListener("keydown", (event) => {
  const items = [...$("#themeMenu").querySelectorAll(".menu-item:enabled")];
  const at = items.indexOf(document.activeElement);
  const step = { ArrowDown: 1, ArrowUp: -1 }[event.key];
  if (event.key === "Escape" || event.key === "Tab") closeMenu(true);
  else if (step) items[(at + step + items.length) % items.length]?.focus();
  else {
    // Space presses the choice, and neither it nor a sideways arrow steps the slides behind the menu.
    if ([" ", "ArrowLeft", "ArrowRight"].includes(event.key)) event.stopPropagation();
    return;
  }
  event.preventDefault();
  event.stopPropagation();
});
document.addEventListener("pointerdown", (event) => { if (!$("#themeMenu").contains(event.target)) closeMenu(false); }, true);

$("#themeUseSectionBtn").addEventListener("click", () => useTheme("section"));
$("#themeUseSong").addEventListener("click", () => useTheme("song"));
$("#themeUsePlaylist").addEventListener("click", () => useTheme("playlist"));
$("#themeEditBtn").addEventListener("click", () => { const theme = themeById(app.themeUse); if (theme) editTheme(theme); });

async function setSongTheme(theme) {
  try {
    await saveSettings({ song_theme: theme || null });
    if (app.pick.kind === "cue" && app.pick.cue?.kind === "song") loadSlides(app.pick.cue);
  } catch (fault) {
    toast(`The songs' theme wasn't changed: ${faultText(fault)}`);
  }
  renderThemePane();
}

$("#songTheme").addEventListener("change", () => setSongTheme($("#songTheme").value));

async function loadStarters() {
  app.starters ??= await invoke("theme_starters");
  renderThemePane();
}

// The theme sheet works on a copy: { mode, theme, file, exists, fault, busy }. A starter is
// never changed, so its mode is "copy" and saving adds a new theme.
async function editTheme(theme) {
  await loadStarters();
  const copy = app.starters.includes(theme.id);
  const working = structuredClone(theme);
  if (copy) working.name = `${Array.from(theme.name).slice(0, 75).join("")} copy`;
  openTheme({ mode: copy ? "copy" : "edit", theme: working });
}

function openTheme(edit) {
  app.themeEdit = { fault: null, busy: false, exists: false, ...edit };
  if (!app.fonts) {
    app.fonts = [];
    invoke("fonts").then(({ fonts }) => { app.fonts = fonts; fillThemeForm(); }, () => { app.fonts = null; });
  }
  sheetError($("#themeErr"), null);
  fillThemeForm();
  $("#sheetTheme").showModal();
  renderThemeSheet();
}

function fillThemeForm() {
  const theme = app.themeEdit?.theme;
  if (!theme) return;
  $("#thName").value = theme.name;
  $("#thBg").value = theme.background;
  $("#thColor").value = theme.text.color;
  const installed = app.fonts ?? [];
  const names = theme.text.font_name && !installed.includes(theme.text.font_name) ? [theme.text.font_name, ...installed] : installed;
  $("#thFontInstalled").replaceChildren(...names.map((name) => el("option", { value: `installed:${name}` }, name)));
  $("#thFont").value = theme.text.font_name ? `installed:${theme.text.font_name}` : theme.text.font;
  $("#thSize").value = theme.text.size;
  $("#thMargin").value = theme.text.margin;
  $("#thCaps").checked = Boolean(theme.text.all_caps);
  $("#thSpacing").value = (theme.text.line_spacing ?? SPACING_DEFAULT) / 100;
  const tr = theme.translation;
  $("#thTrOn").checked = Boolean(tr);
  $("#thTrSize").value = tr?.size ?? Math.max(16, Math.round(theme.text.size * 0.7));
  $("#thTrColor").value = tr?.color ?? theme.text.color;
  $("#thTrSize").disabled = $("#thTrColor").disabled = !tr;
  for (const [name, { key, start, size }] of Object.entries(EFFECTS)) {
    const effect = theme.text.effects?.[key];
    $(`#th${name}On`).checked = Boolean(effect);
    $(`#th${name}`).value = effect ? size(effect) : start;
    $(`#th${name}Color`).value = effect?.color ?? "#000000";
    $(`#th${name}`).disabled = $(`#th${name}Color`).disabled = !effect;
  }
}

function renderThemeSheet() {
  const e = app.themeEdit;
  if (!e || !$("#sheetTheme").open) return;
  const theme = e.theme;
  const file = e.mode === "file";
  const replace = e.mode === "edit" || (file && e.exists);
  $("#themeH").textContent = file ? "Import a theme file" : e.mode === "copy" ? "Change a starter theme" : "Change a theme";
  $("#themeFrom").hidden = !file;
  $("#themeFileName").textContent = e.file ?? "";
  $("#themeFileKind").textContent = ["LivePresenter theme", theme?.id].filter(Boolean).join(" · ");
  emptyInto("theme", e.fault ? ["Can't import it", faultText(e.fault)] : !theme ? ["Reading the file", ""] : null);
  $("#themeForm").hidden = !theme || Boolean(e.fault);
  if (theme) {
    const preview = slide(THEME_SAMPLE, theme);
    if (theme.translation) preview.querySelector(".txt").append(el("span", { className: "tr", style: { fontSize: `${theme.translation.size / CANVAS_PX_PER_CQW}cqw`, color: theme.translation.color } }, TRANSLATION_SAMPLE));
    if (theme.copyright) preview.append(el("div", { className: "credit", style: { color: theme.text.color, fontFamily: fontFamily(theme.text) } }, COPYRIGHT_SAMPLE));
    $("#themePrev").replaceChildren(preview);
    for (const [group, value] of [["#thAlign", theme.text.align], ["#thPosition", theme.text.position], ["#thCopyright", theme.copyright ?? ""]]) {
      for (const button of $$(`${group} [data-v]`)) button.setAttribute("aria-pressed", String(button.dataset.v === value));
    }
    for (const button of $$("#thFace [data-v]")) button.setAttribute("aria-pressed", String(Boolean(theme.text[button.dataset.v])));
  }
  $("#themeNote").textContent = e.mode === "copy" ? "Starter themes stay as they are, so saving keeps your changes as a new theme."
    : replace && file ? "A theme with this id is here already. Importing replaces it."
    : replace ? "Everything shown in this theme changes when you save, including what's on screen now." : "";
  const sized = theme && Number.isInteger(theme.text.size) && Number.isInteger(theme.text.margin) && effectSizesFit(theme) && spacingFits(theme) && (!theme.translation || Number.isInteger(theme.translation.size));
  $("#themeSave").disabled = app.link !== "up" || e.busy || !sized || Boolean(e.fault) || !theme.name.trim();
  $("#themeSave").textContent = e.busy ? "Saving…" : file ? (e.exists ? "Replace theme" : "Import theme") : e.mode === "copy" ? "Save as a new theme" : "Save theme";
}

function themeInput(apply) {
  const theme = app.themeEdit?.theme;
  if (!theme) return;
  apply(theme);
  renderThemeSheet();
}

async function pickThemeFile(file) {
  app.importLimits ??= await invoke("import_limits");
  const limit = app.importLimits.theme;
  if (file.size > limit) {
    openTheme({ mode: "file", file: file.name, theme: null, fault: { detail: `${file.name} is ${megabytes(file.size)}, and the most a theme file can be is ${megabytes(limit)}` } });
    return;
  }
  openTheme({ mode: "file", file: file.name, theme: null });
  const e = app.themeEdit;
  try {
    const picked = await invoke("theme_file", new Uint8Array(await file.arrayBuffer()));
    e.theme = picked.theme;
    e.exists = picked.exists;
    if (app.themeEdit === e) fillThemeForm();
  } catch (fault) {
    e.fault = fault;
  }
  renderThemeSheet();
}

async function saveTheme() {
  const e = app.themeEdit;
  e.busy = true;
  sheetError($("#themeErr"), null);
  renderThemeSheet();
  try {
    const theme = e.mode === "copy" ? { ...e.theme, id: freeId(e.theme.name, new Set(app.themes.map((t) => t.id)), 40, "theme") } : e.theme;
    const replace = e.mode === "edit" || (e.mode === "file" && e.exists);
    const saved = await invoke(replace ? "theme_update" : "theme_add", { theme });
    $("#sheetTheme").close();
    const at = app.themes.findIndex((t) => t.id === saved.id);
    if (at < 0) app.themes.push(saved);
    else app.themes[at] = saved;
    app.loaded += 1;
    renderThemes();
    renderThemePane();
    renderLive();
    toast(`${saved.name} saved`);
    loadThemes();
  } catch (fault) {
    sheetError($("#themeErr"), fault);
  } finally {
    e.busy = false;
    renderThemeSheet();
  }
}

function renderBiblePane() {
  const shelf = app.library.bibles;
  const list = shelf?.list ?? [];
  emptyInto("biblePane", shelf?.fault ? ["Can't read the Bibles", faultText(shelf.fault)] : !shelf ? ["Reading the Bibles", ""] : !list.length ? ["No Bibles yet", "Import a translation to show scripture."] : null);
  $("#bibleList").hidden = $("#bibleListHead").hidden = !list.length;
  $("#bibleList").replaceChildren(...list.map((bible) => el("div", {}, el("span", { className: "k grow" }, bible.name), el("span", { className: "v" }, `${bible.id.toUpperCase()} · ${bible.license}`),
    el("button", { className: "btn sm", type: "button", textContent: "Open", onclick: () => openBibleShelf(bible.id) }))));
}

// Open in a translation's row in Setup takes the operator to it on the Bible shelf.
function openBibleShelf(bible) {
  setMode("run");
  app.shelf = "bibles";
  pickBible(bible);
}

function isUsfm(bytes) {
  return new TextDecoder().decode(bytes.subarray(0, 256)).replace(/^[\s﻿]+/, "").startsWith("\\");
}

// Picked files become one translation: one OSIS or Zefania file, or USFM books joined the way
// the CLI joins them.
async function pickBibleFiles(files) {
  app.importLimits ??= await invoke("import_limits");
  const limit = app.importLimits.bible;
  const size = files.reduce((sum, file) => sum + file.size + 1, -1);
  const stem = files.length === 1 ? files[0].name.replace(/\.[^.]*$/, "") : "";
  const b = { names: files.map((file) => file.name), size, kind: "", bytes: null, fault: null, busy: false };
  app.bibleImport = b;
  $("#bibleName").value = stem ? labelFor(stem) : "";
  $("#bibleAbbr").value = stem ? freeId(stem, new Set(), 64, "").toUpperCase() : "";
  $("#bibleLicense").value = "";
  sheetError($("#bibleErr"), null);
  $("#sheetBible").showModal();
  renderBibleSheet();
  if (size > limit) {
    b.fault = { detail: `${files.length === 1 ? files[0].name : "The files"} come to ${megabytes(size)}, and the most a translation can be is ${megabytes(limit)}` };
  } else {
    const parts = await Promise.all(files.map(async (file) => new Uint8Array(await file.arrayBuffer())));
    const usfm = parts.every(isUsfm);
    if (parts.length > 1 && !usfm) {
      b.fault = { detail: "Only USFM books, one file each, join into one translation. Import an OSIS or Zefania file on its own." };
    } else {
      b.kind = usfm ? `USFM · ${parts.length} book file${parts.length === 1 ? "" : "s"}` : "OSIS or Zefania XML";
      b.bytes = new Uint8Array(size);
      let at = 0;
      for (const part of parts) {
        if (at) b.bytes[at++] = 10;
        b.bytes.set(part, at);
        at += part.length;
      }
    }
  }
  renderBibleSheet();
}

function renderBibleSheet() {
  const b = app.bibleImport;
  if (!b || !$("#sheetBible").open) return;
  $("#bibleFileName").textContent = b.names.length === 1 ? b.names[0] : `${b.names.length} file${b.names.length === 1 ? "" : "s"}`;
  $("#bibleFileKind").textContent = [b.kind, megabytes(b.size)].filter(Boolean).join(" · ");
  emptyInto("bible", b.fault ? ["Can't import it", faultText(b.fault)] : !b.bytes ? ["Reading the file", ""] : null);
  const filled = ["#bibleName", "#bibleAbbr", "#bibleLicense"].every((field) => $(field).value.trim());
  $("#bibleImport").disabled = app.link !== "up" || b.busy || !b.bytes || !filled;
  $("#bibleImport").textContent = b.busy ? "Importing…" : "Import Bible";
}

async function importBible() {
  const b = app.bibleImport;
  b.busy = true;
  sheetError($("#bibleErr"), null);
  renderBibleSheet();
  const field = (id) => encodeURIComponent($(id).value.trim());
  try {
    const done = await invoke("bible_file_import", b.bytes, { headers: { "x-id": encodeURIComponent($("#bibleAbbr").value.trim().toLowerCase()), "x-name": field("#bibleName"), "x-license": field("#bibleLicense") } });
    $("#sheetBible").close();
    const shelf = app.library.bibles;
    if (shelf?.list && !shelf.list.some((bible) => bible.id === done.bible.id)) shelf.list.push(done.bible);
    renderBiblePane();
    const skipped = done.skipped_books ? `, ${done.skipped_books} book${done.skipped_books === 1 ? "" : "s"} outside the 66 left out` : "";
    toast(`${done.bible.name}: ${done.books} book${done.books === 1 ? "" : "s"}, ${done.verses} verse${done.verses === 1 ? "" : "s"}${skipped}`);
    loadLibrary();
  } catch (fault) {
    sheetError($("#bibleErr"), fault);
  } finally {
    b.busy = false;
    renderBibleSheet();
  }
}

function pickedMessage() {
  return (app.messages?.list ?? []).find((m) => m.id === app.msgPick) ?? null;
}

function renderPage() {
  if (!$("#sheetPage").open) return;
  const list = app.messages;
  const messages = list?.list ?? [];
  emptyInto("msg", !list ? ["Loading", ""] : list.fault ? ["Can't read the messages", faultText(list.fault)]
    : !messages.length ? ["No messages yet", "Write one below, like a nursery page: Parent of {Child}, please come to the nursery."] : null);
  const editing = !!app.msgEdit;
  $("#msgNew").hidden = !(app.msgNew || editing || (list && !list.fault && !messages.length));
  $("#msgNewLab").textContent = editing ? "Edit message" : "New message";
  $("#msgCancel").hidden = !editing;
  $("#msgSave").textContent = editing ? "Save changes" : "Save message";
  $("#msgStarter").hidden = !list || !!list.fault || !!messages.length || editing;
  $("#msgStarter").disabled = app.link !== "up";
  $("#msgNewBtn").hidden = !list || !!list.fault || !$("#msgNew").hidden;
  $("#msgSave").disabled = app.link !== "up" || !$("#msgNewName").value.trim() || !$("#msgNewText").value.trim();
  const msg = pickedMessage();
  $("#msgDelete").hidden = !msg || locked() || editing || app.msgNew;
  $("#msgDelete").disabled = app.link !== "up" || locked();
  $("#msgEdit").hidden = !msg || locked() || editing || app.msgNew;
  $("#msgEdit").disabled = app.link !== "up" || locked();
  const key = JSON.stringify([messages, app.msgPick, app.msgTimers, locked(), app.msgEdit, app.msgNew]);
  if (app.drawn.page !== key) {
    app.drawn.page = key;
    $("#msgKinds").hidden = !messages.length;
    $("#msgKinds").replaceChildren(...messages.map((m) => {
      const button = el("button", { type: "button", "aria-pressed": String(m.id === app.msgPick) }, m.name);
      button.addEventListener("click", () => {
        app.msgPick = m.id;
        app.msgValues = {};
        if (app.msgEdit) clearMessageForm();
        else renderPage();
        $("#msgFields input")?.focus();
      });
      return button;
    }));
    $("#msgIdLine").hidden = !msg;
    $("#msgIdLine").replaceChildren(...(msg ? ["Id for Companion or a Stream Deck ", idTag(msg.id)] : []));
    const counted = msg ? blanksOf(msg.text).filter(blankTimer) : [];
    $("#msgCounts").hidden = !counted.length;
    $("#msgCounts").textContent = counted.length ? `${counted.map((name) => `{${name}}`).join(", ")} counts with ${counted.map((name) => blankTimer(name).name).join(", ")}; showing it starts the timer if it isn't running.` : "";
    $("#msgFields").replaceChildren(...(msg ? typedBlanks(msg.text) : []).map((name, i) => {
      const input = el("input", { className: "input", id: `blank${i}`, autocomplete: "off", spellcheck: false, maxLength: 60, value: app.msgValues[name] ?? "" });
      input.dataset.blank = name;
      input.addEventListener("input", () => { app.msgValues[name] = input.value; renderPageFill(); });
      input.addEventListener("keydown", (event) => { if (event.key === "Enter") { event.preventDefault(); showPage(); } });
      return el("div", { className: "field" }, el("label", { htmlFor: `blank${i}` }, name), input);
    }));
  }
  $("#msgPrevWrap").hidden = !msg;
  renderPageFill();
}

// A message for the people on stage, which the stage screen draws over the words, as a stage
// message does in other presentation apps.
function renderStageNote() {
  const idle = app.link !== "up" || app.sending;
  const note = app.screens.note;
  put($("#stageNoteNow"), note ? `On the stage now: ${note}` : "");
  $("#stageNoteNow").hidden = !note;
  $("#stageNoteClear").hidden = !note;
  $("#stageNoteClear").disabled = idle;
  $("#stageNoteSend").disabled = idle || !$("#stageNoteText").value.trim();
}

async function sendStageNote() {
  const text = $("#stageNoteText").value.trim();
  if (!text || $("#stageNoteSend").disabled) return;
  const fault = await send({ area: "live", type: "stage_note", text });
  sheetError($("#pageErr"), fault);
  if (!fault) $("#stageNoteText").value = "";
  renderStageNote();
}

async function clearStageNote() {
  sheetError($("#pageErr"), await send({ area: "live", type: "clear_stage_note" }));
  renderStageNote();
}

function renderPageFill() {
  const msg = pickedMessage();
  const missing = !msg || typedBlanks(msg.text).some((name) => !(app.msgValues[name] ?? "").trim());
  $("#pageShow").disabled = missing || app.link !== "up" || app.sending;
  if (!$("#sheetPage").open || !msg) return;
  const filled = msg.text.replace(BLANK, (_, name) => (blankTimer(name) ? "0:00" : (app.msgValues[name] ?? "").trim() || name));
  if (app.drawn.pagePrev !== filled) {
    app.drawn.pagePrev = filled;
    $("#msgPrev").replaceChildren(slide(filled, null));
  }
}

function clearLower() {
  if (app.lowerThird && app.link === "up" && !app.sending) send({ area: "live", type: "clear_lower_third" });
}

async function openLower() {
  if (app.link !== "up") return;
  sheetError($("#lowerErr"), null);
  $("#sheetLower").showModal();
  renderLower();
  // Another operator or the CLI may have changed the quick list or added a theme since the app read them.
  const [settings] = await Promise.all([invoke("settings").catch(() => null), loadThemes()]);
  if (settings) app.settings = settings;
  renderLower();
}

function renderLower() {
  const people = app.settings?.people ?? [];
  $("#lowerPeople").replaceChildren(...(people.length ? people.map((person) => {
    const pick = el("button", { className: "btn sm grow", type: "button" }, [person.name, person.second].filter(Boolean).join(", "));
    pick.dataset.person = person.name;
    pick.addEventListener("click", () => {
      $("#lowerName").value = person.name;
      $("#lowerSecond").value = person.second ?? "";
      renderLower();
    });
    const forget = el("button", { className: "iconbtn", type: "button", "aria-label": `Take ${person.name} off the quick list` }, "×");
    forget.dataset.forget = person.name;
    forget.addEventListener("click", () => keepPeople(people.filter((kept) => kept !== person)));
    return el("div", { className: "row" }, pick, forget);
  }) : [el("span", { className: "small" }, "Save someone you show often, such as the pastor, to pick them here")]));
  const theme = app.settings?.lower_third_theme ?? "";
  $("#lowerTheme").replaceChildren(el("option", { value: "" }, "Stream lower third (the starter)"),
    ...app.themes.filter((t) => t.id !== "lower-third").map((t) => el("option", { value: t.id }, t.name)));
  $("#lowerTheme").value = theme;
  renderLowerPreview();
  const typed = $("#lowerName").value.trim() !== "";
  $("#lowerShow").disabled = !typed || app.link !== "up";
  $("#lowerSave").disabled = !typed;
}

// The sheet draws the lower third as the stream will, on the black screen, as the name is typed. It mirrors the
// engine's band (render/lower.rs): 120 px in from the left and up from the bottom of the 1920 x 1080 canvas, padded
// 28 px, the name bold at no more than 72 px over a second line in the theme's translation style or 0.6 the size.
function renderLowerPreview() {
  const theme = themeById($("#lowerTheme").value || "lower-third");
  const { name, second } = typedPerson();
  const style = theme?.text;
  const cqw = (px) => `${px / CANVAS_PX_PER_CQW}cqw`;
  const size = Math.min(style?.size ?? 72, 72);
  const shown = !name ? [el("div", { className: "empty" }, "Type a name to see it here")] : [el("div", {
    className: "lowerband",
    style: {
      left: cqw(120), bottom: cqw(120), padding: cqw(28), maxWidth: cqw(1920 - 240),
      ...(theme ? { background: `color-mix(in srgb, ${theme.background} 88%, transparent)` } : {}),
      ...(style ? { color: style.color, fontFamily: fontFamily(style) } : {}),
    },
  }, el("b", { style: { fontSize: cqw(size) } }, name), ...(second ? [el("span", {
    style: { fontSize: cqw(theme?.translation ? Math.min(theme.translation.size, size) : size * 0.6), color: theme?.translation?.color ?? "" },
  }, second)] : []))];
  $("#lowerPreview").replaceChildren(...shown);
  $("#lowerPreview").dataset.theme = theme?.id ?? "";
}

function typedPerson() {
  const second = $("#lowerSecond").value.trim();
  return { name: $("#lowerName").value.trim(), ...(second ? { second } : {}) };
}

async function showLower() {
  const hide = Number($("#lowerHide").value);
  const on = $("#lowerOn").value;
  const fault = await send({ area: "live", type: "show_lower_third", ...typedPerson(), ...(on === "stream" ? {} : { on }), ...(hide ? { hide_after_s: hide } : {}) });
  sheetError($("#lowerErr"), fault);
  if (!fault) $("#sheetLower").close();
}

function savePerson() {
  const person = typedPerson();
  keepPeople([...(app.settings?.people ?? []).filter((kept) => kept.name !== person.name), person]);
}

function keepPeople(people) {
  keepSettings({ people }, "The quick list");
}

async function keepSettings(change, what) {
  try {
    await saveSettings(change);
  } catch (fault) {
    toast(`${what} wasn't changed: ${faultText(fault)}`);
  }
  renderLower();
}

async function openPage() {
  if (app.link !== "up") return;
  app.msgNew = false;
  app.msgEdit = null;
  sheetError($("#pageErr"), null);
  sheetError($("#msgNewErr"), null);
  $("#sheetPage").showModal();
  renderPage();
  try {
    app.messages = { list: (await invoke("messages")).messages };
  } catch (fault) {
    app.messages = { fault };
  }
  try {
    app.msgTimers = (await invoke("timers")).timers ?? [];
  } catch {
    app.msgTimers = [];
  }
  if (!pickedMessage()) {
    app.msgPick = app.messages.list?.[0]?.id ?? null;
    app.msgValues = {};
  }
  renderPage();
  $("#msgFields input")?.focus();
}

async function saveMessage() {
  if ($("#msgSave").disabled) return;
  const second = $("#msgNewLine2").value.trim();
  await storeMessage($("#msgNewName").value.trim(), $("#msgNewText").value.trim() + (second ? `\n${second}` : ""));
}

function clearMessageForm() {
  app.msgEdit = null;
  app.msgNew = false;
  $("#msgNewName").value = "";
  $("#msgNewText").value = "";
  $("#msgNewLine2").value = "";
  sheetError($("#msgNewErr"), null);
  app.drawn.page = "";
  renderPage();
}

function editMessage() {
  const msg = pickedMessage();
  if (!msg || locked() || app.link !== "up") return;
  const [first, ...rest] = msg.text.split("\n");
  app.msgEdit = msg.id;
  app.msgNew = false;
  $("#msgNewName").value = msg.name;
  $("#msgNewText").value = first;
  $("#msgNewLine2").value = rest.join("\n");
  sheetError($("#msgNewErr"), null);
  app.drawn.page = "";
  renderPage();
  $("#msgNewName").focus();
}

// The page most churches send first, so an empty Messages sheet is one click from paging a parent.
function addNurseryMessage() {
  storeMessage("Nursery", "Parent of {Child}, please come to the nursery.");
}

async function storeMessage(name, text) {
  let made;
  try {
    made = app.msgEdit
      ? await invoke("message_update", { id: app.msgEdit, name, text })
      : await invoke("message_add", { name, text });
  } catch (fault) {
    sheetError($("#msgNewErr"), fault);
    return false;
  }
  sheetError($("#msgNewErr"), null);
  const rest = (app.messages?.list ?? []).filter((kept) => kept.id !== made.id);
  app.messages = { list: [...rest, made].sort((a, b) => a.id.localeCompare(b.id)) };
  app.msgPick = made.id;
  app.msgValues = {};
  app.msgNew = false;
  app.msgEdit = null;
  $("#msgNewName").value = "";
  $("#msgNewText").value = "";
  $("#msgNewLine2").value = "";
  app.drawn.page = "";
  renderPage();
  $("#msgFields input")?.focus();
  return true;
}

async function deleteMessage() {
  const msg = pickedMessage();
  if (!msg || locked() || app.link !== "up") return;
  const gone = await deleteOffered("messages", msg, $("#pageErr"), () => invoke("message_delete", { id: msg.id }), (back) => invoke("message_restore", { gone: back }), async () => {
    const list = (await invoke("messages")).messages;
    app.messages = { list };
    if (!pickedMessage()) {
      app.msgPick = list[0]?.id ?? null;
      app.msgValues = {};
    }
    app.drawn.page = "";
    renderPage();
  });
  if (gone && app.msgPick) $("#msgFields input")?.focus();
}

async function showPage() {
  const msg = pickedMessage();
  if (!msg || $("#pageShow").disabled) return;
  const values = Object.fromEntries(typedBlanks(msg.text).map((name) => [name, app.msgValues[name].trim()]));
  const hide = Number($("#msgHide").value);
  const fault = await send({ area: "live", type: "show_message", message: msg.id, values, ...(hide ? { hide_after_s: hide } : {}) });
  sheetError($("#pageErr"), fault);
  if (fault) return;
  app.msgValues = {};
  app.drawn.page = "";
  $("#sheetPage").close();
}

function renderButtons() {
  const up = app.link === "up";
  $("#showBtn").disabled = !up || app.sending || $("#words").value.trim() === "";
  const logo = app.logo && named("media", app.logo);
  $("#logoBtn").disabled = !up || app.sending;
  $("#logoBtn").setAttribute("aria-pressed", String(logoLive()));
  $("#logoBtn").title = logo ? `${logoLive() ? "Take" : "Put"} ${logo.name} ${logoLive() ? "off" : "on"} every screen (F12); right-click to change it` : "Choose a picture to be the logo; then F12 shows it";
  renderLogoPic();
  renderScreenControls();
  renderClears();
  renderStageNote();
  const cue = liveCue();
  $("#backBtn").disabled = !up || app.sending || !cue || (cue.index === 0 && !neighbour(-1));
  const aim = aimedSlide();
  $("#nextBtn").disabled = !up || app.sending || (aim < 0 && !cue && !app.resume);
  $("#putBackBtn").disabled = !up || app.sending || app.restoring || !app.history.length;
  $("#putBackBtn").title = app.history.length ? `Put back what was showing before (Z): ${pictureName(app.history.at(-1))}` : "Put back what was showing before (Z)";
  renderNext(cue, aim);
  renderPick();
  renderQuick();
  renderEditLive();
}

// A slide picked with Jump to is what Next shows, so the Next monitor shows it too.
function renderNext(cue, aim) {
  const items = named("playlists", app.liveFrom?.playlist)?.items;
  const logo = !!cue && logoLive();
  const over = cue ?? app.resume;
  const back = aim < 0 && over && !over.from && !logo ? app.setAside : null;
  const key = JSON.stringify([aim >= 0 ? ["aim", cueKey(app.pick.cue), aim, app.slides?.list?.length]
    : cue ? [cueKey(cue.cue), cue.index, app.liveSlides && app.liveSlidesRead, app.liveFrom, app.soundAt, items, logo] : [cueKey(app.resume?.cue)], back && [cueKey(back.cue), back.index]]);
  if (app.aheadFor !== key) {
    app.aheadFor = key;
    const backTo = back && `${cueLabel(back.cue)}, slide ${back.index + 1}`;
    app.ahead = aim >= 0 ? aimedAhead(aim)
      : logo ? { say: "Take down logo", slide: app.liveSlides?.[cue.index] ?? null, logo: `Logo is up. Next takes it down and returns to ${slideName(cue)}.` }
      : back ? { say: `Back to ${backTo}`, slide: null, crossing: true, tip: `Next goes back to ${backTo}.` }
      : !cue && app.resume ? { say: `carries on from ${cueLabel(app.resume.cue)}`, slide: null } : null;
    if (back) invoke("slides", { cue: back.cue }).then((list) => {
      if (app.aheadFor !== key || !list?.slides[back.index]) return;
      app.ahead = { ...app.ahead, slide: list.slides[back.index] };
      drawNext();
    }).catch(() => {});
    else if (aim < 0 && cue && app.liveSlides && !logo) aheadOf(cue).then((ahead) => {
      if (app.aheadFor !== key) return;
      app.ahead = ahead;
      drawNext();
    });
  }
  drawNext();
}

function aimedAhead(at) {
  const list = app.slides?.list;
  const groups = slideGroups(app.slides?.song, list, app.pick.cue);
  return { say: groups ? sectionLabel(groups[at]) : `Slide ${at + 1}`, slide: list?.[at] ?? null };
}

// The engine's Next: the live item's next switched-on slide, else the playlist's next item that has
// one or is a sound to play (headers passed, empty items skipped), else nothing, so Next clears.
async function aheadOf(cue) {
  const at = nextOn(app.liveOff, cue.index);
  if (at < app.liveSlides.length) {
    const groups = slideGroups(app.liveSong, app.liveSlides, cue.cue);
    return { say: groups ? sectionLabel(groups[at]) : `Slide ${at + 1}`, slide: app.liveSlides[at] };
  }
  const next = neighbour(1);
  let skips = 0;
  for (const item of next ? named("playlists", next.playlist).items.slice(next.at) : []) {
    if (item.kind === "header") continue;
    if (item.kind === "media" && named("media", item.media)?.kind === "audio") return { say: cueLabel(item), slide: null, crossing: true, skips };
    const list = await invoke("slides", { cue: item }).catch(() => null);
    const first = nextOn(list?.off, -1);
    if (list && first < list.slides.length) return { say: cueLabel(item), slide: list.slides[first], crossing: true, skips };
    skips += 1;
  }
  return { say: cue.cue.kind === "song" ? "End of song" : "End of item", slide: null, end: true };
}

function drawNext() {
  const ahead = app.ahead;
  const crossing = !!ahead?.crossing;
  const say = !ahead ? "Next" : ahead.end ? ahead.say : `Next · ${ahead.say}${ahead.skips ? ` (skips ${ahead.skips} empty)` : ""}`;
  put($("#nextSay"), say);
  $("#nextBtn").title = `${ahead?.logo ?? ahead?.tip ?? `${say}.`} ${$("#nextBtn").dataset.keys}`;
  put($("#nextLab"), ahead?.logo ? "UNDER THE LOGO" : crossing ? "NEXT ITEM" : "NEXT");
  $("#nextBtn").classList.toggle("crossing", crossing);
  $("#nextMon").classList.toggle("crossing", crossing);
  if (app.aheadDrawn === ahead) return;
  app.aheadDrawn = ahead;
  const empty = ahead?.end ? "The background" : ahead && !ahead.slide && crossing ? `Plays ${ahead.say}` : "";
  $("#nextPic").replaceChildren(ahead?.slide ? slideCard(ahead.slide) : slide(null, null, empty));
}

// Every clear stays pressable while the engine is there; each shows full contrast only while
// its layer is up, so the operator can read what is on the screens from the buttons.
function renderClears() {
  const idle = app.link !== "up" || app.sending;
  const screensUp = !!describeLive(app.live) || !!app.message || !!app.prop || !!app.lowerThird;
  const up = {
    clearAll: screensUp || !!app.lostInput || (clearFadesMusic() && musicOn()),
    clearWords: wordsLive() && !wordsCleared(),
    clearMediaBtn: !!mediaLive() || !!app.background || !!app.lostInput,
    clearPropBtn: !!app.prop,
    clearAudioBtn: musicOn(),
    clearMsgBtn: !!app.message,
  };
  for (const [id, on] of Object.entries(up)) {
    $(`#${id}`).disabled = idle || (id === "clearWords" && app.live === null);
    $(`#${id}`).dataset.up = String(on);
  }
  $("#clearAllMusic").hidden = !clearFadesMusic();
  if (typeof renderClearGroupRow === "function") renderClearGroupRow(idle || !(screensUp || musicOn()));
}

function pickedVideo() {
  const list = app.pick.kind === "cue" ? app.slides?.list : null;
  return list?.length === 1 && list[0].kind === "video";
}

function videoLive() {
  const live = liveCue();
  return !!live && live.slide.kind === "video" && cueKey(live.cue) === cueKey(app.pick.cue);
}

function renderPlayer() {
  const video = pickedVideo();
  $("#player").hidden = !video;
  $("#cueSlides").hidden = video;
  if (!video) return;
  const live = videoLive();
  const playing = live && !!app.video?.playing;
  const up = app.link === "up";
  $("#ppBtn").disabled = !up || app.sending;
  $("#ppBtn").setAttribute("aria-label", playing ? "Pause" : "Play");
  $("#ppPlay").toggleAttribute("hidden", playing);
  $("#ppPause").toggleAttribute("hidden", !playing);
  $("#rewindBtn").disabled = !up || app.sending || !live;
  const length = videoLength();
  const at = Math.min(length ?? Infinity, scrubbing ?? (live ? app.video?.position_ms ?? 0 : 0));
  const scrub = $("#scrub");
  scrub.setAttribute("aria-disabled", String(!up || !live || !length));
  scrub.setAttribute("aria-valuemax", String(length ?? 0));
  scrub.setAttribute("aria-valuenow", String(Math.round(at)));
  scrub.setAttribute("aria-valuetext", length ? `${clockText(Math.floor(at / 1000))} of ${clockText(Math.floor(length / 1000))}` : "No video");
  const share = length ? `${(at / length) * 100}%` : "0%";
  $("#scrubFill").style.width = share;
  $("#scrubKnob").style.left = share;
  $("#tcE").textContent = clockText(Math.floor(at / 1000));
  $("#tcR").textContent = length ? `-${clockText(Math.ceil((length - at) / 1000))}` : "";
  // Loop or stop belongs to the video, as ProPresenter keeps it per media cue, so a picked video
  // that isn't live shows its own setting rather than the one on screen.
  const looping = live ? !!app.video?.looping : !!named("media", app.pick.cue?.media)?.loops;
  const soft = live ? !!app.video?.soft_loop : !!named("media", app.pick.cue?.media)?.soft_loop;
  const from = app.pick.from;
  const next = !!from && !!named("playlists", from.playlist)?.items[from.at]?.then_next;
  const end = looping ? "1" : next ? "next" : "0";
  $$("#player [data-loop]").forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.loop === end));
    button.disabled = !up || app.sending || app.setting || (button.dataset.loop === "next" && !from);
  });
  $("#softLoop").setAttribute("aria-pressed", String(soft));
  $("#softLoop").disabled = !up || !looping || app.sending || app.setting;
  $("#vidState").textContent = !live ? "Not on screen. Play puts it on every screen."
    : playing ? "Playing on the audience screens" : "Paused on the audience screens";
}

function pickedSound() {
  const cue = app.pick.kind === "cue" ? app.pick.cue : null;
  return cue?.kind === "media" && named("media", cue.media)?.kind === "audio";
}

// Volume belongs to the media item, so a video and a sound share one control and every cue of
// the item follows it.
function renderSoundCue() {
  renderClears();
  renderMediaSet();
  const sound = pickedSound();
  const video = pickedVideo();
  $("#soundCue").hidden = !sound;
  $("#volRow").hidden = !sound && !video;
  if (!sound && !video) return;
  const id = app.pick.cue.media;
  const up = app.link === "up";
  const volume = $("#volume");
  if (!app.volume.busy && document.activeElement !== volume) volume.value = String(named("media", id)?.volume ?? 100);
  volume.disabled = !up;
  $("#volOut").textContent = `${volume.value}%`;
  if (!sound) return;
  const playing = app.audio?.playing;
  const all = playlistSounds();
  $("#soundPlay").disabled = !up || app.audio === undefined;
  $("#soundAll").hidden = all.length < 2;
  $("#soundAll").disabled = !up || app.audio === undefined;
  $("#soundAll").textContent = `Play all ${all.length} in order`;
  const list = app.audio?.media ?? [];
  $("#soundFade").disabled = !up || (app.audio !== undefined && (!playing || app.audio.fading_out));
  $("#soundNow").textContent = !playing ? "Not playing"
    : app.audio.fading_out ? "Fading out"
    : list.length > 1 ? `Track ${playing.index + 1} of ${list.length}: ${named("media", playing.media)?.name ?? playing.media}; the list starts again after the last`
    : playing.media !== id ? `${named("media", playing.media)?.name ?? "Other music"} is playing`
    : "Playing on the speakers; it starts again at its end";
}

// The picked playlist's sounds from the picked one on, then those before it, so walk-in music
// runs as the playlist orders it however far down the volunteer starts.
function playlistSounds() {
  const from = app.pick.from;
  const items = from ? named("playlists", from.playlist)?.items ?? [] : [];
  const sounds = items.map((cue, at) => ({ cue, at })).filter(({ cue }) => cue.kind === "media" && named("media", cue.media)?.kind === "audio");
  const start = Math.max(0, sounds.findIndex(({ at }) => at >= from.at));
  return [...sounds.slice(start), ...sounds.slice(0, start)].map(({ cue }) => cue.media);
}

async function soundCommand(command, args) {
  $("#cueErr").hidden = true;
  app.audio = undefined;
  renderSoundCue();
  try {
    app.audio = await invoke(command, args);
  } catch (fault) {
    app.audio = null;
    $("#cueErr").textContent = faultText(fault);
    $("#cueErr").hidden = false;
  }
  renderSoundCue();
  renderNowPlaying();
  if (app.shelf === "audio") renderShelf();
  markSounds();
}

// A drag sends each new value as the last one lands, so the sound follows the slider without
// queueing a request per pixel.
async function sendVolume() {
  const id = app.pick.cue?.media;
  if (app.volume.busy || !id) return;
  app.volume.busy = true;
  $("#volErr").hidden = true;
  try {
    let sent = null;
    while (Number($("#volume").value) !== sent) {
      sent = Number($("#volume").value);
      storeMedia(await invoke("media_volume", { id, volume: { volume: sent } }));
    }
  } catch (fault) {
    $("#volErr").textContent = faultText(fault);
    $("#volErr").hidden = false;
  } finally {
    app.volume.busy = false;
  }
  renderSoundCue();
}

function storeMedia(item) {
  app.libraryEdits += 1;
  const list = app.library.media?.list;
  if (!list) return;
  const at = list.findIndex((m) => m.id === item.id);
  if (at < 0) return;
  list[at] = item;
  list.splice(0, list.length, ...readableMedia(list));
}

function renderMeter() {
  const db = app.link === "up" ? app.level?.peak_db ?? null : null;
  const share = db === null ? 0 : Math.max(0, Math.min(1, (db + 60) / 60));
  const fill = $("#meterFill");
  fill.style.width = `${share * 100}%`;
  fill.classList.toggle("hot", db !== null && db > -12);
  fill.classList.toggle("clip", db !== null && db > -1);
  $("#meterBar").setAttribute("aria-valuenow", String(db ?? -60));
  put($("#meterDb"), app.link !== "up" ? "Unknown" : db === null ? "Silent" : `${db} dB`);
}

let scrubbing = null;

// A busy Mac can leave the last poll seconds old, so a jump counts from where a playing video
// has got to since then, not from where that poll found it.
function videoNow() {
  const at = app.video?.position_ms ?? 0;
  return app.video?.playing ? at + performance.now() - app.videoAt : at;
}

function videoLength() {
  const item = named("media", app.pick.cue?.media);
  return item?.end_ms ?? item?.duration_ms ?? null;
}

// How long a video plays between its start and end, which is what a volunteer times a cue by.
function playedMs(item) {
  return (item.end_ms ?? item.duration_ms) - (item.start_ms ?? 0);
}

// "1:15:00", "1:05", "1:05.5" or "65" seconds, as milliseconds; "" is no trim, and anything else is NaN.
function clockMs(text) {
  const t = text.trim();
  if (!t) return null;
  const m = /^(?:(?:(\d+):)?(\d+):)?(\d+(?:\.\d+)?)$/.exec(t);
  return m ? Math.round((Number(m[1] ?? 0) * 3600 + Number(m[2] ?? 0) * 60 + Number(m[3])) * 1000) : NaN;
}

function trimText(ms) {
  if (ms == null) return "";
  const tenths = Math.round(ms / 100);
  return clockText(Math.floor(tenths / 10)) + (tenths % 10 ? `.${tenths % 10}` : "");
}

// Scaling, start and end belong to the media item, as volume does, so every cue of it follows.
function renderMediaSet() {
  const id = app.pick.kind === "cue" && app.pick.cue?.kind === "media" ? app.pick.cue.media : null;
  const item = id ? named("media", id) : null;
  const shown = item?.kind === "video" || item?.kind === "image";
  $("#mediaSet").hidden = !shown;
  if (!shown) return;
  const up = app.link === "up" && !app.setting;
  const scaling = item.scaling ?? "fit";
  $$("#mediaSet [data-scale]").forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.scale === scaling));
    button.disabled = !up;
  });
  const turning = up && !turnQueue.length;
  $$("#mediaSet [data-turn]").forEach((button) => { button.disabled = !turning; });
  $("#mediaSet [data-turn=flip]").setAttribute("aria-pressed", String(!!item.flip));
  $("#mediaSet [data-turn=reset]").disabled = !turning || asItCame(item);
  put($("#turnNow"), turnText(item));
  $$("#mediaSet [data-trim]").forEach((node) => { node.hidden = item.kind !== "video"; });
  const start = $("#trimStart"), end = $("#trimEnd");
  if (document.activeElement !== start) start.value = trimText(item.start_ms);
  if (document.activeElement !== end) end.value = trimText(item.end_ms);
  end.placeholder = trimText(item.duration_ms ?? 0);
  start.disabled = end.disabled = !up;
}

async function sendMediaSet(change, id = app.pick.cue?.media) {
  const item = named("media", id);
  if (!item || app.setting) return false;
  const picked = id === app.pick.cue?.media;
  const settings = { scaling: item.scaling ?? "fit", rotation: item.rotation ?? "none", flip: !!item.flip, start_ms: item.start_ms ?? null, end_ms: item.end_ms ?? null, loops: !!item.loops, soft: !!item.soft_loop, ...change };
  if (Number.isNaN(settings.start_ms) || Number.isNaN(settings.end_ms)) {
    $("#setErr").textContent = "Type a time such as 0:05 or 1:30.5";
    $("#setErr").hidden = false;
    return false;
  }
  for (const key of ["start_ms", "end_ms"]) if (settings[key] == null) delete settings[key];
  app.setting = true;
  renderMediaSet();
  let took = false;
  try {
    storeMedia(await invoke("media_settings", { id, settings }));
    $("#setErr").hidden = true;
    took = true;
  } catch (fault) {
    if (!picked) toast(faultText(fault));
    $("#setErr").textContent = faultText(fault);
    $("#setErr").hidden = !picked;
    $("#trimStart").value = trimText(item.start_ms);
    $("#trimEnd").value = trimText(item.end_ms);
  }
  app.setting = false;
  app.drawn.shelf = app.drawn.bin = null;
  if ("rotation" in change) {
    mediaThumbs.delete(id);
    app.drawn.pick = "";
    renderPick();
  }
  if (app.shelf === "media") renderShelf();
  renderBin();
  renderMediaSet();
  renderPlayer();
  return took;
}

function seekTo(ms) {
  const length = videoLength();
  if ($("#scrub").getAttribute("aria-disabled") === "true" || app.sending || !length) return;
  send({ area: "live", type: "seek", position_ms: Math.round(Math.min(length, Math.max(0, ms))) });
}

function scrubAt(event) {
  const rail = $("#scrub").getBoundingClientRect();
  return (Math.min(1, Math.max(0, (event.clientX - rail.left) / rail.width))) * (videoLength() ?? 0);
}

async function playPause() {
  if ($("#ppBtn").disabled) return;
  if (!videoLive()) return showSlide(app.pick.cue, 0, app.pick.from);
  if (app.video?.playing) {
    send({ area: "live", type: "pause" });
    return;
  }
  send({ area: "live", type: "play" });
}

// A picture is held as a blob, never as a base64 string, and each one is let go with drop once nothing
// shows it; a picture a second as base64 kept the web view's memory swinging by hundreds of megabytes.
async function pngUrl(command, args) {
  return URL.createObjectURL(new Blob([await invoke(command, args)], { type: "image/png" }));
}

function drop(url) {
  if (url) URL.revokeObjectURL(url);
}

// The web view holds on to every picture it decodes from a blob URL long after the URL is let go:
// the stage's picture, new each minute for its clock, grew it by about 50 MB an hour. So what's
// live is decoded once into a bitmap, drawn onto a canvas, and closed when the next replaces it.
const frames = new Map();
let framesMade = 0;
async function pngFrame(command, args) {
  const bitmap = await createImageBitmap(new Blob([await invoke(command, args)], { type: "image/png" }));
  const id = `frame-${(framesMade += 1)}`;
  frames.set(id, bitmap);
  return id;
}

function dropFrame(id) {
  frames.get(id)?.close();
  frames.delete(id);
}

function paint(canvas, id) {
  const bitmap = frames.get(id);
  if (!bitmap) return canvas;
  canvas.width = bitmap.width;
  canvas.height = bitmap.height;
  canvas.getContext("2d").drawImage(bitmap, 0, 0);
  canvas.dataset.frame = id;
  return canvas;
}

function frameCanvas(id) {
  return paint(el("canvas", { className: "frame" }), id);
}

// The editor redraws on every click, so each picture is fetched once per run rather than per redraw.
const mediaThumbs = new Map();
// A shelf of hundreds of pictures asks only for those within a screen of view, so the ones on screen
// don't wait behind the rest: with 500 they took half a second to appear. Each list is watched within
// its own scroller, since one watching the shelf never sees a tile in the media bin.
const thumbsSeen = new Map();
function thumbsInView(root) {
  if (!thumbsSeen.has(root)) thumbsSeen.set(root, new IntersectionObserver((seen, watcher) => {
    for (const { target, isIntersecting } of seen) {
      if (!isIntersecting) continue;
      watcher.unobserve(target);
      target.show();
    }
  }, { root, rootMargin: "100% 0px" }));
  return thumbsSeen.get(root);
}
function mediaThumb(id) {
  if (!mediaThumbs.has(id)) mediaThumbs.set(id, pngUrl("media_thumbnail", { id }).catch((fault) => {
    if (fault?.kind !== "refused") mediaThumbs.delete(id);
    return null;
  }));
  return mediaThumbs.get(id);
}

// A playing video's picture is read every second, so it is asked for no wider than the monitors `at` show it.
function playingWidth(settled, at) {
  if (!settled || !app.video?.playing) return null;
  return Math.ceil(Math.max(...$$(at).map((e) => e.clientWidth)) * devicePixelRatio) || null;
}

// A playing video moves on while its picture is drawn, so any picture of what is still live will do.
async function loadFrame(key, shows, settled) {
  let url;
  let moving = false;
  app.frameLoading = true;
  try {
    url = await pngFrame("frame", { settled, width: playingWidth(settled, "#program, #edProgram, #screenCards [data-screen=audience] .slide") });
  } catch (fault) {
    // A picture a busy engine didn't answer for is asked for again on the next poll.
    if (app.frameFor === key) app.frameFor = "";
    moving = fault?.code === "still_moving";
  } finally {
    app.frameLoading = false;
  }
  // While the screen still dissolves to the new slide, the monitor shows each step of it as the
  // screen draws it, then asks again whether it has settled, so it fades as the screens do.
  app.frameMoving = moving;
  if (url === undefined) return moving && followLive();
  // A picture that comes back after live moved on is dropped, and asked for again if live
  // returns before the next poll, rather than leaving the monitor blank.
  if (liveKey() !== shows) {
    if (app.frameFor === key) app.frameFor = "";
    return dropFrame(url);
  }
  const old = app.frame?.url;
  app.frame = { key: shows, url };
  renderLive();
  dropFrame(old);
  if (settled) return;
  if (app.frameFor === key) app.frameFor = "";
  followLive();
}

// The stage changes with what's live, the first started timer and the minute on its clock.
// Setup also shows the second stage screen, so opening it reads that one too.
function stageKey() {
  return JSON.stringify([liveKey(), app.timers[0]?.text ?? null, Math.floor(Date.now() / 60000), app.mode === "setup"]);
}

async function loadStage(key, shows) {
  let url;
  let two = null;
  app.stageLoading = true;
  try {
    url = await pngFrame("stage_frame");
    if (app.mode === "setup") two = await pngFrame("stage_frame", { screen: "stage_two" });
  } catch {
    if (url) dropFrame(url);
    if (app.stageFor === key) app.stageFor = "";
    return;
  } finally {
    app.stageLoading = false;
  }
  if (liveKey() !== shows) {
    if (app.stageFor === key) app.stageFor = "";
    dropFrame(url);
    if (two) dropFrame(two);
    return;
  }
  const old = [app.stage, app.stageTwo];
  app.stage = url;
  if (two) app.stageTwo = two;
  renderStage();
  dropFrame(old[0]);
  if (two && old[1]) dropFrame(old[1]);
}

async function loadWords(key, shows, settled) {
  let url;
  app.wordsLoading = true;
  try {
    url = await pngFrame("stream_frame", { settled, width: playingWidth(settled, "#miniWords, #screenCards [data-screen=stream] .slide") });
  } catch (fault) {
    if (app.wordsFor === key) app.wordsFor = "";
    if (fault?.code === "still_moving") setTimeout(followLive, SETTLE_RETRY_MS);
    return;
  } finally {
    app.wordsLoading = false;
  }
  if (liveKey() !== shows) {
    if (app.wordsFor === key) app.wordsFor = "";
    return dropFrame(url);
  }
  const old = app.words;
  app.words = url;
  app.wordsShow = shows;
  renderWordsMini();
  dropFrame(old);
  if (!settled) followLive();
}

function renderWordsMini() {
  renderSetup();
  const url = app.link === "up" ? app.words : null;
  const shown = !!describeLive(app.live);
  if (unchanged("words", url, shown)) return;
  const picture = slide(null, null, app.link !== "up" ? "Not connected" : shown ? "" : "No slide over the stream");
  if (url) picture.append(frameCanvas(url));
  $("#miniWords").replaceChildren(picture);
  $("#miniWords").dataset.state = url ? "shown" : "none";
}

function renderStage() {
  renderSetup();
  const url = app.link === "up" ? app.stage : null;
  if (unchanged("stage", url)) return;
  // The stage carries a clock, so its picture changes each minute; drawing over the canvas keeps
  // that from adding a node to the page every minute of a service.
  const held = $("#miniStage canvas.frame");
  if (url && held) {
    paint(held, url);
    return;
  }
  const picture = slide(null, null, app.link !== "up" ? "Not connected" : url ? "" : "Opening the stage");
  if (url) picture.append(frameCanvas(url));
  $("#miniStage").replaceChildren(picture);
  $("#miniStage").dataset.state = url ? "shown" : "none";
}

// The stored macros, for a playlist item or a slide to run as it goes live; one since deleted
// stays named, so the pick doesn't quietly change.
function macroOptions(select, chosen) {
  const names = app.macroNames ?? new Map();
  const gone = chosen && !names.has(chosen) ? [el("option", { value: chosen }, `${chosen} (deleted)`)] : [];
  select.replaceChildren(el("option", { value: "" }, "No macro"), ...[...names].map(([id, name]) => el("option", { value: id }, name)), ...gone);
  select.value = chosen ?? "";
}

// The engine runs the item's macro as the item goes up from another, with the app closed too.
async function setItemMacro() {
  const id = $("#plMacro").value;
  await changeItem(({ macro: _, ...bare }) => (id ? { ...bare, macro: id } : bare));
}

// The seconds are kept on the playlist item, so the engine runs the announcement loop with the app
// closed too: each slide holds that long, then the next, on through the playlist and round.
async function setAdvance() {
  const seconds = Number($("#advSel").value);
  await changeItem(({ advance_s: _, ...bare }) => (seconds ? { ...bare, advance_s: seconds } : bare));
}

// Slides read again for the same cue stand until the new answer lands, and redraw nothing if it
// says what they did; a read that fails is asked for again on the next poll.
async function loadLiveSlides(cue, key) {
  const ticket = ++app.liveSlidesTicket;
  if (app.liveSlidesOf !== key) {
    app.liveSlides = null;
    app.liveSlidesSaid = "";
  }
  if (!cue) return;
  try {
    const [list, song] = await Promise.all([
      invoke("slides", { cue }),
      cue.kind === "song" ? invoke("song", { id: cue.song }).catch(() => null) : null,
    ]);
    if (ticket !== app.liveSlidesTicket) return;
    const read = JSON.stringify([list.slides, list.off ?? [], song]);
    if (app.liveSlidesOf === key && app.liveSlidesSaid === read) return;
    app.liveSlides = list.slides;
    app.liveOff = list.off ?? [];
    app.liveSong = song;
    app.liveSlidesOf = key;
    app.liveSlidesSaid = read;
    app.liveSlidesRead = ticket;
  } catch {
    if (ticket === app.liveSlidesTicket) app.liveSlidesFor = "";
    return;
  }
  renderButtons();
}

function followLive() {
  if (app.link !== "up" || app.live === null) return;
  if (app.stageFor !== stageKey() && !app.stageLoading) {
    app.stageFor = stageKey();
    loadStage(app.stageFor, liveKey());
  }
  // A playing video or a running timer asks for a new picture every poll, so each waits for the last; on a busy Mac
  // a picture can take longer than a poll, and asking again would only queue more.
  const words = frameKey(app.wordsShow);
  if (app.wordsFor !== words && !app.wordsLoading) {
    app.wordsFor = words;
    loadWords(words, liveKey(), app.wordsShow === liveKey());
  }
  const key = frameKey(app.frame?.key);
  if ((describeLive(app.live) || logoLive()) && app.frameFor !== key && !app.frameLoading) {
    app.frameFor = key;
    loadFrame(key, liveKey(), app.frame?.key === liveKey() && !app.frameMoving);
  }
  const cue = liveCue()?.cue;
  if (app.liveSlidesFor !== slidesKey(cue)) {
    app.liveSlidesFor = slidesKey(cue);
    loadLiveSlides(cue, app.liveSlidesFor);
  }
  if (app.liveSlidesOf === slidesKey(cue)) noteLive(app.liveSlides);
}

// Whether the video that was playing has just reached its end, still live, and is set to go on to
// the playlist's next item then. Only a poll asks, so a pause sent from here never counts.
// Puts a slide live, remembering the playlist place it came from, if any. A video plays as it goes
// up, as a click on one does in ProPresenter.
async function showSlide(cue, slide, from) {
  app.aim = null;
  keepLiveFrom(from ? { ...from, key: cueKey(cue) } : null);
  const refused = await send({ area: "live", type: "show_cue", cue, slide, ...fromPart(from) });
  if (refused || liveCue()?.slide.kind !== "video" || app.video?.playing) return refused;
  return send({ area: "live", type: "play" });
}

// The playlist place is kept in the engine's home, so an app quit by accident mid-service still
// runs on through the playlist when it opens again. Losing it only stops Next at an item's end.
function keepLiveFrom(place) {
  app.liveFrom = place;
  app.soundAt = null;
  invoke("place_set", { place }).catch(() => {});
}

// The engine is told the playlist place too, so a Stream Deck's or the phone's Next runs on
// through the playlist; a show_cue left without it would forget the place.
function fromPart(place) {
  return place ? { from: { playlist: place.playlist, at: place.at } } : {};
}

// Next, a Stream Deck or the phone moved to another playlist item, which may hold the same song
// again, so the place the engine reached becomes this Mac's too.
function adoptLiveFrom(was) {
  const live = liveCue();
  if (!live?.from || (app.liveFrom?.key === cueKey(live.cue) && (!was || sameJson(was, live.from)))) return;
  keepLiveFrom({ ...live.from, key: cueKey(live.cue) });
}

// The place kept when the app last ran, unless something has gone live from a playlist since.
async function loadLiveFrom() {
  const place = await invoke("place_get").catch(() => null);
  if (app.liveFrom || typeof place?.playlist !== "string" || !Number.isInteger(place.at) || typeof place.key !== "string") return;
  app.liveFrom = { playlist: place.playlist, at: place.at, key: place.key, item: place.item ?? undefined };
  renderButtons();
}

// The playlist item before or after the live one, when the live cue went up from a playlist and
// that playlist still holds it there.
function neighbour(delta) {
  const from = app.liveFrom;
  if (!from || from.key !== cueKey(liveCue()?.cue)) return null;
  const items = named("playlists", from.playlist)?.items;
  const ahead = app.soundAt !== null && (delta > 0 ? app.soundAt > from.at : app.soundAt < from.at);
  const at = (ahead ? app.soundAt : from.at) + delta;
  if (!items || cueKey(items[from.at]) !== from.key || !items[at]) return null;
  return { cue: items[at], playlist: from.playlist, at };
}

// Next past an item's last slide goes on to the first slide of the playlist's next item, and Back
// before its first slide to the last slide of the one before, as a playlist runs in ProPresenter.
// The engine steps from what is live there, as a Stream Deck or the phone may have moved it since
// the last poll.
async function step(delta) {
  if (delta > 0 && aimedSlide() >= 0) return showPicked();
  const was = liveCue() ?? (delta > 0 ? app.resume : null);
  if (!was && delta > 0) return $("#cueSlides .card:not(:disabled, .is-off)")?.click();
  if (!was || $(delta > 0 ? "#nextBtn" : "#backBtn").disabled) return;
  $("#moves").open = false;
  const at = delta > 0 && app.record ? await trackTime() : null;
  const landed = app.soundAt;
  const refused = await send({ area: "live", type: delta > 0 ? "next" : "back" });
  if (refused?.code === "last_slide" && liveCue()) return endClear();
  if (refused) return;
  // A playlist's sound item that Next or Back lands on plays, as ProPresenter plays a playlist's
  // audio cue, leaving the live slide up until the following step.
  if (app.soundAt !== null && app.soundAt !== landed) {
    soundCommand("audio_status");
    renderButtons();
    return;
  }
  const live = liveCue();
  keepTime(was, live, at);
  if (live?.from && (cueKey(live.cue) !== cueKey(was.cue) || !sameJson(live.from, was.from)) && app.pick.kind === "cue") pickCue(live.cue, live.from);
  if (live?.slide.kind === "video" && !app.video?.playing) send({ area: "live", type: "play" });
  const skipped = skippedBetween(was.from, live?.from);
  const said = (cues, one, more) => {
    const names = cues.map(cueLabel);
    return names.length ? [`${names.length > 1 ? `${names.slice(0, -1).join(", ")} and ${names.at(-1)}` : names[0]}, which ${names.length > 1 ? more : one}`] : [];
  };
  const input = (cue) => cue.kind === "input";
  const parts = [...said(skipped.filter((cue) => !input(cue)), "has nothing to show yet", "have nothing to show yet"), ...said(skipped.filter(input), "isn't connected", "aren't connected")];
  if (parts.length) toast(`Skipped ${parts.join(", and ")}`);
}

// Past an item's last slide with nowhere to go on to, Next clears to the background: the slide or
// media goes, a message, prop or lower third stays, and Z puts the slide back.
async function endClear() {
  if (await send({ area: "live", type: "clear" })) return;
  toast("That was the last slide. Screens cleared to the background.", true);
}

// The items Next passed over between two places in one playlist, as the engine steps over an
// item with no slides or an input that isn't connected; headers and sound items aren't counted, as Next means to pass those.
function skippedBetween(was, now) {
  if (!was || !now || was.playlist !== now.playlist || now.at <= was.at + 1) return [];
  return (named("playlists", now.playlist)?.items ?? []).slice(was.at + 1, now.at)
    .filter((cue) => cue.kind !== "header" && !(cue.kind === "media" && named("media", cue.media)?.kind === "audio"));
}

// The Live header's Logo toggle shows the logo's own picture, or a shield while there is none.
function renderLogoPic() {
  const pic = $("#logoPic");
  const id = app.logo && named("media", app.logo) ? app.logo : "";
  if (pic.dataset.logo === id) return;
  pic.dataset.logo = id;
  pic.querySelector("img")?.remove();
  if (id) mediaThumb(id).then((url) => url && pic.dataset.logo === id && pic.append(el("img", { src: url, alt: "" })));
}

// The church's logo: a picture from Media, chosen with Use as logo and kept in the engine's settings.
// It goes up as a prop over the whole screen, so the slide under it stays live and comes back when
// it comes down.
function logoLive() {
  return !!app.logo && app.upProps.some((prop) => prop.media === app.logo && !prop.place);
}

// The live slide by its group and place, as "Verse 2, slide 4".
function slideName(cue) {
  const groups = app.liveSlides && slideGroups(app.liveSong, app.liveSlides, cue.cue);
  return groups ? `${sectionLabel(groups[cue.index])}, slide ${cue.index + 1}` : `slide ${cue.index + 1}`;
}

function logoReady() {
  return !$("#logoBtn").disabled && !!app.logo && !!named("media", app.logo);
}

// F12 puts the logo on every screen, and takes it off again if it's already up.
function toggleLogo() {
  if (!logoReady()) return;
  if (logoLive()) send({ area: "live", type: "clear_prop", media: app.logo });
  else send({ area: "live", type: "show_prop", media: app.logo });
}

async function useAsLogo() {
  const cue = app.pick.cue;
  if (cue?.kind !== "media") return;
  await setLogo(cue.media);
}

// The logo's own menu, from its button or the logo up on the program monitor: another picture
// from Media or a file, or no logo at all.
function logoMenu(at) {
  if (!libraryReady()) return;
  const pictures = shelfList("media").filter((item) => item.kind === "image" && item.id !== app.logo && !app.missingMedia?.has(item.id));
  const change = () => openMenu(at, [
    { head: "Use as logo" },
    ...pictures.map((item) => ({ label: item.name, run: () => setLogo(item.id) })),
    { label: "From a file…", run: () => { $("#logoFile").value = ""; $("#logoFile").click(); } },
  ]);
  if (!app.logo) return change();
  openMenu(at, [
    ...(logoLive() ? [{ label: "Take the logo off the screens (F12)", run: toggleLogo }] : []),
    { label: "Change logo…", run: change },
    { label: "Stop using as logo", run: () => setLogo(null) },
  ]);
}

async function logoFromFile(file) {
  if (!file) return;
  try {
    await setLogo((await importPictureFile(file)).id);
  } catch (fault) {
    toast(`The logo wasn't changed: ${faultText(fault)}`);
  }
}

// A logo changed while it is up changes on the screens too, and one no longer used comes down.
async function setLogo(media) {
  const up = logoLive() ? app.logo : null;
  try {
    await saveSettings({ logo: media });
    app.logo = media;
    if (up && up !== media) {
      if (media) await send({ area: "live", type: "show_prop", media });
      await send({ area: "live", type: "clear_prop", media: up });
    }
  } catch (fault) {
    toast(`The logo wasn't changed: ${faultText(fault)}`);
  }
  renderPick();
  renderButtons();
}

// Fade out, and F5 as ProPresenter's Clear audio, fade the music out over two seconds.
async function fadeSound() {
  if (app.audio && (!app.audio.playing || app.audio.fading_out)) return;
  await soundCommand("audio_stop", { stop: { fade_ms: 2000 } });
  setTimeout(() => soundCommand("audio_status"), 2300);
}

// F7, as ProPresenter's Clear announcements, takes off what the announcement loop put up, which
// stops the loop; anything else live stays up.
function clearAnnouncements() {
  const from = liveCue()?.from;
  if (from && named("playlists", from.playlist)?.items[from.at]?.advance_s) clearAll(["slide", "media"]);
}

// F3 takes a video or picture off, or the one put behind live words; words and Bible passages stay up.
function mediaLive() {
  const s = liveCue()?.slide;
  return s && s.kind !== "text" ? s : null;
}

function clearMedia() {
  if (mediaLive() || app.background || app.lostInput) clearAll(["media"]);
  else toast("No picture or video is up.");
}

function clearProps() {
  if (app.prop) send({ area: "live", type: "clear_prop" });
  else toast("No props are up.");
}

function clearMessage() {
  if (app.message && app.link === "up" && !app.sending) send({ area: "live", type: "clear_message" });
  else if (!app.message) toast("No message is up.");
}

function fadeAudio() {
  if (musicOn()) fadeSound();
  else toast("No music is playing.");
}

function showError(message) {
  for (const box of [$("#sendErr"), $("#cueErr")]) {
    box.textContent = message ?? "";
    box.hidden = !message;
  }
}

function linkFrom(fault) {
  switch (fault?.kind) {
    case "not_running": case "no_home": return "down";
    case "bad_token": return "badToken";
    case "refused": return fault.status === 401 || fault.status === 403 ? "refused" : "up";
    case "other_version": return "otherVersion";
    default: return "lost";
  }
}

function refEmpty(fault) {
  if (app.refHits) return ["Verses with those words", "Click one to open its passage."];
  if (fault?.kind === "refused" && fault.status === 404) return ["Not in this translation", faultText(fault)];
  if (fault && fault.kind !== "refused" && typeof fault !== "string") return ["Can't open it", faultText(fault)];
  return ["Not a passage", fault ? faultText(fault) : "Try a book, chapter and verses, like John 3:16-18."];
}

function faultText(fault) {
  if (typeof fault === "string") return fault;
  return fault?.detail ?? "The engine couldn't be reached.";
}

// Themes are their own request, so a token without library:read still runs the screens.
async function loadThemes() {
  // Asked for again while a read is out, as after a save, that read may be older than the save.
  if (app.themesLoading) {
    app.themesAgain = true;
    return;
  }
  app.themesLoading = true;
  app.themesAgain = false;
  try {
    const themes = (await invoke("themes")).themes;
    if (app.themesAgain) return;
    const held = JSON.stringify(themes);
    if (!app.themesFault && held === app.themesHeld && held === JSON.stringify(app.themes)) return;
    app.themesHeld = held;
    app.themes = themes;
    app.themesFault = null;
    app.loaded += 1;
    if (!themeById(app.themeId)) app.themeId = app.themes[0]?.id ?? null;
  } catch (fault) {
    app.themesFault = fault;
  } finally {
    app.themesLoading = false;
    if (app.themesAgain) loadThemes();
  }
  renderThemes();
  renderThemePane();
  renderLive();
}

function libraryStale(was) {
  const shown = describeLive(app.live);
  return was !== "up" || app.pollsSinceLibrary >= LIBRARY_EVERY_POLLS || (shown?.theme && !themeById(shown.theme));
}

// What a live state put up: a playlist edit that only moves the place it came from puts up nothing new.
function wentUp(live) {
  return live?.type === "cue" ? `${cueKey(live.cue)}#${live.index}` : JSON.stringify(live ?? null);
}

// A message counting down with a timer has its words filled again each second; it is new only when its id or values are.
function shownAs(message) {
  return message ? JSON.stringify([message.message, message.values]) : null;
}

// A message, prop, lower third or timer that this state puts up and the last didn't.
function wentUpBeside(state) {
  const key = (each) => JSON.stringify(each ?? null);
  const fresh = (now, was) => now != null && key(now) !== key(was);
  const props = new Set((app.upProps ?? []).map(key));
  const timers = new Set((app.timers ?? []).map((reading) => reading.timer));
  return fresh(shownAs(state.message), shownAs(app.message)) || fresh(state.lower_third, app.lowerThird)
    || (state.props ?? []).some((prop) => !props.has(key(prop))) || (state.timers ?? []).some((reading) => !timers.has(reading.timer));
}

function took(state) {
  // After a clear, Next goes on from the slide it took off, as Space does in ProPresenter.
  if (app.live?.type === "cue" && state?.live?.type === "nothing") app.resume = app.live;
  else if (state && state.live?.type !== "nothing") app.resume = null;
  const now = state?.live;
  if (now?.type === "cue" && !now.from && (now.cue.kind === "media" || now.cue.kind === "input")) app.setAside = app.live?.type === "cue" && app.live.from ? app.live : app.setAside;
  else if (now?.type === "cue" || now?.type === "text") app.setAside = null;
  if ((state?.live && state.live.type !== "nothing" && wentUp(state.live) !== wentUp(app.live)) || (state && wentUpBeside(state))) dropPlUndo();
  const from = liveCue()?.from;
  app.live = state?.live ?? null;
  app.background = state?.background ?? null;
  app.message = state?.message ?? null;
  app.prop = state?.prop ?? null;
  app.upProps = state?.props ?? [];
  app.lowerThird = state?.lower_third ?? null;
  app.timers = state?.timers ?? [];
  app.video = state?.video ?? null;
  app.level = state?.sound ?? null;
  app.lostInput = state?.lost_input;
  const lostSound = () => `${!!app.audio?.output_lost} ${!!app.audio?.video_output_lost}`;
  const soundLost = lostSound();
  if (state && app.audio !== undefined) app.audio = state.audio ?? NO_AUDIO;
  // The outputs are read again first, as one unplugged or chosen on another Mac changes which to name.
  if (lostSound() !== soundLost) loadSound();
  app.videoAt = performance.now();
  app.screens = { ...PLAIN_SCREENS, ...state?.screens };
  // A clicker or remote sets a slide's macro off too, so every answer is looked at, but not one from before the app opened.
  const stop = state?.macro_stopped;
  if (stop && app.macroStops !== undefined && stop.count !== app.macroStops) {
    toast(`The macro ${app.macroNames?.get(stop.macro) ?? stop.macro} didn't finish: ${stop.detail}`, false, null, "Undo", 8000);
  }
  if (state) app.macroStops = stop?.count ?? 0;
  renderMoves();
  adoptLiveFrom(from);
  if (state) app.soundAt = state.landed && state.landed.playlist === app.liveFrom?.playlist ? state.landed.at : null;
  if (state) keepShown(screensNow(), state);
  renderEditLive();
}

async function poll() {
  if (app.polling) return;
  app.polling = true;
  invoke("engine_notice").then((notice) => { app.notice = notice; }, () => {});
  const epoch = app.epoch;
  const was = app.link;
  try {
    const [state, follow] = await Promise.all([invoke("live"), invoke("follow").catch(() => null)]);
    if (epoch !== app.epoch) return;
    app.link = "up";
    if (!app.followBusy) app.follow = follow;
    took(state);
    // Opened mid-service, as after a crash, the app opens on the playlist item that is live.
    if (!app.metLive) {
      app.metLive = true;
      const live = liveCue();
      if (live?.from && app.pick.kind === "words") pickCue(live.cue, live.from);
    }
    if (!locked()) for (const e of app.unsaved.values()) if (e.unsent && !e.saving) saveEdit(e);
  } catch (fault) {
    if (epoch !== app.epoch) return;
    app.link = linkFrom(fault);
    took(null);
  } finally {
    app.polling = false;
  }
  app.pollsSinceLibrary += 1;
  if (app.link === "up" && app.mode === "setup" && app.pane === "screens") loadDisplays();
  renderLink();
  renderLost();
  renderLive();
  renderFollow();
  followLive();
  renderMeter();
  if (app.link === "up") app.hearing = true;
  if (app.shelf === "audio") renderShelf();
  if (app.link === "up" && libraryStale(was)) {
    app.pollsSinceLibrary = 0;
    app.liveSlidesFor = "";
    loadThemes();
    loadLibrary();
    loadSync();
    loadOutputs();
  }
}

function renderSyncFoot() {
  const sync = app.link !== "up" || app.sync?.fault ? null : app.sync?.status ?? null;
  const at = (time) => new Date(time).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  let text = "Everything runs on this Mac";
  if (sync === null) text = "Library sync: unknown";
  else if (sync.state === "on" && !sync.last_pass) text = "Library syncs through a shared folder; first pass soon";
  else if (sync.state === "on" && sync.last_pass.problem) text = `Library sync stopped at ${at(sync.last_pass.at)}: ${sync.last_pass.problem}`;
  else if (sync.state === "on") text = `Library synced at ${at(sync.last_pass.at)}`;
  if (sync?.state === "on" && sync.last_pass && !sync.last_pass.problem && newerText(sync)) text += ` · ${newerText(sync)}`;
  const conflict = sync?.state === "on" ? sync.conflicts[0] : undefined;
  if (conflict && Date.now() - Date.parse(conflict.at) < 86400000) {
    const whose = conflict.kept === sync.device ? "this Mac's" : "another Mac's";
    // The verdict goes before the title, so a long title can't push it out of sight or fake it.
    text += ` · Kept ${whose} edit of ${conflict.title ?? `a ${conflict.kind}`}, changed on two Macs at once`;
  }
  put($("#syncText"), text);
  $("#syncText").dataset.state = sync?.state ?? "unknown";
  renderSyncChip(sync, at);
}

function newerText({ newer = [] }) {
  const what = `${newer[0]?.title ?? `a ${newer[0]?.kind}`}${newer.length > 1 ? ` and ${newer.length - 1} more` : ""}`;
  return newer.length ? `Update LivePresenter on this Mac to get ${what}, changed on a newer one` : "";
}

// The header chip shows only while this Mac shares a library; sync off is the normal case and says
// nothing there. Whatever it says, the show runs from this Mac, so a stopped pass is a warning only.
function renderSyncChip(sync, at) {
  const on = sync?.state === "on";
  $("#syncChip").hidden = sync !== null && !on;
  if ($("#syncChip").hidden && !$("#syncPop").hidden) closeSyncPop();
  const pass = on ? sync.last_pass : null;
  const state = sync === null ? "unknown" : !pass ? "soon" : pass.problem ? "stopped" : newerText(sync) ? "behind" : "synced";
  const dot = { unknown: "dot off", soon: "dot off", stopped: "dot warn", behind: "dot warn", synced: "dot" }[state];
  $("#syncDot").className = $("#popDot").className = dot;
  $("#syncChip").dataset.state = state;
  put($("#syncChipText"), { unknown: "Sync unknown", soon: "Syncing soon", stopped: "Sync stopped · show is safe", behind: "Update to sync", synced: "Synced" }[state]);
  put($("#popTitle"), {
    unknown: "Can't read sync",
    soon: "First pass soon",
    stopped: pass && `Sync stopped at ${at(pass.at)}`,
    behind: pass && `Synced at ${at(pass.at)}`,
    synced: pass && `Synced at ${at(pass.at)}`,
  }[state]);
  const did = pass?.done ? ` Last pass sent ${pass.done.pushed} and took in ${pass.done.applied}.` : "";
  put($("#popBody"), {
    unknown: faultText(app.sync?.fault) || "LivePresenter didn't say.",
    soon: "This Mac shares its library through a folder and keeps it in step on its own.",
    stopped: `${pass?.problem ?? ""} Nothing on screen depends on it; the next pass tries again.`,
    behind: `${on ? newerText(sync) : ""}. This Mac keeps its own copy until then.`,
    synced: `Songs, services and themes match the other Macs.${did}`,
  }[state]);
  const recent = on ? sync.conflicts.filter((conflict) => Date.now() - Date.parse(conflict.at) < 86400000) : [];
  const arriving = on ? sync.media ?? [] : [];
  $("#popConflicts").replaceChildren(...recent.slice(0, 3).map((conflict) =>
    el("li", {}, `${conflict.title ?? `A ${conflict.kind}`} was changed on two Macs at once; ${conflict.kept === sync.device ? "this Mac's" : "another Mac's"} edit was kept`)),
  ...arriving.slice(0, 3).map((item) =>
    el("li", {}, item.problem ? `${item.name ?? item.id} isn't here: ${item.problem}` : item.have === item.bytes ? `The new version of ${item.name ?? item.id} is here; it takes the old one's place once that's off the screens` : `${item.name ?? item.id} is still arriving${item.bytes ? `, ${Math.floor((item.have * 100) / item.bytes)}% here` : ""}; it goes live once it's here`)));
}

// Options holds the picked item's settings that aren't run every service; it shows when any of them apply.
function syncItemOpts() {
  const any = app.pick.kind !== "sheet" && !$("#cuePane").hidden && [...$("#itemOpts").querySelectorAll("select, button")].some((control) => !control.hidden);
  $("#itemOptsBtn").hidden = !any;
  if (!any) closeItemOpts();
}

function openItemOpts() {
  const button = $("#itemOptsBtn").getBoundingClientRect();
  $("#itemOpts").style.top = `${button.bottom + 8}px`;
  $("#itemOpts").style.left = `${Math.max(8, Math.min(window.innerWidth - 328, button.right - 320))}px`;
  $("#itemOpts").hidden = false;
  $("#itemOptsBtn").setAttribute("aria-expanded", "true");
  $("#itemOpts").querySelector("select:not([hidden]), button:not([hidden])")?.focus();
}

function closeItemOpts() {
  if ($("#itemOpts").hidden) return;
  $("#itemOpts").hidden = true;
  $("#itemOptsBtn").setAttribute("aria-expanded", "false");
}

function openSyncPop() {
  const chip = $("#syncChip").getBoundingClientRect();
  $("#syncPop").style.top = `${chip.bottom + 8}px`;
  $("#syncPop").style.left = `${Math.max(8, Math.min(window.innerWidth - 348, chip.right - 340))}px`;
  $("#syncPop").hidden = false;
  $("#syncChip").setAttribute("aria-expanded", "true");
  $("#popSettings").focus();
}

function closeSyncPop() {
  $("#syncPop").hidden = true;
  $("#syncChip").setAttribute("aria-expanded", "false");
}

// Returns the fault when the engine refused it or couldn't be reached, else null.
async function send(command) {
  let refused = null;
  app.sending = true;
  app.epoch += 1;
  renderButtons();
  showError(null);
  try {
    const state = await invoke("send", { command });
    app.epoch += 1;
    took(state);
  } catch (fault) {
    refused = fault;
    showError(faultText(fault));
    if (fault?.kind && !["refused", "other_version"].includes(fault.kind)) app.link = linkFrom(fault);
  } finally {
    app.sending = false;
    renderLink();
    renderLive();
    followLive();
  }
  return refused;
}

function showWords() {
  const text = $("#words").value.trim();
  if (!text || $("#showBtn").disabled) return;
  const layout = $("#layoutPick").value;
  send({ area: "live", type: "show_text", text, ...(app.themeId ? { theme: app.themeId } : {}), ...(layout ? { layout } : {}) });
}

// Clear all keeps what it took off, so Undo or Z can put it back until something else goes live.
// Clear all takes the message and prop off too, as ProPresenter's does; Undo puts back the slide.
// A clicker's Esc is easy to hit by accident, so it clears everything only when pressed again soon after; F1 clears at once.
let escArmed = 0;
function escClear() {
  if ($("#clearAll").disabled || $("#clearAll").dataset.up !== "true") return;
  if (Date.now() - escArmed < 1500) {
    escArmed = 0;
    clearAll();
    return;
  }
  escArmed = Date.now();
  toast("Press Esc again to clear all");
}

function musicOn() {
  return !!app.audio?.playing && !app.audio.fading_out;
}

function clearFadesMusic() {
  return localStorage.getItem("clearFadesMusic") === "1";
}

// Clear all fades the music out too, as ProPresenter's Clear All stops its audio, so the walk-in
// ends when the service starts.
async function clearAll(layers = "all") {
  if ($("#clearAll").disabled) return;
  const was = { live: app.live };
  const fadesAll = layers === "all" && clearFadesMusic() && musicOn();
  const screensUp = !!describeLive(app.live) || !!app.message || !!app.prop || !!app.lowerThird;
  const said = fadesAll && screensUp ? "Cleared everything and faded the music. Z puts the screens back." : clearedText(layers);
  if (fadesAll) fadeSound();
  const fades = Array.isArray(layers) && layers.includes("audio") && musicOn();
  if (!screensUp && !app.lostInput && !fades) {
    toast(said || "Nothing is up to clear.");
    return;
  }
  if (await send({ area: "live", type: "clear", ...(layers ? { layers } : {}) })) return;
  if (fades) setTimeout(() => soundCommand("audio_status"), 2300);
  if (said) toast(said, !!was.live && was.live.type !== "nothing");
}

// Clear leaves the stage note and the timers up, so the toast names what went and what stayed
// rather than claiming every screen is empty.
function clearedText(layers) {
  const has = (layer) => layers === "all" || (layers ?? ["slide", "media"]).includes(layer);
  const live = app.live;
  const words = wordsLive();
  const gone = [
    live?.type === "cue" && !words && has("media") && (live.slide?.kind === "video" ? "the video" : "the picture"),
    app.lostInput && has("media") && `${cueLabel(app.lostInput.cue)}, which won't go back up`,
    words && has("slide") && "the slide",
    app.background && has("media") && !has("slide") && "the background",
    app.message && has("message") && "the message",
    app.prop && has("props") && (app.upProps.length > 1 ? "the props" : "the prop"),
    app.lowerThird && has("lower_third") && "the lower third",
    (Array.isArray(layers) ? layers.includes("audio") : clearFadesMusic()) && musicOn() && "the music",
  ].filter(Boolean);
  if (!gone.length) return "";
  const running = app.timers.filter((timer) => timer.running).length;
  const stay = [app.screens.note && "the stage note", running && (running === 1 ? "the running timer" : "the running timers")].filter(Boolean);
  const list = (parts) => parts.length > 1 ? `${parts.slice(0, -1).join(", ")} and ${parts.at(-1)}` : parts[0];
  return `Cleared ${list(gone)}${stay.length ? `. ${list(stay)[0].toUpperCase()}${list(stay).slice(1)} ${stay.length > 1 || running > 1 ? "stay" : "stays"} on the stage screen` : ""}`;
}

function unfreeze() {
  if (app.screens?.frozen && !$("#unfreezeBtn").disabled) send({ area: "live", type: "unfreeze" });
}

// What the screens show, as Put back keeps and restores it: the slide, the background put behind it, the look
// (with the words on or off), the message, the props and the lower third. A video's place is kept to seek back
// to, but moving through a video isn't a change of its own.
function screensNow() {
  const live = app.live?.type === "text" || app.live?.type === "cue" ? app.live : { type: "nothing" };
  return {
    live,
    background: app.background,
    screens: { look: app.screens.look, stage_layout: app.screens.stage_layout ?? null, stage_two_layout: app.screens.stage_two_layout ?? null },
    message: app.message ? { message: app.message.message, values: app.message.values ?? {}, ...(app.message.hide_after_s ? { hide_after_s: app.message.hide_after_s } : {}) } : null,
    props: app.upProps.map((prop) => ({ media: prop.media, ...(prop.place ? { place: prop.place } : {}) })),
    lowerThird: app.lowerThird,
    video: app.video,
  };
}

function liveOf(live) {
  return JSON.stringify(live.type === "text" ? ["text", live.text, live.theme ?? null, live.layout ?? null]
    : live.type === "cue" ? ["cue", cueKey(live.cue), live.index, live.from?.playlist ?? null, live.from?.at ?? null] : ["nothing"]);
}

function pictureKey(shown) {
  return JSON.stringify([liveOf(shown.live), shown.background, shown.screens, shown.message, shown.props, shown.lowerThird]);
}

// A change that only switched the look is named by its look, so Z after Room only says it put back Everything.
function pictureName(shown, beside) {
  const look = lookShowing(shown.screens);
  if (beside && liveOf(shown.live) === liveOf(beside.live) && look !== lookShowing(beside.screens)) {
    return everyLook().find((one) => one.id === look)?.name ?? "the screens as they were";
  }
  const live = shown.live;
  if (beside && liveOf(live) === liveOf(beside.live) && shown.background !== beside.background) {
    return shown.background ? `${cueLabel({ kind: "media", media: shown.background })} behind the words` : "the background as it was";
  }
  if (live.type === "cue") return `${cueLabel(live.cue)}, slide ${live.index + 1}`;
  if (live.type === "text") return "the typed words";
  return "a clear screen";
}

// Every change to the screens, from this app or anywhere else, keeps what they showed before, five deep.
function keepShown(now, state) {
  if (app.restoring) return;
  const was = app.shown;
  app.shown = now;
  if (!was || pictureKey(was) === pictureKey(now)) return;
  app.history = [...app.history, was].slice(-PUT_BACK_DEPTH);
  app.future = [];
  const before = was.live.type === "cue" ? cueKey(was.live.cue) : null;
  const after = now.live.type === "cue" ? cueKey(now.live.cue) : null;
  if (before && after && before !== after && state.live?.type === "cue") {
    toast(`Showing ${pictureName(now, was)}. Z puts back ${pictureName(was, now)}.`, true, null, "Undo", PUT_BACK_TOAST_MS);
  }
}

// The commands that take the screens from what they show now to `want`, layer by layer.
function picturesTo(now, want) {
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  const commands = [];
  const live = want.live;
  if (liveOf(now.live) !== liveOf(live)) {
    if (live.type === "text") commands.push({ area: "live", type: "show_text", text: live.text, ...(live.theme ? { theme: live.theme } : {}), ...(live.layout ? { layout: live.layout } : {}) });
    else if (live.type === "cue") commands.push({ area: "live", type: "show_cue", cue: live.cue, slide: live.index, ...fromPart(live.from) });
    else commands.push({ area: "live", type: "clear" });
    if (live.type === "cue" && live.slide?.kind === "video" && want.video) {
      commands.push({ area: "live", type: "seek", position_ms: want.video.position_ms }, { area: "live", type: want.video.playing ? "play" : "pause" });
    }
  }
  if (wordsLive(live) && (now.background !== want.background || (commands.length && want.background))) {
    commands.push({ area: "live", type: "set_background", ...(want.background ? { media: want.background } : {}) });
  }
  const uncleared = ({ look, ...rest }) => ({ ...rest, look: { ...look, words_cleared: null } });
  if (!same(uncleared(now.screens), uncleared(want.screens))) {
    const look = lookShowing(want.screens);
    const { audience, stream, stage } = want.screens.look;
    commands.push(look ? { area: "live", type: "use_look", look } : { area: "live", type: "set_look", audience, stream, stage });
  }
  // A slide or a look going up shows the words, so words that were cleared are cleared after it.
  const shows = { audience: false, stream: false };
  const cleared = want.screens.look.words_cleared ?? shows;
  if (!same((!commands.length && now.screens.look.words_cleared) || shows, cleared)) commands.push({ area: "live", type: "set_look", words_cleared: cleared });
  if (!same(now.message, want.message)) {
    commands.push(want.message ? { area: "live", type: "show_message", ...want.message } : { area: "live", type: "clear_message" });
  }
  for (const prop of now.props) if (!want.props.some((kept) => same(kept, prop))) commands.push({ area: "live", type: "clear_prop", media: prop.media });
  for (const prop of want.props) if (!now.props.some((up) => same(up, prop))) commands.push({ area: "live", type: "show_prop", ...prop });
  if (!same(now.lowerThird, want.lowerThird)) {
    commands.push(want.lowerThird ? { area: "live", type: "show_lower_third", ...want.lowerThird } : { area: "live", type: "clear_lower_third" });
  }
  return commands;
}

// Put back shows what the screens showed before the last change; Shift-Z shows again what it took down.
async function putBack(back = true) {
  const from = back ? "history" : "future";
  const to = back ? "future" : "history";
  const want = app[from].at(-1);
  if (!want || app.sending || app.restoring || app.link !== "up") return;
  const was = screensNow();
  app.restoring = true;
  hideToast();
  let fault = null;
  try {
    for (const command of picturesTo(was, want)) {
      fault = await send(command);
      if (fault) break;
    }
  } finally {
    app.restoring = false;
  }
  app.shown = screensNow();
  if (!fault) {
    app[from] = app[from].slice(0, -1);
    app[to] = [...app[to], was].slice(-PUT_BACK_DEPTH);
    const next = app[from].at(-1);
    toast(back
      ? `Put back ${pictureName(want, was)}. ${next ? `Z puts back ${pictureName(next, want)}; ` : ""}⇧Z shows ${pictureName(was, want)} again.`
      : `Showing ${pictureName(want, was)} again. Z puts back ${pictureName(was, want)}.`, false, null, "Undo", PUT_BACK_TOAST_MS);
  }
  renderButtons();
}

let toastTimer;
// `undo` is true for a clear, which Z also takes back, or the function that takes back a delete;
// `done` runs once the toast goes, or another replaces it, without Undo; `act` names its button and `ms` is how
// long it stays.
function toast(text, undo, done, act = "Undo", ms) {
  settleToast();
  app.toastUndo = typeof undo === "function" ? undo : null;
  app.toastDone = done ?? null;
  hostToast();
  $("#toastText").textContent = text;
  $("#toastUndo").hidden = !undo;
  $("#toastAct").textContent = act;
  $("#toastUndo kbd").hidden = !!app.toastUndo;
  $("#toast").classList.add("on");
  armToast(ms ?? (undo ? 8000 : 2600));
}

// An open sheet covers the page and takes its clicks, so the toast sits inside it.
function hostToast() {
  const host = $$("dialog[open]").at(-1) ?? document.body;
  if ($("#toast").parentElement !== host) host.append($("#toast"));
}

// The toast's clock stops while the pointer or the focus is on it, so its Undo can't go while
// the operator reaches for it, and runs on with the time it had left once both leave.
const toastHeld = new Set();
let toastLeft = 0;
let toastFrom = 0;
function armToast(ms) {
  clearTimeout(toastTimer);
  toastTimer = null;
  toastLeft = ms;
  toastFrom = performance.now();
  if (!toastHeld.size) toastTimer = setTimeout(hideToast, ms);
}

function holdToast(by) {
  if (!toastHeld.size && toastTimer !== null) {
    clearTimeout(toastTimer);
    toastTimer = null;
    toastLeft -= performance.now() - toastFrom;
  }
  toastHeld.add(by);
}

function releaseToast(by) {
  toastHeld.delete(by);
  if (toastHeld.size || !$("#toast").classList.contains("on") || toastTimer !== null) return;
  armToast(Math.max(toastLeft, 1500));
}

// A file just brought in has its name ready to type over, unless something is on the screens: then a key meant for
// the slides would land in the name box, so the toast offers Name it… instead and focus stays where it was.
function nameFresh(id, where, name) {
  if (describeLive(app.live) == null) {
    toast(`Brought ${name} into the library`);
    return startRename("media", id, where, NAME_HINT);
  }
  toast(`Brought ${name} into the library`, () => startRename("media", id, where, NAME_HINT), null, "Name it…");
}

function hideToast() {
  clearTimeout(toastTimer);
  toastTimer = null;
  toastHeld.clear();
  $("#toast").classList.remove("on");
  settleToast();
}

function settleToast() {
  const done = app.toastDone;
  app.toastDone = null;
  return done?.();
}

function setAppearance(mode) {
  if (mode) document.documentElement.dataset.theme = mode;
  else delete document.documentElement.dataset.theme;
  for (const button of document.querySelectorAll("#lookSeg [data-appearance]")) button.setAttribute("aria-pressed", String(button.dataset.appearance === (mode ?? "")));
}

function chooseAppearance(mode) {
  if (mode) localStorage.setItem("appearance", mode);
  else localStorage.removeItem("appearance");
  setAppearance(mode || null);
}

// Slide size is Small, Medium or Large from Setup, or any width in pixels from the dock's slider or Cmd + and Cmd -.
const THUMB_PX = { small: 180, "": 280, large: 420 };
const THUMB_RANGE = [140, 640];
function thumbPx() {
  const size = localStorage.getItem("thumbs") ?? "";
  return THUMB_PX[size] ?? (Number(size) || THUMB_PX[""]);
}
function stepThumbs(by) {
  setThumbs(String(Math.min(THUMB_RANGE[1], Math.max(THUMB_RANGE[0], thumbPx() + by))));
}
function setThumbs(size) {
  const root = document.documentElement;
  const px = Number(size);
  const name = Object.keys(THUMB_PX).find((n) => n === (size ?? "") || THUMB_PX[n] === px) ?? (px > 0 ? undefined : "");
  root.style.removeProperty("--thumb");
  delete root.dataset.thumbs;
  if (name === undefined) {
    root.style.setProperty("--thumb", `${px}px`);
    localStorage.setItem("thumbs", String(px));
  } else if (name) {
    root.dataset.thumbs = name;
    localStorage.setItem("thumbs", name);
  } else {
    localStorage.removeItem("thumbs");
  }
  $("#thumbRange").value = String(thumbPx());
  for (const button of document.querySelectorAll("#thumbSeg [data-thumbs]")) button.setAttribute("aria-pressed", String(button.dataset.thumbs === name));
}

function setMode(mode) {
  if (locked() && mode !== "run") return;
  if (app.mode === "edit" && mode !== "edit") tellUnsaved(app.edit);
  app.mode = mode;
  if (mode !== "edit") {
    app.reportBack = null;
    $("#edReport").hidden = true;
  }
  if (mode !== "setup") {
    hideCode();
    hideKey();
  }
  for (const view of document.querySelectorAll("main.view")) view.hidden = view.id !== mode;
  $("#tools").hidden = mode !== "run";
  for (const button of document.querySelectorAll(".modes [data-mode]")) button.setAttribute("aria-pressed", String(button.dataset.mode === mode));
  renderSetup();
  if (mode === "setup" && app.pane === "screens") { loadNeeds(); loadDisplays(); }
}

// The app keeps the lock in the engine home, so quitting the app doesn't unlock it. While it's on
// the app's Rust side refuses every command that changes anything, and `invoke` says so.
function locked() {
  return app.locked === true;
}

function heldByLock() {
  if (locked()) toast("The app is locked. Unlock it to change this.");
  return locked();
}

function renderLock() {
  const on = locked();
  if (on) document.documentElement.dataset.locked = "";
  else delete document.documentElement.dataset.locked;
  $("#lockChip").hidden = !on;
  if (on) {
    for (const sheet of $$("dialog[open]")) sheet.close();
    closeMenu();
    app.welcome = null;
    $("#welcome").hidden = true;
  }
  if (on && app.mode === "edit") closeEditor();
  else if (on && app.mode !== "run") setMode("run");
}

async function loadLock() {
  try {
    app.locked = await invoke("lock_state");
  } catch {
    app.locked = true;
  }
  renderLock();
}

function lockSays(selector, why) {
  $(selector).textContent = why;
  $(selector).hidden = !why;
}

async function lockNow(event) {
  event.preventDefault();
  const password = $("#lockPass").value;
  const why = !password ? "Type a password to unlock with." : password !== $("#lockAgain").value ? "The two passwords aren't the same." : "";
  lockSays("#lockErr", why);
  if (why) return;
  // Words not saved yet and a delete still waiting on its Undo go through before the lock would refuse them.
  const unsaved = await settleEdits();
  if (unsaved) {
    lockSays("#lockErr", `Lock the app once the words typed in ${unsaved.song.title} are saved: ${unsaved.saved}`);
    return;
  }
  await settleToast();
  try {
    await invoke("lock_set", { password });
  } catch (fault) {
    lockSays("#lockErr", fault.detail ?? "The lock couldn't be saved.");
    return;
  }
  $("#lockPass").value = "";
  $("#lockAgain").value = "";
  app.locked = true;
  renderLock();
}

function openUnlock() {
  $("#unlockPass").value = "";
  lockSays("#unlockErr", "");
  $("#sheetUnlock").showModal();
}

async function unlock(event) {
  event.preventDefault();
  let tried;
  try {
    tried = await invoke("lock_open", { password: $("#unlockPass").value });
  } catch (fault) {
    lockSays("#unlockErr", fault.detail ?? "The lock couldn't be read.");
    return;
  }
  if (tried === "wrong") {
    lockSays("#unlockErr", "That isn't the password.");
    $("#unlockPass").select();
    return;
  }
  $("#sheetUnlock").close();
  app.locked = false;
  renderLock();
  if (tried === "damaged") toast("The lock's file was damaged, so any password opened it. Set the lock again in Setup, under Volunteer lock.", undefined, undefined, undefined, 8000);
}

// The pairing code shows only while someone is looking at it.
function hideCode() {
  if (!app.sync?.code) return;
  app.sync.code = null;
  renderSync();
}

const isCamera = (cue) => cue?.kind === "input" && !cue.input.startsWith("ndi:");
const cameraPlanned = () => shelfList("playlists").some((playlist) => playlist.items.some((item) => isCamera(item)));

// macOS asks for the camera once. Asked as one is planned, nobody meets the question mid-service.
function askForCamera(...cues) {
  if (cues.some(isCamera)) invoke("camera_ask").catch(() => {});
}

// Each output that needs software LivePresenter can't ship, with where to get it; an output whose
// check fails says nothing here, since the engine's own status already shows it is down.
// The engine names the DeckLink part it couldn't load by its path, for the log; an operator reads only what to do.
const dlWords = (why) => why && /shim|ABI version|DeckLink host/.test(why)
  ? "This copy of LivePresenter is missing its DeckLink part. Reinstall LivePresenter to use a DeckLink card."
  : why;

const CAMERA_BLOCKED = "macOS is blocking the camera. Turn on LivePresenter under Privacy & Security › Camera in System Settings.";
const CAMERA_UNASKED = "macOS hasn't been asked to allow the camera. Ask now, then click Allow.";

const NEEDS = [
  {
    what: "SDI output through a DeckLink card",
    read: async () => dlWords((await invoke("decklink")).report.unavailable),
    missing: "Desktop Video isn't installed",
    install: "Blackmagic Desktop Video",
    from: "https://www.blackmagicdesign.com/support/family/capture-and-playback",
  },
  {
    what: "NDI output to the network",
    read: async () => {
      const { runtime } = await invoke("ndi");
      return runtime.available ? null : runtime.problem;
    },
    missing: "the NDI runtime isn't installed",
    install: "the NDI runtime",
    from: "https://ndi.link/NDIRedistV6Apple",
  },
  {
    what: "Live cameras",
    read: async () => {
      if (!cameraPlanned()) return null;
      const { access } = await invoke("camera_access");
      return { blocked: CAMERA_BLOCKED, undecided: CAMERA_UNASKED }[access] ?? null;
    },
    button: (why) => {
      const blocked = why === CAMERA_BLOCKED;
      const go = el("button", { type: "button", className: "btn sm" }, blocked ? "Open System Settings" : "Ask macOS");
      if (blocked) go.dataset.link = "camera-privacy";
      else go.addEventListener("click", () => invoke("camera_ask").catch((fault) => toast(faultText(fault))));
      return go;
    },
  },
];

async function loadNeeds() {
  app.needs = await Promise.all(NEEDS.map((need) => need.read().then((why) => ({ need, why }), () => ({ need, why: null }))));
  renderNeeds();
}

function renderNeeds() {
  const needed = (app.needs ?? []).filter(({ why }) => why);
  $("#outputNeeds").hidden = !needed.length;
  fill($("#outputNeeds"), JSON.stringify(needed.map(({ need, why }) => [need.what, why])), () => needed.flatMap(({ need, why }) => {
    const row = el("div", {}, el("span", { className: "grow" }, el("span", { className: "k" }, need.what), el("span", { className: "v" }, why.includes(need.missing) ? "Not installed" : why)));
    if (need.button) row.append(need.button(why));
    if (!why.includes(need.missing)) return [row];
    const link = el("code", {}, need.from);
    const copy = el("button", { type: "button", className: "btn sm" }, "Copy");
    copy.addEventListener("click", () => navigator.clipboard.writeText(need.from));
    return [row, el("div", {}, el("span", { className: "v grow" }, `Install ${need.install}, free from `, link), copy)];
  }));
}

// The page names a link, never a URL, so only the app's own list of pages can open.
async function openLink(link) {
  $("#linkErr").hidden = true;
  try {
    await invoke("open_link", { link });
  } catch (fault) {
    $("#linkErr").textContent = faultText(fault);
    $("#linkErr").hidden = false;
    if (!$("#linkErr").offsetParent) toast(faultText(fault));
  }
}

const NDI_FEEDS = ["audience", "stream", "overlay"];

// fill puts the engine's names in the fields; a refresh leaves what the operator is typing alone.
async function loadNdi(fill) {
  try {
    app.ndi = await invoke("ndi");
  } catch (fault) {
    app.ndi = { fault };
  }
  renderNdi(fill);
}

function renderNdi(fill) {
  const ndi = app.ndi;
  if (!ndi) return;
  if (ndi.fault) {
    $("#ndiRuntime").textContent = faultText(ndi.fault);
    $("#ndiGet").hidden = true;
    return;
  }
  const problem = ndi.runtime.problem?.includes("isn't installed") ? null : ndi.runtime.problem;
  put($("#ndiRuntime"), ndi.runtime.available ? ndi.runtime.version ?? "Installed" : problem ?? "Not installed");
  $("#ndiGet").hidden = ndi.runtime.available;
  $("#ndiNotice").textContent = ndi.notice;
  for (const feed of NDI_FEEDS) {
    const row = $(`#ndiForm [data-feed=${feed}]`);
    const sender = ndi.senders.find((s) => s.feed === feed);
    if (fill) row.querySelector("input").value = sender?.name ?? "";
    row.querySelector("[data-state]").textContent = !sender ? "" : sender.problem ?? (sender.receivers === 1 ? "1 receiver" : `${sender.receivers} receivers`);
  }
}

async function ndiSave(event) {
  event.preventDefault();
  const choice = {};
  for (const feed of NDI_FEEDS) {
    const name = $(`#ndiForm [data-feed=${feed}] input`).value.trim();
    if (name) choice[feed] = name;
  }
  $("#ndiErr").hidden = true;
  try {
    app.ndi = await invoke("ndi_choose", { choice });
    renderNdi(true);
  } catch (fault) {
    $("#ndiErr").textContent = faultText(fault);
    $("#ndiErr").hidden = false;
  }
  loadOutputs();
}

async function loadDisplays() {
  try {
    app.displays = await invoke("screen_displays");
  } catch (fault) {
    app.displays = { fault };
  }
  renderSetup();
  renderLost();
  welcomeDisplays();
}

async function displayChoose(screen, placement) {
  app.displayRefused = null;
  renderSetup();
  try {
    app.displays = await invoke("screen_display_choose", { choice: { screen, placement } });
  } catch (fault) {
    app.displayRefused = { screen, fault };
  }
  renderSetup();
  renderLost();
}

// Where a screen goes: a chosen display that is unplugged stays listed, and the screen goes nowhere until it's back,
// so it never lands on the operator's own display.
// Each screen as a sentence names it.
const SCREEN_NAMES = { audience: "audience", stream: "stream", stage: "stage", stage_two: "second stage" };

function displayPicker(screen, up) {
  const displays = app.displays;
  const at = displays?.screens?.find((s) => s.screen === screen);
  if (!at) return displays?.fault ? el("p", { className: "fault", role: "status" }, faultText(displays.fault)) : "";
  const chosen = at.chosen;
  const select = el("select", { className: "input", disabled: !up, "data-shows-on": screen, ariaLabel: `The ${SCREEN_NAMES[screen]} screen shows on` },
    el("option", { value: "window" }, "A window"),
    ...displayOptions(chosen),
    el("option", { value: "off" }, "Not shown"));
  select.value = chosen.to === "display" ? `display:${chosen.display}` : chosen.to;
  const full = el("button", { type: "button", className: "check", "data-full-screen": screen, disabled: !up || chosen.to !== "display" }, "Full screen");
  full.setAttribute("aria-pressed", String(chosen.to === "display" && chosen.full_screen));
  const place = (value, fullScreen) => displayChoose(screen, value.startsWith("display:")
    ? { to: "display", display: value.slice("display:".length), full_screen: fullScreen }
    : { to: value });
  select.addEventListener("change", () => place(select.value, true));
  full.addEventListener("click", () => place(select.value, !(chosen.to === "display" && chosen.full_screen)));
  const why = chosen.to === "display" && !chosen.connected && mirroring() ? `Nothing shows. ${MIRRORING}`
    : chosen.to === "display" && !chosen.connected ? "Not connected. Nothing shows until it's plugged back in or you choose another display."
    : displays.windows || chosen.to === "off" ? "" : "Screens don't open windows on this Mac, so this is where it would go.";
  return el("div", { className: "shows-on" },
    el("div", { className: "pattern" }, el("span", { className: "k small" }, "Shows on"), select, full),
    ...(why ? [el("p", { className: "small", role: "status" }, why)] : []),
    ...(app.displayRefused?.screen === screen ? [el("p", { className: "fault", role: "status" }, faultText(app.displayRefused.fault))] : []));
}

async function loadSound() {
  try {
    app.sound = await invoke("audio_outputs");
  } catch (fault) {
    app.sound = { fault };
  }
  renderSound();
  renderLost();
}

// A chosen output that is unplugged stays in the list, so the operator sees what is set and why nothing plays.
function renderSound() {
  const sound = app.sound;
  if (!sound) return;
  const mac = sound.outputs?.find((o) => o.default);
  const fill = (select, pair, state, chosen, unset) => {
    select.disabled = !!sound.fault;
    const channels = sound.outputs?.find((o) => o.device === chosen?.device)?.channels ?? 2;
    pair.hidden = !!sound.fault || channels < 4;
    // Sound outputs are read again every ten seconds, so the lists are drawn only when they change.
    const drawn = JSON.stringify([sound.fault ? faultText(sound.fault) : sound.outputs, chosen, unset, pair.hidden]);
    if (select.dataset.drawn === drawn) return;
    select.dataset.drawn = drawn;
    if (!pair.hidden) {
      pair.replaceChildren(...Array.from({ length: Math.floor(channels / 2) }, (_, i) => el("option", { value: String(2 * i + 1) }, `Channels ${2 * i + 1} and ${2 * i + 2}`)));
      pair.value = String(chosen.pair);
    }
    if (sound.fault) {
      select.replaceChildren();
      put(state, faultText(sound.fault));
      return;
    }
    const options = [el("option", { value: "" }, unset), ...sound.outputs.map((o) => el("option", { value: o.device }, o.name))];
    if (chosen && !chosen.connected) options.push(el("option", { value: chosen.device }, `${chosen.name} (not connected)`));
    select.replaceChildren(...options);
    select.value = chosen?.device ?? "";
    put(state, chosen && !chosen.connected ? "Not connected. Nothing plays until it's plugged back in or you choose another output." : "");
  };
  fill($("#soundOutput"), $("#soundPair"), $("#soundState"), sound.chosen, mac ? `The Mac's default (${mac.name})` : "The Mac's default");
  fill($("#videoSoundOutput"), $("#videoSoundPair"), $("#videoSoundState"), sound.video, "Same as the sound output");
}

async function loadSinger() {
  try {
    app.singer = await invoke("singer");
  } catch (fault) {
    app.singer = { fault };
  }
  renderSinger();
}

// The lead vocal's input and channel, and how loud it is now, so the operator sees the singer's mic arrive.
function renderSinger() {
  const singer = app.singer;
  $("#singerForm").hidden = !singer;
  if (!singer) return;
  const input = $("#singerInput");
  const channel = $("#singerChannel");
  const chosen = singer.chosen;
  input.disabled = channel.disabled = !!singer.fault || !!app.singerBusy;
  const channels = singer.inputs?.find((i) => i.device === chosen?.device)?.channels ?? 0;
  channel.hidden = !chosen || channels < 2;
  const drawn = JSON.stringify([singer.fault ? faultText(singer.fault) : singer.inputs, chosen, channel.hidden]);
  if (input.dataset.drawn !== drawn) {
    input.dataset.drawn = drawn;
    const options = [el("option", { value: "" }, "None"), ...(singer.inputs ?? []).map((i) => el("option", { value: i.device }, i.name))];
    if (chosen && !chosen.connected) options.push(el("option", { value: chosen.device }, `${chosen.name} (not connected)`));
    input.replaceChildren(...options);
    input.value = chosen?.device ?? "";
    if (!channel.hidden) {
      channel.replaceChildren(...Array.from({ length: channels }, (_, i) => el("option", { value: String(i + 1) }, `Channel ${i + 1}`)));
      channel.value = String(chosen.channel);
    }
  }
  const why = singer.fault ? faultText(singer.fault)
    : chosen && !chosen.connected ? "Not connected. Nothing is heard until it's plugged back in or you choose another input."
    : singer.problem ?? speechText(singer.speech) ?? "";
  put($("#singerState"), why);
  $("#singerAllow").hidden = !singer.blocked;
  $("#singerMeter").hidden = !chosen || !!singer.fault;
  const db = singer.peak_db ?? null;
  const share = db === null ? 0 : Math.max(0, Math.min(1, (db + 60) / 60));
  const fill = $("#singerFill");
  fill.style.width = `${share * 100}%`;
  fill.classList.toggle("hot", db !== null && db > -12);
  fill.classList.toggle("clip", db !== null && db > -1);
  $("#singerBar").setAttribute("aria-valuenow", String(db ?? -60));
  put($("#singerDb"), db === null ? "Silent" : `${db} dB`);
}

async function loadHeard() {
  if (app.hearingWords) return;
  app.hearingWords = true;
  try {
    app.heard = await invoke("singer_heard");
  } catch {
    app.heard = null;
  } finally {
    app.hearingWords = false;
  }
  renderHeard();
}

// The speech model's state in words, or none once it's ready.
function speechText(speech) {
  switch (speech?.state) {
    case "fetching": return `Getting the speech model, once: ${speech.percent}% of 574 MB`;
    case "loading": return "Loading the speech model…";
    case "failed": return `The speech model isn't ready: ${speech.why}`;
    default: return null;
  }
}

// What the lead vocal is singing, as the speech model hears it, and how sure it is.
function renderHeard() {
  const heard = app.link === "up" ? app.heard : null;
  $("#heard").hidden = !heard?.listening;
  if (!heard?.listening) return;
  const words = heard.words;
  const said = words ? (words.text.length > 120 ? `…${words.text.slice(-120)}` : words.text)
    : heard.problem ?? speechText(heard.speech) ?? "Listening…";
  put($("#heardWords"), said);
  announce("heard", heard.problem ?? "Listening to the lead vocal");
  $("#heardWords").classList.toggle("quiet", !words);
  put($("#heardSure"), words ? `${words.sure}%` : "");
  const on = !!(heard.switch ?? app.singer?.switch);
  const toggle = $("#singerSwitch");
  toggle.hidden = false;
  toggle.setAttribute("aria-pressed", String(on));
  toggle.disabled = !!app.singerBusy;
}

async function singerSwitch() {
  if (app.singerBusy) return;
  const on = !(app.heard?.switch ?? app.singer?.switch);
  app.singerBusy = true;
  renderHeard();
  renderSinger();
  try {
    app.singer = await invoke("singer_switch", { switch: { on } });
    if (app.heard) app.heard = { ...app.heard, switch: on };
  } catch (fault) {
    toast(faultText(fault));
  }
  app.singerBusy = false;
  renderHeard();
  renderSinger();
}

// A new input starts on its channel 1; a new channel keeps the input.
async function singerChoose(event) {
  $("#singerErr").hidden = true;
  const input = $("#singerInput");
  const channel = event.target === input ? null : Number(event.target.value);
  app.singerBusy = true;
  renderSinger();
  try {
    app.singer = await invoke("singer_choose", { choice: { device: input.value || null, channel } });
  } catch (fault) {
    delete input.dataset.drawn;
    $("#singerErr").textContent = faultText(fault);
    $("#singerErr").hidden = false;
  }
  app.singerBusy = false;
  renderSinger();
}

// A new output starts on its channels 1 and 2; a new pair keeps the output.
async function soundChoose(event) {
  $("#soundErr").hidden = true;
  const video = event.target.id.startsWith("video");
  const output = $(video ? "#videoSoundOutput" : "#soundOutput");
  const pair = event.target === output ? null : Number(event.target.value);
  try {
    app.sound = await invoke("audio_output_choose", { choice: { device: output.value || null, video, pair } });
  } catch (fault) {
    delete output.dataset.drawn;
    $("#soundErr").textContent = faultText(fault);
    $("#soundErr").hidden = false;
  }
  renderSound();
  renderLost();
}

// A projector or sound output chosen for the service that is unplugged, or a DeckLink or NDI output that
// failed, named in the status bar in every mode, so the operator in Run learns the room went dark or silent without opening Setup.
function lostOutputs() {
  if (app.link !== "up") return [];
  const screens = (app.displays?.screens ?? [])
    .filter((s) => s.chosen.to === "display" && !s.chosen.connected)
    .map((s) => ({ line: `${s.chosen.name} ${mirroring() ? "can't be used while macOS mirrors this Mac's screen" : "unplugged"}: the ${SCREEN_NAMES[s.screen] ?? s.screen} screen shows nowhere`, pane: "screens" }));
  const sound = [[app.sound?.chosen, "nothing plays"], [app.sound?.video, "video sound doesn't play"]]
    .filter(([chosen]) => chosen && !chosen.connected)
    .map(([chosen, what]) => ({ line: `${chosen.name} unplugged: ${what}`, pane: "sound" }));
  for (const [silent, output] of [[app.audio?.output_lost, app.sound?.chosen], [app.audio?.video_output_lost, app.sound?.video ?? app.sound?.chosen]]) {
    const line = `${output?.name ?? "The sound output"} takes no sound: trying it again`;
    if (silent && output?.connected !== false && !sound.some((s) => s.line === line)) sound.push({ line, pane: "sound" });
  }
  const sent = Object.keys(OUTPUT_SCREENS).flatMap((screen) => screenOutputs(screen) ?? [])
    .filter((o) => o.problem && !o.starting)
    .map((o) => ({ line: `${o.text} isn't sending: ${o.problem}`, pane: o.pane }));
  const input = app.lostInput;
  const inputs = input ? [{ line: `${cueLabel(input.cue)} stopped sending: it goes back up when it sends again`, pane: "screens" }] : [];
  return [...inputs, ...screens, ...sent, ...sound];
}

const LOST_PANES = { screens: "Screens & outputs", sound: "Sound", decklink: "DeckLink", ndi: "NDI" };

function renderLost() {
  const lost = lostOutputs();
  const button = $("#lostOut");
  button.hidden = !lost.length;
  const lines = lost.map((l) => l.line);
  if (app.link === "up") announce("lost", lines.length ? lines.join(". ") : "Every output works again");
  if (!lost.length) return;
  put(button.querySelector("[data-text]"), lines.length === 1 ? lines[0] : `${lines[0]} (and ${lines.length - 1} more)`);
  button.title = [...lines, `Opens Setup › ${LOST_PANES[lost[0].pane]}`].join("\n");
  button.dataset.pane = lost[0].pane;
}

// The words overlay card is the engine's stream screen; NDI sends it whole and as words alone.
const OUTPUT_SCREENS = {
  audience: { name: "Audience", decklink: ["audience"], ndi: ["audience"] },
  stream: { name: "Words overlay", decklink: ["overlay"], ndi: ["stream", "overlay"] },
};

async function loadOutputs() {
  if (app.link !== "up" || app.outputsLoading) return;
  app.outputsLoading = true;
  try {
    app.outputs = await invoke("outputs");
  } catch (fault) {
    app.outputs = { fault };
  } finally {
    app.outputsLoading = false;
  }
  // A DeckLink output's name needs the card list; ask for it once per output it's missing for.
  const ids = DL_FEEDS.map((feed) => app.outputs.decklink?.[feed]?.output).filter(Boolean);
  const unnamed = ids.filter((id) => !dlOutputs().some((o) => o.persistent_id === id) && !app.dlNamesAsked?.has(id));
  if (unnamed.length) {
    app.dlNamesAsked = new Set([...(app.dlNamesAsked ?? []), ...unnamed]);
    await loadDecklink(false);
  }
  renderOutputs();
}

// Each DeckLink and NDI output one screen goes out on, with why it isn't going when it isn't; null when unknown.
function screenOutputs(screen) {
  const out = app.link === "up" ? app.outputs : null;
  if (!out || out.fault) return null;
  const { decklink, ndi } = OUTPUT_SCREENS[screen];
  const list = [];
  for (const feed of decklink) {
    const sent = out.decklink[feed];
    if (!sent) continue;
    const name = dlOutputs().find((o) => o.persistent_id === sent.output)?.display_name ?? "DeckLink";
    const how = feed === "overlay" ? (sent.keying === "external" ? "fill + key" : "keyed over its input") : DL_CONNECTIONS[sent.connection] ?? sent.connection;
    list.push({ text: `${name} ${how}`, problem: sent.running ? null : sent.problem ?? "Starting", starting: !sent.problem, pane: "decklink" });
  }
  for (const sender of out.ndi.senders) {
    if (ndi.includes(sender.feed)) list.push({ text: `NDI “${sender.name}”`, problem: sender.problem, pane: "ndi" });
  }
  return list;
}

function outputsText(list) {
  if (list === null) return "unknown";
  return list.map((o) => o.text).join(", ") || "no DeckLink or NDI";
}

function renderOutputs() {
  for (const [screen, { name }] of Object.entries(OUTPUT_SCREENS)) {
    const list = screenOutputs(screen);
    const button = $(`.status [data-out=${screen}]`);
    const problems = (list ?? []).filter((o) => o.problem).map((o) => `${o.text}: ${o.problem}`);
    button.querySelector(".dot").className = `dot ${!list?.length ? "off" : problems.length ? "fail" : ""}`;
    put(button.querySelector("[data-text]"), `${name} · ${outputsText(list)}`);
    button.title = [...problems, "Opens Setup › Screens & outputs"].join("\n");
  }
  renderSetup();
  renderLost();
}

const DL_FEEDS = ["audience", "overlay"];
const DL_CONNECTIONS = { sdi: "SDI", hdmi: "HDMI", optical_sdi: "Optical SDI", component: "Component", composite: "Composite", s_video: "S-Video" };
const DL_KEYING = { external: "Fill and key out", internal: "Over the card's input" };
const DL_REFERENCE = { locked: "locked to reference", unlocked: "not locked to reference", none: "no reference" };

function dlOutputs() {
  return (app.decklink?.report?.cards ?? []).flatMap((card) => card.outputs);
}

function dlOptions(select, entries, value) {
  select.replaceChildren(...entries.map(([key, label]) => el("option", { value: key }, label)));
  select.value = entries.some(([key]) => key === value) ? value : entries[0]?.[0] ?? "";
  select.disabled = entries.length < 2 && select.dataset.field !== "output";
}

// Fills one row's pickers from the output chosen in it, keeping what still fits.
function dlRow(feed, want = {}) {
  const row = $(`#dlForm [data-feed=${feed}]`);
  const pick = (field) => row.querySelector(`[data-field=${field}]`);
  const outputs = dlOutputs().filter((o) => feed !== "overlay" || o.keying.length);
  dlOptions(pick("output"), [["", "Not sent"], ...outputs.map((o) => [o.persistent_id, o.display_name])], want.output ?? pick("output").value);
  const output = outputs.find((o) => o.persistent_id === pick("output").value);
  for (const field of ["connection", "mode", "keying"]) if (pick(field)) pick(field).hidden = !output;
  if (!output) return;
  dlOptions(pick("connection"), output.connections.map((c) => [c, DL_CONNECTIONS[c] ?? c]), want.connection ?? pick("connection").value);
  const modes = output.modes.filter((m) => m.connections.includes(pick("connection").value));
  dlOptions(pick("mode"), modes.map((m) => [m.code, m.name]), want.mode ?? pick("mode").value);
  if (pick("keying")) dlOptions(pick("keying"), output.keying.map((k) => [k, DL_KEYING[k] ?? k]), want.keying ?? pick("keying").value);
}

function dlState(sent) {
  if (!sent) return "";
  if (!sent.running) return sent.problem ?? "Starting";
  const health = sent.health;
  if (!health) return "Sending";
  const count = (n) => n ?? "unknown";
  return [`Sending, ${count(health.frames_late)} late, ${count(health.frames_dropped)} dropped`, DL_REFERENCE[health.reference]].filter(Boolean).join(", ");
}

// fill puts the engine's choices in every row; a refresh leaves a row the operator is picking in alone.
async function loadDecklink(fill) {
  try {
    app.decklink = await invoke("decklink");
  } catch (fault) {
    app.decklink = { fault };
  }
  renderDecklink(fill);
}

// Listing the cards holds up the frames and sound going to them, so while one is sending only its state is read,
// until another engine is the one sending.
async function refreshDecklink() {
  if (app.mode !== "setup" || app.pane !== "decklink") return;
  if (!DL_FEEDS.some((feed) => app.decklink?.status?.[feed]?.running)) return loadDecklink(false);
  const read = await invoke("outputs").catch(() => null);
  if (!read || read.engine !== app.decklink.engine) return loadDecklink(false);
  app.decklink.status = read.decklink;
  renderDecklink(false);
}

function renderDecklink(fill) {
  const dl = app.decklink;
  if (!dl) return;
  // A card added or gone, or the engine restarted without one, changes what each picker offers. A read
  // that failed says nothing about the cards, so the pickers stay as they are.
  const outputs = dlOutputs();
  const offered = dl.fault ? app.decklinkOutputs : outputs.map((o) => o.persistent_id).join();
  const changed = offered !== app.decklinkOutputs;
  app.decklinkOutputs = offered;
  const cards = dl.report?.cards ?? [];
  $("#dlCard").textContent = dl.fault ? faultText(dl.fault) : dlWords(dl.report.unavailable) ?? (cards.length ? cards.map((c) => c.model).join(", ") : "No DeckLink card found");
  for (const feed of DL_FEEDS) {
    const row = $(`#dlForm [data-feed=${feed}]`);
    const at = row.querySelector("[data-field=output]").value;
    if (!dl.fault && (fill || changed)) {
      if (fill || (at && !outputs.some((o) => o.persistent_id === at))) delete row.dataset.picked;
      dlRow(feed, row.dataset.picked ? {} : dl.status?.[feed] ?? { output: "" });
    }
    row.querySelector("[data-state]").textContent = dlState(dl.status?.[feed]);
  }
}

async function dlSave(event) {
  event.preventDefault();
  $("#dlErr").hidden = true;
  const sent = app.decklink?.status ?? {};
  const chosen = {};
  const picked = DL_FEEDS.filter((feed) => $(`#dlForm [data-feed=${feed}]`).dataset.picked);
  for (const feed of picked) {
    const row = $(`#dlForm [data-feed=${feed}]`);
    const value = (field) => row.querySelector(`[data-field=${field}]`)?.value;
    chosen[feed] = !value("output") ? null : feed === "overlay"
      ? { output: value("output"), connection: value("connection"), mode: value("mode"), keying: value("keying") }
      : { output: value("output"), connection: value("connection"), mode: value("mode") };
  }
  const same = (feed) => {
    const was = sent[feed];
    const now = chosen[feed];
    if (!was || !now) return !was && !now;
    return Object.keys(now).every((key) => was[key] === now[key]);
  };
  // Stops go first, so an output freed by one screen is there for the other.
  const steps = [...picked.filter((f) => !same(f) && !chosen[f]), ...picked.filter((f) => !same(f) && chosen[f])];
  try {
    for (const feed of steps) app.decklink.status = await invoke(`decklink_${feed}`, { choice: chosen[feed] });
  } catch (fault) {
    $("#dlErr").textContent = faultText(fault);
    $("#dlErr").hidden = false;
  }
  await loadDecklink(true);
  loadOutputs();
}

function showPane(pane) {
  app.pane = pane;
  for (const section of document.querySelectorAll(".spane")) section.hidden = section.id !== `pane-${pane}`;
  for (const button of document.querySelectorAll(".snav [data-pane]")) button.setAttribute("aria-current", String(button.dataset.pane === pane));
  if (pane === "ccli") {
    loadUsage();
    renderLicence();
  }
  if (pane === "screens") { loadNeeds(); loadDisplays(); }
  if (pane === "themes") { loadStarters(); loadThemes(); }
  if (pane === "bibles") { renderBiblePane(); loadLibrary(); }
  if (pane === "ndi") loadNdi(true);
  if (pane === "record") loadRecord();
  if (pane === "sound") { loadSound(); loadSinger(); }
  if (pane === "decklink") loadDecklink(true);
  hideCode();
  if (pane === "cloud") loadSync();
  if (pane === "remote") { loadRemotes(); loadMidi(); }
  else hideKey();
  if (pane === "backups") loadBackups();
  if (pane === "follow") loadFollow();
  if (pane === "pco") loadPco();
  if (pane === "calendar") loadCalendar();
}

const BACKUP_REASONS = { start: "When LivePresenter started", daily: "Daily", asked: "Asked for", before_restore: "Just before a restore" };

function backupTime(backup) {
  return new Date(backup.taken).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });
}

async function loadBackups() {
  try {
    app.backups = { ...app.backups, list: (await invoke("backups")).backups, fault: null };
  } catch (fault) {
    app.backups = { ...app.backups, fault };
  }
  renderBackups();
}

// Restoring asks first, and what it answers holds the backup that undoes it.
async function backupRestore(id, undoing) {
  app.backups = { ...app.backups, busy: true, error: null };
  renderBackups();
  try {
    const restored = await invoke("backup_restore", { restore: { backup: id } });
    const from = app.backups.list?.find((backup) => backup.id === id);
    app.backups.done = undoing ? null : { undo: restored.undo, text: `Restored the backup from ${from ? backupTime(from) : id}.${restored.left?.length ? ` It's from an older LivePresenter that didn't back up ${restored.left.join(" and ")}, so those stay as they were.` : ""}` };
    app.backups.asking = null;
    if (undoing) toast("Undid the restore");
  } catch (fault) {
    app.backups.error = fault;
  }
  app.backups.busy = false;
  await Promise.all([loadBackups(), loadLibrary()]);
}

function renderBackups() {
  const backups = app.backups;
  const list = backups?.list;
  emptyInto("backup", backups?.fault ? ["Can't read the backups", faultText(backups.fault)] : !list ? ["Reading the backups", ""]
    : !list.length ? ["No backups yet", "One is taken each time LivePresenter starts."] : null);
  $("#backupDone").hidden = !backups?.done;
  $("#backupDoneText").textContent = backups?.done?.text ?? "";
  $("#backupUndo").disabled = !!backups?.busy;
  const error = backups?.error;
  $("#backupErr").hidden = !error;
  $("#backupErr").textContent = !error ? "" : error.code === "sync_on"
    ? "This library is shared through Cloud sync, so a restore would reach every Mac sharing it. Leave Cloud sync first." : faultText(error);
  $("#backupList").hidden = $("#backupListHead").hidden = !list?.length;
  $("#backupList").replaceChildren(...(list ?? []).map((backup) => {
    const row = el("div", {}, el("span", { className: "k grow" }, backupTime(backup)), el("span", { className: "v" }, BACKUP_REASONS[backup.reason] ?? backup.reason));
    row.dataset.backup = backup.id;
    if (backups.asking === backup.id) {
      row.append(el("button", { className: "btn sm danger", type: "button", disabled: !!backups.busy, textContent: "Replace the library with this", onclick: () => backupRestore(backup.id, false) }),
        el("button", { className: "btn sm", type: "button", textContent: "Keep", onclick: () => { backups.asking = null; renderBackups(); } }));
    } else {
      row.append(el("button", { className: "btn sm", type: "button", disabled: !!backups.busy, textContent: "Restore", onclick: () => { backups.asking = backup.id; renderBackups(); } }));
    }
    return row;
  }));
}

async function loadPco() {
  try {
    const status = await invoke("planning_center");
    app.pco = { ...app.pco, status, fault: null, plans: status.state === "on" ? app.pco?.plans : null };
    renderPco();
    if (status.state === "on") {
      const { plans, missing } = await invoke("planning_center_plans");
      Object.assign(app.pco, { plans, missing: missing ?? [] });
    }
  } catch (fault) {
    app.pco = { ...app.pco, fault };
  }
  renderPco();
}

async function pcoDo(work) {
  if (app.pco?.busy) return;
  app.pco = { ...app.pco, busy: true, error: null, done: null };
  renderPco();
  try {
    const got = await work();
    Object.assign(app.pco, got);
  } catch (fault) {
    app.pco.error = fault;
  }
  app.pco.busy = false;
  renderPco();
}

async function pcoConnect(event) {
  event.preventDefault();
  const appId = $("#pcoAppId").value;
  const secret = $("#pcoSecret").value;
  const blank = [$("#pcoAppId"), $("#pcoSecret")].find((input) => !input.value.trim());
  if (blank) {
    app.pco = { ...app.pco, error: "Paste the application ID and the secret from Planning Center first.", done: null };
    renderPco();
    blank.focus();
    return;
  }
  await pcoDo(async () => {
    const status = await invoke("planning_center_connect", { appId, secret });
    $("#pcoAppId").value = "";
    $("#pcoSecret").value = "";
    return { status, plans: null };
  });
  if (app.pco.status?.state === "on") loadPco();
}

function pcoLiveTurn() {
  const advance = $("#pcoLive").checked;
  pcoDo(async () => ({ status: await invoke("planning_center_live", { advance }) }));
}

function pcoDisconnect() {
  pcoDo(async () => ({ status: await invoke("planning_center_disconnect"), plans: null, asking: false }));
}

// What fills each of a pulled playlist's placeholders, asked of the engine and shown on one sheet, so the operator
// fills them all with one press rather than one by one.
const FILL_BY = { ccli: "same CCLI number", title: "same title", name: "closest name", passage: "Bible passage", attachment: "file attached in Planning Center" };

async function openFillAll(playlist) {
  if (locked() || app.link !== "up") return;
  app.fillAll = { playlist, answer: null, busy: true, fault: null };
  $("#fillAllLyrics").checked = false;
  renderFillAll();
  if (!$("#sheetFillAll").open) $("#sheetFillAll").showModal();
  try {
    app.fillAll.answer = await invoke("planning_center_fill", { fill: { playlist } });
  } catch (fault) {
    app.fillAll.fault = fault;
  }
  app.fillAll.busy = false;
  renderFillAll();
}

// The placeholders sorted three ways: filled from the library, made from the plan's lyrics when asked, and those
// left for the operator.
function fillAllCounts(answer, lyrics) {
  const rows = answer?.placeholders ?? [];
  const fromLyrics = rows.filter((row) => row.by === "lyrics").length;
  const found = rows.filter((row) => row.by && row.by !== "lyrics").length + (lyrics ? fromLyrics : 0);
  return { found, fromLyrics, need: rows.length - found };
}

function renderFillAll() {
  const fill = app.fillAll;
  if (!fill) return;
  const lyrics = $("#fillAllLyrics").checked;
  const { found, fromLyrics, need } = fillAllCounts(fill.answer, lyrics);
  put($("#fillAllSaid"), fill.busy ? "Looking in the library…" : !fill.answer ? ""
    : `${found} matched, ${need} need${need === 1 ? "s" : ""} you`);
  $("#fillAllList").replaceChildren(...(fill.answer?.placeholders ?? []).map((row) => {
    const said = row.by === "lyrics" ? (lyrics ? "A new song from the plan's lyrics" : "Not in the library. The plan has its lyrics.")
      : row.by ? `${row.with} · ${FILL_BY[row.by]}` : "Nothing in the library is close enough. Fill it from the playlist.";
    const line = el("div", {}, el("span", { className: "grow" }, el("span", { className: "k" }, row.title), el("br"), el("span", { className: "v" }, said)));
    line.dataset.state = row.by === "lyrics" ? (lyrics ? "matched" : "lyrics") : row.by ? "matched" : "needs";
    return line;
  }));
  $("#fillAllLyricsRow").hidden = !fromLyrics;
  put($("#fillAllLyricsSaid"), `Make ${fromLyrics === 1 ? "the song" : "each song"} the library hasn't got from the plan's lyrics`);
  $("#fillAllGo").textContent = found ? `Fill ${found}` : "Fill";
  $("#fillAllGo").disabled = fill.busy || !found || app.link !== "up";
  sheetError($("#fillAllErr"), fill.fault ?? fill.answer?.problem);
}

async function fillAllGo() {
  const fill = app.fillAll;
  if (!fill || fill.busy || locked()) return;
  const lyrics = $("#fillAllLyrics").checked;
  fill.busy = true;
  fill.fault = null;
  renderFillAll();
  try {
    const filled = await invoke("planning_center_fill", { fill: { playlist: fill.playlist, apply: true, lyrics } });
    storePlaylist(filled.playlist);
    // A file attached in Planning Center is still downloading when the answer comes back.
    const coming = filled.placeholders.filter((row) => !row.filled && row.by === "attachment").length;
    const done = filled.placeholders.filter((row) => row.filled).length + coming;
    const left = filled.placeholders.length - done;
    $("#sheetFillAll").close();
    toast(`Filled ${done} of ${filled.placeholders.length}`
      + (coming ? ` (${coming} file${coming === 1 ? " is" : "s are"} still coming from Planning Center)` : "")
      + (left ? `. ${left} still to fill from the playlist.` : ".")
      + (filled.problem ? ` ${filled.problem}` : ""));
    renderPco();
  } catch (fault) {
    fill.fault = fault;
  }
  fill.busy = false;
  renderFillAll();
}

function pcoImport(plan) {
  pcoDo(async () => {
    const imported = await invoke("planning_center_import", { import: { service_type: plan.service_type, plan: plan.plan } });
    storePlaylist(imported.playlist);
    const missing = imported.placeholders.length;
    const songs = imported.matched.length;
    const text = `${imported.replaced ? "Updated" : "Made"} the playlist ${imported.playlist.name} with ${songs} song${songs === 1 ? "" : "s"} from the library`
      + (missing ? `; ${missing} item${missing === 1 ? " isn't" : "s aren't"} in the library yet.` : ".");
    return { done: text, pulled: imported.playlist.id };
  }).then(() => {
    const pulled = named("playlists", app.pco?.pulled);
    if (!app.pco?.error && pulled?.items.some((cue) => cue.kind === "placeholder")) openFillAll(pulled.id);
  });
}

function pcoOpen() {
  showPlaylist(app.pco?.pulled);
}

// Opens a playlist on its shelf, its folder unfolded, with its first item picked.
function showPlaylist(id) {
  const playlist = named("playlists", id);
  if (!playlist) return;
  setMode("run");
  app.shelf = "playlists";
  app.plShut.delete(playlist.id);
  if (playlist.folder) app.folded.delete(playlist.folder);
  app.drawn.shelf = null;
  const at = playlist.items.findIndex((cue) => cue.kind !== "header");
  if (at >= 0) pickCue(playlist.items[at], { playlist: playlist.id, at });
  else renderShelf();
}

function renderPco() {
  const pco = app.pco;
  const status = pco?.status;
  const on = status?.state === "on";
  emptyInto("pco", pco?.fault ? ["Can't reach Planning Center", faultText(pco.fault)] : !status ? ["Reading Planning Center", ""]
    : on && pco.plans?.length === 0 && !pco.missing?.length ? ["No plans coming up", "Planning Center has no future plans in any service type."] : null);
  $("#pcoOn").hidden = !on;
  $("#pcoOrg").textContent = on ? status.organization : "";
  $("#pcoLive").checked = on && status.advance_live;
  $("#pcoLive").disabled = !!pco?.busy;
  put($("#pcoLiveNote"), !on ? "" : status.live_problem ? `Didn't move last time: ${status.live_problem}`
    : status.advance_live ? "Taking an item of a pulled plan live moves Services LIVE to it. Nobody else's control is taken." : "Off: Services LIVE stays where its own operator puts it.");
  $("#pcoAsk").hidden = !pco?.asking;
  $("#pcoDisconnect").hidden = !!pco?.asking;
  $("#pcoAskYes").disabled = !!pco?.busy;
  $("#pcoForm").hidden = !status || on;
  $("#pcoConnect").disabled = !!pco?.busy;
  if (app.pcoFocus && status) {
    app.pcoFocus = false;
    if (!on) $("#pcoAppId").focus();
  }
  const error = pco?.error;
  $("#pcoErr").hidden = !error;
  $("#pcoErr").textContent = error ? faultText(error) : "";
  $("#pcoDone").hidden = !pco?.done;
  $("#pcoPulled").hidden = !pco?.done;
  $("#pcoOpen").hidden = !named("playlists", pco?.pulled);
  $("#pcoFill").hidden = !named("playlists", pco?.pulled)?.items.some((cue) => cue.kind === "placeholder");
  $("#pcoDone").textContent = pco?.done ?? "";
  const plans = on ? pco.plans : null;
  const missing = plans && pco.missing?.length ? pco.missing : null;
  $("#pcoMissing").hidden = !missing;
  $("#pcoMissing").textContent = missing ? `Planning Center didn't list the plans of ${missing.join(", ")}. Open this page again to ask once more.` : "";
  $("#pcoPlans").hidden = !plans?.length;
  $("#pcoPlans").replaceChildren(...(plans ?? []).map((plan) => {
    const row = el("div", {}, el("span", { className: "k grow" }, plan.name), el("span", { className: "v" }, plan.service_type_name),
      el("button", { className: "btn sm", type: "button", disabled: !!pco.busy, textContent: "Pull into a playlist", onclick: () => pcoImport(plan) }));
    row.dataset.plan = plan.plan;
    return row;
  }));
}

// The first day of this quarter on this Mac's clock, as the engine writes days.
function quarterStart(now = new Date()) {
  const month = Math.floor(now.getMonth() / 3) * 3 + 1;
  return `${now.getFullYear()}-${String(month).padStart(2, "0")}-01`;
}

function renderLicence() {
  if (document.activeElement !== $("#ccliLicence")) $("#ccliLicence").value = app.settings?.ccli_licence ?? "";
}

// Keeps the rest of the settings as they are, and an empty box takes the licence number away.
async function saveLicence() {
  const typed = $("#ccliLicence").value.trim();
  const number = Number(typed);
  sheetError($("#licenceErr"), null);
  $("#licenceNote").textContent = "";
  if (typed && !(/^[0-9]{1,8}$/.test(typed) && number >= 1)) {
    sheetError($("#licenceErr"), { detail: "A CCLI licence number is 1 to 99999999" });
    return;
  }
  try {
    await saveSettings({ ccli_licence: typed ? number : null });
    $("#licenceNote").textContent = "Saved";
  } catch (fault) {
    sheetError($("#licenceErr"), fault);
  }
  renderLicence();
}

async function loadUsage() {
  try {
    app.usage = await invoke("usage", { from: quarterStart() });
  } catch (fault) {
    app.usage = { fault };
  }
  renderUsage();
}

// Each song shown live this quarter, with its CCLI number and the days it was shown.
function renderUsage() {
  const from = quarterStart();
  const songs = app.usage?.songs ?? [];
  if (!$("#ccliFrom").value) $("#ccliFrom").value = from;
  if (!$("#ccliTo").value) $("#ccliTo").value = localDay();
  $("#ccliExport").disabled = !app.usage?.logged;
  $("#ccliCount").textContent = !app.usage ? "Reading the log" : app.usage.fault ? "Unknown"
    : `${songs.length} song${songs.length === 1 ? "" : "s"} shown since ${from}`;
  emptyInto("usage", !app.usage ? null : app.usage.fault ? ["Can't read the usage log", faultText(app.usage.fault)]
    : !songs.length ? ["No songs shown this quarter", "A song is logged here the first time each day it goes live."] : null);
  $("#usageList").hidden = !songs.length;
  $("#usageList").replaceChildren(...songs.map((song) =>
    el("div", {}, el("span", { className: "k grow" }, song.title),
      el("span", { className: "v small" }, [song.ccli ? `CCLI ${song.ccli}` : "No CCLI number", `${song.days} day${song.days === 1 ? "" : "s"}`].join(" · ")))));
}

function localDay(now = new Date()) {
  return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-${String(now.getDate()).padStart(2, "0")}`;
}

// A loop drives the app headless, so the debug-only drive harness may stand in for the save dialog.
function saveReport(report, name, text) {
  return (window.__drive?.saveReport ?? ((kind, file, words) => invoke("save_report", { report: kind, name: file, text: words })))(report, name, text);
}

async function exportUsage() {
  const from = $("#ccliFrom").value;
  const to = $("#ccliTo").value;
  $("#exportNote").textContent = "";
  try {
    const csv = await invoke("usage_report", { from, to });
    if (await saveReport("ccli", `ccli-report-${from}-to-${to}.csv`, csv)) $("#exportNote").textContent = "Saved";
  } catch (fault) {
    $("#exportNote").textContent = faultText(fault);
  }
}

// A request in flight answers for itself, so a refresh landing meanwhile is dropped rather than
// writing an older state over what that request brings back.
async function loadSync() {
  if (!app.places) loadPlaces();
  if (app.sync?.busy) return;
  const asked = app.syncAsked;
  let read;
  try {
    read = { status: await invoke("sync_status"), fault: null, error: null };
  } catch (fault) {
    read = { fault };
  }
  if (app.sync?.busy || app.syncAsked !== asked) return;
  const sync = { ...app.sync, ...read };
  if (JSON.stringify(sync) === JSON.stringify(app.sync)) return;
  const waits = () => JSON.stringify(sharedMedia().map((item) => [item.id, item.problem]));
  const before = waits();
  app.sync = sync;
  renderSync();
  if (waits() === before) return;
  // The library can be as it was while what an item waits for has changed, so its marks are drawn here.
  app.loaded += 1;
  renderShelf();
  renderPick();
  // A file that has all arrived is in the library now, so the library is read again for it.
  loadLibrary();
}

// One sync request at a time; a fault shows under the pane and leaves what's shown as it was.
async function syncDo(work) {
  if (app.sync?.busy) return;
  app.syncAsked = (app.syncAsked ?? 0) + 1;
  app.sync = { ...app.sync, busy: true, error: null, leaving: false };
  renderSync();
  try {
    const done = await work();
    Object.assign(app.sync, done);
  } catch (fault) {
    app.sync.error = fault;
  }
  app.sync.busy = false;
  renderSync();
}

function syncStart(event) {
  event.preventDefault();
  const folder = $("#startFolder").value.trim();
  if (!folder) return;
  syncDo(async () => {
    const created = await invoke("sync_create", { create: { folder } });
    $("#startFolder").value = "";
    return { status: created.status, code: created.code, pass: null };
  });
}

function syncJoin(event) {
  event.preventDefault();
  const folder = $("#joinFolder").value.trim();
  const code = $("#joinCode").value.trim();
  if (!folder || !code) return;
  syncDo(async () => {
    const status = await invoke("sync_join", { join: { folder, code } });
    $("#joinFolder").value = "";
    $("#joinCode").value = "";
    return { status, pass: null };
  });
}

// The synced folders this Mac has, each offered as one click, iCloud Drive first.
async function loadPlaces() {
  app.places = [];
  try {
    app.places = await invoke("sync_places");
  } catch {
    // Without them the pane still offers the folder picker and a typed path.
  }
  for (const field of ["startFolder", "joinFolder"]) {
    const bar = $(`#${field === "startFolder" ? "startPlaces" : "joinPlaces"}`);
    bar.querySelectorAll("[data-place]").forEach((button) => button.remove());
    const buttons = app.places.map((place, i) => el("button", {
      type: "button",
      className: "btn sm",
      textContent: `Use ${place.service}`,
      title: place.folder,
      "data-place": "",
      onclick: () => { $(`#${field}`).value = place.folder; },
    }));
    bar.prepend(...buttons);
  }
}

// The service a folder belongs to, or the folder itself when it's none this Mac has.
function placeName(folder) {
  const place = (app.places ?? []).find((p) => folder === p.folder || folder.startsWith(`${p.folder}/`));
  return place ? `Through ${place.service}` : `Through ${marksShown(folder)}`;
}

async function pickFolder(field) {
  try {
    // A loop drives the app headless, so the debug-only drive harness may stand in for the picker.
    const folder = await (window.__drive?.pickFolder ?? (() => invoke("pick_folder")))();
    if (folder) $(`#${field}`).value = folder;
  } catch (fault) {
    app.sync.error = fault;
    renderSync();
  }
}

function syncShowCode() {
  syncDo(async () => ({ code: (await invoke("sync_code")).code }));
}

// A slow folder can hold a pass for minutes, so it takes only its own button and the pane stays live.
async function syncNow() {
  if (app.sync?.passing) return;
  app.sync = { ...app.sync, passing: true, error: null };
  renderSync();
  let done;
  try {
    done = { pass: await invoke("sync_now") };
  } catch (fault) {
    done = { error: fault };
  }
  app.sync = { ...app.sync, ...done, passing: false };
  renderSync();
  if (done.pass) loadSync();
}

function syncLeave() {
  syncDo(async () => ({ status: await invoke("sync_leave"), code: null, pass: null }));
}

// Direction and invisible marks in a name could make it read as another, so they show as escapes.
function marksShown(text) {
  return text.replace(/[\u200B-\u200F\u202A-\u202E\u2066-\u2069]/g, (mark) => `\\u{${mark.codePointAt(0).toString(16).toUpperCase()}}`);
}

async function loadRemotes() {
  try {
    const got = await invoke("remotes");
    app.remote = { ...app.remote, ...got, fault: null, error: null };
  } catch (fault) {
    app.remote = { ...app.remote, address: null, tokens: [], fault };
  }
  renderRemotes();
}

// One request at a time; a fault shows under the pane and leaves the list as it was.
async function remoteDo(work) {
  if (app.remote?.busy) return;
  app.remote = { ...app.remote, busy: true, error: null };
  renderRemotes();
  try {
    const got = await work();
    Object.assign(app.remote, got);
  } catch (fault) {
    app.remote.error = fault;
  }
  app.remote.busy = false;
  renderRemotes();
}

function remoteAdd(event) {
  event.preventDefault();
  const name = $("#remoteName").value;
  const control = $("#remoteControl").value === "control";
  remoteDo(async () => {
    const minted = await invoke("remote_add", { name, control });
    $("#remoteName").value = "";
    return { minted, revoking: null, tokens: [...(app.remote.tokens ?? []).filter((t) => t.id !== minted.info.id), minted.info] };
  });
}

function networkTurn() {
  const on = $("#netOn").checked;
  remoteDo(async () => ({ network: await invoke(on ? "network_on" : "network_off") }));
}

function tcpTurn() {
  const on = $("#tcpOn").checked;
  remoteDo(async () => ({ tcp: await invoke(on ? "tcp_on" : "tcp_off") }));
}

function remoteRevoke(id) {
  remoteDo(async () => ({ tokens: (await invoke("remote_revoke", { id })).tokens, revoking: null }));
}

// One request at a time, and its fault shows under the phone remote's own form.
async function phoneDo(work) {
  if (app.remote?.phoneBusy) return;
  app.remote = { ...app.remote, phoneBusy: true, phoneError: null };
  renderRemotes();
  try {
    const phone = await work();
    app.remote.phone = phone;
  } catch (fault) {
    app.remote.phoneError = fault;
  }
  app.remote.phoneBusy = false;
  renderRemotes();
}

function phoneOn(event) {
  event.preventDefault();
  const port = Number($("#phonePort").value) || null;
  phoneDo(() => invoke("phone_on", { port }));
}

// The PIN shows until a phone pairs with it, it runs out or wrong tries stop it; the pane asks
// the engine which every two seconds, and counts down in between.
function phonePair(event) {
  event.preventDefault();
  const label = $("#pairLabel").value.trim() || null;
  const control = $("#pairRole").value === "control";
  phoneDo(async () => {
    const pin = await invoke("phone_pair", { label, control });
    const remote = app.remote;
    remote.pin = { ...pin, until: Date.now() + pin.expires_in_s * 1000, had: (remote.phone?.phones ?? []).map((p) => p.id) };
    remote.pairNote = null;
    $("#pairLabel").value = "";
    clearInterval(remote.pinTick);
    let ticks = 0;
    remote.pinTick = setInterval(() => phoneTick(++ticks % 2 === 0), 1000);
    return invoke("phone_status");
  });
}

async function phoneTick(ask) {
  const remote = app.remote;
  const pin = remote?.pin;
  if (!pin) return clearInterval(remote?.pinTick);
  if (ask) {
    try {
      remote.phone = await invoke("phone_status");
    } catch (fault) {
      remote.phoneError = fault;
    }
  }
  const phones = remote.phone?.phones ?? [];
  const paired = phones.find((p) => !pin.had.includes(p.id));
  const waiting = remote.phone?.state === "on" && !!remote.phone.pairing && Date.now() < pin.until;
  if (paired || !waiting) {
    remote.pin = null;
    clearInterval(remote.pinTick);
    remote.pairNote = paired ? `Paired ${paired.label}.` : remote.phone?.state !== "on" ? null
      : Date.now() >= pin.until ? "The PIN ran out before a phone used it. Pair again for a new one." : "The PIN stopped working after wrong tries. Pair again for a new one.";
  }
  renderPhone();
}

const PHONE_ROLES = { control: "Runs the screens", view: "Only watches" };

function seenText(s) {
  if (s == null) return "not seen since the engine started";
  if (s < 60) return "seen just now";
  if (s < 3600) return `seen ${Math.round(s / 60)} min ago`;
  return `seen ${Math.round(s / 3600)} h ago`;
}

function renderPhone() {
  const remote = app.remote;
  const phone = remote?.address ? remote.phone : null;
  const on = phone?.state === "on";
  const phones = on ? phone.phones : [];
  $("#phoneForm").hidden = !phone;
  $("#phoneState").textContent = !on ? "Off" : `On, ${phones.length === 1 ? "1 phone" : `${phones.length} phones`} paired`;
  $("#phoneOff").hidden = $("#phoneAt").hidden = !on;
  $("#phoneOnRow").hidden = on;
  $("#phoneAddress").textContent = on ? phone.address : "";
  $("#phoneOn").disabled = $("#phoneOff").disabled = $("#pairBtn").disabled = !!remote?.phoneBusy;
  $("#pairForm").hidden = !on;
  const pin = on ? remote.pin : null;
  $("#pairPinRow").hidden = !pin;
  $("#pairFor").textContent = pin ? `Type this on ${pin.label}` : "";
  $("#pairPin").textContent = pin?.pin ?? "";
  const left = pin ? Math.max(0, Math.ceil((pin.until - Date.now()) / 1000)) : 0;
  $("#pairLeft").textContent = pin ? `${Math.floor(left / 60)}:${String(left % 60).padStart(2, "0")} left` : "";
  $("#pairNoteRow").hidden = !on || !remote.pairNote;
  $("#pairNote").textContent = remote?.pairNote ?? "";
  $("#phoneList").hidden = !on || !phones.length;
  $("#phoneList").replaceChildren(...phones.map((p) => {
    const row = el("div", {}, el("span", { className: "k grow" }, p.label), el("span", { className: "v" }, `${PHONE_ROLES[p.role] ?? p.role}, ${seenText(p.seen_s_ago)}`),
      el("button", { className: "btn sm", type: "button", disabled: !!remote.phoneBusy, textContent: "Unpair", onclick: () => phoneDo(() => invoke("phone_revoke", { id: p.id })) }));
    row.dataset.phone = p.id;
    return row;
  }));
  sheetError($("#phoneErr"), remote?.phoneError ?? null);
}

// A new key shows only while someone is looking at it.
function hideKey() {
  if (!app.remote?.minted) return;
  app.remote.minted = null;
  renderRemotes();
}

const GRANTS = { human: "A person", device: "A remote", agent: "An AI agent" };

function grantText(grant) {
  const scopes = grant.scopes ?? [];
  const does = scopes.includes("live:control") ? "runs the screens" : scopes.includes("live:view") ? "only watches" : scopes.join(", ") || "can do nothing";
  return `${GRANTS[grant.kind] ?? grant.kind} that ${does}`;
}

function renderRemotes() {
  renderPhone();
  const remote = app.remote;
  const loaded = !!remote?.address && !remote.fault;
  emptyInto("remote", remote?.fault ? ["Can't read the remotes", faultText(remote.fault)] : !loaded ? ["Reading the remotes", ""] : null);
  $("#remoteFacts").hidden = !loaded;
  $("#remoteAddress").textContent = remote?.address ?? "";
  const network = remote?.network?.state === "on" ? remote.network : null;
  $("#netOn").checked = !!network;
  $("#netOn").disabled = !!remote?.busy;
  $("#netNote").textContent = network
    ? "Type this host and port into Companion. When Companion runs on this Mac, 127.0.0.1 works as the host too."
    : "Only apps on this Mac can reach LivePresenter. Turn this on for Companion, even when it runs on this Mac.";
  $("#netHostRow").hidden = $("#netPortRow").hidden = !network;
  $("#netHost").textContent = network ? new URL(network.address).hostname : "";
  $("#netPort").textContent = network ? String(network.port) : "";
  const tcp = remote?.tcp?.state === "on" ? remote.tcp : null;
  $("#tcpOn").checked = !!tcp;
  $("#tcpOn").disabled = !!remote?.busy;
  $("#tcpNote").textContent = tcp
    ? "A script on this Mac sends one JSON line per request, with the same key as the HTTP API."
    : "Off until you turn it on. It listens on this Mac only, and uses the same keys as the HTTP API.";
  $("#tcpPortRow").hidden = !tcp;
  $("#tcpPort").textContent = tcp ? String(tcp.port) : "";
  $("#remoteNew").hidden = !remote?.minted;
  $("#remoteNewName").textContent = remote?.minted ? `Key for ${remote.minted.info.name}` : "";
  $("#remoteKey").textContent = remote?.minted?.token ?? "";
  $("#remoteForm").hidden = !loaded;
  $("#remoteAdd").disabled = !!remote?.busy;
  sheetError($("#remoteErr"), remote?.error ?? null);
  const tokens = remote?.tokens ?? [];
  $("#remoteList").hidden = !loaded;
  $("#remoteList").replaceChildren(...(!tokens.length ? [el("div", {}, el("span", { className: "v grow" }, "No remote has a key yet."))] : tokens.map((token) => {
    const row = el("div", {}, el("span", { className: "k grow" }, token.name), el("span", { className: "v" }, grantText(token.grant)));
    row.dataset.token = token.id;
    if (remote.revoking === token.id) {
      row.append(el("button", { className: "btn sm danger", type: "button", disabled: !!remote.busy, textContent: "Take the key back", onclick: () => remoteRevoke(token.id) }),
        el("button", { className: "btn sm", type: "button", textContent: "Keep", onclick: () => { remote.revoking = null; renderRemotes(); } }));
    } else {
      row.append(el("button", { className: "btn sm", type: "button", disabled: !!remote.busy, textContent: "Revoke", onclick: () => { remote.revoking = token.id; renderRemotes(); } }));
    }
    return row;
  })));
}

async function loadCalendar() {
  try {
    const calendar = await invoke("calendar");
    app.calendar = calendar;
    $("#calendarNote").textContent = calendar.missed || $("#calendarNote").textContent;
    $("#calendarList").replaceChildren(...(calendar.events.length ? calendar.events.map((event) => {
      const when = event.when.kind === "weekly" ? `${event.when.weekday} ${event.when.time}` : event.when.at;
      const last = event.last ? `${event.last.kind} ${event.last.at}` : "waiting";
      return el("div", {}, el("span", { className: "k grow" }, event.name), el("span", { className: "v" }, `${when} · ${last}`));
    }) : [el("div", {}, el("span", { className: "v grow" }, "No events yet."))]));
    sheetError($("#calendarErr"), null);
  } catch (fault) {
    sheetError($("#calendarErr"), fault);
  }
}

async function calendarAdd(event) {
  event.preventDefault();
  const name = $("#calendarName").value.trim();
  const id = name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || "event";
  const when = $("#calendarWhen").value === "weekly"
    ? { kind: "weekly", weekday: $("#calendarDay").value, time: $("#calendarTime").value }
    : { kind: "once", at: $("#calendarAt").value };
  const action = $("#calendarDo").value === "playlist"
    ? { kind: "start_playlist", playlist: $("#calendarTarget").value.trim() }
    : { kind: "run_macro", macro: $("#calendarTarget").value.trim() };
  const events = [...(app.calendar?.events ?? []), { id, name, when, action }];
  try {
    app.calendar = await invoke("calendar_set", { calendar: { events } });
    $("#calendarName").value = $("#calendarTarget").value = "";
    await loadCalendar();
  } catch (fault) {
    sheetError($("#calendarErr"), fault);
  }
}

async function loadMidi() {
  try {
    const [status, list] = await Promise.all([invoke("midi"), invoke("macros")]);
    app.midi = { ...app.midi, status, macros: list.macros, fault: null };
  } catch (fault) {
    app.midi = { ...app.midi, fault };
  }
  renderMidiMacros();
  renderMidi();
}

// Read again while the pane is open, so a pad pressed now shows as heard.
async function loadMidiStatus() {
  if (!app.midi || app.midi.busy) return;
  if (!app.midi.status) return loadMidi();
  try {
    app.midi = { ...app.midi, status: await invoke("midi"), fault: null };
  } catch (fault) {
    app.midi = { ...app.midi, fault };
  }
  renderMidi();
}

async function midiSave(triggers, map = app.midi.status.propresenter_map ?? null) {
  if (app.midi?.busy) return;
  Object.assign(app.midi, { busy: true, error: null });
  renderMidi();
  const kept = triggers === app.midi.status.triggers;
  try {
    app.midi.status = await invoke("midi_set", { triggers: { triggers, propresenter_map: map, output: app.midi.status.output ?? undefined } });
    if (!kept) $("#midiNumber").value = $("#midiChannel").value = "";
  } catch (fault) {
    app.midi.error = fault;
  }
  app.midi.busy = false;
  renderMidi();
}

function midiAdd(event) {
  event.preventDefault();
  const on = { kind: $("#midiKind").value, number: Number($("#midiNumber").value) };
  if ($("#midiChannel").value !== "") on.channel = Number($("#midiChannel").value);
  midiSave([...app.midi.status.triggers, { on, macro: $("#midiMacro").value }]);
}

function midiLearn() {
  const heard = app.midi?.status?.heard;
  if (!heard) return;
  $("#midiKind").value = heard.kind;
  $("#midiNumber").value = heard.number;
  $("#midiChannel").value = heard.channel;
}

// ProPresenter's names for its MIDI Map's actions.
const PRO_ACTIONS = {
  clear_all: "Clear All", clear_slide: "Clear Slide", clear_background: "Clear Background", clear_props: "Clear Props",
  clear_audio: "Clear Audio", bail_to_logo: "Logo", video_to_start: "Video to Start", video_play_pause: "Play/Pause",
  video_play: "Play", video_pause: "Pause", next_item: "Next Item", previous_item: "Previous Item", next_slide: "Next Slide",
  previous_slide: "Previous Slide", start_timeline: "Start Timeline", stop_timeline: "Stop Timeline",
  rewind_timeline: "Rewind Timeline", select_playlist: "Select Playlist", select_item: "Select Item",
  trigger_slide: "Trigger Slide", select_media_playlist: "Select Media Playlist", trigger_media: "Trigger Media",
  select_audio_playlist: "Select Audio Playlist", trigger_audio: "Trigger Audio", trigger_prop: "Trigger Prop",
  start_clock: "Start Clock", stop_clock: "Stop Clock", reset_clock: "Reset Clock", clear_messages: "Clear Messages",
};

function bandCueWords(cue) {
  const pro = cue.propresenter;
  const what = `${PRO_ACTIONS[pro.action] ?? pro.action}${pro.number ? ` ${pro.number}` : ""} (note ${cue.number})`;
  if (pro.problem) return `${what}: ${pro.problem}`;
  return pro.section ? `${what} → ${sectionLabel(pro.section)}` : what;
}

function renderBand() {
  const status = app.midi?.status;
  $("#bandForm").hidden = !status;
  if (!status) return;
  const on = status.propresenter_map != null;
  const cue = status.cue;
  $("#bandState").textContent = !on ? "Off" : cue ? `Connected to ${cue.device}` : "Waiting for a cue";
  $("#bandToggle").textContent = on ? "Turn off" : "Turn on";
  $("#bandToggle").disabled = !!app.midi.busy;
  $("#bandCue").textContent = cue ? bandCueWords(cue) : "None yet";
}

function midiWords(on) {
  return `${on.kind === "note" ? "Note" : "Program change"} ${on.number}, ${on.channel ? `channel ${on.channel}` : "any channel"}`;
}

function renderMidi() {
  const midi = app.midi;
  const status = midi?.status;
  $("#midiForm").hidden = !status;
  sheetError($("#midiErr"), midi?.fault ?? midi?.error ?? null);
  renderBand();
  if (!status) return;
  const devices = status.devices;
  $("#midiDevices").textContent = !devices.length ? "No MIDI device on this Mac" : `Listening to ${devices.join(", ")}`;
  const outs = status.outputs ?? [];
  const pick = $("#midiOut");
  if (pick && document.activeElement !== pick) {
    pick.replaceChildren(el("option", { value: "" }, "No output"), ...outs.map((name) => el("option", { value: name }, name)));
    pick.value = status.output ?? "";
  }
  const heard = status.heard;
  $("#midiHeard").textContent = !heard ? "Press a pad or key to see what it sends." : `Last heard: ${midiWords(heard)} from ${heard.device}` + (heard.macro ? `, which ran ${heard.macro}` : "");
  $("#midiLearn").hidden = !heard;
  const names = new Map(midi.macros.map((m) => [m.id, m.name]));
  $("#midiList").replaceChildren(...(!status.triggers.length ? [el("span", { className: "v grow" }, "No MIDI trigger yet.")] : status.triggers.map((trigger, index) => {
    const row = el("div", {}, el("span", { className: "k grow" }, midiWords(trigger.on)), el("span", { className: "v" }, `Runs ${names.get(trigger.macro) ?? trigger.macro}`),
      el("button", { className: "btn sm", type: "button", disabled: !!midi.busy, textContent: "Remove", onclick: () => midiSave(status.triggers.filter((_, at) => at !== index)) }));
    row.dataset.trigger = index;
    return row;
  })));
  $("#midiAdd").disabled = !!midi.busy || !midi.macros.length;
}

async function loadFollow() {
  try {
    app.follow = await invoke("follow");
    app.followFault = null;
  } catch (fault) {
    app.followFault = fault;
  }
  renderFollow();
}

async function followDo(command, args) {
  if (app.followBusy) return false;
  Object.assign(app, { followBusy: true, followError: null });
  renderFollow();
  let done = true;
  try {
    app.follow = await invoke(command, args);
    app.followFault = null;
  } catch (fault) {
    app.followError = fault;
    done = false;
  }
  app.followBusy = false;
  renderFollow();
  return done;
}

async function followSet(event) {
  event.preventDefault();
  if (await followDo("follow_set", { main: { address: $("#followAddr").value.trim(), key: $("#followKey").value.trim() } })) $("#followKey").value = "";
}

function takeOver() {
  if (app.follow?.state === "following") followDo("follow_take_over");
}

function followAgo(ms) {
  const seconds = Math.floor(ms / 1000);
  return seconds < 1 ? "just now" : seconds < 120 ? `${seconds} s ago` : `${Math.floor(seconds / 60)} min ago`;
}

// While this Mac follows its main, the slide, words and live columns are inert: the engine
// refuses what they send, and a click that does nothing would read as a fault mid-service.
function renderFollow() {
  const status = app.follow;
  const state = status?.state ?? "off";
  const following = state === "following";
  const quiet = following && status.quiet;
  for (const node of [$("#cuePane"), $("#wordsPane"), ...$$(".livecol > :not(.livehead):not(#followBanner)")]) node.inert = following;
  const banner = $("#followBanner");
  banner.hidden = state === "off";
  banner.dataset.state = quiet ? "quiet" : state;
  $("#followDot").className = `dot${quiet ? " warn" : state === "took_over" ? " off" : ""}`;
  const heard = status?.heard_ago_ms;
  put($("#followText"), state === "took_over" ? `Running on its own after taking over from ${status.main}`
    : !quiet ? `Following ${status?.main ?? ""}, heard ${followAgo(heard ?? 0)}`
    : heard === undefined ? `${status.main} hasn't answered yet` : `${status.main} stopped answering ${followAgo(heard)}`);
  const more = app.followError ? faultText(app.followError) : quiet ? (status.problem ?? "Take over to run the screens from this Mac.") : following && status.waiting ? `Can't show ${status.waiting}` : "";
  put($("#followMore"), more);
  const act = $("#followAct");
  fill(act, String(following), () => (following ? ["Take over ", el("kbd", {}, "⇧⌘T")] : ["Follow again"]));
  act.className = `btn sm${quiet ? " primary" : ""}`;
  act.disabled = !!app.followBusy;
  emptyInto("follow", app.followFault ? ["Can't read whether this Mac is a backup", faultText(app.followFault)] : null);
  $("#followFacts").hidden = !status || state === "off";
  $("#followForm").hidden = !status || state !== "off";
  put($("#followState"), state === "took_over" ? `Took over from ${status.main}. Follow again from the banner in Run.` : following ? $("#followText").textContent : "");
  put($("#followAddress"), status?.address ?? "");
  $("#followGo").disabled = $("#followStop").disabled = !!app.followBusy;
  sheetError($("#followErr"), app.mode === "setup" ? app.followError ?? null : null);
}

// Only when the macros are read, so the second-by-second refresh never closes an open picker.
function renderMidiMacros() {
  const macros = app.midi?.macros ?? [];
  $("#midiMacro").replaceChildren(...(!macros.length ? [el("option", { value: "", textContent: "Make a macro first" })] : macros.map((m) => el("option", { value: m.id, textContent: m.name }))));
}

// One glance: when it last synced, how many Macs, and any edit two Macs made at once.
function renderCloudStatus(status) {
  $("#cloudStatus").hidden = !status;
  $("#cloudSteps").hidden = status?.state === "on";
  const apart = status?.left_out ?? [];
  const lacks = apart.filter((item) => !item.here);
  $("#cloudLeftOut").parentElement.hidden = !apart.length;
  $("#cloudLeftOut").textContent = `Not synced, so set up each on every Mac: ${leftOut(apart)}.${lacks.length ? ` This Mac lacks ${leftOut(lacks)}.` : ""}`;
  if (!status) return;
  const at = (time) => new Date(time).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  if (status.state !== "on") {
    $("#cloudDot").className = "dot off";
    $("#cloudWhen").textContent = "Off · this Mac keeps its library to itself";
    $("#cloudMacs").textContent = "";
    $("#cloudConflict").parentElement.hidden = $("#cloudFolder").parentElement.hidden = true;
    return;
  }
  const pass = status.last_pass;
  $("#cloudDot").className = !pass ? "dot off" : pass.problem || newerText(status) ? "dot warn" : "dot";
  $("#cloudWhen").textContent = !pass ? "On · first sync soon"
    : pass.problem ? `Stopped at ${at(pass.at)} · ${pass.problem}` : [`Last synced at ${at(pass.at)}`, newerText(status)].filter(Boolean).join(" · ");
  $("#cloudMacs").textContent = status.macs == null ? "" : status.macs === 1 ? "Only this Mac so far" : `${status.macs} Macs`;
  $("#cloudMacs").title = "Counts each Mac that has sent a change";
  const conflict = status.conflicts[0];
  const whose = conflict?.kept === status.device ? "this Mac's" : "another Mac's";
  $("#cloudConflict").textContent = !conflict ? "No conflicts"
    : `${status.conflicts.length === 1 ? "1 conflict" : `${status.conflicts.length} conflicts`} · kept ${whose} edit of ${conflict.title ?? `a ${conflict.kind}`}, changed on two Macs at once`;
  $("#cloudFolder").textContent = placeName(status.folder);
  $("#cloudConflict").parentElement.hidden = $("#cloudFolder").parentElement.hidden = false;
  renderArriving(status.media ?? []);
}

// The pictures and videos the shared playlists use that haven't all reached this Mac, each with how
// much is here. Only a change is drawn, so the second-by-second poll leaves the list alone.
function renderArriving(media) {
  const drawn = JSON.stringify(media);
  $("#cloudMediaRow").hidden = !media.length;
  if ($("#cloudMedia").dataset.drawn === drawn) return;
  $("#cloudMedia").dataset.drawn = drawn;
  const count = (n) => `${n} ${n === 1 ? "picture or video" : "pictures and videos"}`;
  const stuck = media.filter((item) => item.problem).length;
  const coming = media.length - stuck;
  $("#cloudMediaHead").textContent = `${[
    coming && `${count(coming)} still arriving · each goes live once it's here`,
    stuck && `${count(stuck)} couldn't be brought in, for the reason shown`,
  ].filter(Boolean).join(" · ")}, and the rest of the playlist goes live now`;
  $("#cloudMedia").replaceChildren(...media.map((item) => {
    const share = item.bytes ? Math.floor((item.have * 100) / item.bytes) : 0;
    const name = el("span", { className: "t", title: item.name ?? item.id }, item.name ?? item.id);
    if (item.problem) return el("li", {}, name, el("span", { className: "why" }, item.problem));
    return el("li", {}, name,
      el("div", { className: "rail", role: "progressbar", "aria-label": `${item.name ?? item.id} arriving`, "aria-valuemin": "0", "aria-valuemax": "100", "aria-valuenow": String(share) }, el("div", { className: "fill", style: { width: `${share}%` } })),
      el("span", { className: "small" }, item.bytes == null ? "Not sent yet" : `${share}% · ${megabytes(item.have)} of ${megabytes(item.bytes)}`));
  }));
}

function renderSync() {
  const sync = app.sync;
  const status = sync?.status;
  emptyInto("cloud", sync?.fault ? ["Can't read sync", faultText(sync.fault)] : !status ? ["Reading sync", ""] : null);
  const on = status?.state === "on";
  $("#cloudCode").hidden = !sync?.code;
  $("#syncCode").textContent = sync?.code ?? "";
  $("#cloudOn").hidden = !on;
  $("#leaveAsk").hidden = !sync?.leaving;
  $("#syncPass").textContent = !sync?.pass ? "Syncs on its own while the engine runs."
    : `Sent ${sync.pass.pushed}, took in ${sync.pass.applied}` + (sync.pass.refused ? `, skipped ${sync.pass.refused} it couldn't use` : "") + ".";
  $("#startForm").hidden = $("#joinForm").hidden = !status || on;
  for (const button of ["#syncStart", "#syncJoin", "#syncShowCode", "#syncNow", "#syncLeave", "#leaveYes"]) $(button).disabled = !!sync?.busy;
  if (sync?.passing) $("#syncNow").disabled = true;
  sheetError($("#cloudErr"), sync?.error ?? null);
  renderSyncFoot();
  renderCloudStatus(status);
}

const LAYER_NAMES = { slide: "Slides", media: "Media", message: "Messages", props: "Props", lower_third: "Lower thirds" };
const EVERY_LAYER = { slide: true, media: true, message: true, props: true, lower_third: true };
const NO_LAYER = { slide: false, media: false, message: false, props: false, lower_third: false };
const WORDS_LAYERS = { ...NO_LAYER, slide: true, message: true, lower_third: true };
// The four built-in looks: which layers the audience and stream screens each show. The stage keeps its own view.
// The engine holds the same four; a church's own follow them, from looks.js.
const LOOKS = [
  { id: "everything", name: "Everything", what: "Every layer on the audience and stream screens", audience: EVERY_LAYER, stream: EVERY_LAYER },
  { id: "words", name: "Words only", what: "Slides, messages and lower thirds on both screens, without pictures, video or props", audience: WORDS_LAYERS, stream: WORDS_LAYERS },
  { id: "room", name: "Room only", what: "Every layer in the room; the stream shows nothing", audience: EVERY_LAYER, stream: NO_LAYER },
  { id: "stream", name: "Stream only", what: "Every layer on the stream; the room's audience screen shows nothing", audience: NO_LAYER, stream: EVERY_LAYER },
];
const PATTERNS = { grid: "Grid", bars: "Bars", white: "White" };
const LANGUAGES = { both: "Both languages", first: "First language only", second: "Second language only" };
const STAGE_SHOWS = { slides: "Slides, next slide, timer and clock", chords: "Slides with chords, next slide, timer and clock", notes: "The stage note, timer and clock", audience: "The same as the audience screen", blank: "Nothing" };

// A test pattern takes one screen's picture over, for lining up a projector, until it is turned off.
async function showPattern(screen, pattern) {
  showError(null);
  try {
    took(await invoke("screen_pattern", { screen, pattern }));
  } catch (fault) {
    showError(faultText(fault));
  }
  renderSetup();
}

// Identify puts each output's name on it, so the booth can tell which projector, card and sender
// is which; the note lists them until the names come off.
let identifyTimer;
async function identifyScreens() {
  showError(null);
  try {
    const { until, outputs } = await invoke("screens_identify");
    $("#identifyNote").textContent = `Showing its name on each output: ${outputs.join(", ")}`;
    $("#identifyNote").hidden = false;
    clearTimeout(identifyTimer);
    identifyTimer = setTimeout(() => { $("#identifyNote").hidden = true; }, Math.max(0, until - Date.now()));
  } catch (fault) {
    showError(faultText(fault));
  }
}

// The stream's words in their own theme, such as a lower third while the room's fill the screen.
async function setStreamTheme(theme) {
  try {
    await saveSettings({ stream_theme: theme || null });
  } catch (fault) {
    toast(`The stream's theme wasn't changed: ${faultText(fault)}`);
  }
  renderSetup();
}

// What each of the engine's three screens shows, with the picture it sends now.
function renderSetup() {
  if (app.mode !== "setup") return;
  const up = app.link === "up";
  $("#identifyBtn").disabled = !up;
  renderFits(up);
  renderScreenCards(up);
  const pictures = { audience: app.frame?.url, stream: app.words, stage: app.stage, stage_two: app.stageTwo };
  for (const card of $("#screenCards").children) {
    const url = up ? pictures[card.dataset.screen] : null;
    const canvas = card.querySelector("canvas.frame");
    if (!url) canvas?.remove();
    else if (!canvas) card.querySelector(".slide").append(frameCanvas(url));
    else if (canvas.dataset.frame !== url) paint(canvas, url);
  }
}

function renderScreenCards(up) {
  const { look, patterns = {} } = app.screens;
  const sends = Object.fromEntries(Object.keys(OUTPUT_SCREENS).map((screen) => [screen, screenOutputs(screen)]));
  const streamTheme = app.settings?.stream_theme ?? "";
  const stageLayouts = (stl.stored?.list ?? []).map((layout) => [layout.id, layout.name]);
  const stageTwoLayout = app.screens.stage_two_layout ?? "";
  if (sameInputs("setup", up, look, patterns, sends, app.displays, app.displayRefused, streamTheme, app.themes.map((t) => [t.id, t.name]), stageLayouts, stageTwoLayout)) return;
  const sendsTo = (screen) => {
    if (!(screen in sends)) return "";
    const list = sends[screen];
    return el("div", { className: "sends" },
      el("p", {}, el("span", { className: "k" }, "Sends to "), outputsText(list)),
      ...(list ?? []).filter((o) => o.problem).map((o) => el("p", { className: "fault", role: "status" }, `${o.text}: ${o.problem}`)),
      el("div", { className: "row" }, ...["decklink", "ndi"].map((pane) => {
        const button = el("button", { type: "button", className: "btn sm" }, pane === "ndi" ? "NDI" : "DeckLink");
        button.dataset.goto = pane;
        button.addEventListener("click", () => showPane(pane));
        return button;
      })));
  };
  const pattern = (screen) => el("div", { className: "pattern" }, el("span", { className: "k small" }, "Test pattern"),
    el("div", { className: "seg-ctl", role: "group", ariaLabel: `The ${screen} screen's test pattern` },
      ...[...Object.entries(PATTERNS), [null, "Off"]].map(([value, label]) => {
        const button = el("button", { type: "button", disabled: !up }, label);
        button.dataset.pattern = value ?? "off";
        button.setAttribute("aria-pressed", String((patterns[screen] ?? null) === value));
        button.addEventListener("click", () => showPattern(screen, value));
        return button;
      })));
  const card = (screen, name, what, controls) => {
    const picture = slide(null, null, up ? "" : "Not connected");
    const article = el("article", { className: "scard" }, picture,
      el("div", { className: "sb" }, el("h3", {}, name), el("p", { className: "what" }, what), sendsTo(screen), controls, screen === "stage_two" ? "" : pattern(screen)));
    article.dataset.screen = screen;
    return article;
  };
  const layers = (screen) => el("div", { className: "checks", role: "group", ariaLabel: `${screen} shows` },
    ...Object.entries(LAYER_NAMES).map(([layer, label]) => {
      const button = el("button", { type: "button", className: "check", disabled: !up }, label);
      button.dataset.layer = layer;
      const words = layer === "slide";
      const on = words ? !wordsOff(screen) : look[screen][layer];
      button.setAttribute("aria-pressed", String(on));
      button.addEventListener("click", () => send({ area: "live", type: "set_look", [screen]: { ...look[screen], [layer]: !on }, words_cleared: words ? undefined : look.words_cleared }));
      return button;
    }));
  const stage = el("select", { className: "input", disabled: !up, ariaLabel: "The stage screen shows" },
    ...Object.entries(STAGE_SHOWS).map(([value, label]) => el("option", { value, selected: look.stage === value }, label)));
  stage.addEventListener("change", () => send({ area: "live", type: "set_look", stage: stage.value }));
  const languages = (screen) => {
    const key = `${screen}_languages`;
    const pick = el("select", { className: "input", disabled: !up, ariaLabel: `The ${screen} screen shows a song's` },
      ...Object.entries(LANGUAGES).map(([value, label]) => el("option", { value, selected: (look[key] ?? "both") === value }, label)));
    pick.dataset.languages = screen;
    pick.addEventListener("change", () => send({ area: "live", type: "set_look", [key]: pick.value }));
    return pick;
  };
  const streamPick = el("select", { className: "input", disabled: !up, ariaLabel: "The stream's words are drawn in" },
    el("option", { value: "", selected: !streamTheme }, "Words as in the room"),
    ...app.themes.map((t) => el("option", { value: t.id, selected: t.id === streamTheme }, `Words in ${t.name}`)));
  streamPick.dataset.streamTheme = "";
  streamPick.addEventListener("change", () => setStreamTheme(streamPick.value));
  // The second stage screen keeps its own stage layout; the first's is chosen in Run.
  const stageTwoPick = el("select", { className: "input", disabled: !up, ariaLabel: "The second stage screen's layout" },
    el("option", { value: "", selected: !stageTwoLayout }, "Built-in layout"),
    ...stageLayouts.map(([id, name]) => el("option", { value: id, selected: id === stageTwoLayout }, name)));
  stageTwoPick.dataset.stageTwoLayout = "";
  stageTwoPick.addEventListener("focus", loadStageLayouts);
  stageTwoPick.addEventListener("change", () => send({ area: "live", type: "set_stage_layout", screen: "stage_two", ...(stageTwoPick.value ? { layout: stageTwoPick.value } : {}) }));
  redraw($("#screenCards"),
    card("audience", "Audience", "The screens in the room", el("div", { className: "places" }, displayPicker("audience", up), layers("audience"), languages("audience"))),
    card("stream", "Stream", "What the stream, a lobby TV or a back-wall display show; the words alone also go out keyed", el("div", { className: "places" }, displayPicker("stream", up), streamPick, layers("stream"))),
    card("stage", "Stage", "What the people on stage see", el("div", { className: "places" }, displayPicker("stage", up), stage, languages("stage"))),
    card("stage_two", "Stage 2", "A second stage screen with its own layout, such as a confidence monitor at the back", el("div", { className: "places" }, displayPicker("stage_two", up), stageTwoPick)),
  );
}

const FIT_OUTPUTS = { audience: "Audience", stage: "Stage", ndi: "NDI", decklink: "DeckLink" };
const PLAIN_COLOUR = { brightness: 0, contrast: 0, saturation: 0 };
const PLAIN_FIT = { scale: 100, x: 0, y: 0, crop: { left: 0, right: 0, top: 0, bottom: 0 }, colour: PLAIN_COLOUR, wall: null, mask: null, blend: { left: 0, right: 0, top: 0, bottom: 0, gamma: 22 } };
const MASK_SHAPES = { "": "None", rectangle: "Rectangle", rounded_rectangle: "Rounded rectangle", ellipse: "Ellipse", polygon: "Drawn shape" };
const MASK_HINTS = {
  "": "The whole output shows.",
  polygon: "Click the preview to add each corner, in order. The shape shows once it has three.",
  box: "Drag across the preview to draw it. Only what's inside shows, back wall too.",
};

// The engine leaves out an output that isn't changed, and a crop edge, colour, wall or blend that isn't set.
function keptFit(output) {
  const kept = app.settings?.outputs?.[output] ?? {};
  return { ...PLAIN_FIT, ...kept, crop: { ...PLAIN_FIT.crop, ...kept.crop }, colour: { ...PLAIN_COLOUR, ...kept.colour }, wall: kept.wall ?? null, mask: kept.mask ?? null, blend: { ...PLAIN_FIT.blend, ...kept.blend } };
}

// The mask as an SVG path over a 1920 by 1080 box: the whole box, then the shape, so even-odd
// filling darkens only what the shape leaves out.
function maskPath(mask) {
  const whole = "M0 0H1920V1080H0Z";
  if (!mask) return whole;
  if (mask.shape === "polygon") return mask.points.length < 3 ? whole : `${whole}M${mask.points.map((p) => `${p.x} ${p.y}`).join("L")}Z`;
  const { left: l, top: t, width: w, height: h } = mask.area;
  if (mask.shape === "ellipse") return `${whole}M${l} ${t + h / 2}a${w / 2} ${h / 2} 0 1 0 ${w} 0a${w / 2} ${h / 2} 0 1 0 ${-w} 0Z`;
  const r = mask.shape === "rounded_rectangle" ? mask.radius : 0;
  return `${whole}M${l + r} ${t}H${l + w - r}a${r} ${r} 0 0 1 ${r} ${r}V${t + h - r}a${r} ${r} 0 0 1 ${-r} ${r}H${l + r}a${r} ${r} 0 0 1 ${-r} ${-r}V${t + r}a${r} ${r} 0 0 1 ${r} ${-r}Z`;
}

// A mask the engine can take: a drawn shape counts once it has three corners.
function keptMask(mask) {
  return mask?.shape === "polygon" && mask.points.length < 3 ? null : mask;
}

// The engine draws every output at 1920 × 1080; a display shows it at its own size.
function fitSize(output) {
  if (output === "audience" || output === "stage") {
    const chosen = app.displays?.screens?.find((s) => s.screen === output)?.chosen;
    if (!chosen) return "Unknown";
    if (chosen.to !== "display") return chosen.to === "window" ? "1920 × 1080 in a window" : "Not shown";
    const display = app.displays.displays?.find((d) => d.id === chosen.display);
    return display ? `${display.width} × ${display.height} on ${display.name}` : "Display not connected";
  }
  const out = app.outputs;
  if (!out || out.fault) return "Unknown";
  const sending = output === "ndi" ? out.ndi.senders.length > 0 : DL_FEEDS.some((feed) => out.decklink[feed]);
  return sending ? "1920 × 1080" : "Not sending";
}

// What the output's picture shows: the stage screen its own view, the rest the audience's layers.
function fitLook(output) {
  const look = app.screens?.look;
  if (!look) return "Unknown";
  if (output === "stage") return STAGE_SHOWS[look.stage] ?? look.stage;
  const layers = Object.entries(LAYER_NAMES).filter(([layer]) => (layer === "slide" ? !wordsOff("audience") : look.audience[layer])).map(([, name]) => name);
  return layers.length === Object.keys(LAYER_NAMES).length ? "Every layer" : layers.length ? layers.join(", ") : "Nothing";
}

// The picture as the output draws it: CSS's filters change colour as the engine's shader does.
function fitStyle(fit) {
  const { scale, x, y, crop, colour } = fit;
  return {
    width: `${scale}%`, height: `${scale}%`,
    left: `${50 + x / 19.2 - scale / 2}%`, top: `${50 + y / 10.8 - scale / 2}%`,
    clipPath: `inset(${crop.top / 10.8}% ${crop.right / 19.2}% ${crop.bottom / 10.8}% ${crop.left / 19.2}%)`,
    filter: `brightness(${1 + colour.brightness / 100}) contrast(${1 + colour.contrast / 100}) saturate(${1 + colour.saturation / 100})`,
  };
}

// Each output's picture sized, moved and trimmed over its back wall. The preview follows each
// change at once and the engine gets it a moment later, so a drag doesn't send every step.
function renderFits(up) {
  const kept = JSON.stringify(app.settings?.outputs ?? {});
  if (kept !== app.fitKept) {
    app.fitKept = kept;
    app.fitDraft = {};
    app.fitReset = (app.fitReset ?? 0) + 1;
  }
  app.fitOutput ??= "audience";
  const output = app.fitOutput;
  const pictures = (app.library.media?.list ?? []).filter((item) => item.kind === "image" || item.kind === "video");
  const about = Object.keys(FIT_OUTPUTS).map((o) => [fitSize(o), fitLook(o)]);
  if (sameInputs("fits", up, output, about, app.fitReset, pictures.map((p) => [p.id, p.name]))) return;
  const fit = app.fitDraft[output] ??= keptFit(output);
  const minis = {};
  const boxes = el("div", { className: "fit-outputs", role: "group", ariaLabel: "The output to adjust" },
    ...Object.entries(FIT_OUTPUTS).map(([value, label], i) => {
      const mini = el("span", { className: "fit-mini-pic" });
      minis[value] = mini;
      Object.assign(mini.style, fitStyle(app.fitDraft[value] ?? keptFit(value)));
      const [size, look] = about[i];
      const button = el("button", { type: "button", className: "fit-out", "aria-pressed": String(value === output) },
        el("span", { className: "fit-mini" }, mini),
        el("span", { className: "fit-name" }, label),
        el("span", { className: "fit-about" }, size),
        el("span", { className: "fit-about" }, look));
      button.dataset.fitOutput = value;
      button.addEventListener("click", () => { app.fitOutput = value; renderFits(app.link === "up"); });
      return button;
    }));
  const pic = el("div", { className: "fit-pic" }, el("span", {}, `${FIT_OUTPUTS[output]} picture`), el("span", { className: "fit-bars" }));
  const svgNs = "http://www.w3.org/2000/svg";
  const shade = document.createElementNS(svgNs, "svg");
  const shadePath = document.createElementNS(svgNs, "path");
  shade.setAttribute("viewBox", "0 0 1920 1080");
  shade.setAttribute("preserveAspectRatio", "none");
  shade.setAttribute("class", "fit-mask");
  shade.id = "fitMaskDraw";
  shadePath.setAttribute("fill-rule", "evenodd");
  shade.append(shadePath);
  const fades = el("span", { className: "fit-blend" });
  const preview = el("div", { className: "fit-preview", id: "fitPreview" }, pic, fades, shade);
  const paint = () => {
    const { wall } = fit;
    shadePath.setAttribute("d", maskPath(fit.mask));
    shade.classList.toggle("drawing", Boolean(fit.mask));
    Object.assign(pic.style, fitStyle(fit));
    Object.assign(minis[output].style, fitStyle(fit));
    const ramp = (side, to, across) => fit.blend[side] ? [`linear-gradient(to ${to}, #000, transparent ${(fit.blend[side] / across) * 100}%)`] : [];
    fades.style.backgroundImage = [...ramp("left", "right", 1920), ...ramp("right", "left", 1920), ...ramp("top", "bottom", 1080), ...ramp("bottom", "top", 1080)].join(",");
    preview.style.backgroundColor = wall?.kind === "colour" ? wall.colour : "#000";
    preview.style.backgroundImage = "";
    if (wall?.kind === "media") mediaThumb(wall.media).then((url) => { if (url && fit.wall === wall) preview.style.backgroundImage = `url("${url}")`; });
  };
  const changed = () => { paint(); saveFits(); };
  const row = (label, key, min, max, get, set) => {
    const range = el("input", { type: "range", min, max, step: 1, value: get(), disabled: !up, ariaLabel: label });
    const number = el("input", { className: "input", type: "number", min, max, step: 1, value: get(), disabled: !up, ariaLabel: `${label}, exactly` });
    range.dataset.fit = key;
    number.dataset.fitNumber = key;
    const take = (from, to) => {
      const value = Math.round(Math.min(max, Math.max(min, Number(from.value) || 0)));
      set(value);
      to.value = String(value);
      changed();
    };
    range.addEventListener("input", () => take(range, number));
    number.addEventListener("change", () => { take(number, range); number.value = range.value; });
    return el("label", { className: "fit-row" }, el("span", { className: "k" }, label), range, number);
  };
  // The preview's point under the pointer, in canvas pixels.
  const canvasAt = (event) => {
    const box = shade.getBoundingClientRect();
    const clamp = (v, max) => Math.round(Math.min(max, Math.max(0, v)));
    return { x: clamp(((event.clientX - box.left) / box.width) * 1920, 1920), y: clamp(((event.clientY - box.top) / box.height) * 1080, 1080) };
  };
  let dragFrom = null;
  shade.addEventListener("pointerdown", (event) => {
    if (!up || !fit.mask) return;
    const at = canvasAt(event);
    if (fit.mask.shape === "polygon") {
      if (fit.mask.points.length < 64) fit.mask = { ...fit.mask, points: [...fit.mask.points, at] };
      changed();
      return;
    }
    dragFrom = at;
    shade.setPointerCapture?.(event.pointerId);
  });
  shade.addEventListener("pointermove", (event) => {
    if (!dragFrom || !fit.mask?.area) return;
    const at = canvasAt(event);
    const area = { left: Math.min(dragFrom.x, at.x), top: Math.min(dragFrom.y, at.y), width: Math.max(8, Math.abs(at.x - dragFrom.x)), height: Math.max(8, Math.abs(at.y - dragFrom.y)) };
    area.width = Math.min(area.width, 1920 - area.left);
    area.height = Math.min(area.height, 1080 - area.top);
    const radius = fit.mask.shape === "rounded_rectangle" ? Math.min(fit.mask.radius, Math.floor(Math.min(area.width, area.height) / 2)) : undefined;
    fit.mask = { ...fit.mask, area, ...(radius === undefined ? {} : { radius }) };
    paint();
  });
  const dragDone = () => { if (dragFrom) { dragFrom = null; changed(); } };
  shade.addEventListener("pointerup", dragDone);
  shade.addEventListener("pointercancel", dragDone);
  const maskHint = el("span", { className: "small", id: "fitMaskHint" });
  const maskPick = el("select", { className: "input", id: "fitMask", disabled: !up, ariaLabel: "Mask shape" },
    ...Object.entries(MASK_SHAPES).map(([value, label]) => el("option", { value, selected: (fit.mask?.shape ?? "") === value }, label)));
  const radiusRow = row("Corner radius", "radius", 0, 540, () => fit.mask?.radius ?? 0, (v) => {
    if (fit.mask?.shape !== "rounded_rectangle") return;
    fit.mask = { ...fit.mask, radius: Math.min(v, Math.floor(Math.min(fit.mask.area.width, fit.mask.area.height) / 2)) };
  });
  const clearCorners = el("button", { className: "btn sm", type: "button", id: "fitMaskClear", disabled: !up }, "Start the shape again");
  const showMaskControls = () => {
    const shape = fit.mask?.shape ?? "";
    radiusRow.hidden = shape !== "rounded_rectangle";
    clearCorners.hidden = shape !== "polygon";
    maskHint.textContent = MASK_HINTS[shape === "polygon" || shape === "" ? shape : "box"];
  };
  maskPick.addEventListener("change", () => {
    const shape = maskPick.value;
    const area = fit.mask?.area ?? { left: 480, top: 270, width: 960, height: 540 };
    fit.mask = !shape ? null
      : shape === "polygon" ? { shape, points: [] }
      : shape === "rounded_rectangle" ? { shape, area, radius: Math.min(120, Math.floor(Math.min(area.width, area.height) / 2)) }
      : { shape, area };
    const range = radiusRow.querySelector("input[type=range]");
    range.value = String(fit.mask?.radius ?? 0);
    radiusRow.querySelector("input[type=number]").value = range.value;
    showMaskControls();
    changed();
  });
  clearCorners.addEventListener("click", () => { fit.mask = { shape: "polygon", points: [] }; changed(); });
  showMaskControls();
  const edge = (label, side) => row(label, `crop-${side}`, 0, 480, () => fit.crop[side], (v) => { fit.crop[side] = v; });
  const fade = (label, side, max) => row(label, `blend-${side}`, 0, max, () => fit.blend[side], (v) => { fit.blend = { ...fit.blend, [side]: v }; });
  const tone = (label, key) => row(label, key, -100, 100, () => fit.colour[key], (v) => { fit.colour = { ...fit.colour, [key]: v }; });
  const wallPick = el("select", { className: "input", id: "fitWall", disabled: !up, ariaLabel: "Back wall" },
    el("option", { value: "", selected: !fit.wall }, "Black"),
    el("option", { value: "colour", selected: fit.wall?.kind === "colour" }, "A colour"),
    ...pictures.map((item) => el("option", { value: `media:${item.id}`, selected: fit.wall?.kind === "media" && fit.wall.media === item.id }, item.kind === "video" ? `${item.name} (video)` : item.name)));
  const colour = el("input", { type: "color", id: "fitColour", value: fit.wall?.kind === "colour" ? fit.wall.colour : "#1d2a44", disabled: !up, ariaLabel: "Back wall colour" });
  colour.hidden = fit.wall?.kind !== "colour";
  wallPick.addEventListener("change", () => {
    const value = wallPick.value;
    fit.wall = !value ? null : value === "colour" ? { kind: "colour", colour: colour.value } : { kind: "media", media: value.slice(6) };
    colour.hidden = value !== "colour";
    changed();
  });
  colour.addEventListener("input", () => { fit.wall = { kind: "colour", colour: colour.value }; changed(); });
  const reset = el("button", { className: "btn sm", type: "button", id: "fitReset", disabled: !up }, `Reset ${FIT_OUTPUTS[output]}`);
  reset.addEventListener("click", () => {
    app.fitDraft[output] = structuredClone(PLAIN_FIT);
    app.fitReset += 1;
    saveFits();
    renderFits(app.link === "up");
  });
  redraw($("#outputFits"), boxes, preview, el("div", { className: "fit-controls" },
    row("Size %", "scale", 10, 200, () => fit.scale, (v) => { fit.scale = v; }),
    row("Left / right", "x", -960, 960, () => fit.x, (v) => { fit.x = v; }),
    row("Up / down", "y", -540, 540, () => fit.y, (v) => { fit.y = v; }),
    edge("Trim left", "left"), edge("Trim right", "right"), edge("Trim top", "top"), edge("Trim bottom", "bottom"),
    tone("Brightness", "brightness"), tone("Contrast", "contrast"), tone("Saturation", "saturation"),
    el("label", { className: "fit-row" }, el("span", { className: "k" }, "Back wall"), wallPick, colour),
    el("label", { className: "fit-row" }, el("span", { className: "k" }, "Mask"), maskPick),
    radiusRow,
    el("div", { className: "row" }, maskHint, clearCorners),
    fade("Blend left", "left", 960), fade("Blend right", "right", 960), fade("Blend top", "top", 540), fade("Blend bottom", "bottom", 540),
    row("Blend gamma", "blend-gamma", 10, 30, () => fit.blend.gamma, (v) => { fit.blend = { ...fit.blend, gamma: v }; }),
    el("span", { className: "small", id: "fitBlendHint" }, "Fade an edge over the width where two projectors overlap, so they make one picture. Gamma is in tenths: 22 suits most projectors; raise it if the overlap looks dark."),
    el("div", { className: "row" }, reset, el("span", { className: "small", id: "fitNote", role: "status" }))));
  paint();
}

function saveFits() {
  clearTimeout(app.fitTimer);
  app.fitTimer = setTimeout(async () => {
    const outputs = Object.fromEntries(Object.entries(app.fitDraft).map(([o, fit]) => [o, { ...fit, mask: keptMask(fit.mask) }]));
    try {
      await saveSettings({ outputs });
      app.fitKept = JSON.stringify(app.settings.outputs ?? {});
      $("#fitNote").textContent = "";
      app.frameFor = "";
      app.stageFor = "";
    } catch (fault) {
      $("#fitNote").textContent = `Not kept: ${faultText(fault)}`;
    }
  }, 150);
}

// The Live column's brightness for each screen the engine sends, kept as Setup › Screens keeps
// it, so a dim or glaring screen is fixed without leaving Run.
function renderBrightness() {
  if (!$("#brightness").open) return;
  const up = app.link === "up";
  const shown = Object.keys(FIT_OUTPUTS).filter((o) => o === "audience" || o === "stage" || fitSize(o) !== "Not sending");
  $("#brightRows").replaceChildren(...shown.map((output) => {
    const value = app.brightDraft?.[output] ?? keptFit(output).colour.brightness;
    const said = (v) => (v > 0 ? `+${v}` : String(v));
    const range = el("input", { type: "range", min: -100, max: 100, step: 1, value, disabled: !up, ariaLabel: `${FIT_OUTPUTS[output]} brightness` });
    const shows = el("span", { className: "small v" }, said(value));
    range.dataset.bright = output;
    range.addEventListener("input", () => {
      (app.brightDraft ??= {})[output] = Number(range.value);
      shows.textContent = said(Number(range.value));
      saveBrightness();
    });
    range.addEventListener("dblclick", () => { range.value = "0"; range.dispatchEvent(new Event("input")); });
    return el("label", { className: "brightrow" }, el("span", { className: "k" }, FIT_OUTPUTS[output]), range, shows);
  }));
}

function saveBrightness() {
  clearTimeout(app.brightTimer);
  app.brightTimer = setTimeout(async () => {
    const sent = Object.entries(app.brightDraft ?? {});
    try {
      await saveSettings({ outputs: Object.fromEntries(sent.map(([o, brightness]) => [o, { colour: { brightness } }])) });
      for (const [o, brightness] of sent) if (app.brightDraft[o] === brightness) delete app.brightDraft[o];
      $("#brightNote").textContent = "";
      app.frameFor = "";
      app.stageFor = "";
    } catch (fault) {
      $("#brightNote").textContent = `Not kept: ${faultText(fault)}`;
    }
  }, 150);
}

$("#brightness").addEventListener("toggle", renderBrightness);
document.addEventListener("pointerdown", (event) => { if ($("#brightness").open && !$("#brightness").contains(event.target)) $("#brightness").open = false; });

const MOVE_SHORT = { ...MOVE_NAMES, fade_through_black: "Black" };
// The engine leaves the screens out while they are as it starts them, each moving in a 0.5 s dissolve.
const PLAIN_MOVES = { audience: { kind: "dissolve", ms: 500 }, stream: { kind: "dissolve", ms: 500 }, clear: { kind: "dissolve", ms: 500 } };

// The Live column's transition for each moving screen and Clear's own fade, set without leaving
// Run; the button names the audience screen's.
function renderMoves() {
  const now = app.screens.transitions ?? PLAIN_MOVES;
  put($("#movesSum"), MOVE_SHORT[now.audience.kind]);
  $("#moves summary").title = `${moveText(now.audience)} on the audience screen; each screen's transition and Clear's fade`;
  if (!$("#moves").open) return;
  const up = app.link === "up";
  if (!$("#moveRows").childElementCount) {
    $("#moveRows").replaceChildren(...Object.entries(MOVE_SCREENS).map(([screen, name]) => {
      const pick = el("select", { className: "input sm", ariaLabel: `${name} transition` });
      pick.dataset.move = screen;
      pick.addEventListener("change", async () => {
        $("#moveNote").textContent = "";
        const fault = await send({ area: "live", type: "set_transition", screen, ...moveOf(pick.value) });
        if (fault) $("#moveNote").textContent = `Not set: ${faultText(fault)}`;
      });
      return el("label", { className: "brightrow" }, el("span", { className: "k" }, name), pick);
    }));
  }
  for (const pick of $$("#moveRows select")) {
    moveOptions(pick, "", now?.[pick.dataset.move], pick.dataset.move === "clear" ? CLEAR_MOVES : MOVES);
    pick.disabled = !up;
  }
}

$("#moves").addEventListener("toggle", renderMoves);
document.addEventListener("pointerdown", (event) => { if ($("#moves").open && !$("#moves").contains(event.target)) $("#moves").open = false; });
$("#words").addEventListener("input", () => { renderThemes(); renderButtons(); });
$("#showBtn").addEventListener("click", showWords);
$("#sheetBtn").addEventListener("click", () => pickSheet(app.pick.from.playlist));
$("#identifyBtn").addEventListener("click", identifyScreens);
$("#wordsBtn").addEventListener("click", pickWords);
for (const button of document.querySelectorAll("#shelves [data-shelf]")) {
  button.addEventListener("click", () => {
    app.shelf = button.dataset.shelf;
    renderShelf();
    if (app.link === "up") loadLibrary();
    if (app.link === "up" && (app.shelf === "media" || (app.shelf === "playlists" && usesInputs()))) loadInputs();
  });
}
$("#find").addEventListener("input", renderShelf);
// Any translation but the one picked can go beside it; a choice that's gone falls back to none.
function fillSecond() {
  const kept = $("#bibleWith").value;
  const others = shelfList("bibles").filter((b) => b.id !== app.pick.bible);
  $("#bibleWith").replaceChildren(el("option", { value: "" }, "None"), ...others.map((b) => el("option", { value: b.id, selected: b.id === kept }, b.name)));
  $("#bibleLayout").hidden = !$("#bibleWith").value;
}

// The engine reads the reference, so the box takes every form the CLI does, such as "jn 3 16".
async function pickPassage() {
  const ticket = ++app.refTicket;
  const { pick } = app;
  const reference = $("#ref").value.trim();
  let passage = null;
  let fault = null;
  let hits = null;
  if (reference) {
    try {
      passage = (await invoke("bible_lookup", { bible: pick.bible, lookup: { reference } })).passage;
    } catch (error) {
      fault = error;
    }
    // Words with no number aren't a reference, so they're looked for in the verses instead.
    if (!passage && fault?.status === 422 && !/\d/.test(reference)) {
      try {
        const found = await invoke("bible_search", { bible: pick.bible, search: { words: reference } });
        if (found.hits.length) {
          hits = found;
          fault = null;
        } else fault = `No verse in this translation has all of “${reference}”.`;
      } catch (error) {
        fault = error;
      }
    }
  }
  if (ticket !== app.refTicket || app.pick !== pick) return;
  app.refFault = fault;
  showHits(hits);
  const per = $("#perSlide [aria-pressed=true]")?.dataset.per;
  const look = $("#bibleLook [aria-pressed=true]")?.dataset.look;
  const second = $("#bibleWith").value;
  const layout = $("#bibleLayout [aria-pressed=true]")?.dataset.layout ?? "side_by_side";
  const parallel = second ? { parallel: { bible: second, layout } } : {};
  app.pick.cue = passage ? { kind: "scripture", bible: app.pick.bible, passage, ...(per ? { verses_per_slide: Number(per) } : {}), ...(look ? { theme: look } : {}), ...parallel } : null;
  loadSlides(app.pick.cue);
}
$("#ref").addEventListener("input", pickPassage);

async function passageLive() {
  const { pick } = app;
  const answered = pickPassage();
  const ticket = app.refTicket;
  await answered;
  if (app.pick === pick && ticket === app.refTicket && pick.cue && app.link === "up" && !app.sending) showSlide(app.pick.cue, 0, app.pick.from);
}

function showHits(found) {
  app.refHits = found;
  $("#refHits").hidden = !found;
  $("#refHits").replaceChildren(...(found?.hits ?? []).map((hit) => {
    const row = el("button", { className: "item", type: "button" }, el("span", { className: "t" }, hit.reference), el("span", { className: "m" }, hit.text));
    row.addEventListener("click", () => {
      $("#ref").value = hit.reference;
      pickPassage();
    });
    return row;
  }), ...(found?.more ? [el("span", { className: "small" }, "More verses have those words; add a word to narrow it.")] : []));
}
$("#bibleWith").addEventListener("change", () => { $("#bibleLayout").hidden = !$("#bibleWith").value; pickPassage(); });
for (const group of ["#perSlide", "#bibleLook", "#bibleLayout"]) $$(`${group} button`).forEach((button) => button.addEventListener("click", () => {
  $$(`${group} button`).forEach((b) => b.setAttribute("aria-pressed", String(b === button)));
  pickPassage();
  if (group !== "#perSlide" || locked()) return;
  saveSettings({ verses_per_slide: button.dataset.per ? Number(button.dataset.per) : null }).catch((fault) => console.warn("Per slide wasn't kept", fault));
}));
$("#clearAll").addEventListener("click", () => clearAll());
$("#logoBtn").addEventListener("click", (event) => (logoReady() ? toggleLogo() : logoMenu(menuAt(event, $("#logoBtn")))));
$("#logoBtn").addEventListener("contextmenu", (event) => { event.preventDefault(); logoMenu(menuAt(event, $("#logoBtn"))); });
$("#program").addEventListener("contextmenu", (event) => { if (!logoLive()) return; event.preventDefault(); logoMenu(menuAt(event, $("#program"))); });
$("#logoFile").addEventListener("change", () => logoFromFile($("#logoFile").files[0]));
$("#logoSet").addEventListener("click", useAsLogo);
$("#propSet").addEventListener("click", () => shelveProp(app.pick.cue?.kind === "media" ? app.pick.cue.media : null));
$("#propShelf").addEventListener("click", pressProp);
$("#propCorner").addEventListener("change", moveProp);
$("#propMove").addEventListener("change", setPropMove);
$("#startForm").addEventListener("submit", syncStart);
$("#joinForm").addEventListener("submit", syncJoin);
$("#syncNow").addEventListener("click", syncNow);
$("#syncShowCode").addEventListener("click", syncShowCode);
$$("[data-pick]").forEach((button) => button.addEventListener("click", () => pickFolder(button.dataset.pick)));
$("#remoteForm").addEventListener("submit", remoteAdd);
$("#netOn").addEventListener("change", networkTurn);
$("#tcpOn").addEventListener("change", tcpTurn);
$("#remoteKeyDone").addEventListener("click", hideKey);
$("#phoneForm").addEventListener("submit", phoneOn);
$("#pairForm").addEventListener("submit", phonePair);
$("#midiForm").addEventListener("submit", midiAdd);
$("#midiLearn").addEventListener("click", midiLearn);
$("#calendarForm").addEventListener("submit", calendarAdd);
// The triggers are read again first: the app's copy can be older than a change made from elsewhere,
// and saving it would put back a trigger that change took out.
$("#bandToggle").addEventListener("click", async () => {
  if (app.midi?.busy) return;
  try {
    app.midi.status = await invoke("midi");
  } catch (fault) {
    app.midi.error = fault;
    renderMidi();
    return;
  }
  midiSave(app.midi.status.triggers, app.midi.status.propresenter_map != null ? null : 0);
});
$("#phoneOff").addEventListener("click", () => phoneDo(() => invoke("phone_off")));
$("#pcoForm").addEventListener("submit", pcoConnect);
$("#pcoDisconnect").addEventListener("click", () => { app.pco.asking = true; renderPco(); });
$("#pcoAskNo").addEventListener("click", () => { app.pco.asking = false; renderPco(); });
$("#pcoAskYes").addEventListener("click", pcoDisconnect);
$("#pcoLive").addEventListener("change", pcoLiveTurn);
$("#pcoOpen").addEventListener("click", pcoOpen);
$("#pcoFill").addEventListener("click", () => openFillAll(app.pco?.pulled));
$("#fillAllLyrics").addEventListener("change", renderFillAll);
$("#fillAllGo").addEventListener("click", fillAllGo);
$("#backupUndo").addEventListener("click",() => { if (app.backups?.done) backupRestore(app.backups.done.undo, true); });
$$("[data-copy]").forEach((button) => button.addEventListener("click", () => navigator.clipboard.writeText($(`#${button.dataset.copy}`).textContent)));
$("#syncLeave").addEventListener("click", () => { app.sync.leaving = true; renderSync(); });
$("#leaveNo").addEventListener("click", () => { app.sync.leaving = false; renderSync(); });
$("#leaveYes").addEventListener("click", syncLeave);
$("#codeDone").addEventListener("click", hideCode);
$("#clearWords").addEventListener("click", clearWords);
$("#clearMediaBtn").addEventListener("click", clearMedia);
$("#clearPropBtn").addEventListener("click", clearProps);
$("#clearMsgBtn").addEventListener("click", clearMessage);
$("#clearAudioBtn").addEventListener("click", fadeAudio);
$("#clearFadesMusic").checked = clearFadesMusic();
$("#clearFadesMusic").addEventListener("change", (event) => {
  localStorage.setItem("clearFadesMusic", event.target.checked ? "1" : "0");
  renderClears();
});
$("#freezeTog").addEventListener("click", () => {
  if (!$("#freezeTog").disabled) send({ area: "live", type: app.screens.frozen ? "unfreeze" : "freeze" });
});
$("#allTog").addEventListener("click", () => {
  if (!$("#allTog").disabled) send({ area: "live", type: "set_look", stage: app.screens.look.stage === "audience" ? "slides" : "audience" });
});
$("#ppBtn").addEventListener("click", playPause);
$("#soundPlay").addEventListener("click", () => playSound(app.pick.cue.media));
$("#soundAll").addEventListener("click", () => soundCommand("audio_play", { play: { media: playlistSounds(), repeat: true } }));
$("#soundFade").addEventListener("click", fadeSound);
$$("#mediaSet [data-scale]").forEach((button) => button.addEventListener("click", () => {
  if (!button.disabled) sendMediaSet({ scaling: button.dataset.scale });
}));
$$("#mediaSet [data-turn]").forEach((button) => button.addEventListener("click", () => {
  if (!button.disabled) turnMedia(app.pick.cue?.media, button.dataset.turn);
}));
$("#replaceFile").addEventListener("change", () => replaceMedia(app.replaceFor, $("#replaceFile").files[0]));
$("#trimStart").addEventListener("change", () => sendMediaSet({ start_ms: clockMs($("#trimStart").value) }));
$("#trimEnd").addEventListener("change", () => sendMediaSet({ end_ms: clockMs($("#trimEnd").value) }));
$("#volume").addEventListener("input", () => {
  $("#volOut").textContent = `${$("#volume").value}%`;
  sendVolume();
});
$("#rewindBtn").addEventListener("click", () => {
  if (!$("#rewindBtn").disabled) send({ area: "live", type: "seek", position_ms: Math.max(0, Math.round(videoNow() - 10000)) });
});
$("#scrub").addEventListener("pointerdown", (event) => {
  if ($("#scrub").getAttribute("aria-disabled") === "true") return;
  try { $("#scrub").setPointerCapture(event.pointerId); } catch { /* a synthetic pointer can't be captured, and the drag still works without it */ }
  scrubbing = scrubAt(event);
  renderPlayer();
});
$("#scrub").addEventListener("pointermove", (event) => {
  if (scrubbing === null) return;
  scrubbing = scrubAt(event);
  renderPlayer();
});
$("#scrub").addEventListener("pointerup", (event) => {
  if (scrubbing === null) return;
  scrubbing = null;
  seekTo(scrubAt(event));
});
$("#scrub").addEventListener("pointercancel", () => { scrubbing = null; renderPlayer(); });
$$("#player [data-loop]").forEach((button) => button.addEventListener("click", async () => {
  if (button.disabled) return;
  const next = button.dataset.loop === "next";
  const on = button.dataset.loop === "1";
  const soft = on && $("#softLoop").getAttribute("aria-pressed") === "true";
  const from = app.pick.from;
  const live = videoLive();
  if (from && next !== !!named("playlists", from.playlist)?.items[from.at]?.then_next) setItemEnd(next);
  await sendMediaSet({ loops: on, soft });
  if (live) send({ area: "live", type: "set_loop", on, soft });
}));
$("#softLoop").addEventListener("click", async () => {
  if ($("#softLoop").disabled) return;
  const soft = $("#softLoop").getAttribute("aria-pressed") !== "true";
  const live = videoLive();
  await sendMediaSet({ loops: true, soft });
  if (live) send({ area: "live", type: "set_loop", on: true, soft });
});
// Every key the app binds. The key handlers and the Keyboard shortcuts sheet both read this, so
// the sheet can't drift from what the keys do. An `anywhere` key, or the keys `anywhere` lists, work while typing in a box; a
// `field` key works only in that box. The `live` keys of an entry are the ones a volunteer reaches
// for mid-service: they work with a sheet open and with the cursor in a one-line box or the editor's slide too, as the
// clear keys and a clicker do in ProPresenter. Esc isn't one, so it closes a sheet first. Held down, only
// a `repeats` key runs again, so holding Esc never counts as its second press.
const KEYS = [
  // ProPresenter's clear keys.
  { group: "Clear", keys: ["F1"], label: "Clear all", run: () => clearAll(), anywhere: true, live: ["F1"] },
  { group: "Clear", keys: ["Escape"], label: "Clear all, pressed twice", run: escClear, anywhere: true },
  { group: "Clear", keys: ["F2"], label: "Clear words", run: clearWords, anywhere: true, live: ["F2"] },
  { group: "Clear", keys: ["F3"], label: "Clear media", run: clearMedia, anywhere: true, live: ["F3"] },
  { group: "Clear", keys: ["F4"], label: "Clear props", run: clearProps, anywhere: true, live: ["F4"] },
  { group: "Clear", keys: ["F5"], label: "Fade audio", run: fadeAudio, anywhere: true, live: ["F5"] },
  { group: "Clear", keys: ["F6"], label: "Clear message", run: clearMessage, anywhere: true, live: ["F6"] },
  { group: "Clear", keys: ["F7"], label: "Clear announcements", run: clearAnnouncements, anywhere: true, live: ["F7"] },
  { group: "Clear", keys: ["F8"], label: "Clear lower third", run: clearLower, anywhere: true, live: ["F8"] },
  { group: "Clear", keys: ["F12"], label: "Logo", run: toggleLogo, anywhere: true, live: ["F12"] },
  // Before the group letters, so U unfreezes while frozen and finds a group otherwise.
  { group: "Clear", keys: ["u"], label: "Unfreeze the screens", run: unfreeze, when: () => !!app.screens?.frozen },
  // Space is Next even on a focused slide, so it never re-sends the slide just clicked, but on another
  // control reached with Tab it presses that. A presentation clicker sends Page Down and Page Up.
  { group: "Slides", keys: ["ArrowRight", " ", "PageDown"], label: "Next slide, or the picked item's first when nothing is up; after the last, the next item or the background", run: () => step(1), when: stepsSlides, repeats: true, live: ["PageDown"], button: "#nextBtn" },
  { group: "Slides", keys: ["ArrowLeft", "PageUp"], label: "Previous slide", run: () => step(-1), when: stepsSlides, repeats: true, live: ["PageUp"], button: "#backBtn" },
  // ProPresenter's slide number. In a song, 1–9 go to a verse first, below.
  { group: "Slides", caps: ["0–9 then ↩"], label: "Go to the slide with that number, counting from 1", match: (event) => slideKeysHere() && slideNumberKey(event), run: slideNumber },
  { group: "Slides", keys: ["Enter"], label: "Show the slide picked with Jump to, or the picture picked with a click, which goes behind live words", when: returnShows, run: showPicked },
  // A playlist add or move's ⌘Z comes before Put back's.
  { group: "Playlist", keys: ["Alt+ArrowUp"], label: "Move the open playlist item up", run: () => stepItem(-1), repeats: true, when: () => app.mode === "run" && !!app.pick.from },
  { group: "Playlist", keys: ["Alt+ArrowDown"], label: "Move the open playlist item down", run: () => stepItem(1), repeats: true, when: () => app.mode === "run" && !!app.pick.from },
  { group: "Playlist", keys: ["Shift+Enter"], label: "Add the picked song to the playlist beside the library, after its live item, to run next", run: () => addPicked(true), when: canAddPicked },
  { group: "Playlist", keys: ["Enter"], label: "Add the picked song to the playlist beside the library, after its open item", run: () => addPicked(false), when: canAddPicked },
  { group: "Playlist", keys: ["Delete", "Backspace"], label: "Take the open item out of the playlist", run: () => removeItem(), when: () => app.mode === "run" && !!app.pick.from && !locked() },
  { group: "Playlist", keys: ["Mod+z"], label: "Undo the last playlist add, replace, move or removal, group transition, or turn of what's on screen", run: undoMove, when: () => app.mode === "run" && !!app.plUndo },
  { group: "Put back", keys: ["Shift+z"], label: "Show again what Put back took down", run: () => putBack(false), when: () => app.mode === "run" },
  { group: "Put back", keys: ["z", "Mod+z"], label: "Put back what was showing before, a slide or a look, up to five changes back", run: () => putBack(), when: () => app.mode === "run", button: "#putBackBtn" },
  // ProPresenter's group hot keys. Z stays Undo, as it comes first.
  { group: "Song groups", caps: ["A–Z"], label: "Next group whose name starts with the letter, like C for Chorus", match: (event) => /^[a-z]$/i.test(event.key) && slideKeysHere() && groupSlide(event.key.toLowerCase()) >= 0, run: showGroup },
  { group: "Song groups", caps: ["1–9"], label: "That verse", match: (event) => /^[1-9]$/.test(event.key) && slideKeysHere() && groupSlide(event.key) >= 0, run: showGroup },
  // ProPresenter's up and down arrows move through the playlist.
  { group: "Library", keys: ["ArrowDown"], label: "Pick the next item in the list", run: () => stepRow(1), repeats: true, when: () => app.mode === "run" },
  { group: "Library", keys: ["ArrowUp"], label: "Pick the item before", run: () => stepRow(-1), repeats: true, when: () => app.mode === "run" },
  { group: "Library", keys: ["Mod+f"], label: "Search the library", run: () => $("#find").select(), when: () => app.mode === "run", anywhere: true },
  { group: "Library", keys: ["Mod+b"], label: "Look up a Bible passage", run: openBibleKey, when: () => app.mode !== "edit" && !locked(), anywhere: true },
  { group: "Library", keys: ["Mod+=", "Mod++"], caps: ["⌘+"], label: "Bigger slides", run: () => stepThumbs(40), repeats: true, when: () => app.mode === "run", anywhere: true },
  { group: "Library", keys: ["Mod+-"], label: "Smaller slides", run: () => stepThumbs(-40), repeats: true, when: () => app.mode === "run", anywhere: true },
  { group: "Backup Mac", keys: ["Shift+Mod+t"], label: "Take over from the main Mac", run: takeOver, when: () => app.follow?.state === "following", anywhere: true, live: ["Shift+Mod+t"] },
  // Only when the cursor isn't in the words, so Cmd-C and Backspace there still work on text.
  { group: "Song editor", keys: ["Mod+e"], label: "Edit the slide's words, and close them; in the song editor, back to Run", run: editKey, when: () => app.mode === "edit" || (app.mode === "run" && (!!app.quick || (app.pick.kind === "cue" && quickable(app.pick.cue)))), anywhere: true },
  { group: "Song editor", keys: ["Mod+c"], label: "Copy the picked slides", run: copySlides, when: () => app.mode === "edit" && !String(getSelection()) },
  { group: "Song editor", keys: ["Mod+v"], label: "Paste copied slides after the picked one, in this song or another", run: pasteSlides, when: () => app.mode === "edit" && !!app.slideClip?.length },
  { group: "Song editor", keys: ["Delete", "Backspace"], label: "Delete the picked slides", run: deletePicked, when: () => app.mode === "edit" },
  { group: "Song editor", keys: ["Shift+Mod+z"], label: "Redo", run: () => undoEdit(false), repeats: true, when: () => app.mode === "edit" },
  { group: "Song editor", keys: ["Mod+z"], label: "Undo", run: () => undoEdit(true), repeats: true, when: () => app.mode === "edit" },
  // Shift+Tab comes first, as a plain Tab entry matches with Shift held too.
  { group: "Moving around", keys: ["Shift+Tab"], label: "The control before", run: () => tabTo(-1), repeats: true, anywhere: true, live: ["Shift+Tab"] },
  { group: "Moving around", keys: ["Tab"], label: "The next control; Return or Space presses it", run: () => tabTo(1), repeats: true, anywhere: true, live: ["Tab"] },
  { group: "Moving around", keys: ["Shift+F10"], label: "The focused row or slide's menu", run: openFocusedMenu, anywhere: true },
  { group: "Help", keys: ["?", "Mod+/"], label: "Keyboard shortcuts", run: openShortcuts, anywhere: ["Mod+/"] },
  { group: "Search box", field: "#find", keys: ["Enter"], label: "Open the typed Bible reference", when: () => app.shelf === "bibles" && !!$("#find").value.trim(), run: openTyped },
  { group: "Search box", field: "#find", keys: ["Escape"], label: "Empty the search box", when: () => !!$("#find").value, run: () => { $("#find").value = ""; renderShelf(); } },
  { group: "Words box", field: "#words", keys: ["Mod+Enter"], label: "Show the words", run: showWords },
  // Plain Enter only opens the passage, so a stray Enter in a service never changes the screens;
  // Shift+Enter is the deliberate way to put its first slide up, as ProPresenter's Trigger does.
  { group: "Bible reference", field: "#ref", keys: ["Shift+Enter"], label: "Put the passage's first slide live", run: passageLive },
  { group: "Bible reference", field: "#ref", keys: ["Enter"], label: "Open the passage", run: pickPassage },
  { group: "Bible reference", field: "#ref", keys: ["Mod+Enter"], label: "Add the passage to a playlist", run: () => { if (app.pick.cue) openPlaylistSheet(app.pick.cue); } },
  { group: "Video", field: "#scrub", keys: ["ArrowRight"], label: "Forward 5 seconds", run: () => seekTo(videoNow() + 5000), repeats: true, own: true },
  { group: "Video", field: "#scrub", keys: ["ArrowLeft"], label: "Back 5 seconds", run: () => seekTo(videoNow() - 5000), repeats: true, own: true },
];

// While following, a key that would change the screens does nothing; these still work.
const KEYS_WHILE_FOLLOWING = new Set(["Backup Mac", "Library", "Help", "Search box", "Moving around"]);

// WebKit on a Mac tabs only between text boxes unless the Mac's keyboard navigation is on, so Tab is the
// app's own: it visits every control in page order, and stays inside an open sheet or popover, where Esc
// is the way out. `keyed` shows the focus ring until the next click; `data-ring` marks the control moved to,
// as :focus doesn't match while the window is in the background.
const TAB_STOPS = "button, a[href], input, select, textarea, summary, [tabindex], [contenteditable]";
function tabStops() {
  const pop = [...$$(".pop:not([hidden])")].find((p) => p.contains(document.activeElement));
  const scope = document.querySelector("dialog[open]") ?? pop ?? document.body;
  return [...scope.querySelectorAll(TAB_STOPS)].filter((e) => e.tabIndex >= 0 && !e.disabled && !e.closest("[inert]")
    && !e.closest("details:not([open]) > :not(summary)")
    && e.getClientRects().length && getComputedStyle(e).visibility !== "hidden"
    && !(e.type === "radio" && !e.checked && scope.querySelector(`input[type=radio][name="${e.name}"]:checked`)));
}

function tabTo(delta) {
  const stops = tabStops();
  if (!stops.length) return;
  const now = document.activeElement;
  let at = stops.indexOf(now);
  if (at < 0) {
    const after = stops.findIndex((e) => now.compareDocumentPosition(e) & Node.DOCUMENT_POSITION_FOLLOWING);
    at = after < 0 ? stops.length : after;
    if (delta > 0) at -= 1;
  }
  const to = (at + delta + stops.length) % stops.length;
  // Leaving a number saves it, which may draw the controls after it again.
  now.blur();
  keyFocus(stops[to].isConnected ? stops[to] : tabStops()[to] ?? stops[to]);
}

function keyFocus(target) {
  document.documentElement.classList.add("keyed");
  for (const was of $$("[data-ring]")) delete was.dataset.ring;
  target.dataset.ring = "";
  target.addEventListener("blur", () => delete target.dataset.ring, { once: true });
  // Scrolled in by hand, as focus() alone leaves out the room scroll-padding keeps for the ring.
  target.focus({ preventScroll: true });
  target.scrollIntoView({ block: "nearest", inline: "nearest" });
}
document.addEventListener("pointerdown", () => document.documentElement.classList.remove("keyed"), true);

// The shelf's next or previous row, picked as a click picks it but without starting its sound.
function stepRow(delta) {
  const rows = $$("#shelf .item:not(.plhead)").filter((row) => row.getClientRects().length);
  if (!rows.length) return;
  const at = rows.findIndex((row) => row.getAttribute("aria-current") === "true");
  const row = rows[at < 0 ? (delta > 0 ? 0 : rows.length - 1) : Math.max(0, Math.min(rows.length - 1, at + delta))];
  row.browse();
  keyFocus($$("#shelf .item").find((r) => r.getAttribute("aria-current") === "true") ?? row);
}

// As ProPresenter's Control-B: the Bible shelf, with the cursor in the reference box.
function openBibleKey() {
  const bible = app.pick.kind === "bible" ? app.pick.bible : defaultBible();
  setMode("run");
  app.shelf = "bibles";
  if (!bible) {
    renderShelf();
    return $("#find").focus();
  }
  openBibleShelf(bible);
  $("#ref").select();
}

// A Mac keyboard has no menu key, so Shift-F10 opens the menu a right click would.
function openFocusedMenu() {
  const target = document.activeElement;
  if (target && target !== document.body) target.dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true }));
}

function keyMatches(event, spec) {
  if (spec.startsWith("Shift+")) return event.shiftKey && keyMatches(event, spec.slice(6));
  if (spec.startsWith("Alt+")) return event.altKey && keyMatches(event, spec.slice(4));
  const mod = spec.startsWith("Mod+");
  const key = mod ? spec.slice(4) : spec;
  if (mod !== (event.metaKey || event.ctrlKey)) return false;
  if (key.length === 1 && !mod && event.altKey) return false;
  return key.length === 1 ? event.key.toLowerCase() === key : event.key === key;
}

// The editor keeps Space and the arrows from the screens, as a stray one is meant for its words.
function stepsSlides(event) {
  if (event.key === "PageDown" || event.key === "PageUp") return true;
  if (app.mode === "edit") return false;
  const tabbed = document.documentElement.classList.contains("keyed") && document.activeElement?.matches("button:not(.card, #shelf .item), summary");
  return event.key !== " " || !tabbed;
}

// `typing` is where the cursor is: null, "line" for a one-line box or the words on the editor's slide, or "text" for any
// other box. The editor opens with the cursor in the slide's words, so a clicker has to work there.
function keyFor(event, field, typing, sheet = false) {
  const plain = !event.metaKey && !event.ctrlKey && !event.altKey;
  const hit = (k) => (k.match ? plain && k.match(event) : k.keys.some((spec) => keyMatches(event, spec)));
  const live = (k) => !!k.live?.some((spec) => keyMatches(event, spec));
  const anywhere = (k) => k.anywhere === true || !!k.anywhere?.some((spec) => keyMatches(event, spec));
  const reach = (k) => field || (sheet ? live(k) : !typing || anywhere(k) || (typing === "line" && live(k)));
  const allowed = (k) => app.follow?.state !== "following" || KEYS_WHILE_FOLLOWING.has(k.group);
  return KEYS.find((k) => (k.field ?? null) === field && hit(k) && reach(k) && allowed(k) && (!k.when || k.when(event)));
}

const KEY_CAPS = { " ": "Space", ArrowRight: "→", ArrowLeft: "←", ArrowDown: "↓", ArrowUp: "↑", Tab: "⇥", PageDown: "Page Down", PageUp: "Page Up", Escape: "Esc", Enter: "↩", Backspace: "⌫", Delete: "⌦" };
function keyCap(spec) {
  if (spec.startsWith("Shift+")) return `⇧${keyCap(spec.slice(6))}`;
  if (spec.startsWith("Alt+")) return `⌥${keyCap(spec.slice(4))}`;
  const mod = spec.startsWith("Mod+");
  const key = mod ? spec.slice(4) : spec;
  return (mod ? "⌘" : "") + (KEY_CAPS[key] ?? key.toUpperCase());
}

function capsOf(k) {
  return k.caps ?? k.keys.map(keyCap);
}

for (const k of KEYS.filter((k) => k.button)) {
  $(`${k.button} .caps`).replaceChildren(...capsOf(k).slice(0, 2).map((cap) => el("kbd", {}, cap)));
  $(k.button).dataset.keys = k.label;
  $(k.button).title = k.label;
}

function openShortcuts() {
  const rows = [];
  let group = null;
  for (const k of KEYS) {
    if (k.group !== group) rows.push(el("div", {}, el("span", { className: "k" }, (group = k.group))));
    const caps = capsOf(k).flatMap((cap, n) => [...(n ? [" or "] : []), el("kbd", {}, cap)]);
    rows.push(el("div", {}, el("span", { className: "grow" }, k.label), el("span", { className: "v" }, ...caps)));
  }
  $("#keysList").replaceChildren(...rows);
  if (!$("#sheetKeys").open) $("#sheetKeys").showModal();
}

for (const field of new Set(KEYS.map((k) => k.field).filter(Boolean))) {
  $(field).addEventListener("keydown", (event) => {
    const k = keyFor(event, field, "line");
    if (!k) return;
    event.preventDefault();
    if (k.own) event.stopPropagation();
    if (!event.repeat || k.repeats) k.run(event);
  });
}
document.addEventListener("keydown", (event) => {
  if (event.defaultPrevented) return;
  // Escape closes the sync popover first, so dismissing it never clears the screens.
  if (event.key === "Escape" && !$("#syncPop").hidden) { closeSyncPop(); $("#syncChip").focus(); return; }
  if (event.key === "Escape" && $("#brightness").open) { $("#brightness").open = false; $("#brightness summary").focus(); return; }
  if (event.key === "Escape" && $("#moves").open) { $("#moves").open = false; $("#moves summary").focus(); return; }
  if (event.key === "Escape" && !$("#itemOpts").hidden) { closeItemOpts(); $("#itemOptsBtn").focus(); return; }
  if (event.key === "Escape" && app.quick) { closeQuick(true); return; }
  const target = event.target;
  const typing = target instanceof HTMLInputElement || target.isContentEditable ? "line"
    : target instanceof HTMLTextAreaElement || target instanceof HTMLSelectElement ? "text" : null;
  const k = keyFor(event, null, typing, !!document.querySelector("dialog[open]"));
  if (!k) return;
  event.preventDefault();
  if (!event.repeat || k.repeats) k.run(event);
});
document.addEventListener("close", hostToast, true);
$("#toast").addEventListener("pointerenter", () => holdToast("pointer"));
$("#toast").addEventListener("pointerleave", () => releaseToast("pointer"));
$("#toast").addEventListener("focusin", () => holdToast("focus"));
$("#toast").addEventListener("focusout", () => releaseToast("focus"));
for (const id of ["#frozenChipX", "#unfreezeBtn"]) $(id).addEventListener("click", unfreeze);
$("#toastUndo").addEventListener("click", () => {
  const undo = app.toastUndo;
  if (!undo) return putBack();
  app.toastUndo = app.toastDone = null;
  hideToast();
  undo();
});
$("#editBtn").addEventListener("click", () => openEditor());
function editKey() {
  if (app.mode === "edit") return $("#edDone").click();
  if (app.quick) return closeQuick(true);
  const live = liveCue();
  quickEdit(live && cueKey(live.cue) === cueKey(app.pick.cue) ? live.index : Math.max(0, aimedSlide()));
}
$("#quickText").addEventListener("input", renderQuick);
$("#quickText").addEventListener("keydown", (event) => {
  if (event.key !== "Enter" || !(event.metaKey || event.ctrlKey)) return;
  event.preventDefault();
  event.stopPropagation();
  saveQuick(true);
});
$("#quickCancel").addEventListener("click", () => closeQuick(true));
$("#quickSave").addEventListener("click", () => saveQuick(true));
$("#quickLater").addEventListener("click", () => saveQuick(false));
$("#quickFull").addEventListener("click", async () => {
  const q = app.quick;
  if (q && $("#quickText").value.trim() && $("#quickText").value !== q.words) {
    await saveQuick(false);
    if (app.quick) return;
  }
  closeQuick(true);
  if (q && slideEditable(q.cue)) openEditor(q.index);
});
$("#edUpdate").addEventListener("click", updateScreen);
$("#edBack").addEventListener("click", () => $("#backBtn").click());
$("#edNext").addEventListener("click", () => $("#nextBtn").click());
$("#edClear").addEventListener("click", () => $("#clearAll").click());
$("#edImport").addEventListener("click", () => $("#edFile").click());
$("#edFile").addEventListener("change", () => {
  const [file] = $("#edFile").files;
  $("#edFile").value = "";
  if (file) importIntoSong(file);
});
$("#edDone").addEventListener("click", closeEditor);
$("#edKeep").addEventListener("click", keepMine);
$("#edTheirs").addEventListener("click", dropMine);
$("#edScreens").addEventListener("click", (event) => {
  const button = event.target.closest("[data-ls]");
  if (!button || !app.edit) return;
  app.edit.screen = button.dataset.ls;
  renderEditor();
});
$("#edAsText").addEventListener("click", () => editAsText(!app.edit.asText));
$("#edText").addEventListener("input", textTyped);
$("#edTr").addEventListener("input", () => {
  const e = app.edit;
  const section = e.sections[e.at[0]];
  if (!section) return;
  if (e.typing !== `tr:${e.at}`) remember(e, `tr:${e.at}`);
  section.translation = $("#edTr").value;
  saveEdit();
});
// A slide's label, such as "Bridge ×2", is the operator's alone: it shows on the slide in Run.
$("#edLabel").addEventListener("input", () => {
  const e = app.edit;
  const [si, i] = e.at;
  const section = e.sections[si];
  if (!section) return;
  if (e.typing !== `label:${e.at}`) remember(e, `label:${e.at}`);
  (section.labels ??= [])[i] = $("#edLabel").value.trim() || null;
  const row = $("#elist .erow[aria-current=true] > span");
  row?.querySelector(".lbl")?.remove();
  if (section.labels[i]) row?.querySelector(".t").before(el("span", { className: "lbl" }, section.labels[i]));
  saveEdit();
});
// A slide's notes, such as "Band drops out", go to the stage screen's Notes box while it is live.
$("#edNote").addEventListener("input", () => {
  const e = app.edit;
  const [si, i] = e.at;
  const section = e.sections[si];
  if (!section) return;
  if (e.typing !== `note:${e.at}`) remember(e, `note:${e.at}`);
  (section.notes ??= [])[i] = $("#edNote").value.trim() || null;
  saveEdit();
});
// The song's operator notes show in Run above its slides, never on a screen.
$("#edOpNote").addEventListener("input", () => {
  const e = app.edit;
  const notes = $("#edOpNote").value.trim();
  e.song = { ...e.song, notes: notes || undefined };
  saveEdit();
});
// A slide's macro, such as starting the sermon timer, runs in the engine each time the slide goes live.
function saveSlideMidi() {
  const e = app.edit;
  const [si, i] = e.at;
  const section = e.sections[si];
  if (!section) return;
  remember(e);
  const kind = $("#edMidiKind").value;
  (section.midi ??= [])[i] = !kind ? null : {
    kind,
    channel: $("#edMidiChannel").value === "" ? 1 : Number($("#edMidiChannel").value),
    number: $("#edMidiNumber").value === "" ? 0 : Number($("#edMidiNumber").value),
    value: $("#edMidiValue").value === "" ? undefined : Number($("#edMidiValue").value),
    mmc: kind === "mmc" ? $("#edMidiMmc").value : undefined,
  };
  saveEdit();
}
for (const id of ["edMidiKind", "edMidiNumber", "edMidiChannel", "edMidiValue", "edMidiMmc"]) {
  $(`#${id}`).addEventListener("change", saveSlideMidi);
}
$("#midiOut")?.addEventListener("change", () => {
  if (!app.midi?.status) return;
  app.midi.status.output = $("#midiOut").value || undefined;
  midiSave(app.midi.status.triggers, app.midi.status.propresenter_map ?? null);
});
$("#edMacro").addEventListener("change", () => {
  const e = app.edit;
  const [si, i] = e.at;
  const section = e.sections[si];
  if (!section) return;
  remember(e);
  (section.fires ??= [])[i] = $("#edMacro").value || null;
  saveEdit();
});
// A disabled slide stays in the song, dimmed in Run, and Next and Back step over it.
$("#edOff").addEventListener("change", () => {
  const e = app.edit;
  const [si, i] = e.at;
  const section = e.sections[si];
  if (!section) return;
  remember(e);
  (section.offs ??= [])[i] = $("#edOff").checked || null;
  renderEditor();
  saveEdit();
});
$("#addSlide").addEventListener("click", () => addSlide(false));
$("#edUndo").addEventListener("click", () => undoEdit(true));
$("#edRedo").addEventListener("click", () => undoEdit(false));
$("#dupSlide").addEventListener("click", () => addSlide(true));
$("#nextBtn").addEventListener("click", () => step(1));
$("#screensDrawer").open = localStorage.getItem("screensDrawer") === "open";
$("#screensDrawer").addEventListener("toggle", () => localStorage.setItem("screensDrawer", $("#screensDrawer").open ? "open" : "shut"));
$$("[data-goto-screens]").forEach((button) => button.addEventListener("click", () => { setMode("setup"); showPane("screens"); }));
$("#pageBtn").addEventListener("click", openPage);
$("#lowerBtn").addEventListener("click", openLower);
$("#lowerShow").addEventListener("click", showLower);
$("#lowerSave").addEventListener("click", savePerson);
$("#lowerTheme").addEventListener("change", () => keepSettings({ lower_third_theme: $("#lowerTheme").value || null }, "The lower thirds' theme"));
for (const id of ["#lowerName", "#lowerSecond"]) $(id).addEventListener("input", renderLower);
$("#lowerTheme").addEventListener("change", renderLowerPreview);
$("#pageShow").addEventListener("click", showPage);
$("#stageNoteText").addEventListener("input", renderStageNote);
$("#stageNoteText").addEventListener("keydown", (event) => { if (event.key === "Enter") { event.preventDefault(); sendStageNote(); } });
$("#stageNoteSend").addEventListener("click", sendStageNote);
$("#stageNoteClear").addEventListener("click", clearStageNote);
$("#timersBtn").addEventListener("click", openTimers);
$("#syncChip").addEventListener("click", (event) => {
  event.stopPropagation();
  if ($("#syncPop").hidden) openSyncPop();
  else closeSyncPop();
});
$("#popSettings").addEventListener("click", () => {
  closeSyncPop();
  setMode("setup");
  showPane("cloud");
});
document.addEventListener("click", (event) => {
  if (!$("#syncPop").hidden && !event.target.closest("#syncPop, #syncChip")) closeSyncPop();
  // While times are recorded, Options stays open so Save is where Record was.
  if (!app.record && !event.target.closest("#itemOpts, #itemOptsBtn")) closeItemOpts();
});
$("#itemOptsBtn").addEventListener("click", (event) => {
  event.stopPropagation();
  if ($("#itemOpts").hidden) openItemOpts();
  else closeItemOpts();
});
$("#macrosBtn").addEventListener("click", openMacros);
$("#sheetMacros").addEventListener("close", leaveMacDraft);
$("#macNewName").addEventListener("input", () => {
  app.macDraft.name = $("#macNewName").value;
  $("#macSave").disabled = app.link !== "up" || !macroDraftReady();
});
$("#macNewName").addEventListener("keydown", (event) => {
  if (event.key === "Enter") { event.preventDefault(); saveMacro(); }
});
$("#macStepAdd").addEventListener("click", addMacroStep);
$("#macSave").addEventListener("click", saveMacro);
$("#macCancel").addEventListener("click", () => {
  leaveMacDraft();
  resetMacDraft();
  app.drawn.macros = "";
  renderMacros();
});
$("#newSongBtn").addEventListener("click", openNewSong);
$("#newSongForm").addEventListener("input", () => { $("#newSongMake").disabled = !$("#newSongTitle").value.trim() || !newSongText(); });
$("#newSongForm").addEventListener("submit", addNewSong);
$("#newPlBtn").addEventListener("click", () => openPlaylistSheet(null));
$("#newSvcBtn").addEventListener("click", openServiceSheet);
$("#svcName").addEventListener("input", renderServiceSheet);
$("#addToBtn").addEventListener("click", () => { if (app.pick.cue) openPlaylistSheet(app.pick.cue); });
$("#plName").addEventListener("input", renderPlaylistSheet);
$("#plFind").addEventListener("input", renderPlaylistSheet);
$("#plFind").addEventListener("keydown", (event) => {
  const first = playlistChoices()[0];
  if (event.key !== "Enter" || !first || app.link !== "up") return;
  event.preventDefault();
  addToPlaylist(first, false);
});
$("#plSwapShow").addEventListener("click", () => {
  app.plSwapOpen = !app.plSwapOpen;
  renderPlaylistSheet();
});
$("#plName").addEventListener("keydown", (event) => { if (event.key === "Enter") { event.preventDefault(); createPlaylist(); } });
$("#plCreate").addEventListener("click", createPlaylist);
$("#plDone").addEventListener("click", () => (app.plFor ? $("#sheetPlaylist").close() : createPlaylist()));
$("#plFolder").addEventListener("keydown", (event) => { if (event.key === "Enter") { event.preventDefault(); createPlaylist(); } });
$("#shelf").addEventListener("dragover", (event) => {
  if (!app.dragging && !app.draggingItem && !app.draggingMedia) return;
  event.preventDefault();
  const over = app.draggingMedia ? event.target.closest?.("[data-bin]") : app.draggingItem ? itemTarget(event) : dropTarget(event).over;
  for (const was of document.querySelectorAll("#shelf .is-over")) if (was !== over) was.classList.remove("is-over");
  over?.classList.add("is-over");
});
$("#shelf").addEventListener("drop", (event) => (app.binDrag || draggingFiles(event) ? null : app.draggingMedia ? mediaDropped(event) : app.draggingItem ? itemDropped(event) : fileDropped(event)));
$("#newBinBtn").addEventListener("click", () => {
  app.namingBin = true;
  app.drawn.shelf = null;
  renderShelf();
});
$("#plDockRows").addEventListener("dragover", (event) => {
  if (!app.draggingItem) return;
  event.preventDefault();
  const over = itemTarget(event);
  for (const was of document.querySelectorAll("#plDockRows .is-over")) if (was !== over) was.classList.remove("is-over");
  over?.classList.add("is-over");
});
$("#plDockRows").addEventListener("drop", (event) => app.draggingItem && itemDropped(event));
$("#plDockRail").addEventListener("click", () => {
  app.dockRail = !app.dockRail;
  localStorage.setItem("dockRail", app.dockRail ? "1" : "0");
  renderDock();
});
$("#cueTitle").addEventListener("dragstart", (event) => {
  if (app.pick.kind !== "bible" || !app.pick.cue || locked() || app.link !== "up") return event.preventDefault();
  app.draggingCue = app.pick.cue;
  event.dataTransfer?.setData("text/plain", cueLabel(app.pick.cue));
  if (event.dataTransfer) event.dataTransfer.effectAllowed = "copy";
});
$("#cueTitle").addEventListener("dragend", endPlaylistDrag);
$("#plDockClose").addEventListener("click", () => {
  dockOn(null);
  renderDock();
});
$("#plDockUp").addEventListener("click", () => stepItem(-1));
$("#plDockDown").addEventListener("click", () => stepItem(1));
DOCK_FITS.addEventListener("change", renderDock);
$("#plUp").addEventListener("click", () => stepItem(-1));
$("#plDown").addEventListener("click", () => stepItem(1));
$("#plHeadAdd").addEventListener("click", addHeader);
$("#headName").addEventListener("change", () => {
  const title = $("#headName").value.trim();
  if (title && title !== app.pick.cue?.title) changeItem((cue) => ({ ...cue, title }));
});
$("#headName").addEventListener("keydown", (event) => { if (event.key === "Enter") $("#headName").blur(); });
$("#headColor").addEventListener("change", () => changeItem((cue) => ({ ...cue, color: $("#headColor").value })));
$("#headRemove").addEventListener("click", () => removeItem());
$("#plRemove").addEventListener("click", () => removeItem());
$("#plTransition").addEventListener("change", setItemTransition);
$("#edGroupMove").addEventListener("change", () => {
  const e = app.edit;
  const section = e.sections[e.at[0]];
  if (section) setEditGroupMove(e, section, moveOf($("#edGroupMove").value));
});
$("#edMove").addEventListener("change", () => {
  const e = app.edit;
  const [si, i] = e.at;
  if (!e.sections[si]) return;
  remember(e);
  (e.sections[si].moves ??= [])[i] = moveOf($("#edMove").value);
  renderEditor();
  saveEdit();
});
$("#plArr").addEventListener("change", setItemArrangement);
$("#edArrPick").addEventListener("change", () => { app.edit.arrEdit = $("#edArrPick").value || null; renderEditor(); });
$("#edArrNew").addEventListener("click", newArrangement);
$("#edArrName").addEventListener("keydown", (event) => { if (event.key === "Enter") { event.preventDefault(); newArrangement(); } });
$("#plTrack").addEventListener("change", setItemTrack);
$("#plRecord").addEventListener("click", recordTimes);
$("#importBtn").addEventListener("click", () => $("#sheetImportPick").showModal());
function chooseImport(kind) {
  const input = $("#importFile");
  input.accept = IMPORT_ACCEPT[kind];
  input.value = "";
  input.click();
}
for (const button of document.querySelectorAll("#impKinds [data-import]")) {
  button.addEventListener("click", () => {
    $("#sheetImportPick").close();
    chooseImport(button.dataset.import);
  });
}
$("#importSndBtn").addEventListener("click", () => chooseImport("audio"));
$("#impFolder").addEventListener("click", importFolder);
$("#impProLibrary").addEventListener("click", bringOver);
$("#welcomeClose").addEventListener("click", closeWelcome);
$("#welcomeOpen").addEventListener("click", () => tuckWelcome(false));
$("#welcomeSkip").addEventListener("click", closeWelcome);
$("#welcomeUse").addEventListener("click", welcomeUse);
$("#keysWelcome").addEventListener("click", openWelcome);
// Files picked, or dragged in from the Finder, come in the same way.
function importFiles(files) {
  if (files.length > 1) importBatch(files);
  else if (files.length) importPicked(files[0]);
}
$("#importFile").addEventListener("change", () => importFiles([...$("#importFile").files]));
const draggingFiles = (event) => event.dataTransfer?.types.includes("Files") && !document.querySelector("dialog[open]");
document.addEventListener("dragover", (event) => {
  if (!draggingFiles(event)) return;
  event.preventDefault();
  event.dataTransfer.dropEffect = "copy";
  document.body.classList.add("filedrag");
});
document.addEventListener("dragleave", (event) => { if (!event.relatedTarget) document.body.classList.remove("filedrag"); });
document.addEventListener("drop", (event) => {
  document.body.classList.remove("filedrag");
  const files = draggingFiles(event) ? [...event.dataTransfer.files] : null;
  const cues = app.binDrag ?? dockCues(event);
  if (!files && !cues) return;
  event.preventDefault();
  if (files && heldByLock()) return endBinDrag();
  const target = binTarget(event, cues);
  endBinDrag();
  if (target) return binDropped(target.into, cues, files);
  if (files && event.target.closest?.("#mediaBin")) return importDropped(files).then(({ cues: got }) => {
    if (!got.length) return;
    if (got.length === 1) return nameFresh(got[0].media, "bin", cueLabel(got[0]));
    toast(`Brought ${got.length} file${got.length === 1 ? "" : "s"} into the library`);
  });
  if (files) importFiles(files);
});
document.addEventListener("dragover", (event) => {
  const files = draggingFiles(event);
  const cues = app.binDrag ?? dockCues(event);
  if (!cues && !files) return (app.draggingCue || app.draggingMedia) && markDrop(null);
  const target = binTarget(event, cues);
  markDrop(target ?? (files && event.target.closest?.("#mediaBin") ? { over: $("#mediaBin"), mark: "drop-on" } : null));
  if (!target) return;
  event.preventDefault();
  if (event.dataTransfer) event.dataTransfer.dropEffect = "copy";
});
document.addEventListener("keydown", (event) => {
  if (event.key !== "Escape" || !app.binDrag) return;
  event.stopImmediatePropagation();
  endBinDrag();
}, true);
document.addEventListener("dragleave", (event) => { if (!event.relatedTarget) markDrop(null); });
$("#binFold").addEventListener("click", () => {
  bin.shut = !bin.shut;
  localStorage.setItem("binShut", bin.shut ? "1" : "0");
  renderBin();
});
$("#binTabs").addEventListener("click", (event) => {
  const tab = event.target.closest("[data-bintab]")?.dataset.bintab;
  if (!tab) return;
  bin.tab = tab;
  bin.chosen.clear();
  localStorage.setItem("binTab", tab);
  renderBin();
});
$("#binSize").addEventListener("pointerdown", (event) => {
  const handle = event.currentTarget;
  const top = event.clientY;
  const was = bin.height;
  handle.setPointerCapture(event.pointerId);
  const move = (moved) => sizeBin(was + top - moved.clientY);
  handle.addEventListener("pointermove", move);
  handle.addEventListener("pointerup", () => handle.removeEventListener("pointermove", move), { once: true });
});
$("#binSize").addEventListener("keydown", (event) => {
  const step = { ArrowUp: 1, ArrowDown: -1 }[event.key];
  if (!step) return;
  event.preventDefault();
  sizeBin(bin.height + step * (event.shiftKey ? 64 : 16));
});
sizeBin(bin.height);
$("#batchDone").addEventListener("click", () => $("#sheetBatch").close());
$("#batchSave").addEventListener("click", saveBringReport);
$("#batchShow").addEventListener("click", (event) => {
  const button = event.target.closest("button[data-show]");
  if (!button || !app.batch) return;
  app.batch.show = button.dataset.show;
  renderBatch();
});
$("#batchCancel").addEventListener("click", cancelBring);
$("#batchRest").addEventListener("click", () => retryBring(true));
$("#shelfReport").addEventListener("click", reopenReport);
$("#edReport").addEventListener("click", () => {
  if (closeEditor()) reopenReport();
});
$("#sheetBatch").addEventListener("cancel", (event) => {
  if (!app.batch?.running && !app.batch?.retrying) return;
  event.preventDefault();
  cancelBring();
});
$("#batchDupes").addEventListener("click", () => { $("#sheetBatch").close(); openDuplicates(); });
$("#dupesBtn").addEventListener("click", openDuplicates);
$("#dupesUndo").addEventListener("click", undoMerge);
$("#fillBtn").addEventListener("click", () => {
  $("#fillFind").value = "";
  $("#fillPick").hidden = false;
  $("#fillBtn").hidden = true;
  renderFill();
  $("#fillFind").focus();
});
$("#fillFind").addEventListener("input", renderFill);
$("#relinkBtn").addEventListener("click", () => pickRelink(app.pick.cue));
$("#relinkFile").addEventListener("change", () => relinkPicked(app.relinkFor, $("#relinkFile").files[0]));
$("#relinkAllBtn").addEventListener("click", () => {
  $("#relinkFolder").value = "";
  $("#relinkFolder").click();
});
$("#relinkFolder").addEventListener("change", () => relinkFolder([...$("#relinkFolder").files]));
$("#songImport").addEventListener("click", () => importNow(
  (imp) => imp.preview?.exists ? invoke("song_replace", { song: imp.preview.song }) : invoke("song_file_import", imp.bytes, { headers: { "x-format": imp.kind } }),
  "#sheetSong", "#songErr", "songs", (song) => ({ kind: "song", song: song.id })));
$("#pptxImport").addEventListener("click", () => importNow(importDeck, "#sheetPptx", "#pptxErr", mediaShelfFor(app.importing?.kind), (item) => ({ kind: "media", media: item.id })));
$("#themeImportBtn").addEventListener("click", () => { $("#themeFile").value = ""; $("#themeFile").click(); });
$("#themeFile").addEventListener("change", () => { const file = $("#themeFile").files[0]; if (file) pickThemeFile(file); });
$("#thName").addEventListener("input", () => themeInput((t) => { t.name = $("#thName").value; }));
$("#edFollow").addEventListener("change", () => { app.edit.follow = $("#edFollow").checked; renderEditor(); saveEdit(); });
for (const [id, by] of [["#edKeyDown", -1], ["#edKeyUp", 1]]) {
  $(id).addEventListener("click", () => { app.edit.transpose += by; renderEditor(); saveEdit(); });
}
$("#thBg").addEventListener("input", () => themeInput((t) => { t.background = $("#thBg").value; }));
$("#thColor").addEventListener("input", () => themeInput((t) => { t.text.color = $("#thColor").value; }));
$("#thFont").addEventListener("change", () => themeInput((t) => {
  const value = $("#thFont").value;
  if (value.startsWith("installed:")) t.text.font_name = value.slice("installed:".length);
  else {
    t.text.font = value;
    delete t.text.font_name;
  }
}));
$("#thSize").addEventListener("input", () => themeInput((t) => { t.text.size = $("#thSize").valueAsNumber; }));
$("#thMargin").addEventListener("input", () => themeInput((t) => { t.text.margin = $("#thMargin").valueAsNumber; }));
$("#thCaps").addEventListener("change", () => themeInput((t) => {
  if ($("#thCaps").checked) t.text.all_caps = true;
  else delete t.text.all_caps;
}));
$$("#thFace [data-v]").forEach((button) => button.addEventListener("click", () => themeInput((t) => {
  if (t.text[button.dataset.v]) delete t.text[button.dataset.v];
  else t.text[button.dataset.v] = true;
})));
$("#thSpacing").addEventListener("input", () => themeInput((t) => {
  const percent = Math.round($("#thSpacing").valueAsNumber * 100);
  if (Number.isNaN(percent) || percent === SPACING_DEFAULT) delete t.text.line_spacing;
  else t.text.line_spacing = percent;
}));
$$("#thAlign [data-v]").forEach((button) => button.addEventListener("click", () => themeInput((t) => { t.text.align = button.dataset.v; })));
$$("#thPosition [data-v]").forEach((button) => button.addEventListener("click", () => themeInput((t) => { t.text.position = button.dataset.v; })));
$$("#thCopyright [data-v]").forEach((button) => button.addEventListener("click", () => themeInput((t) => {
  if (button.dataset.v) t.copyright = button.dataset.v;
  else delete t.copyright;
})));
const translationInput = () => themeInput((t) => {
  const on = $("#thTrOn").checked;
  $("#thTrSize").disabled = $("#thTrColor").disabled = !on;
  if (on) t.translation = { size: $("#thTrSize").valueAsNumber, color: $("#thTrColor").value };
  else delete t.translation;
});
$("#thTrOn").addEventListener("change", translationInput);
$("#thTrSize").addEventListener("input", translationInput);
$("#thTrColor").addEventListener("input", translationInput);
$("#ccliLicence").addEventListener("change", saveLicence);
for (const name of Object.keys(EFFECTS)) {
  const effect = () => themeInput((t) => { setEffect(t, name, $(`#th${name}On`).checked, $(`#th${name}`).valueAsNumber, $(`#th${name}Color`).value); });
  $(`#th${name}On`).addEventListener("change", () => { $(`#th${name}`).disabled = $(`#th${name}Color`).disabled = !$(`#th${name}On`).checked; effect(); });
  $(`#th${name}`).addEventListener("input", effect);
  $(`#th${name}Color`).addEventListener("input", effect);
}
$("#themeSave").addEventListener("click", saveTheme);
$("#bibleImportBtn").addEventListener("click", () => { $("#bibleFile").value = ""; $("#bibleFile").click(); });
$("#bibleFile").addEventListener("change", () => { const files = [...$("#bibleFile").files]; if (files.length) pickBibleFiles(files); });
for (const field of ["#bibleName", "#bibleAbbr", "#bibleLicense"]) $(field).addEventListener("input", renderBibleSheet);
$("#bibleImport").addEventListener("click", importBible);
$("#msgNewBtn").addEventListener("click", () => { app.msgEdit = null; app.msgNew = true; $("#msgNewName").value = ""; $("#msgNewText").value = ""; $("#msgNewLine2").value = ""; sheetError($("#msgNewErr"), null); renderPage(); $("#msgNewName").focus(); });
$("#msgEdit").addEventListener("click", editMessage);
$("#msgCancel").addEventListener("click", clearMessageForm);
for (const id of ["#msgNewName", "#msgNewText"]) $(id).addEventListener("input", renderPage);
$("#msgNewText").addEventListener("keydown", (event) => { if (event.key === "Enter") { event.preventDefault(); saveMessage(); } });
$("#msgSave").addEventListener("click", saveMessage);
$("#msgDelete").addEventListener("click", deleteMessage);
$("#msgStarter").addEventListener("click", addNurseryMessage);
for (const button of $$("#timKinds button")) button.addEventListener("click", () => { app.timKind = button.dataset.kind; renderTimerNew(); $("#timNewName").focus(); });
for (const id of ["#timNewName", "#timNewValue"]) {
  $(id).addEventListener("input", renderTimerNew);
  $(id).addEventListener("keydown", (event) => { if (event.key === "Enter") { event.preventDefault(); addTimer(); } });
}
$("#timAdd").addEventListener("click", addTimer);
$("#timCancel").addEventListener("click", clearTimerForm);
$("#timStarter").addEventListener("click", addSermonTimer);
for (const button of document.querySelectorAll("[data-close]")) button.addEventListener("click", () => button.closest("dialog").close(button.dataset.close));
$("#backBtn").addEventListener("click", () => step(-1));
$("#putBackBtn").addEventListener("click", () => putBack());
$("#runFromBtn").addEventListener("click", runFromPlaylist);
$("#themeBtn").addEventListener("click", () => chooseAppearance(getComputedStyle(document.documentElement).colorScheme === "dark" ? "light" : "dark"));
for (const button of document.querySelectorAll("#lookSeg [data-appearance]")) button.addEventListener("click", () => chooseAppearance(button.dataset.appearance));
for (const button of document.querySelectorAll(".modes [data-mode]")) button.addEventListener("click", () => setMode(button.dataset.mode));
for (const button of document.querySelectorAll(".snav [data-pane]")) button.addEventListener("click", () => showPane(button.dataset.pane));
$("#followForm").addEventListener("submit", followSet);
$("#followStop").addEventListener("click", () => followDo("follow_stop"));
$("#followAct").addEventListener("click", () => (app.follow?.state === "following" ? takeOver() : followDo("follow_resume")));
document.addEventListener("click", (event) => {
  const link = event.target.closest?.("[data-link]");
  if (link) openLink(link.dataset.link);
});
invoke("app_version").then((version) => { $("#aboutVersion").textContent = version; }, () => {});
$("#ccliImport").addEventListener("click", () => chooseImport("songselect"));
$("#ccliExport").addEventListener("click", exportUsage);

setAppearance(localStorage.getItem("appearance"));
app.folded = new Set(storedNames(localStorage.getItem("folded")));
app.plShut = new Set(storedNames(localStorage.getItem("plShut")));
app.dock = localStorage.getItem("dock");
app.shuffle = localStorage.getItem("shuffle") === "true";
$("#advSel").addEventListener("change", setAdvance);
$("#plMacro").addEventListener("change", setItemMacro);
app.props = storedNames(localStorage.getItem("props") ?? JSON.stringify([localStorage.getItem("prop")]));
$("#propCorner").value = localStorage.getItem("propCorner") ?? "";
loadLiveFrom();
$("#troubleShow").addEventListener("click", () => invoke("engine_trouble_show"));
invoke("engine_restarts").then((restarts) => { app.restarts = restarts; renderLink(); }, () => {});
$("#restartEngine").addEventListener("click", async () => {
  $("#restartEngine").disabled = true;
  put($("#footText"), "Restarting the screens");
  try {
    await invoke("engine_restart");
  } catch (fault) {
    toast(faultText(fault));
  } finally {
    $("#restartEngine").disabled = false;
  }
});
for (const button of document.querySelectorAll("#thumbSeg [data-thumbs]")) button.addEventListener("click", () => setThumbs(button.dataset.thumbs));
$("#thumbRange").addEventListener("input", () => setThumbs($("#thumbRange").value));
setThumbs(localStorage.getItem("thumbs"));
$("#lockForm").addEventListener("submit", lockNow);
$("#lockChip").addEventListener("click", openUnlock);
$("#unlockForm").addEventListener("submit", unlock);
loadLock();
renderLink();
renderLive();
renderThemes();
renderShelf();
poll();
setInterval(poll, POLL_MS);
setInterval(() => { if (app.mode === "setup" && app.pane === "ndi") loadNdi(false); }, 2000);
setInterval(() => { if (app.mode === "setup" && app.pane === "screens") loadNeeds(); }, 2000);
setInterval(() => { if (app.mode === "setup" && app.pane === "remote") loadMidiStatus(); }, 1000);
$("#ndiForm").addEventListener("submit", ndiSave);
$("#soundOutput").addEventListener("change", soundChoose);
$("#videoSoundOutput").addEventListener("change", soundChoose);
$("#soundPair").addEventListener("change", soundChoose);
$("#videoSoundPair").addEventListener("change", soundChoose);
$("#singerInput").addEventListener("change", singerChoose);
$("#singerChannel").addEventListener("change", singerChoose);
$("#singerSwitch").addEventListener("click", singerSwitch);
setInterval(() => { if (app.link === "up" && app.mode === "setup" && app.pane === "sound" && !app.singerBusy) loadSinger(); }, 250);
setInterval(() => { if (app.link === "up" && app.mode === "run") loadHeard(); else renderHeard(); }, 500);
setInterval(refreshDecklink, 2000);
$("#dlForm").addEventListener("submit", dlSave);
setInterval(loadOutputs, 3000);
// Displays are cheap to read; sound outputs run FFmpeg and System Information, so they're read only while one is chosen.
loadSound();
setInterval(() => { if (app.link === "up") loadDisplays(); }, 2000);
setInterval(() => { if (app.link === "up" && (!app.sound || app.sound.fault || app.sound.chosen || app.sound.video || (app.mode === "setup" && app.pane === "sound"))) loadSound(); }, 10000);
$("#lostOut").addEventListener("click", (event) => { setMode("setup"); showPane(event.currentTarget.dataset.pane); });
$$("#dlForm select").forEach((select) => select.addEventListener("change", () => {
  const row = select.closest("[data-feed]");
  row.dataset.picked = "true";
  dlRow(row.dataset.feed);
}));

// The update chip offers a newer LivePresenter; one press installs it once nothing is live and every output is off, then reopens the app, and another puts it off.
const UPDATE_TEXT = {
  checking: () => "Checking for updates…",
  current: (status) => `LivePresenter ${status.version} is up to date`,
  available: (status) => `Update to ${status.version}`,
  downloading: (status) => `Downloading ${status.version}${status.percent == null ? "…" : ` · ${status.percent}%`}`,
  verifying: (status) => `Verifying ${status.version}…`,
  waiting: (status) => `${status.version} installs once nothing is live and the outputs are off`,
  put_off: (status) => `Update to ${status.version} is ready`,
  installing: (status) => `Installing ${status.version}…`,
  failed: (status) => status.reason,
};
const UPDATE_PRESS = { available: "update_install", waiting: "update_put_off", put_off: "update_install", failed: "update_check" };
const UPDATE_CURRENT_MS = 6000;
async function pollUpdate() {
  const status = await invoke("update_status").catch(() => ({ state: "idle" }));
  if (status.state !== "current") app.updateCurrentSince = null;
  else app.updateCurrentSince ??= Date.now();
  app.update = status;
  const text = UPDATE_TEXT[status.state];
  const chip = $("#updateChip");
  chip.hidden = !text || (status.state === "current" && Date.now() - app.updateCurrentSince > UPDATE_CURRENT_MS);
  if (!text) return;
  chip.dataset.state = status.state;
  $("#updateText").textContent = text(status);
  chip.disabled = !UPDATE_PRESS[status.state];
  const waits = "It waits until nothing is on screen, playing, recording or streaming, and no screen is on a display, DeckLink or NDI";
  chip.title = { available: `Download it and reopen LivePresenter. ${waits}`, waiting: `Press to put it off. ${waits}`, put_off: `Install it and reopen LivePresenter. ${waits}`, failed: "Check again" }[status.state] ?? "";
}
$("#updateChip").addEventListener("click", () => {
  const command = UPDATE_PRESS[app.update?.state];
  if (command) invoke(command).then(pollUpdate, () => {});
});
function openUpdateQuit() {
  sheetError($("#updateErr"), null);
  $("#updateH").textContent = `Install ${app.update?.version ?? "the update"} before quitting?`;
  if (!$("#sheetUpdate").open) $("#sheetUpdate").showModal();
}
async function updateQuit(install) {
  const buttons = $$("#sheetUpdate footer button");
  for (const button of buttons) button.disabled = true;
  try {
    await invoke("update_quit", { install });
  } catch (fault) {
    sheetError($("#updateErr"), fault);
  }
  for (const button of buttons) button.disabled = false;
}
$("#updateQuit").addEventListener("click", () => updateQuit(false));
$("#updateInstallQuit").addEventListener("click", () => updateQuit(true));
pollUpdate();
setInterval(pollUpdate, POLL_MS);
