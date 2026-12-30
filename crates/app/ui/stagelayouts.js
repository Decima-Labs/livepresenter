"use strict";

const STAGE_PARTS = {
  current: { label: "Current slide", frame: { x: 40, y: 40, width: 1220, height: 560 } },
  next: { label: "Next slide", frame: { x: 40, y: 640, width: 1220, height: 260 } },
  clock: { label: "Clock", frame: { x: 1300, y: 40, width: 580, height: 160 } },
  timer: { label: "Timer", frame: { x: 1300, y: 240, width: 580, height: 160 } },
  notes: { label: "Notes", frame: { x: 1300, y: 860, width: 580, height: 180 } },
  message: { label: "Message", frame: { x: 1300, y: 640, width: 580, height: 180 } },
  up_next: { label: "Up next", frame: { x: 40, y: 940, width: 1220, height: 100 } },
  video_left: { label: "Video left", frame: { x: 1300, y: 440, width: 580, height: 160 } },
  chords: { label: "Chords", frame: { x: 40, y: 40, width: 1220, height: 560 } },
  group: { label: "Group", frame: { x: 40, y: 20, width: 600, height: 80 } },
  slides_left: { label: "Slides left", frame: { x: 1320, y: 20, width: 560, height: 80 } },
  text: { label: "Static text", frame: { x: 40, y: 960, width: 1840, height: 80 } },
  preview: { label: "Screen preview", frame: { x: 1280, y: 200, width: 600, height: 338 } },
  pco_timer: { label: "Planning Center timer", frame: { x: 1300, y: 200, width: 580, height: 160 } },
};
const STAGE_TOGGLES = ["current", "next", "clock", "timer", "notes", "message", "up_next", "video_left"];
const STAGE_ADDS = ["chords", "group", "slides_left", "text", "preview", "pco_timer", "current", "timer"];
const STAGE_PRESETS = [
  { name: "Current and next", boxes: { current: [40, 40, 1840, 600], next: [40, 680, 1840, 360] } },
  { name: "Words and clock", boxes: { clock: [40, 20, 900, 160], timer: [980, 20, 900, 160], current: [40, 200, 1840, 560], next: [40, 800, 1840, 240] } },
  { name: "Clock and timer", boxes: { clock: [80, 140, 1760, 360], timer: [80, 560, 1760, 360] } },
  { name: "Speaker notes", boxes: { message: [40, 20, 1840, 180], notes: [40, 220, 1240, 820], timer: [1320, 220, 560, 300], clock: [1320, 560, 560, 200] } },
  { name: "Everything", boxes: Object.fromEntries(STAGE_TOGGLES.map((part) => [part, [STAGE_PARTS[part].frame.x, STAGE_PARTS[part].frame.y, STAGE_PARTS[part].frame.width, STAGE_PARTS[part].frame.height]])) },
];
const STAGE_FITS = [["shrink", "Shrink to fit"], ["wrap", "Wrap"], ["clip", "Clip"], ["fit", "Fit"], ["fill", "Fill"]];
const STAGE_ALIGNS = [["left", "Left"], ["center", "Centre"], ["right", "Right"]];

const stl = {
  stored: null,
  draft: null,
  from: "",
  opened: null,
  chosen: -1,
  drag: null,
  busy: false,
  timers: [],
  missing: "",
};

function presetBoxes(preset) {
  return Object.entries(preset.boxes).map(([part, [x, y, width, height]]) => ({ part, frame: { x, y, width, height } }));
}

function partLabel(placed) {
  return STAGE_PARTS[placed.part]?.label ?? placed.part;
}

async function loadStageLayouts() {
  try {
    stl.stored = { list: (await invoke("stage_layouts")).layouts };
  } catch (fault) {
    stl.stored = { fault };
  }
  const ready = app.link === "up" && !app.sending && app.live !== null;
  renderStagePick(ready);
  renderStageTwoPick(ready);
}

function fillStageLayoutPick(pick, using) {
  if (!pick) return;
  const list = stl.stored?.list ?? [];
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
}

function renderStagePick(ready) {
  const pick = $("#stageLayoutPick");
  fillStageLayoutPick(pick, app.screens.stage_layout ?? "");
  if (pick) pick.disabled = !ready;
}

function renderStageTwoPick(ready) {
  const pick = $("#stageTwoLayoutPick");
  fillStageLayoutPick(pick, app.screens.stage_two_layout ?? "");
  if (pick) pick.disabled = !ready;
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

function addPart(part) {
  const boxes = stl.draft.boxes;
  if (boxes.length >= 32) return;
  const placed = { part, frame: freeSpot(part, boxes) };
  if (part === "text") placed.text = "Static text";
  if (part === "preview") placed.screen = "audience";
  boxes.push(placed);
  stl.chosen = boxes.length - 1;
  renderStageLayouts();
}

function togglePart(part) {
  const boxes = stl.draft.boxes;
  const at = boxes.findIndex((placed) => placed.part === part);
  if (at < 0) {
    addPart(part);
  } else if (boxes.length > 1) {
    const keep = boxes.filter((placed) => placed.part !== part);
    if (!keep.length) return;
    stl.draft.boxes = keep;
    if (part === "timer") delete stl.draft.timer;
    stl.chosen = Math.min(stl.chosen, keep.length - 1);
    renderStageLayouts();
  }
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
  $("#stlParts").replaceChildren(...STAGE_TOGGLES.map((part) => {
    const placed = draft.boxes.some((one) => one.part === part);
    const button = el("button", { className: "check", type: "button", disabled: placed && draft.boxes.length === 1 }, STAGE_PARTS[part].label);
    button.dataset.part = part;
    button.setAttribute("aria-pressed", String(placed));
    button.addEventListener("click", () => togglePart(part));
    return button;
  }), ...STAGE_ADDS.map((part) => {
    const button = el("button", { className: "btn sm", type: "button" }, `Add ${STAGE_PARTS[part].label}`);
    button.dataset.add = part;
    button.addEventListener("click", () => addPart(part));
    return button;
  }));
  $("#stlCanvas").replaceChildren(...draft.boxes.map((placed, index) => {
    const { x, y, width, height } = placed.frame;
    const box = el("div", { className: `lbox ${placed.part}`, style: {
      left: `${(x / CANVAS.width) * 100}%`, top: `${(y / CANVAS.height) * 100}%`,
      width: `${(width / CANVAS.width) * 100}%`, height: `${(height / CANVAS.height) * 100}%`,
    } }, el("span", {}, partLabel(placed)), el("i", { className: "grip" }));
    box.dataset.item = String(index);
    box.dataset.part = placed.part;
    Object.assign(box, { tabIndex: 0 });
    box.setAttribute("role", "button");
    box.setAttribute("aria-pressed", String(index === stl.chosen));
    return box;
  }));
  renderStagePanel();
}

function renderStagePanel() {
  const placed = stl.draft.boxes[stl.chosen];
  const panel = $("#stlPanel");
  if (!placed) {
    panel.replaceChildren(el("p", { className: "small" }, "Click a box on the stage screen to place it exactly. Arrow keys move it; Shift and arrows size it."));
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
  const select = (id, options, value, change) => {
    const pick = el("select", { className: "input", id }, ...options.map(([key, label]) => el("option", { value: key }, label)));
    pick.value = value;
    pick.addEventListener("change", () => change(pick.value));
    return pick;
  };
  const size = el("input", { className: "input", type: "number", min: 8, max: 400, value: placed.size ?? "" });
  size.id = "stlSize";
  size.addEventListener("change", () => {
    if (size.value) placed.size = clamp(Number(size.value), 8, 400);
    else delete placed.size;
    renderStageLayouts();
  });
  const color = el("input", { className: "input", type: "color", value: placed.color ?? "#ffffff" });
  color.id = "stlColor";
  color.addEventListener("change", () => {
    placed.color = color.value;
    renderStageLayouts();
  });
  redraw(panel, el("h3", { className: "lab" }, partLabel(placed)),
    el("div", { className: "row4" }, field("X", number("x", CANVAS.width - 1)), field("Y", number("y", CANVAS.height - 1)),
      field("Width", number("width", CANVAS.width)), field("Height", number("height", CANVAS.height))),
    el("div", { className: "row4" }, field("Size", size), field("Colour", color),
      field("Align", select("stlAlign", STAGE_ALIGNS, placed.align ?? "left", (value) => { placed.align = value; renderStageLayouts(); })),
      field("Fit", select("stlFit", STAGE_FITS, placed.fit ?? "shrink", (value) => { placed.fit = value; renderStageLayouts(); }))),
    ...(placed.part === "timer" ? [field("Shows", stageTimerPick(placed))] : []),
    ...(placed.part === "text" ? [field("Text", stageTextField(placed))] : []),
    ...(placed.part === "preview" ? [field("Screen", select("stlScreen", [["audience", "Audience"], ["stream", "Stream"]], placed.screen ?? "audience", (value) => { placed.screen = value; renderStageLayouts(); }))] : []),
    el("div", { className: "row" }, el("button", { className: "btn sm", type: "button", id: "stlRemove" }, "Remove box")));
  $("#stlRemove")?.addEventListener("click", removeChosen);
}

function stageTimerPick(placed) {
  const picked = placed.timer ?? stl.draft.timer ?? "";
  const known = stl.timers.map((timer) => [timer.id, timer.name]);
  if (picked && !known.some(([id]) => id === picked)) known.push([picked, `${picked} (deleted)`]);
  const select = el("select", { className: "input", id: "stlTimer" }, el("option", { value: "" }, "First started timer"),
    ...known.map(([id, name]) => el("option", { value: id }, name)));
  select.value = picked;
  select.addEventListener("change", () => {
    if (select.value) placed.timer = select.value;
    else delete placed.timer;
  });
  return select;
}

function stageTextField(placed) {
  const input = el("input", { className: "input", id: "stlText", value: placed.text ?? "", maxlength: 2000 });
  input.addEventListener("change", () => {
    if (input.value.trim()) placed.text = input.value;
    else delete placed.text;
  });
  return input;
}

function removeChosen() {
  const boxes = stl.draft?.boxes;
  if (!boxes || boxes.length < 2 || stl.chosen < 0) return;
  boxes.splice(stl.chosen, 1);
  stl.chosen = Math.min(stl.chosen, boxes.length - 1);
  renderStageLayouts();
}

function nudgeChosen(dx, dy, sizing) {
  const placed = stl.draft?.boxes[stl.chosen];
  if (!placed) return;
  const frame = { ...placed.frame };
  if (sizing) {
    frame.width = clamp(frame.width + dx, BOX_LEAST, CANVAS.width - frame.x);
    frame.height = clamp(frame.height + dy, BOX_LEAST, CANVAS.height - frame.y);
  } else {
    frame.x = clamp(frame.x + dx, 0, CANVAS.width - frame.width);
    frame.y = clamp(frame.y + dy, 0, CANVAS.height - frame.height);
  }
  placed.frame = frame;
  renderStageLayouts();
  $(`#stlCanvas .lbox[data-item="${stl.chosen}"]`)?.focus();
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

async function useStageLayout(pick, screen) {
  let layout = pick.value;
  const preset = STAGE_PRESETS.find((one) => `preset:${idFor(one.name)}` === layout);
  if (preset) {
    try {
      layout = (await invoke("stage_layout_save", { layout: { id: idFor(preset.name), name: preset.name, boxes: presetBoxes(preset) }, opened: null })).id;
    } catch (fault) {
      showError(faultText(fault));
      renderStagePick(true);
      renderStageTwoPick(true);
      return;
    }
    await loadStageLayouts();
  }
  send({ area: "live", type: "set_stage_layout", ...(screen ? { screen } : {}), ...(layout ? { layout } : {}) });
}

$("#stlCanvas").addEventListener("keydown", (event) => {
  const box = event.target.closest(".lbox");
  if (!box) return;
  if (event.key === "Enter" || event.key === " ") {
    event.preventDefault();
    stl.chosen = Number(box.dataset.item);
    renderStageLayouts();
    $(`#stlCanvas .lbox[data-item="${stl.chosen}"]`)?.focus();
    return;
  }
  const step = event.shiftKey ? 10 : 1;
  const arrows = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] };
  if (arrows[event.key]) {
    event.preventDefault();
    stl.chosen = Number(box.dataset.item);
    nudgeChosen(arrows[event.key][0], arrows[event.key][1], event.shiftKey || event.altKey);
    return;
  }
  if (event.key === "Delete" || event.key === "Backspace") {
    event.preventDefault();
    stl.chosen = Number(box.dataset.item);
    removeChosen();
  }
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
$("#stageLayoutPick").addEventListener("change", () => useStageLayout($("#stageLayoutPick")));
$("#stageLayoutPick").addEventListener("focus", loadStageLayouts);
if ($("#stageTwoLayoutPick")) {
  $("#stageTwoLayoutPick").addEventListener("change", () => useStageLayout($("#stageTwoLayoutPick"), "stage_two"));
  $("#stageTwoLayoutPick").addEventListener("focus", loadStageLayouts);
}
setInterval(() => { if (!stl.stored?.list) loadStageLayouts(); }, 5000);
loadStageLayouts();
