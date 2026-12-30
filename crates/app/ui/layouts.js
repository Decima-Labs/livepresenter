"use strict";

// The layout editor: boxes of words, text, shapes and pictures placed on the 1920 x 1080 canvas,
// saved to the engine's library, with the engine's own drawing of the layout beside them.

const CANVAS = { width: 1920, height: 1080 };
const BOX_LEAST = 16;
const PREVIEW_AFTER_MS = 350;
const KINDS = {
  words: { label: "Slide words", frame: { x: 160, y: 640, width: 1600, height: 360 }, content: () => ({ kind: "words" }) },
  text: { label: "Text", frame: { x: 160, y: 80, width: 1600, height: 160 }, content: () => ({ kind: "text", text: "Heading" }) },
  shape: { label: "Shape", frame: { x: 0, y: 600, width: 1920, height: 480 }, content: () => ({ kind: "shape", shape: "rectangle", fill: "#000000", opacity: 60 }) },
  media: { label: "Picture", frame: { x: 1320, y: 80, width: 520, height: 300 }, content: (media) => ({ kind: "media", media, fit: "fit" }) },
};
const STYLE_KEYS = ["color", "font", "size", "align", "position"];

const lay = {
  // The stored layouts: null until they load, then { list } or { fault }.
  stored: null,
  media: [],
  // The layout being edited, a copy; `saved` says whether one with its id is stored.
  draft: null,
  // The draft as it began, as JSON.
  from: "",
  saved: false,
  chosen: -1,
  theme: "",
  drag: null,
  previewTicket: 0,
  previewTimer: 0,
  previewFault: null,
  busy: false,
};

function clamp(value, least, most) {
  return Math.min(most, Math.max(least, Math.round(value)));
}

function idFor(name) {
  const id = name.toLowerCase().normalize("NFKD").replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 64);
  return /^[a-z0-9]/.test(id) ? id : `layout-${id}`.slice(0, 64).replace(/-+$/, "");
}

function stills() {
  return lay.media.filter((m) => m.kind !== "video");
}

function boxLabel(content) {
  switch (content.kind) {
    case "words": return "Slide words";
    case "text": return content.text;
    case "shape": return content.shape === "ellipse" ? "Ellipse" : "Rectangle";
    case "media": return lay.media.find((m) => m.id === content.media)?.name ?? content.media;
    default: return "";
  }
}

async function loadLayouts() {
  try {
    lay.stored = { list: (await invoke("layouts")).layouts };
  } catch (fault) {
    lay.stored = { fault };
  }
  fillLayoutPick();
}

// The words pane's layout choice, kept when the list reloads.
function fillLayoutPick() {
  const pick = $("#layoutPick");
  const was = pick.value;
  const list = lay.stored?.list ?? [];
  pick.replaceChildren(el("option", { value: "" }, "None: words fill the theme's margins"),
    ...list.map((layout) => el("option", { value: layout.id }, layout.name)));
  pick.value = list.some((layout) => layout.id === was) ? was : "";
}

async function openLayouts(id = null) {
  if (app.link !== "up") return;
  $("#layTheme").replaceChildren(el("option", { value: "" }, "Plain theme"), ...app.themes.map((theme) => el("option", { value: theme.id }, theme.name)));
  $("#layTheme").value = lay.theme;
  sheetError($("#layErr"), null);
  lay.draft = null;
  $("#sheetLayouts").showModal();
  renderLayouts();
  await loadLayouts();
  try {
    lay.media = (await invoke("media")).media;
  } catch {
    lay.media = [];
  }
  const list = lay.stored?.list ?? [];
  editLayout(list.find((layout) => layout.id === id) ?? list[0] ?? null);
}

function editLayout(layout) {
  lay.draft = layout ? structuredClone(layout) : { id: "", name: "", items: [{ frame: { ...KINDS.words.frame }, content: KINDS.words.content() }] };
  lay.saved = Boolean(layout);
  lay.opened = layout ? structuredClone(layout) : null;
  lay.from = JSON.stringify(lay.draft);
  lay.chosen = lay.draft.items.length ? 0 : -1;
  sheetError($("#layErr"), null);
  renderLayouts();
  schedulePreview();
}

function leaveLayout() {
  const { draft, from, saved, opened, chosen } = lay;
  offerDraft(draft, from, $("#sheetLayouts"), () => {
    Object.assign(lay, { draft, from, saved, opened, chosen });
    changed();
  });
}

function changed() {
  renderLayouts();
  schedulePreview();
}

function addBox(kind) {
  if (!lay.draft || lay.draft.items.length >= 32) return;
  if (kind === "words" && lay.draft.items.some((item) => item.content.kind === "words")) return;
  if (kind === "media") {
    $("#layPicFile").click();
    return;
  }
  placeBox(kind);
}

function placeBox(kind, media) {
  lay.draft.items.push({ frame: { ...KINDS[kind].frame }, content: KINDS[kind].content(media) });
  lay.chosen = lay.draft.items.length - 1;
  changed();
}

function removeBox() {
  if (lay.chosen < 0) return;
  lay.draft.items.splice(lay.chosen, 1);
  lay.chosen = Math.min(lay.chosen, lay.draft.items.length - 1);
  changed();
}

function moveBox(by) {
  const items = lay.draft.items;
  const to = lay.chosen + by;
  if (lay.chosen < 0 || to < 0 || to >= items.length) return;
  [items[lay.chosen], items[to]] = [items[to], items[lay.chosen]];
  lay.chosen = to;
  changed();
}

function renderLayouts() {
  if (!$("#sheetLayouts").open) return;
  const stored = lay.stored;
  const list = stored?.list ?? [];
  emptyInto("lay", !stored ? ["Loading", ""] : stored.fault ? ["Can't read the layouts", faultText(stored.fault)]
    : !list.length ? ["No layouts yet", "Click New layout to place words, text, shapes and pictures on a slide."] : null);
  $("#layList").replaceChildren(...list.map((layout) => {
    const button = el("button", { className: "layrow", type: "button" }, layout.name);
    button.dataset.layout = layout.id;
    button.setAttribute("aria-current", String(lay.saved && lay.draft?.id === layout.id));
    button.addEventListener("click", () => {
      leaveLayout();
      editLayout(layout);
    });
    return button;
  }));
  const draft = lay.draft;
  $("#layEditor").hidden = !draft;
  if (!draft) {
    $("#layCanvas").replaceChildren();
    return;
  }
  if (document.activeElement !== $("#layName")) $("#layName").value = draft.name;
  $("#layDelete").hidden = !lay.saved;
  $("#layAddTo").hidden = !lay.saved;
  $("#laySave").disabled = lay.busy || !draft.name.trim() || !draft.items.length;
  $("#layAddWords").disabled = draft.items.some((item) => item.content.kind === "words");
  const theme = themeById(lay.theme) ?? app.themes[0];
  $("#layCanvas").style.background = theme?.background ?? "#000";
  $("#layCanvas").replaceChildren(...draft.items.map((item, index) => {
    const { x, y, width, height } = item.frame;
    const box = el("div", { className: `lbox ${item.content.kind}`, style: {
      left: `${(x / CANVAS.width) * 100}%`, top: `${(y / CANVAS.height) * 100}%`,
      width: `${(width / CANVAS.width) * 100}%`, height: `${(height / CANVAS.height) * 100}%`,
    } }, ...(item.content.kind === "shape" ? [el("i", { className: "fill", style: { background: item.content.fill, opacity: String(item.content.opacity / 100), borderRadius: item.content.shape === "ellipse" ? "50%" : "0" } })] : []), el("span", {}, boxLabel(item.content)), el("i", { className: "grip" }));
    box.dataset.item = String(index);
    Object.assign(box, { tabIndex: 0 });
    box.setAttribute("role", "button");
    box.setAttribute("aria-pressed", String(index === lay.chosen));
    return box;
  }));
  renderPanel();
}

// The chosen box's settings. Each control writes straight into the draft.
function renderPanel() {
  const item = lay.draft.items[lay.chosen];
  const panel = $("#layPanel");
  if (!item) {
    panel.replaceChildren(el("p", { className: "small" }, "Add a box, or click one on the slide."));
    return;
  }
  const field = (label, control) => el("label", { className: "field" }, el("span", { className: "lab" }, label), control);
  const number = (key, most) => {
    const input = el("input", { className: "input", type: "number", min: key === "width" || key === "height" ? 1 : 0, max: most, value: item.frame[key] });
    input.dataset.frame = key;
    input.addEventListener("change", () => {
      const frame = { ...item.frame, [key]: clamp(Number(input.value), key === "width" || key === "height" ? 1 : 0, most) };
      frame.width = Math.min(frame.width, CANVAS.width - frame.x);
      frame.height = Math.min(frame.height, CANVAS.height - frame.y);
      item.frame = frame;
      changed();
    });
    return input;
  };
  const choose = (value, options, set) => {
    const select = el("select", { className: "input" }, ...options.map(([v, label]) => el("option", { value: v }, label)));
    select.value = value ?? "";
    select.addEventListener("change", () => { set(select.value); changed(); });
    return select;
  };
  const content = item.content;
  const parts = [el("div", { className: "row4" }, field("X", number("x", CANVAS.width - 1)), field("Y", number("y", CANVAS.height - 1)),
    field("Width", number("width", CANVAS.width)), field("Height", number("height", CANVAS.height)))];
  if (content.kind === "text") {
    const text = el("textarea", { className: "input", rows: 2, maxLength: 2000, value: content.text });
    text.dataset.key = "text";
    text.addEventListener("input", () => { content.text = text.value; schedulePreview(); });
    text.addEventListener("change", () => renderLayouts());
    parts.push(field("Text", text));
  }
  if (content.kind === "words" || content.kind === "text") {
    const style = content.style ?? {};
    const set = (key, value) => {
      const next = { ...style, [key]: value };
      if (value === "" || value === undefined) delete next[key];
      if (STYLE_KEYS.every((k) => next[k] === undefined)) delete content.style;
      else content.style = next;
    };
    const colour = el("input", { className: "input", type: "color", value: style.color ?? "#ffffff" });
    colour.dataset.key = "color";
    colour.addEventListener("change", () => { set("color", colour.value); changed(); });
    const size = el("input", { className: "input", type: "number", min: 8, max: 400, placeholder: "Theme's", value: style.size ?? "" });
    size.dataset.key = "size";
    size.addEventListener("change", () => { set("size", size.value ? clamp(Number(size.value), 8, 400) : ""); changed(); });
    parts.push(el("div", { className: "row4" },
      field("Colour", colour),
      field("Size", size),
      field("Font", choose(style.font, [["", "Theme's"], ["sans", "Sans"], ["serif", "Serif"], ["monospace", "Mono"]], (v) => set("font", v))),
      field("Align", choose(style.align, [["", "Theme's"], ["left", "Left"], ["center", "Centre"], ["right", "Right"]], (v) => set("align", v)))),
    field("Sits at", choose(style.position, [["", "Theme's"], ["top", "Top"], ["middle", "Middle"], ["bottom", "Bottom"]], (v) => set("position", v))));
    if (style.color !== undefined) {
      const reset = el("button", { className: "btn sm", type: "button" }, "Theme's colour");
      reset.addEventListener("click", () => { set("color", ""); changed(); });
      parts.push(reset);
    }
  }
  if (content.kind === "shape") {
    const fill = el("input", { className: "input", type: "color", value: content.fill });
    fill.dataset.key = "fill";
    fill.addEventListener("change", () => { content.fill = fill.value; changed(); });
    const opacity = el("input", { type: "range", min: 0, max: 100, value: content.opacity });
    opacity.dataset.key = "opacity";
    opacity.addEventListener("change", () => { content.opacity = clamp(Number(opacity.value), 0, 100); changed(); });
    parts.push(el("div", { className: "row4" },
      field("Shape", choose(content.shape, [["rectangle", "Rectangle"], ["ellipse", "Ellipse"]], (v) => { content.shape = v; })),
      field("Fill", fill), field("Opacity", opacity)));
  }
  if (content.kind === "media") {
    parts.push(el("div", { className: "row4" },
      field("Picture", choose(content.media, stills().map((m) => [m.id, m.name]), (v) => { content.media = v; })),
      field("Fit", choose(content.fit, [["fit", "Whole picture"], ["fill", "Fill the box"]], (v) => { content.fit = v; }))));
  }
  const act = (label, run, disabled) => {
    const button = el("button", { className: "btn sm", type: "button", disabled }, label);
    button.addEventListener("click", run);
    return button;
  };
  const build = item.build ?? { kind: "", start: "click", delay_ms: 500 };
  const setBuild = (next) => {
    if (!next.kind) delete item.build;
    else item.build = next.start === "after_delay" ? { kind: next.kind, start: next.start, delay_ms: next.delay_ms ?? 500 } : { kind: next.kind, start: next.start };
  };
  parts.push(el("div", { className: "row4" },
    field("Build", choose(build.kind, [["", "Always shown"], ["appear", "Appear"], ["leave", "Leave"]], (v) => setBuild({ ...build, kind: v }))),
    field("When", choose(build.start, [["click", "On next"], ["with_previous", "With previous"], ["after_delay", "After delay"]], (v) => setBuild({ ...build, start: v }))),
    field("Delay ms", (() => { const input = el("input", { className: "input", type: "number", min: 1, max: 60000, value: build.delay_ms ?? 500 }); input.dataset.key = "delay"; input.disabled = build.start !== "after_delay" || !build.kind; input.addEventListener("change", () => setBuild({ ...build, delay_ms: clamp(Number(input.value), 1, 60000) })); return input; })())));
  const last = lay.draft.items.length - 1;
  parts.push(el("div", { className: "row" }, act("Bring forward", () => moveBox(1), lay.chosen === last),
    act("Send back", () => moveBox(-1), lay.chosen === 0), el("span", { className: "spacer" }), act("Remove box", removeBox, false)));
  redraw(panel, el("h3", { className: "lab" }, KINDS[content.kind]?.label ?? content.kind), ...parts);
}

function schedulePreview() {
  clearTimeout(lay.previewTimer);
  lay.previewTimer = setTimeout(drawPreview, PREVIEW_AFTER_MS);
}

async function drawPreview() {
  const draft = lay.draft;
  if (!draft || !draft.items.length || !$("#sheetLayouts").open) return;
  const ticket = ++lay.previewTicket;
  const layout = { ...draft, id: draft.id || idFor(draft.name || "draft"), name: draft.name.trim() || "Draft" };
  const text = $("#words").value.trim();
  let url = null, fault = null;
  try {
    const bytes = new Uint8Array(await invoke("layout_preview", { preview: { layout, ...(lay.theme ? { theme: lay.theme } : {}), ...(text ? { text } : {}) } }));
    let binary = "";
    for (let at = 0; at < bytes.length; at += 0x8000) binary += String.fromCharCode(...bytes.subarray(at, at + 0x8000));
    url = `data:image/png;base64,${btoa(binary)}`;
  } catch (caught) {
    fault = caught;
  }
  if (ticket !== lay.previewTicket) return;
  if (url) $("#layPreview").src = url;
  $("#layPreview").dataset.drawn = String(ticket);
  sheetError($("#layPrevErr"), fault);
}

async function saveLayout() {
  const draft = lay.draft;
  if (!draft || $("#laySave").disabled) return;
  if (!lay.saved) draft.id = idFor(draft.name);
  draft.name = draft.name.trim();
  lay.busy = true;
  renderLayouts();
  try {
    const stored = await invoke("layout_save", { layout: draft, opened: lay.saved ? lay.opened : null });
    sheetError($("#layErr"), null);
    await loadLayouts();
    editLayout(stored);
  } catch (fault) {
    sheetError($("#layErr"), fault);
  } finally {
    lay.busy = false;
    renderLayouts();
  }
}

async function deleteLayout() {
  if (!lay.draft || !lay.saved) return;
  const { id, name } = lay.opened;
  const gone = await deleteOffered("layouts", { id, name }, $("#layErr"), () => invoke("layout_delete", { id }), (layout) => invoke("layout_save", { layout, opened: null }), async () => {
    await loadLayouts();
    renderLayouts();
  });
  if (gone) editLayout(lay.stored?.list?.[0] ?? null);
}

// Dragging a box moves it; dragging its corner grip sizes it. Both stay on the canvas.
// Return or Space on a box picks it, as a click does, and keeps the focus on it once it's redrawn.
$("#layCanvas").addEventListener("keydown", (event) => {
  const box = event.target.closest(".lbox");
  if (!box || (event.key !== "Enter" && event.key !== " ")) return;
  event.preventDefault();
  lay.chosen = Number(box.dataset.item);
  renderLayouts();
  $(`#layCanvas .lbox[data-item="${lay.chosen}"]`)?.focus();
});
$("#layCanvas").addEventListener("pointerdown", (event) => {
  const box = event.target.closest(".lbox");
  if (!box) return;
  event.preventDefault();
  lay.chosen = Number(box.dataset.item);
  const item = lay.draft.items[lay.chosen];
  const scale = CANVAS.width / $("#layCanvas").clientWidth;
  lay.drag = { item, scale, sizing: event.target.classList.contains("grip"), from: [event.clientX, event.clientY], frame: { ...item.frame } };
  try { $("#layCanvas").setPointerCapture(event.pointerId); } catch { /* a synthetic pointer can't be captured, and the drag still works without it */ }
  renderLayouts();
});
$("#layCanvas").addEventListener("pointermove", (event) => {
  const drag = lay.drag;
  if (!drag) return;
  const dx = (event.clientX - drag.from[0]) * drag.scale, dy = (event.clientY - drag.from[1]) * drag.scale;
  const f = drag.frame;
  drag.item.frame = drag.sizing
    ? { ...f, width: clamp(f.width + dx, BOX_LEAST, CANVAS.width - f.x), height: clamp(f.height + dy, BOX_LEAST, CANVAS.height - f.y) }
    : { ...f, x: clamp(f.x + dx, 0, CANVAS.width - f.width), y: clamp(f.y + dy, 0, CANVAS.height - f.height) };
  renderLayouts();
});
const dropped = () => {
  if (!lay.drag) return;
  lay.drag = null;
  schedulePreview();
};
$("#layCanvas").addEventListener("pointerup", dropped);
$("#layCanvas").addEventListener("pointercancel", dropped);
$("#layName").addEventListener("input", () => { lay.draft.name = $("#layName").value; $("#laySave").disabled = lay.busy || !lay.draft.name.trim() || !lay.draft.items.length; });
$("#layTheme").addEventListener("change", () => { lay.theme = $("#layTheme").value; changed(); });
$("#layNew").addEventListener("click", () => {
  leaveLayout();
  editLayout(null);
});
$("#sheetLayouts").addEventListener("close", leaveLayout);
$("#laySave").addEventListener("click", saveLayout);
$("#layDelete").addEventListener("click", deleteLayout);
// A playlist holds the layout as it was last saved, so it goes on screen as one slide in the service.
$("#layAddTo").addEventListener("click", () => {
  if (!lay.saved) return;
  $("#sheetLayouts").close();
  openPlaylistSheet({ kind: "layout", layout: lay.draft.id });
});
$("#layAddWords").addEventListener("click", () => addBox("words"));
$("#layAddText").addEventListener("click", () => addBox("text"));
$("#layAddShape").addEventListener("click", () => addBox("shape"));
$("#layAddMedia").addEventListener("click", () => addBox("media"));
$("#layPicFile").accept = Object.keys(IMPORT_KINDS).filter((ext) => IMPORT_KINDS[ext] === "image").map((ext) => `.${ext}`).join(",");
$("#layPicFile").addEventListener("change", async () => {
  const file = $("#layPicFile").files[0];
  $("#layPicFile").value = "";
  const draft = lay.draft;
  if (!file || !draft) return;
  sheetError($("#layErr"), null);
  try {
    const item = await importPictureFile(file);
    lay.media = (await invoke("media")).media;
    if (lay.draft !== draft || draft.items.length >= 32) return;
    placeBox("media", item.id);
  } catch (fault) {
    sheetError($("#layErr"), faultText(fault));
  }
});
$("#layoutsBtn").addEventListener("click", () => openLayouts());
$("#layoutPick").addEventListener("focus", loadLayouts);
// The engine may start after the app; the words pane's list fills once it answers.
setInterval(() => { if (!lay.stored?.list) loadLayouts(); }, 5000);
loadLayouts();
