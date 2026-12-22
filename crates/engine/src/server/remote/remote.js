"use strict";
const $ = (id) => document.getElementById(id);
const PICKED = "livepresenter.playlist";
let polling = null;
let shown = null;
let list = null;
let tappable = [];
let listed = null;
let from = null;
let looks = null;
let look = null;
let props = null;
let up = [];
let sheet = null;

// The booth's answer, or null when none comes.
async function call(path, body) {
  const init = { method: body === undefined ? "GET" : "POST", credentials: "same-origin" };
  if (body !== undefined) {
    init.headers = { "Content-Type": "application/json" };
    init.body = JSON.stringify(body);
  }
  return fetch(path, init).catch(() => null);
}

async function read(path) {
  const response = await call(path);
  return response?.ok ? response.json().catch(() => null) : null;
}

function signedOut() {
  clearInterval(polling);
  polling = null;
  $("lost").textContent = "";
  shown = null;
  listed = null;
  looks = null;
  props = null;
  $("remote").hidden = true;
  $("signin").hidden = false;
  $("pin").focus();
}

// A screen reader reads out whatever is written to the live parts of the page, so a poll writes only what changed.
function put(id, text) {
  if ($(id).textContent !== text) $(id).textContent = text;
}

function show(now) {
  $("signin").hidden = true;
  $("remote").hidden = false;
  const control = now.role === "control";
  document.body.classList.toggle("stage", !control);
  $("operate").hidden = !control;
  put("clock", now.clock ?? "");
  put("live", now.live ?? "Nothing is live");
  $("live").hidden = !!now.chords;
  $("chords").hidden = !now.chords;
  if (sheet !== (now.chords ?? "")) {
    sheet = now.chords ?? "";
    $("chords").replaceChildren(...(sheet ? chordSheet(sheet) : []));
  }
  put("message", now.message ?? "");
  $("message").hidden = !now.message;
  put("timer", now.timer ? `${now.timer.name} ${now.timer.text}` : "");
  $("timer").hidden = !now.timer;
  $("timer").classList.toggle("over", (now.timer?.seconds ?? 0) < 0);
  put("videoLeft", now.video_left ? `Video ${now.video_left}` : "");
  $("videoLeft").hidden = !now.video_left;
  put("upNext", now.up_next ?? "");
  $("upNextBox").hidden = !now.up_next;
  put("next", now.next ?? "—");
  put("notes", now.notes ?? "");
  $("notesBox").hidden = !now.notes;
  const known = now.slide != null && now.slides != null && now.slide < now.slides;
  put("where", known ? `${now.slide + 1} of ${now.slides}` : "");
  from = now.from ?? null;
  look = now.look ?? null;
  if (control && (looks === null || (look && !looks.some((one) => one.id === look)))) loadLooks();
  else markLook();
  up = now.props ?? [];
  if (control && props === null) loadProps();
  else markProps();
  if (control && listed === null) loadPlaylists();
  else if (control && from && from.playlist !== shown) openPlaylist(from.playlist);
  else if (control && shown && now.list && now.list !== list) openPlaylist(shown);
  else mark();
  if (!polling) polling = setInterval(refresh, 1500);
}

// Each chord sits over the words it falls on, and the pair wraps as one so a narrow phone never
// parts a chord from its syllable.
function chordSheet(chorded) {
  const pair = (chord, words) => {
    const both = document.createElement("span");
    const above = document.createElement("b");
    const under = document.createElement("span");
    both.className = "pair";
    above.textContent = chord || "\u00a0";
    under.textContent = words || "\u00a0";
    both.append(above, under);
    return both;
  };
  return chorded.split("\n").map((line) => {
    const row = document.createElement("div");
    const parts = line.split(/\[([^\]]*)\]/);
    row.className = "line";
    if (parts[0]) row.append(pair("", parts[0]));
    for (let at = 1; at < parts.length; at += 2) row.append(pair(parts[at], parts[at + 1]));
    return row;
  });
}

async function answer(response) {
  if (!response) {
    $("err").textContent = "No answer from the booth. Check what is live before tapping again.";
    return;
  }
  if (response.status === 401) return signedOut();
  const body = await response.json().catch(() => ({}));
  if (!response.ok) {
    $("err").textContent = body.error ?? body.detail ?? "That didn't work";
    return;
  }
  $("err").textContent = "";
  show(body);
}

async function refresh() {
  polling ??= setInterval(refresh, 1500);
  try {
    const response = await call(shown ? `/state?playlist=${encodeURIComponent(shown)}` : "/state");
    if (response?.status === 401) return signedOut();
    if (!response?.ok) throw new Error("no state");
    const now = await response.json();
    $("lost").textContent = "";
    show(now);
  } catch {
    $("lost").textContent = "Can't reach the booth";
  }
}

async function loadPlaylists() {
  listed = [];
  listed = (await read("/playlists"))?.playlists ?? null;
  if (!listed) return;
  const pick = $("playlistPick");
  pick.replaceChildren(...listed.map(({ id, name }) => new Option(name, id)));
  const known = (id) => id && listed.some((one) => one.id === id);
  const first = [from?.playlist, localStorage.getItem(PICKED), listed[0]?.id].find(known);
  if (first) openPlaylist(first);
}

async function openPlaylist(id) {
  shown = id;
  $("playlistPick").value = id;
  const found = await read(`/playlist?playlist=${encodeURIComponent(id)}`);
  if (shown !== id) return;
  list = found?.list ?? "";
  if (!found) return;
  tappable = found.items;
  $("items").replaceChildren(
    ...tappable.map(({ title, inert }, at) => {
      const item = document.createElement("li");
      if (inert === "header") {
        item.className = "label";
        item.textContent = title;
        return item;
      }
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = title;
      button.dataset.at = at;
      button.disabled = inert === "placeholder";
      item.append(button);
      return item;
    }),
  );
  mark();
}

async function loadLooks() {
  looks = [];
  looks = (await read("/looks"))?.looks ?? null;
  if (!looks) return;
  $("looks").replaceChildren(
    ...looks.map(({ id, name }) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = name;
      button.dataset.look = id;
      return button;
    }),
  );
  markLook();
}

function markLook() {
  for (const button of $("looks").querySelectorAll("button")) {
    button.setAttribute("aria-pressed", String(button.dataset.look === look));
  }
}

async function loadProps() {
  props = [];
  props = (await read("/props"))?.props ?? null;
  if (!props) return;
  $("props").replaceChildren(
    ...props.map(({ id, name }) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = name;
      button.dataset.prop = id;
      return button;
    }),
  );
  markProps();
}

function markProps() {
  for (const button of $("props").querySelectorAll("button")) {
    button.setAttribute("aria-pressed", String(up.includes(button.dataset.prop)));
  }
}

function mark() {
  const at = from && from.playlist === shown ? String(from.at) : null;
  for (const button of $("items").querySelectorAll("button")) {
    const live = button.dataset.at === at;
    button.classList.toggle("live", live);
    if (live) button.setAttribute("aria-current", "true");
    else button.removeAttribute("aria-current");
  }
}

$("signin").addEventListener("submit", async (event) => {
  event.preventDefault();
  const response = await fetch("/login", {
    method: "POST",
    credentials: "same-origin",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ pin: $("pin").value }),
  }).catch(() => null);
  if (response?.ok) {
    $("pin").value = "";
    $("signinErr").textContent = "";
    return refresh();
  }
  const body = response ? await response.json().catch(() => ({})) : { error: "Can't reach the booth. Try again." };
  $("signinErr").textContent = body.error ?? "Couldn't pair this phone";
});

$("playlistPick").addEventListener("change", (event) => {
  localStorage.setItem(PICKED, event.target.value);
  openPlaylist(event.target.value);
});

$("items").addEventListener("click", async (event) => {
  const button = event.target.closest("button");
  if (!button || !shown) return;
  const at = Number(button.dataset.at);
  answer(await call("/go", { playlist: shown, at, item: tappable[at].item }));
});

$("looks").addEventListener("click", async (event) => {
  const button = event.target.closest("button");
  if (button) answer(await call("/look", { look: button.dataset.look }));
});

$("props").addEventListener("click", async (event) => {
  const button = event.target.closest("button");
  if (button) answer(await call("/prop", { media: button.dataset.prop }));
});

for (const button of $("clears").querySelectorAll("button")) {
  const layers = button.dataset.layers === "all" ? "all" : [button.dataset.layers];
  button.addEventListener("click", async () => answer(await call("/clear", { layers })));
}

$("back").addEventListener("click", async () => answer(await call("/back", {})));
$("forward").addEventListener("click", async () => answer(await call("/next", {})));

refresh();
