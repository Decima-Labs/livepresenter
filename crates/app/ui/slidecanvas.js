"use strict";

// The song editor's slide drawn as the audience sees it, at the audience canvas's own shape, with each
// box placed in canvas pixels as the engine places it. A box is dragged to move it, by a handle to size
// it, and clicked to type in it; the first change gives the slide boxes of its own.

const SNAP_PX = 12;
const BOX_MIN = 40;
const HANDLES = ["nw", "n", "ne", "e", "se", "s", "sw", "w"];
const BOXES_MOST = 32;
const EDIT_HISTORY = 100;
const SPACING_CHOICES = [["", "Theme's spacing"], ["100", "Spacing 1"], ["125", "Spacing 1.25"], ["150", "Spacing 1.5"], ["200", "Spacing 2"]];
const FONT_CHOICES = [["", "Theme's font"], ["sans", "Sans"], ["serif", "Serif"], ["monospace", "Mono"]];
const ALIGN_CHOICES = [["left", "Left"], ["center", "Centre"], ["right", "Right"]];
const NEW_BOXES = {
  text: () => ({ frame: centred(1 / 2, 1 / 5), content: { kind: "text", text: "Text" } }),
  shape: () => ({ frame: centred(1 / 3, 1 / 3), content: { kind: "shape", shape: "rectangle", fill: "#808080", opacity: 100 } }),
  media: (media) => ({ frame: centred(1 / 3, 1 / 3), content: { kind: "media", media, fit: "fit" } }),
};

function canvasShape() {
  return app.canvas ?? { width: 1920, height: 1080 };
}

// The canvas takes the shape of the display the audience screen fills, so it's read each time the
// editor opens rather than kept from launch.
async function loadCanvasShape() {
  const { width, height } = canvasShape();
  try {
    const { canvas } = await invoke("screen_displays");
    if (canvas?.width > 0 && canvas?.height > 0) app.canvas = canvas;
  } catch {
    // An engine that can't say keeps the shape last read, else 16:9.
  }
  if (!app.edit || (canvasShape().width === width && canvasShape().height === height)) return;
  const typing = !!document.activeElement?.closest("#canvas .txt");
  renderEditor();
  if (typing) $("#canvas .txt")?.focus();
}

// With no boxes of its own or its theme's, the engine sets the words inside the theme's margin.
function slideItems(e, theme) {
  const own = e.sections[e.at[0]]?.looks?.[e.at[1]];
  if (own) return own;
  if (theme?.items) return theme.items;
  const { width, height } = canvasShape();
  const margin = theme?.text?.margin ?? 120;
  return [{ frame: { x: margin, y: margin, width: width - 2 * margin, height: height - 2 * margin }, content: { kind: "words" } }];
}

// The slide's own boxes, made from what it shows now the first time one of them changes.
function ownItems(e, theme) {
  const section = e.sections[e.at[0]];
  section.looks ??= [];
  section.looks[e.at[1]] ??= structuredClone(slideItems(e, theme));
  return section.looks[e.at[1]];
}

function boxStyle(theme, own, cqw) {
  const style = { ...(theme?.text ?? { color: "#ffffff", size: 88, align: "center", position: "middle" }) };
  for (const [key, value] of Object.entries(own ?? {})) if (value !== undefined) style[key] = value;
  if (own?.font) delete style.font_name;
  return {
    color: style.color,
    fontFamily: fontFamily(style),
    fontSize: cqw(style.size),
    textAlign: style.align,
    justifyContent: JUSTIFY[style.position] ?? "center",
    fontWeight: style.bold ? "700" : "",
    fontStyle: style.italic ? "italic" : "",
    lineHeight: style.line_spacing ? String(style.line_spacing / 100) : "",
    ...effectStyle(style.effects, cqw),
  };
}

function frameBox(node, frame) {
  const { width, height } = canvasShape();
  Object.assign(node.style, {
    left: `${(frame.x / width) * 100}%`,
    top: `${(frame.y / height) * 100}%`,
    width: `${(frame.width / width) * 100}%`,
    height: `${(frame.height / height) * 100}%`,
  });
}

function boxNode(e, item, at, here, theme, cqw) {
  const content = item.content;
  const box = el("div", { className: `bx ${content.kind}`, "aria-current": String(e.box === at) });
  box.dataset.at = at;
  frameBox(box, item.frame);
  if (content.kind === "words" || content.kind === "text") {
    const words = el("div", { className: "txt", contentEditable: "plaintext-only", spellcheck: true, style: boxStyle(theme, content.style, cqw) });
    words.setAttribute("aria-label", content.kind === "words" ? "Slide words" : "Text box");
    words.textContent = content.kind === "words" ? here?.text ?? "" : content.text;
    words.addEventListener("focus", () => { e.unpressed = true; pickTyped(e, at, theme); });
    words.addEventListener("input", () => typed(e, at, content.kind, words, theme));
    box.append(fitting(words));
  } else if (content.kind === "shape") {
    Object.assign(box.style, { background: content.fill, opacity: String(content.opacity / 100), borderRadius: content.shape === "ellipse" ? "50%" : "" });
    pickable(e, box, at, content.shape === "ellipse" ? "Oval" : "Rectangle");
  } else if (content.kind === "media") {
    const picture = el("img", { alt: "", draggable: false, style: { objectFit: content.fit === "fill" ? "cover" : "contain" } });
    mediaThumb(content.media).then((url) => { if (url) picture.src = url; });
    box.append(picture);
    pickable(e, box, at, named("media", content.media)?.name ?? "Picture");
  }
  if (e.box === at && !(at === 0 && playsBehind([item]))) box.append(...handles());
  return box;
}

const handles = () => HANDLES.map((hd) => el("span", { className: "hd", "data-hd": hd }));

// The caret in a box's words picks that box, with the words left in place under the caret.
function pickTyped(e, at, theme) {
  if (e.box === at) return;
  e.box = at;
  for (const node of $$("#canvas .hd")) node.remove();
  for (const box of $$("#canvas .bx")) {
    const on = Number(box.dataset.at) === at;
    box.setAttribute("aria-current", String(on));
    if (box.hasAttribute("aria-pressed")) box.setAttribute("aria-pressed", String(on));
    if (on) box.append(...handles());
  }
  $("#canvas .fmt").replaceChildren(...formatBar(e, theme, slideItems(e, theme)));
}

// Draws the slide ready to type on: its words picked, with the caret in them.
function typeOnSlide(e) {
  const at = slideItems(e, themeById(shownTheme(e))).findIndex((item) => item.content.kind === "words");
  e.box = at < 0 ? null : at;
  renderEditor();
  ($("#canvas .bx.words .txt") ?? $("#canvas .txt"))?.focus();
}

// A shape or picture box is a button too, so the keyboard picks it as a click does; a words box picks with its words.
function pickable(e, box, at, name) {
  Object.assign(box, { tabIndex: 0 });
  box.setAttribute("role", "button");
  box.setAttribute("aria-label", name);
  box.setAttribute("aria-pressed", String(e.box === at));
  box.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" && event.key !== " ") return;
    event.preventDefault();
    e.box = at;
    renderEditor();
    $(`#canvas .bx[data-at="${at}"]`)?.focus();
  });
}

function typed(e, at, kind, words, theme) {
  const run = `box:${e.at}:${at}`;
  if (e.typing !== run) remember(e, run);
  const text = words.innerText.replace(/\n+$/, "");
  if (kind === "words") {
    e.sections[e.at[0]].slides[e.at[1]] = text;
    const rows = $$("#elist .erow");
    const row = rows.find((r) => r.getAttribute("aria-current") === "true");
    if (row) {
      row.querySelector(".t").textContent = text;
      row.querySelector(".slide").replaceWith(slide(text, theme));
    }
    markTooLong();
  } else {
    ownItems(e, theme)[at].content.text = text;
  }
  fitText(words);
  saveEdit(e);
}

function slideCanvas(e, here) {
  const theme = themeById(shownTheme(e));
  const { width, height } = canvasShape();
  const cqw = (px) => `${(px / width) * 100}cqw`;
  const face = el("div", { className: "slide boxes", style: { aspectRatio: `${width} / ${height}`, width: `min(100%, ${(62 * width) / height}vh)` } });
  if (theme) face.style.background = theme.background;
  face.dataset.canvas = `${width}x${height}`;
  const items = slideItems(e, theme);
  face.append(...items.map((item, at) => boxNode(e, item, at, here, theme, cqw)), el("i", { className: "guide v", hidden: true }), el("i", { className: "guide h", hidden: true }));
  face.addEventListener("pointerdown", (event) => boxDown(e, face, theme, event));
  const bar = el("div", { className: "fmt", role: "toolbar", "aria-label": "Slide boxes" });
  bar.append(...formatBar(e, theme, items));
  const shown = document.createDocumentFragment();
  shown.append(layoutScope(e, theme), bar, face);
  return shown;
}

function centred(across, down) {
  const { width, height } = canvasShape();
  const [w, h] = [Math.round(width * across), Math.round(height * down)];
  return { x: Math.round((width - w) / 2), y: Math.round((height - h) / 2), width: w, height: h };
}

function changeBoxes(e, theme, change) {
  remember(e);
  change(ownItems(e, theme));
  renderEditor();
  saveEdit();
}

function slideAdd(e, theme, kind, media) {
  changeBoxes(e, theme, (items) => {
    if (items.length >= BOXES_MOST) return;
    items.push(NEW_BOXES[kind](media));
    e.box = items.length - 1;
  });
}

// Later boxes draw over earlier ones, so the front is the end of the list. A video playing behind the
// slide stays at the very back, since it would stop anywhere else.
function slideRestack(e, theme, front) {
  changeBoxes(e, theme, (items) => {
    const [item] = items.splice(e.box, 1);
    const to = front ? items.length : Number(playsBehind(items));
    items.splice(to, 0, item);
    e.box = to;
  });
}

function slideRemove(e, theme) {
  changeBoxes(e, theme, (items) => {
    items.splice(e.box, 1);
    e.box = null;
  });
}

const PLACE = {
  left: (frame, width) => ({ ...frame, x: 0 }),
  centre: (frame, width) => ({ ...frame, x: Math.round((width - frame.width) / 2) }),
  right: (frame, width) => ({ ...frame, x: width - frame.width }),
  top: (frame, _width, height) => ({ ...frame, y: 0 }),
  middle: (frame, _width, height) => ({ ...frame, y: Math.round((height - frame.height) / 2) }),
  bottom: (frame, _width, height) => ({ ...frame, y: height - frame.height }),
};

function alignedFrame(frame, edge) {
  const { width, height } = canvasShape();
  return PLACE[edge](frame, width, height);
}

function slideAlign(e, theme, edge) {
  const item = slideItems(e, theme)[e.box];
  if (!item) return;
  const next = alignedFrame(item.frame, edge);
  if (next.x === item.frame.x && next.y === item.frame.y) return;
  changeBoxes(e, theme, (items) => {
    items[e.box].frame = next;
  });
}

// Whatever a box's style leaves out is its theme's, so choosing the theme's again removes the key.
function restyle(e, theme, key, value) {
  changeBoxes(e, theme, (items) => {
    const content = items[e.box].content;
    if (content.kind === "shape") {
      content.fill = value;
      return;
    }
    const style = { ...content.style };
    if (value === "" || value === undefined) delete style[key]; else style[key] = value;
    if (Object.keys(style).length) content.style = style; else delete content.style;
  });
}

function formatBar(e, theme, items) {
  const button = (label, run, props = {}) => {
    const node = el("button", { className: "btn sm", type: "button", ...props }, label);
    node.addEventListener("click", run);
    return node;
  };
  const choose = (key, name, value, options, set) => {
    const node = el("select", { className: "input", "data-fmt": key }, ...options.map(([v, label]) => el("option", { value: v }, label)));
    node.setAttribute("aria-label", name);
    node.value = value;
    node.addEventListener("change", () => set(node.value));
    return node;
  };
  const full = items.length >= BOXES_MOST;
  const images = (app.library.media?.list ?? []).filter((item) => item.kind === "image");
  const image = choose("image", "Add a picture", "", [["", images.length ? "+ Image" : "No images in Media"], ...images.map((item) => [item.id, item.name])],
    (id) => { if (id) slideAdd(e, theme, "media", id); });
  image.disabled = full || !images.length;
  const parts = [button("+ Text", () => slideAdd(e, theme, "text"), { disabled: full, "data-fmt": "text" }), image,
    button("+ Shape", () => slideAdd(e, theme, "shape"), { disabled: full, "data-fmt": "shape" })];
  const content = items[e.box]?.content;
  if (!content) return parts;
  const plays = playsBehind(items);
  const behind = plays && e.box === 0;
  parts.push(el("span", { className: "sep" }),
    button("Front", () => slideRestack(e, theme, true), { disabled: behind || e.box === items.length - 1, "data-fmt": "front", title: behind ? "A video plays only behind the whole slide" : "Bring to front" }),
    button("Back", () => slideRestack(e, theme, false), { disabled: e.box <= Number(plays), "data-fmt": "back", title: "Send to back" }),
    button("Delete", () => slideRemove(e, theme), { disabled: content.kind === "words", "data-fmt": "delete", title: content.kind === "words" ? "The slide's words stay; size or move them instead" : "Delete this box" }));
  const frame = items[e.box].frame;
  const place = (edge, label, title) => {
    const next = alignedFrame(frame, edge);
    return button(label, () => slideAlign(e, theme, edge), { "aria-pressed": String(next.x === frame.x && next.y === frame.y), "data-fmt": `place-${edge}`, title });
  };
  parts.push(el("span", { className: "sep" }),
    place("left", "Align left", "Align the box to the left of the slide"),
    place("centre", "Align centre", "Align the box to the horizontal centre of the slide"),
    place("right", "Align right", "Align the box to the right of the slide"),
    place("top", "Align top", "Align the box to the top of the slide"),
    place("middle", "Align middle", "Align the box to the vertical middle of the slide"),
    place("bottom", "Align bottom", "Align the box to the bottom of the slide"));
  const colour = (value) => {
    const node = el("input", { className: "input", type: "color", value, "data-fmt": "color", title: "Colour" });
    node.addEventListener("change", () => restyle(e, theme, "color", node.value));
    return node;
  };
  if (content.kind === "shape") parts.push(el("span", { className: "sep" }), colour(content.fill));
  if (content.kind !== "words" && content.kind !== "text") return parts;
  const own = content.style ?? {};
  const look = { ...(theme?.text ?? { color: "#ffffff", size: 88, align: "center" }), ...own };
  const effects = own.effects ?? theme?.text?.effects ?? {};
  const size = el("input", { className: "input", type: "number", min: 16, max: 240, value: look.size, "data-fmt": "size", title: "Size" });
  size.addEventListener("change", () => restyle(e, theme, "size", clamp(Number(size.value) || look.size, 16, 240)));
  const toggle = (key, label, on, set, props = {}) => button(label, set, { "aria-pressed": String(Boolean(on)), "data-fmt": key, ...props });
  const effect = (name) => toggle(EFFECTS[name].key, name, effects[EFFECTS[name].key], () => {
    const { key, start, make } = EFFECTS[name];
    const next = { ...effects };
    if (next[key]) delete next[key]; else next[key] = make(start, "#000000");
    restyle(e, theme, "effects", next);
  });
  parts.push(el("span", { className: "sep" }),
    choose("font", "Font", own.font ?? "", FONT_CHOICES, (v) => restyle(e, theme, "font", v)), size, colour(look.color),
    toggle("bold", "B", look.bold, () => restyle(e, theme, "bold", !look.bold), { title: "Bold", style: { fontWeight: "800" } }),
    toggle("italic", "I", look.italic, () => restyle(e, theme, "italic", !look.italic), { title: "Italic", style: { fontStyle: "italic" } }),
    ...ALIGN_CHOICES.map(([v, label]) => toggle(`align-${v}`, label, look.align === v, () => restyle(e, theme, "align", v))),
    choose("spacing", "Line spacing", String(own.line_spacing ?? ""), SPACING_CHOICES, (v) => restyle(e, theme, "line_spacing", v ? Number(v) : "")),
    effect("Shadow"), effect("Outline"));
  return parts;
}

// A change on the canvas is this slide's own. "Apply to theme" makes the slide's boxes its theme's, for
// every slide that follows the theme, and the slide follows it again; a starter theme is never
// changed, so it becomes a new theme the song then uses.
function layoutScope(e, theme) {
  const own = e.sections[e.at[0]]?.looks?.[e.at[1]];
  const row = el("div", { className: "scope", "data-scope": own ? "slide" : "theme" });
  if (!own) {
    row.append(el("span", { className: "small" }, `This slide follows ${theme?.name ?? "its theme"}. A change here is for this slide only.`));
    return row;
  }
  const apply = el("button", { className: "btn sm", type: "button", "data-fmt": "apply-theme", disabled: !theme, title: "Every slide that follows the theme takes this slide's boxes" }, `Apply to ${theme?.name ?? "theme"}`);
  apply.addEventListener("click", () => applyToTheme(e, theme));
  const revert = el("button", { className: "btn sm", type: "button", "data-fmt": "use-theme", title: "Drop this slide's own boxes" }, "Use the theme's layout");
  revert.addEventListener("click", () => {
    remember(e);
    e.sections[e.at[0]].looks[e.at[1]] = null;
    e.box = null;
    renderEditor();
    saveEdit();
  });
  row.append(el("span", { className: "small" }, "This slide has its own layout."), apply, revert);
  return row;
}

async function applyToTheme(e, theme) {
  const [si, i] = e.at;
  const items = e.sections[si].looks[i];
  e.saved = "Saving";
  $("#edSaved").textContent = e.saved;
  try {
    app.starters ??= await invoke("theme_starters");
    const starter = app.starters.includes(theme.id);
    const next = { ...structuredClone(theme), items: structuredClone(items) };
    if (starter) Object.assign(next, { id: freeId(theme.name, new Set(app.themes.map((t) => t.id)), 40, "theme"), name: `${Array.from(theme.name).slice(0, 75).join("")} copy` });
    const saved = await invoke(starter ? "theme_add" : "theme_update", { theme: next });
    const at = app.themes.findIndex((t) => t.id === saved.id);
    if (at < 0) app.themes.push(saved);
    else app.themes[at] = saved;
    app.loaded += 1;
    toast(`${saved.name} saved`);
    loadThemes();
    if (app.edit !== e || e.sections[si]?.looks?.[i] !== items) return renderEditor();
    remember(e);
    e.sections[si].looks[i] = null;
    e.box = null;
    if (starter) e.theme = saved.id;
    renderEditor();
    saveEdit();
    if (starter && e.svc?.on) saveServiceLook(e);
  } catch (fault) {
    e.saved = faultText(fault);
    if (app.edit === e) $("#edSaved").textContent = e.saved;
  }
}

// The song's words, groups, boxes and order as they stand, for undo and redo.
function editSnapshot(e) {
  return JSON.stringify({ sections: e.sections, at: e.at, arrangement: e.arrangement, arrangements: e.arrangements });
}

// Called before each change. A run of typing in one place is one step, so `typing` names that place
// and the keystrokes after the first add nothing.
function remember(e, typing = null) {
  e.undo.push(editSnapshot(e));
  if (e.undo.length > EDIT_HISTORY) e.undo.shift();
  e.redo = [];
  e.typing = typing;
  $("#edUndo").disabled = false;
  $("#edRedo").disabled = true;
}

function undoEdit(back) {
  const e = app.edit;
  const [from, to] = back ? [e.undo, e.redo] : [e.redo, e.undo];
  if (!from.length) return;
  to.push(editSnapshot(e));
  Object.assign(e, JSON.parse(from.pop()), { box: null, typing: null, sel: null, anchor: null });
  e.back = true;
  renderEditor();
  saveEdit();
}

// Moves a dragged edge or middle onto the canvas's edge or middle when it comes within SNAP_PX.
function snapped(at, length, size, moving) {
  const marks = [0, size / 2, size];
  const ends = moving === "start" ? [at] : moving === "end" ? [at + length] : [at, at + length / 2, at + length];
  let best = null;
  for (const [i, end] of ends.entries()) {
    for (const mark of marks) {
      const off = mark - end;
      if (Math.abs(off) <= SNAP_PX && (!best || Math.abs(off) < Math.abs(best.off))) best = { off, mark, i };
    }
  }
  return best;
}

function dragged(start, handle, dx, dy) {
  const { width, height } = canvasShape();
  let { x, y, width: w, height: h } = start;
  const guides = {};
  if (!handle) {
    x = Math.min(Math.max(0, x + dx), width - w);
    y = Math.min(Math.max(0, y + dy), height - h);
    const sx = snapped(x, w, width);
    const sy = snapped(y, h, height);
    if (sx) { x += sx.off; guides.v = sx.mark; }
    if (sy) { y += sy.off; guides.h = sy.mark; }
    return { frame: { x, y, width: w, height: h }, guides };
  }
  const edge = (from, length, delta, size, low, key) => {
    let a = from, b = from + length;
    if (low) a = Math.min(Math.max(0, a + delta), b - BOX_MIN);
    else b = Math.max(Math.min(size, b + delta), a + BOX_MIN);
    const s = snapped(low ? a : b, 0, size, "start");
    if (s && (low ? b - (a + s.off) : b + s.off - a) >= BOX_MIN) {
      if (low) a += s.off; else b += s.off;
      guides[key] = s.mark;
    }
    return [a, b - a];
  };
  if (/[we]/.test(handle)) [x, w] = edge(x, w, dx, width, handle.includes("w"), "v");
  if (/[ns]/.test(handle)) [y, h] = edge(y, h, dy, height, handle.includes("n"), "h");
  return { frame: { x, y, width: w, height: h }, guides };
}

function showGuides(face, guides) {
  const { width, height } = canvasShape();
  const [v, h] = [face.querySelector(".guide.v"), face.querySelector(".guide.h")];
  v.hidden = guides.v === undefined;
  h.hidden = guides.h === undefined;
  if (guides.v !== undefined) v.style.left = `${(guides.v / width) * 100}%`;
  if (guides.h !== undefined) h.style.top = `${(guides.h / height) * 100}%`;
}

// A click picks a box, a second click without moving types in it, and once typing, a press in its
// words places the caret as in any text. Words the caret came to unpressed, as when the editor opens,
// still move their box when dragged.
function boxDown(e, face, theme, event) {
  const box = event.target.closest(".bx");
  const handle = event.target.closest(".hd")?.dataset.hd ?? "";
  const words = box?.querySelector(".txt");
  const at = Number(box?.dataset.at);
  if (!box) {
    if (e.box !== null && e.box !== undefined) { e.box = null; renderEditor(); }
    return;
  }
  if (!handle && words && words.contains(document.activeElement) && (e.typing || (e.box === at && !e.unpressed))) return;
  event.preventDefault();
  const start = { ...slideItems(e, theme)[at].frame };
  const scale = canvasShape().width / face.getBoundingClientRect().width;
  const from = [event.clientX, event.clientY];
  let frame = null;
  const move = (step) => {
    const [dx, dy] = [(step.clientX - from[0]) * scale, (step.clientY - from[1]) * scale];
    if (!frame && Math.hypot(step.clientX - from[0], step.clientY - from[1]) < 3) return;
    const next = dragged(start, handle, dx, dy);
    frame = Object.fromEntries(Object.entries(next.frame).map(([key, value]) => [key, Math.round(value)]));
    frameBox(box, frame);
    showGuides(face, next.guides);
  };
  const up = () => {
    face.removeEventListener("pointermove", move);
    face.removeEventListener("pointerup", up);
    face.removeEventListener("pointercancel", up);
    showGuides(face, {});
    const picked = e.box === at;
    e.box = at;
    if (frame) {
      remember(e);
      ownItems(e, theme)[at].frame = frame;
      renderEditor();
      saveEdit();
    } else if (picked && words) {
      words.focus();
      e.unpressed = false;
      const caret = document.getSelection();
      const spot = document.caretRangeFromPoint(...from);
      caret.selectAllChildren(words);
      if (words.contains(spot?.startContainer)) caret.collapse(spot.startContainer, spot.startOffset);
      else caret.collapseToEnd();
    } else renderEditor();
  };
  face.addEventListener("pointermove", move);
  face.addEventListener("pointerup", up);
  face.addEventListener("pointercancel", up);
  try { face.setPointerCapture(event.pointerId); } catch { /* a synthetic press has no pointer to capture */ }
}
