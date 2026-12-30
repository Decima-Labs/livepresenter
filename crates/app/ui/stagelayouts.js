"use strict";

// The stage layout editor: the stage screen's parts placed as boxes on its 1920 x 1080 canvas,
// started from a preset as ProPresenter's stage layouts are, and saved to the engine's library.
// The Live column's Stage layout list puts one on the stage screen, a preset included: picking a
// preset saves it under its own name first, so it takes two clicks and no trip to the editor.

const STAGE_PARTS = {
  current: { label: "Current slide", frame: { x: 40, y: 40, width: 1220, height: 560 } },
  next: { label: "Next slide", frame: { x: 40, y: 640, width: 1220, height: 260 } },
  clock: { label: "Clock", frame: { x: 1300, y: 40, width: 580, height: 160 } },
  timer: { label: "Timer", frame: { x: 1300, y: 240, width: 580, height: 160 } },
  notes: { label: "Notes", frame: { x: 1300, y: 860, width: 580, height: 180 } },
  message: { label: "Message", frame: { x: 1300, y: 640, width: 580, height: 180 } },
  up_next: { label: "Up next", frame: { x: 40, y: 940, width: 1220, height: 100 } },
  video_left: { label: "Video left", frame: { x: 1300, y: 440, width: 580, height: 160 } },
};
const STAGE_PRESETS = [
  { name: "Current and next", boxes: { current: [40, 40, 1840, 600], next: [40, 680, 1840, 360] } },
  { name: "Words and clock", boxes: { clock: [40, 20, 900, 160], timer: [980, 20, 900, 160], current: [40, 200, 1840, 560], next: [40, 800, 1840, 240] } },
  { name: "Clock and timer", boxes: { clock: [80, 140, 1760, 360], timer: [80, 560, 1760, 360] } },
  { name: "Speaker notes", boxes: { message: [40, 20, 1840, 180], notes: [40, 220, 1240, 820], timer: [1320, 220, 560, 300], clock: [1320, 560, 560, 200] } },
  { name: "Everything", boxes: Object.fromEntries(Object.entries(STAGE_PARTS).map(([part, { frame }]) => [part, [frame.x, frame.y, frame.width, frame.height]])) },
];

const stl = {
  // The stored stage layouts: null until they load, then { list } or { fault }.
  stored: null,
  // The layout being edited, a copy; `opened` is it as stored, or null for a new one.
  draft: null,
  // The draft as it began, as JSON.
  from: "",
  opened: null,
  chosen: -1,
  drag: null,
  busy: false,
  // The stored timers, for the timer box's pick.
  timers: [],
  // The layout in use that the list was last read again for, so a missing one is read once.
  missing: "",
};

function presetBoxes(preset) {
  return Object.entries(preset.boxes).map(([part, [x, y, width, height]]) => ({ part, frame: { x, y, width, height } }));
}

async function loadStageLayouts() {
  try {
    stl.stored = { list: (await invoke("stage_layouts")).layouts };
  } catch (fault) {
    stl.stored = { fault };
  }
  renderStagePick(app.link === "up" && !app.sending && app.live !== null);
}

// The Live column's list: the stage screen's own arrangement, each stored layout, then each preset
// not yet stored under its own name, as choosing one stores it, with the one in use chosen. A layout put up from elsewhere
// that this list hasn't read yet is read again.
function renderStagePick(ready) {
  const pick = $("#stageLayoutPick");
  const list = stl.stored?.list ?? [];
  const using = app.screens.stage_layout ?? "";
  const ids = `${locked()}|${list.map((layout) => `${layout.id}:${layout.name}`).join("|")}`;
  if (pick.dataset.ids !== ids) {
    pick.dataset.ids = ids;
    const presets = STAGE_PRESETS.filter((preset) => !locked() && !list.some((layout) => layout.id === idFor(preset.name)));
    pick.replaceChildren(el("option", { value: "" }, "Built-in"),
      ...(list.length ? [el("optgroup", { label: "Saved" }, ...list.map((layout) => el("option", { value: layout.id }, layout.name)))] : []),
      ...(presets.length ? [el("optgroup", { label: "Presets" }, ...presets.map((preset) => el("option", { value: `preset:${idFor(preset.name)}` }, preset.name)))] : []));
  }
  if (using && !list.some((layout) => layout.id === using) && stl.stored?.list && stl.missing !== using) {
    stl.missing = using;
    loadStageLayouts();
  }
  if (document.activeElement !== pick) pick.value = using;
  pick.disabled = !ready;
}

async function openStageLayouts() {
  if (app.link !== "up") return;
  sheetError($("#stlErr"), null);
  stl.draft = null;
  $("#sheetStageLayouts").showModal();
  renderStageLayouts();
  try {
    stl.timers = (await invoke("timers")).timers ?? [];
  } catch {
    stl.timers = [];
  }
  await loadStageLayouts();
  const list = stl.stored?.list ?? [];
  editStageLayout(list.find((layout) => layout.id === app.screens.stage_layout) ?? list[0] ?? null);
}

function editStageLayout(layout) {
  stl.draft = layout ? structuredClone(layout) : { id: "", name: "", boxes: presetBoxes(STAGE_PRESETS[0]) };
  stl.opened = layout ? structuredClone(layout) : null;
  stl.from = JSON.stringify(stl.draft);
  stl.chosen = stl.draft.boxes.length ? 0 : -1;
  sheetError($("#stlErr"), null);
  renderStageLayouts();
}

function leaveStageLayout() {
  const { draft, from, opened, chosen } = stl;
  offerDraft(draft, from, $("#sheetStageLayouts"), () => {
    Object.assign(stl, { draft, from, opened, chosen });
    renderStageLayouts();
  });
}

function usePreset(preset) {
  const { draft } = stl;
  const { boxes } = draft;
  draft.boxes = presetBoxes(preset);
  stl.chosen = 0;
  renderStageLayouts();
  toast(`The boxes are now ${preset.name}`, () => {
    draft.boxes = boxes;
    renderStageLayouts();
  });
}

function overlapping(a, b) {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

// A new part's box never lands on another: where the Everything preset puts it if that is clear,
// else the first clear spot of its size or a smaller one, else the tallest box gives up its bottom.
function freeSpot(part, boxes) {
  const want = STAGE_PARTS[part].frame;
  const clear = (frame) => boxes.every((placed) => !overlapping(frame, placed.frame));
  if (clear(want)) return { ...want };
  for (const scale of [1, 0.75, 0.5]) {
    const width = Math.round(want.width * scale);
    const height = Math.max(80, Math.round(want.height * scale));
    for (let y = 20; y + height <= CANVAS.height - 20; y += 20) {
      for (let x = 20; x + width <= CANVAS.width - 20; x += 20) {
        if (clear({ x, y, width, height })) return { x, y, width, height };
      }
    }
  }
  const tallest = boxes.reduce((most, placed) => (placed.frame.height > most.frame.height ? placed : most));
  const gap = 20;
  const height = Math.min(want.height, Math.floor((tallest.frame.height - gap) / 2));
  tallest.frame = { ...tallest.frame, height: tallest.frame.height - height - gap };
  return { x: tallest.frame.x, y: tallest.frame.y + tallest.frame.height + gap, width: tallest.frame.width, height };
}

// Taking a part away keeps at least one.
function togglePart(part) {
  const boxes = stl.draft.boxes;
  const at = boxes.findIndex((placed) => placed.part === part);
  if (at < 0) {
    boxes.push({ part, frame: freeSpot(part, boxes) });
    stl.chosen = boxes.length - 1;
  } else if (boxes.length > 1) {
    boxes.splice(at, 1);
    if (part === "timer") delete stl.draft.timer;
    stl.chosen = Math.min(stl.chosen, boxes.length - 1);
  }
  renderStageLayouts();
}

function stageSaveBlocked() {
  return stl.busy || !stl.draft.name.trim() || !stl.draft.boxes.length;
}

function renderStageLayouts() {
  if (!$("#sheetStageLayouts").open) return;
  const stored = stl.stored;
  const list = stored?.list ?? [];
  emptyInto("stl", !stored ? ["Loading", ""] : stored.fault ? ["Can't read the stage layouts", faultText(stored.fault)]
    : !list.length ? ["No stage layouts yet", "The stage screen uses the starter until you save one."] : null);
  $("#stlList").replaceChildren(...list.map((layout) => {
    const button = el("button", { className: "layrow", type: "button" }, layout.name);
    button.dataset.layout = layout.id;
    button.setAttribute("aria-current", String(stl.opened?.id === layout.id));
    button.addEventListener("click", () => {
      leaveStageLayout();
      editStageLayout(layout);
    });
    return button;
  }));
  const draft = stl.draft;
  $("#stlEditor").hidden = !draft;
  if (!draft) {
    $("#stlCanvas").replaceChildren();
    return;
  }
  if (document.activeElement !== $("#stlName")) $("#stlName").value = draft.name;
  $("#stlDelete").hidden = !stl.opened;
  $("#stlSave").disabled = stageSaveBlocked();
  $("#stlPresets").replaceChildren(...STAGE_PRESETS.map((preset) => {
    const button = el("button", { className: "btn sm", type: "button" }, preset.name);
    button.dataset.preset = preset.name;
    button.addEventListener("click", () => usePreset(preset));
    return button;
  }));
  $("#stlParts").replaceChildren(...Object.entries(STAGE_PARTS).map(([part, { label }]) => {
    const placed = draft.boxes.some((one) => one.part === part);
    const button = el("button", { className: "check", type: "button", disabled: placed && draft.boxes.length === 1 }, label);
    button.dataset.part = part;
    button.setAttribute("aria-pressed", String(placed));
    button.addEventListener("click", () => togglePart(part));
    return button;
  }));
  $("#stlCanvas").replaceChildren(...draft.boxes.map((placed, index) => {
    const { x, y, width, height } = placed.frame;
    const box = el("div", { className: `lbox ${placed.part}`, style: {
      left: `${(x / CANVAS.width) * 100}%`, top: `${(y / CANVAS.height) * 100}%`,
      width: `${(width / CANVAS.width) * 100}%`, height: `${(height / CANVAS.height) * 100}%`,
    } }, el("span", {}, STAGE_PARTS[placed.part]?.label ?? placed.part), el("i", { className: "grip" }));
    box.dataset.item = String(index);
    box.dataset.part = placed.part;
    Object.assign(box, { tabIndex: 0 });
    box.setAttribute("role", "button");
    box.setAttribute("aria-pressed", String(index === stl.chosen));
    return box;
  }));
  renderStagePanel();
}

// The chosen box's place and size, in the stage screen's pixels.
function renderStagePanel() {
  const placed = stl.draft.boxes[stl.chosen];
  const panel = $("#stlPanel");
  if (!placed) {
    panel.replaceChildren(el("p", { className: "small" }, "Click a box on the stage screen to place it exactly."));
    return;
  }
  const field = (label, control) => el("label", { className: "field" }, el("span", { className: "lab" }, label), control);
  const number = (key, most) => {
    const least = key === "width" || key === "height" ? 1 : 0;
    const input = el("input", { className: "input", type: "number", min: least, max: most, value: placed.frame[key] });
    input.dataset.frame = key;
    input.addEventListener("change", () => {
      const frame = { ...placed.frame, [key]: clamp(Number(input.value), least, most) };
      frame.width = Math.min(frame.width, CANVAS.width - frame.x);
      frame.height = Math.min(frame.height, CANVAS.height - frame.y);
      placed.frame = frame;
      renderStageLayouts();
    });
    return input;
  };
  redraw(panel, el("h3", { className: "lab" }, STAGE_PARTS[placed.part]?.label ?? placed.part),
    el("div", { className: "row4" }, field("X", number("x", CANVAS.width - 1)), field("Y", number("y", CANVAS.height - 1)),
      field("Width", number("width", CANVAS.width)), field("Height", number("height", CANVAS.height))),
    ...(placed.part === "timer" ? [field("Shows", stageTimerPick())] : []));
}

// Which timer the timer box shows; left unpicked, the first one started.
function stageTimerPick() {
  const picked = stl.draft.timer ?? "";
  const known = stl.timers.map((timer) => [timer.id, timer.name]);
  if (picked && !known.some(([id]) => id === picked)) known.push([picked, `${picked} (deleted)`]);
  const select = el("select", { className: "input", id: "stlTimer" }, el("option", { value: "" }, "First started timer"),
    ...known.map(([id, name]) => el("option", { value: id }, name)));
  select.value = picked;
  select.addEventListener("change", () => {
    if (select.value) stl.draft.timer = select.value;
    else delete stl.draft.timer;
  });
  return select;
}

async function saveStageLayout() {
  const draft = stl.draft;
  if (!draft || stageSaveBlocked()) return;
  if (!stl.opened) draft.id = idFor(draft.name);
  draft.name = draft.name.trim();
  stl.busy = true;
  renderStageLayouts();
  try {
    const stored = await invoke("stage_layout_save", { layout: draft, opened: stl.opened });
    sheetError($("#stlErr"), null);
    await loadStageLayouts();
    editStageLayout(stored);
  } catch (fault) {
    sheetError($("#stlErr"), fault);
  } finally {
    stl.busy = false;
    renderStageLayouts();
  }
}

async function deleteStageLayout() {
  if (!stl.opened) return;
  const { id, name } = stl.opened;
  const { stage_layout: stage, stage_two_layout: stage_two } = app.screens;
  const gone = await deleteOffered("stage-layouts", { id, name }, $("#stlErr"), () => invoke("stage_layout_delete", { id }), async (layout) => {
    await invoke("stage_layout_save", { layout, opened: null });
    for (const [screen, was] of Object.entries({ stage, stage_two })) if (was === id) await send({ area: "live", type: "set_stage_layout", screen, layout: id });
  }, async () => {
    await loadStageLayouts();
    renderStageLayouts();
  });
  if (gone) editStageLayout(stl.stored?.list?.[0] ?? null);
}

// Dragging a box moves it; dragging its corner grip sizes it. Both stay on the stage screen.
// Return or Space on a box picks it, as a click does, and keeps the focus on it once it's redrawn.
$("#stlCanvas").addEventListener("keydown", (event) => {
  const box = event.target.closest(".lbox");
  if (!box || (event.key !== "Enter" && event.key !== " ")) return;
  event.preventDefault();
  stl.chosen = Number(box.dataset.item);
  renderStageLayouts();
  $(`#stlCanvas .lbox[data-item="${stl.chosen}"]`)?.focus();
});
$("#stlCanvas").addEventListener("pointerdown", (event) => {
  const box = event.target.closest(".lbox");
  if (!box) return;
  event.preventDefault();
  stl.chosen = Number(box.dataset.item);
  const placed = stl.draft.boxes[stl.chosen];
  const scale = CANVAS.width / $("#stlCanvas").clientWidth;
  stl.drag = { placed, scale, sizing: event.target.classList.contains("grip"), from: [event.clientX, event.clientY], frame: { ...placed.frame } };
  try { $("#stlCanvas").setPointerCapture(event.pointerId); } catch { /* a synthetic pointer can't be captured, and the drag still works without it */ }
  renderStageLayouts();
});
$("#stlCanvas").addEventListener("pointermove", (event) => {
  const drag = stl.drag;
  if (!drag) return;
  const dx = (event.clientX - drag.from[0]) * drag.scale, dy = (event.clientY - drag.from[1]) * drag.scale;
  const f = drag.frame;
  drag.placed.frame = drag.sizing
    ? { ...f, width: clamp(f.width + dx, BOX_LEAST, CANVAS.width - f.x), height: clamp(f.height + dy, BOX_LEAST, CANVAS.height - f.y) }
    : { ...f, x: clamp(f.x + dx, 0, CANVAS.width - f.width), y: clamp(f.y + dy, 0, CANVAS.height - f.height) };
  renderStageLayouts();
});
const stageDropped = () => { stl.drag = null; };
$("#stlCanvas").addEventListener("pointerup", stageDropped);
$("#stlCanvas").addEventListener("pointercancel", stageDropped);
$("#stlName").addEventListener("input", () => { stl.draft.name = $("#stlName").value; $("#stlSave").disabled = stageSaveBlocked(); });
$("#stlNew").addEventListener("click", () => {
  leaveStageLayout();
  editStageLayout(null);
});
$("#sheetStageLayouts").addEventListener("close", leaveStageLayout);
$("#stlSave").addEventListener("click", saveStageLayout);
$("#stlDelete").addEventListener("click", deleteStageLayout);
$("#stageLayoutsBtn").addEventListener("click", openStageLayouts);
$("#stageLayoutPick").addEventListener("change", async () => {
  let layout = $("#stageLayoutPick").value;
  const preset = STAGE_PRESETS.find((one) => `preset:${idFor(one.name)}` === layout);
  if (preset) {
    try {
      layout = (await invoke("stage_layout_save", { layout: { id: idFor(preset.name), name: preset.name, boxes: presetBoxes(preset) }, opened: null })).id;
    } catch (fault) {
      showError(faultText(fault));
      renderStagePick(true);
      return;
    }
    await loadStageLayouts();
  }
  send({ area: "live", type: "set_stage_layout", ...(layout ? { layout } : {}) });
});
$("#stageLayoutPick").addEventListener("focus", loadStageLayouts);
// The engine may start after the app; the list fills once it answers.
setInterval(() => { if (!stl.stored?.list) loadStageLayouts(); }, 5000);
loadStageLayouts();
