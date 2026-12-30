"use strict";

const STAGE_SAMPLE = {
  current: "Out past the breakers\nThe lanterns are low",
  next: "Bring us in, bring us in",
  chords: "[G]Out past the [C]breakers",
  notes: "Hold the last line",
  note: "Wrap up in five",
  clock: "9:05 AM",
  timer: { name: "Main", text: "4:59", seconds: 299 },
  timers: [{ timer: "main", name: "Main", text: "4:59", seconds: 299 }, { timer: "walk", name: "Walk-in", text: "9:12", seconds: 552 }],
  up_next: "Sermon",
  video_left: "1:05",
  group: "Verse",
  slides_left: 3,
  pco_timer: "42:10",
  pco_seconds: 2530,
  boxes: [
    { part: "current", frame: { x: 40, y: 40, width: 900, height: 360 }, size: 64, align: "center", color: "#ffffff", fit: "shrink" },
    { part: "next", frame: { x: 40, y: 420, width: 900, height: 160 }, size: 36, color: "#8c92a0" },
    { part: "chords", frame: { x: 40, y: 600, width: 900, height: 160 }, size: 40, color: "#78c8ff" },
    { part: "notes", frame: { x: 40, y: 780, width: 900, height: 120 }, size: 32 },
    { part: "clock", frame: { x: 980, y: 40, width: 420, height: 100 }, size: 56, align: "right" },
    { part: "timer", frame: { x: 1420, y: 40, width: 460, height: 100 }, size: 56, timer: "main" },
    { part: "pco_timer", frame: { x: 980, y: 160, width: 420, height: 100 }, size: 48 },
    { part: "group", frame: { x: 1420, y: 160, width: 220, height: 80 }, size: 32 },
    { part: "slides_left", frame: { x: 1660, y: 160, width: 220, height: 80 }, size: 32 },
    { part: "message", frame: { x: 980, y: 280, width: 900, height: 100 }, size: 40, color: "#6ee78c" },
    { part: "up_next", frame: { x: 980, y: 400, width: 420, height: 80 }, size: 28 },
    { part: "video_left", frame: { x: 1420, y: 400, width: 460, height: 80 }, size: 36 },
    { part: "text", frame: { x: 980, y: 500, width: 900, height: 80 }, text: "Band only", size: 32, align: "center" },
    { part: "preview", frame: { x: 980, y: 600, width: 900, height: 440 }, screen: "audience", fit: "fit" },
  ],
};

const PART_TEXT = {
  current: (view) => view.current ?? "",
  next: (view) => view.next ?? "",
  clock: (view) => view.clock ?? "",
  timer: (view, box) => timerReading(view, box)?.text ?? "",
  notes: (view) => view.notes ?? "",
  message: (view) => view.note ?? "",
  up_next: (view) => (view.up_next ? `Up next: ${view.up_next}` : ""),
  video_left: (view) => view.video_left ?? "",
  chords: (view) => view.chords ?? "",
  group: (view) => view.group ?? "",
  slides_left: (view) => (view.slides_left == null ? "" : `${view.slides_left} left`),
  text: (_view, box) => box.text ?? "",
  preview: () => "",
  pco_timer: (view) => view.pco_timer ?? "",
};

function timerReading(view, box) {
  if (box.timer) return (view.timers ?? []).find((reading) => reading.timer === box.timer) ?? view.timer;
  return view.timer;
}

function boxText(view, box) {
  return (PART_TEXT[box.part] ?? (() => ""))(view, box);
}

function paintStagePage(view) {
  const canvas = document.getElementById("stageCanvas");
  const boxes = view.boxes ?? [];
  canvas.replaceChildren(...boxes.map((box) => {
    const node = document.createElement("div");
    node.className = `stagebox ${box.part}${box.fit === "fill" ? " fill" : ""}`;
    node.dataset.part = box.part;
    node.style.left = `${(box.frame.x / 1920) * 100}%`;
    node.style.top = `${(box.frame.y / 1080) * 100}%`;
    node.style.width = `${(box.frame.width / 1920) * 100}%`;
    node.style.height = `${(box.frame.height / 1080) * 100}%`;
    node.style.fontSize = `${((box.size ?? 48) / 1920) * 100}vw`;
    node.style.color = box.color ?? (box.part === "timer" || box.part === "pco_timer" ? "#ffc440" : box.part === "next" ? "#8c92a0" : "#ffffff");
    node.style.justifyContent = box.align === "center" ? "center" : box.align === "right" ? "flex-end" : "flex-start";
    node.style.alignItems = "center";
    node.style.textAlign = box.align ?? "left";
    if (box.part === "preview") {
      if (view.preview) {
        const img = document.createElement("img");
        img.alt = box.screen === "stream" ? "Stream screen" : "Audience screen";
        img.src = view.preview;
        node.append(img);
      } else {
        node.textContent = box.screen === "stream" ? "Stream screen" : "Audience screen";
      }
    } else {
      node.textContent = boxText(view, box);
    }
    return node;
  }));
}

async function loadStagePage() {
  if (!document.getElementById("stageCanvas")) return;
  const params = new URLSearchParams(location.search);
  const screen = params.get("screen") ?? "stage";
  try {
    const response = await fetch(`/v1/stage?screen=${encodeURIComponent(screen)}`);
    if (response.ok) {
      paintStagePage(await response.json());
      return;
    }
  } catch {
  }
  paintStagePage(window.STAGE_VIEW ?? STAGE_SAMPLE);
}

loadStagePage();
setInterval(loadStagePage, 500);
