"use strict";

// A church's own looks: what the audience, stream and stage screens each show, kept under a name after the
// four built in. The Live column's Looks row switches to any of them, as macros, Companion and the phone
// remote do; its sheet makes, renames, orders and deletes the church's own.

const own = {
  // The stored looks: null until they load, then { list } or { fault }.
  stored: null,
  // The look being made or changed; `opened` is it as stored, or null for a new one.
  draft: null,
  opened: null,
  busy: false,
};
const STAGE_WORDS = { slides: "slides", chords: "chords", notes: "the stage note", audience: "the audience screen", blank: "nothing" };

async function loadLooks() {
  try {
    own.stored = { list: (await invoke("looks")).looks };
  } catch (fault) {
    own.stored = { fault };
  }
  renderLookRow(app.link === "up" && !app.sending && app.live !== null);
  renderLooks();
}

function ownLooks() {
  return own.stored?.list ?? [];
}

// Every look by id and name, built in first, for the row and a macro's Use look step.
function everyLook() {
  return [...LOOKS, ...ownLooks()].map(({ id, name }) => ({ id, name }));
}

function layerWords(layers) {
  const on = Object.entries(LAYER_NAMES).filter(([layer]) => layers[layer]).map(([, name]) => name.toLowerCase());
  return on.length === Object.keys(LAYER_NAMES).length ? "everything" : on.length ? on.join(", ") : "nothing";
}

// The stage layouts to pick from, with `chosen` among them once it's deleted.
function layoutNames(chosen) {
  const list = stl.stored?.list;
  const names = (list ?? []).map(({ id, name }) => [id, name]);
  if (chosen && !names.some(([id]) => id === chosen)) names.push([chosen, list ? `${chosen} (deleted)` : chosen]);
  return names;
}

function lookWhat(look) {
  const layout = (id) => layoutNames(id).find(([known]) => known === id)?.[1];
  return [`Audience: ${layerWords(look.audience)}`, `stream: ${layerWords(look.stream)}`, `stage: ${STAGE_WORDS[look.stage] ?? look.stage}`,
    ...(look.stage_layout ? [`stage layout: ${layout(look.stage_layout)}`] : []),
    ...(look.stage_two_layout ? [`Stage 2 layout: ${layout(look.stage_two_layout)}`] : [])].join("; ");
}

// The look the screens show, as the engine tells Companion: the church's own whose every screen matches,
// else a built-in one whose audience and stream match.
function lookShowing(screens = app.screens) {
  const mine = ownLooks().find((look) => sameLayers(look.audience, screens.look.audience) && sameLayers(look.stream, screens.look.stream)
    && look.stage === screens.look.stage && (look.stage_layout ?? null) === (screens.stage_layout ?? null)
    && (look.stage_two_layout ?? null) === (screens.stage_two_layout ?? null));
  return mine?.id ?? LOOKS.find((look) => sameLayers(look.audience, screens.look.audience) && sameLayers(look.stream, screens.look.stream))?.id;
}

function renderLookRow(ready) {
  const row = $("#lookRow");
  const looks = [...LOOKS, ...ownLooks()];
  const key = JSON.stringify(ownLooks());
  if (row.dataset.key !== key) {
    row.dataset.key = key;
    row.replaceChildren(...looks.map((look) => {
      const button = el("button", { type: "button", className: "tog", title: look.what ?? lookWhat(look) },
        el("span", { className: "lamp", ariaHidden: "true" }), el("span", { className: "tt" }, look.name));
      button.dataset.look = look.id;
      button.addEventListener("click", () => pickLook(look));
      return button;
    }));
  }
  const showing = lookShowing();
  for (const button of row.children) {
    button.disabled = !ready;
    button.setAttribute("aria-pressed", String(button.dataset.look === showing));
  }
  const name = looks.find((look) => look.id === showing)?.name ?? "Mixed";
  $("#lookChip").hidden = showing === "everything";
  put($("#lookChipText"), `Look: ${name}`);
  $("#lookChip").title = `The screens show the ${name} look, not Everything`;
  $("#lookChipX").disabled = !ready;
}

const LOOK_SAYS = {
  everything: "Every screen shows everything again.",
  words: "The room and stream now show words only.",
  room: "Stream now shows the room only.",
  stream: "The room's screen now shows nothing; the stream shows everything.",
};

// A look picked in the row says what it changed for 6 s. Put back keeps the look with the rest of what the
// screens show, so Z or the toast's Undo puts it back as it does a slide, a misclick on Room only included.
async function pickLook(look) {
  const was = lookShowing();
  if (was === look.id && !app.screens.look.words_cleared) return;
  if (await send({ area: "live", type: "use_look", look: look.id })) return;
  const backName = everyLook().find((one) => one.id === was)?.name ?? "the screens as they were";
  toast(`${LOOK_SAYS[look.id] ?? `The screens now show ${look.name}.`} Z puts back ${backName}.`, true, null, "Undo", 6000);
}

// A new look starts from what the screens show now, so setting the screens by hand and saving keeps it.
function newLook() {
  const screens = app.screens;
  own.opened = null;
  own.draft = {
    id: "", name: "", place: 0, audience: { ...screens.look.audience }, stream: { ...screens.look.stream }, stage: screens.look.stage,
    ...(screens.stage_layout ? { stage_layout: screens.stage_layout } : {}),
    ...(screens.stage_two_layout ? { stage_two_layout: screens.stage_two_layout } : {}),
    audience_screens: (screens.audience_screens ?? []).map((screen) => ({ ...screen, layers: { ...screen.layers } })),
    ...(screens.audience_theme ? { audience_theme: screens.audience_theme } : {}),
    ...(screens.stream_theme ? { stream_theme: screens.stream_theme } : {}),
  };
  $("#lookName").value = "";
  sheetError($("#lookFormErr"), null);
  renderLooks();
}

function changeLook(look) {
  own.opened = look;
  own.draft = structuredClone(look);
  $("#lookName").value = look.name;
  sheetError($("#lookFormErr"), null);
  renderLooks();
  $("#lookName").focus();
}

async function openLooks() {
  if (app.link !== "up") return;
  sheetError($("#lookErr"), null);
  $("#sheetLooks").showModal();
  newLook();
  await Promise.all([loadLooks(), loadStageLayouts()]);
  renderLooks();
}

function layerChecks(box, layers) {
  redraw(box, ...Object.entries(LAYER_NAMES).map(([layer, name]) => {
    const button = el("button", { className: "check", type: "button" }, name);
    button.dataset.layer = layer;
    button.setAttribute("aria-pressed", String(!!layers[layer]));
    button.addEventListener("click", () => {
      layers[layer] = !layers[layer];
      renderLooks();
    });
    return button;
  }));
}

function layoutPick(pick, chosen) {
  pick.replaceChildren(el("option", { value: "" }, "Its own arrangement"),
    ...layoutNames(chosen).map(([value, name]) => el("option", { value }, name)));
  pick.value = chosen ?? "";
}

function renderLooks() {
  if (!$("#sheetLooks").open || !own.draft) return;
  const looks = ownLooks();
  const up = app.link === "up" && !own.busy;
  emptyInto("look", !own.stored ? ["Loading", ""] : own.stored.fault ? ["Can't read the looks", faultText(own.stored.fault)]
    : !looks.length ? ["No looks of your own yet", "Set the screens as you want them, name the look below and save it."] : null);
  const key = JSON.stringify([looks, up, (stl.stored?.list ?? []).map((one) => [one.id, one.name])]);
  const list = $("#lookList");
  if (list.dataset.key !== key) {
    list.dataset.key = key;
    list.replaceChildren(...looks.map((look, at) => {
      const act = (name, text, run, off) => {
        const button = el("button", { className: "btn sm", type: "button", disabled: !up || off, ariaLabel: `${text} ${look.name}` }, text);
        button.dataset.act = name;
        button.addEventListener("click", run);
        return button;
      };
      const row = el("div", {},
        el("div", { className: "grow" }, el("div", { className: "k" }, look.name), el("div", { className: "v" }, lookWhat(look))),
        idTag(look.id),
        act("up", "Up", () => moveLook(at, -1), at === 0),
        act("down", "Down", () => moveLook(at, 1), at === looks.length - 1),
        act("edit", "Edit", () => changeLook(look)),
        act("delete", "Delete", () => deleteLook(look)));
      row.dataset.look = look.id;
      return row;
    }));
  }
  const draft = own.draft;
  $("#lookFormLab").textContent = own.opened ? `Change ${own.opened.name}` : "New look";
  layerChecks($("#lookAudience"), draft.audience);
  layerChecks($("#lookStream"), draft.stream);
  const extras = $("#lookScreens");
  extras.replaceChildren(...(draft.audience_screens ?? []).map((screen) => {
    const box = el("div", { className: "checks", role: "group", ariaLabel: `${screen.name} shows` });
    layerChecks(box, screen.layers);
    return el("div", { className: "field" }, el("span", { className: "lab" }, screen.name), box);
  }));
  const stage = $("#lookStage");
  if (stage.options.length !== Object.keys(STAGE_SHOWS).length) {
    stage.replaceChildren(...Object.entries(STAGE_SHOWS).map(([value, words]) => el("option", { value }, words)));
  }
  stage.value = draft.stage;
  layoutPick($("#lookStageLayout"), draft.stage_layout);
  layoutPick($("#lookStageTwo"), draft.stage_two_layout);
  $("#lookCancel").hidden = !own.opened;
  $("#lookSave").textContent = own.opened ? "Save changes" : "Save look";
  $("#lookSave").disabled = !up || !$("#lookName").value.trim();
}

async function saveLook() {
  if ($("#lookSave").disabled) return;
  const look = { ...own.draft, name: $("#lookName").value.trim() };
  if (!own.opened) {
    look.id = idFor(look.name);
    look.place = Math.min(65535, Math.max(-1, ...ownLooks().map((one) => one.place)) + 1);
  }
  for (const key of ["stage_layout", "stage_two_layout", "audience_theme", "stream_theme"]) if (!look[key]) delete look[key];
  if (!look.audience_screens?.length) delete look.audience_screens;
  own.busy = true;
  renderLooks();
  try {
    await invoke("look_save", { look, opened: own.opened });
    newLook();
  } catch (fault) {
    sheetError($("#lookFormErr"), fault);
  }
  own.busy = false;
  await loadLooks();
}

// Moves a look up or down by giving each look its place in the new order, so places once equal come apart.
async function moveLook(at, by) {
  const order = [...ownLooks()];
  [order[at], order[at + by]] = [order[at + by], order[at]];
  own.busy = true;
  sheetError($("#lookErr"), null);
  renderLooks();
  try {
    for (const [place, look] of order.entries()) {
      if (look.place === place) continue;
      await invoke("look_save", { look: { ...look, place }, opened: look });
      if (own.opened?.id !== look.id) continue;
      own.opened = { ...own.opened, place };
      own.draft.place = place;
    }
  } catch (fault) {
    sheetError($("#lookErr"), fault);
  }
  own.busy = false;
  await loadLooks();
}

async function deleteLook(look) {
  own.busy = true;
  const gone = await deleteOffered("looks", look, $("#lookErr"), () => invoke("look_delete", { id: look.id }), (back) => {
    // The engine refuses a new look that names a deleted stage layout, so this one comes back without it.
    const kept = Object.entries(back).filter(([key, id]) => !key.endsWith("_layout") || (stl.stored?.list?.some((one) => one.id === id) ?? true));
    return invoke("look_save", { look: Object.fromEntries(kept), opened: null });
  }, loadLooks);
  own.busy = false;
  if (gone && own.opened?.id === look.id) newLook();
  renderLooks();
}

$("#addScreenBtn")?.addEventListener("click", async () => {
  const name = "Lobby";
  const id = idFor(name + "-" + Date.now().toString(36));
  try {
    await invoke("audience_screen_add", { id, name });
  } catch (fault) {
    showError(faultText(fault));
  }
});
$("#looksBtn").addEventListener("click", openLooks);
$("#lookChipX").addEventListener("click", () => send({ area: "live", type: "use_look", look: "everything" }));
$("#lookSave").addEventListener("click", saveLook);
$("#lookCancel").addEventListener("click", newLook);
$("#lookName").addEventListener("input", renderLooks);
$("#lookName").addEventListener("keydown", (event) => { if (event.key === "Enter") saveLook(); });
$("#lookStage").addEventListener("change", () => { own.draft.stage = $("#lookStage").value; });
for (const [pick, key] of [["#lookStageLayout", "stage_layout"], ["#lookStageTwo", "stage_two_layout"]]) {
  $(pick).addEventListener("change", () => { own.draft[key] = $(pick).value || undefined; });
}
// Looks changed elsewhere, by the CLI or another Mac, reach the row within a few seconds.
setInterval(() => { if (app.link === "up") loadLooks(); }, 5000);
loadLooks();
