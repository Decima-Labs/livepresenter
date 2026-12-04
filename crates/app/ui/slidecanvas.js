"use strict";

// The song editor's slide drawn as the audience sees it, at the audience canvas's own shape, with each
// box placed in canvas pixels as the engine places it. A box is dragged to move it, by a handle to size
// it, and clicked to type in it; the first change gives the slide boxes of its own.

const SNAP_PX = 12;
const BOX_MIN = 40;
const HANDLES = ["nw", "n", "ne", "e", "se", "s", "sw", "w"];

function canvasShape() {
  return app.canvas ?? { width: 1920, height: 1080 };
}

// The canvas takes the shape of the display the audience screen fills, so it's read each time the
// editor opens rather than kept from launch.
async function loadCanvasShape() {
  try {
    const { canvas } = await invoke("screen_displays");
    if (canvas?.width > 0 && canvas?.height > 0) app.canvas = canvas;
  } catch {
    // An engine that can't say keeps the shape last read, else 16:9.
  }
  if (app.edit) renderEditor();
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
  const box = el("div", { className: `bx ${content.kind}`, "aria-selected": String(e.box === at) });
  box.dataset.at = at;
  frameBox(box, item.frame);
  if (content.kind === "words" || content.kind === "text") {
    const words = el("div", { className: "txt", contentEditable: "true", spellcheck: false, style: boxStyle(theme, content.style, cqw) });
    words.setAttribute("aria-label", content.kind === "words" ? "Slide words" : "Text box");
    words.textContent = content.kind === "words" ? here?.text ?? "" : content.text;
    words.addEventListener("input", () => typed(e, at, content.kind, words, theme));
    box.append(words);
  } else if (content.kind === "shape") {
    Object.assign(box.style, { background: content.fill, opacity: String(content.opacity / 100), borderRadius: content.shape === "ellipse" ? "50%" : "" });
  } else if (content.kind === "media") {
    const picture = el("img", { alt: "", draggable: false, style: { objectFit: content.fit === "fill" ? "cover" : "contain" } });
    mediaThumb(content.media).then((url) => { if (url) picture.src = url; });
    box.append(picture);
  }
  if (e.box === at) box.append(...HANDLES.map((hd) => el("span", { className: "hd", "data-hd": hd })));
  return box;
}

function typed(e, at, kind, words, theme) {
  const text = words.innerText.replace(/\n+$/, "");
  if (kind === "words") {
    e.sections[e.at[0]].slides[e.at[1]] = text;
    const rows = $$("#elist .erow");
    const row = rows.find((r) => r.getAttribute("aria-current") === "true");
    if (row) {
      row.querySelector(".t").textContent = text;
      row.querySelector(".slide").replaceWith(slide(text, theme));
    }
  } else {
    ownItems(e, theme)[at].content.text = text;
  }
  saveEdit(400);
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
  return face;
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
// words places the caret as in any text.
function boxDown(e, face, theme, event) {
  const box = event.target.closest(".bx");
  const handle = event.target.closest(".hd")?.dataset.hd ?? "";
  const words = box?.querySelector(".txt");
  if (!box) {
    if (e.box !== null && e.box !== undefined) { e.box = null; renderEditor(); }
    return;
  }
  if (!handle && words && words.contains(document.activeElement)) return;
  event.preventDefault();
  const at = Number(box.dataset.at);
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
      ownItems(e, theme)[at].frame = frame;
      renderEditor();
      saveEdit();
    } else if (picked && words) {
      words.focus();
      const caret = document.getSelection();
      caret.selectAllChildren(words);
      caret.collapseToEnd();
    } else renderEditor();
  };
  face.addEventListener("pointermove", move);
  face.addEventListener("pointerup", up);
  face.addEventListener("pointercancel", up);
  try { face.setPointerCapture(event.pointerId); } catch { /* a synthetic press has no pointer to capture */ }
}
