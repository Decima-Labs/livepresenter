"use strict";
const tl = { song: null, recording: null, busy: false };
function timelineSongId() {
  const live = liveCue()?.cue;
  if (live?.kind === "song") return live.song;
  if (app.edit?.song?.id) return app.edit.song.id;
  if (app.pick?.kind === "song") return app.pick.id;
  return app.pick?.kind === "cue" && app.pick.cue?.kind === "song" ? app.pick.cue.song : null;
}
async function loadTimelineSong() {
  const id = timelineSongId();
  tl.song = id ? await invoke("song", { id }).catch(() => null) : null;
  return tl.song;
}
function timelineReading() { return app.timeline ?? null; }
function paintTimeline() {
  if (!$("#sheetTimeline")?.open) return;
  const reading = timelineReading(), up = app.link === "up";
  for (const id of ["tlPlay", "tlPause", "tlSeek", "tlLoop"]) $(`#${id}`).disabled = !up || !reading;
  $("#tlRecord").disabled = !up || !tl.song || tl.busy;
  $("#tlSave").disabled = !tl.song || tl.busy || !!tl.recording;
  $("#tlCancel").hidden = !tl.recording;
  $("#tlPlay").setAttribute("aria-pressed", String(!!reading?.playing));
  $("#tlLoop").setAttribute("aria-pressed", String(!!reading?.looping));
  $("#tlTime").textContent = reading ? `${(reading.position_ms / 1000).toFixed(2)} s` : "Put the song up to play its timeline";
  $("#tlRecord").textContent = tl.recording ? "Save times" : "Record times";
  const clock = tl.song?.timeline?.clock;
  $("#tlClock").value = clock?.kind === "audio" ? clock.media : clock?.kind === "timecode" ? clock.source : "free";
  const cues = tl.recording ? tl.recording.cues : (tl.song?.timeline?.cues ?? []);
  const key = JSON.stringify([tl.song?.id, cues, !!tl.recording]);
  if (app.drawn.timeline === key) return;
  app.drawn.timeline = key;
  $("#tlCues").replaceChildren(...cues.map((cue, at) => timelineCueRow(cue, at)));
}
function timelineCueRow(cue, at) {
  const row = el("div", { className: "tlcue" });
  const field = (attrs, on) => { const input = el("input", attrs); input.addEventListener("change", on); return input; };
  const time = field({ className: "input sm", type: "number", min: "0", value: String(cue.at_ms), "aria-label": "Cue time in milliseconds" }, () => editCue(at, { at_ms: time.value }));
  const slide = field({ className: "input sm", type: "number", min: "1", value: cue.slide == null ? "" : String(cue.slide + 1), "aria-label": "Slide counting from 1" }, () => editCue(at, { slide: slide.value }));
  const action = el("select", { className: "input sm", "aria-label": "Action" });
  const kind = cue.action?.type === "clear" ? "clear" : cue.action?.type === "show_text" ? "show_text" : cue.action ? "kept" : "";
  for (const [value, label] of [["", "No action"], ["clear", "Clear the slide"], ["show_text", "Show words"], ...(kind === "kept" ? [["kept", "Saved action"]] : [])]) action.append(el("option", { value }, label));
  action.value = kind;
  const words = field({ className: "input sm grow", value: cue.action?.type === "show_text" ? cue.action.text : "", placeholder: "Words to show", "aria-label": "Words to show" }, () => editCue(at, { action: "show_text", text: words.value }));
  words.hidden = kind !== "show_text";
  action.addEventListener("change", () => editCue(at, { action: action.value, text: words.value }));
  const drop = el("button", { className: "btn sm", type: "button" }, "Remove");
  drop.addEventListener("click", () => dropCue(at));
  row.append(time, slide, action, words, drop);
  return row;
}
function currentTimeline() {
  const held = tl.song?.timeline;
  return held ? { clock: { kind: "free" }, looping: false, cues: [], ...held, cues: [...(held.cues ?? [])] } : { clock: { kind: "free" }, looping: false, cues: [] };
}
function timelineFault(detail) { sheetError($("#tlErr"), detail ? { detail } : null); }
async function saveTimeline(timeline) {
  const song = tl.song; if (!song) return false;
  tl.busy = true;
  try {
    const next = { ...song };
    if (timeline && (timeline.cues.length || timeline.clock?.kind !== "free" || timeline.looping)) next.timeline = timeline; else delete next.timeline;
    tl.song = await invoke("song_replace", { song: next, opened: song, back: false });
    if (app.edit?.song.id === song.id) app.edit.song = tl.song;
    timelineFault(null);
    tl.busy = false; app.drawn.timeline = ""; paintTimeline();
    return true;
  } catch (fault) {
    timelineFault(faultText(fault));
    if (fault?.code === "song_changed") await loadTimelineSong();
    tl.busy = false; app.drawn.timeline = ""; paintTimeline();
    return false;
  }
}
function readTime(value) {
  if (value === "" || value == null) return null;
  const ms = Math.round(Number(value));
  return Number.isFinite(ms) && ms >= 0 ? ms : null;
}
function editCue(at, change) {
  if (tl.recording) return;
  const timeline = currentTimeline(), cue = { ...timeline.cues[at] };
  if ("at_ms" in change) {
    const ms = readTime(change.at_ms);
    if (ms == null) return timelineFault("A cue time is a number of milliseconds, 0 or more");
    cue.at_ms = ms;
  }
  if ("slide" in change) {
    if (change.slide === "") delete cue.slide;
    else {
      const slide = Math.round(Number(change.slide));
      if (!Number.isFinite(slide) || slide < 1) return timelineFault("A slide is counted from 1");
      cue.slide = slide - 1;
    }
  }
  if ("action" in change) {
    if (!change.action || change.action === "kept") { if (change.action !== "kept") delete cue.action; }
    else if (change.action === "clear") cue.action = { area: "live", type: "clear" };
    else if (change.action === "show_text") {
      const text = (change.text ?? "").trim();
      if (!text) return timelineFault("Words to show can't be empty");
      cue.action = { area: "live", type: "show_text", text };
    }
  }
  if (cue.slide == null && cue.action == null) return timelineFault("A cue needs a slide, an action, or both");
  timelineFault(null);
  timeline.cues[at] = cue; timeline.cues.sort((a, b) => a.at_ms - b.at_ms); saveTimeline(timeline);
}
function dropCue(at) {
  if (tl.recording) return;
  const timeline = currentTimeline(); timeline.cues.splice(at, 1); saveTimeline(timeline);
}
async function setClock() {
  const timeline = currentTimeline(), value = $("#tlClock").value;
  timeline.clock = value === "free" ? { kind: "free" } : value === "ltc" || value === "mtc" ? { kind: "timecode", source: value } : { kind: "audio", media: value };
  await saveTimeline(timeline);
}
async function engineTime() { return (await invoke("live").catch(() => null))?.timeline?.position_ms ?? 0; }
async function timelineSend(command) {
  const refused = await send(command);
  if (refused) timelineFault(faultText(refused));
  return refused;
}
function cancelTimelineRecord() {
  if (!tl.recording) return;
  tl.recording = null;
  app.drawn.timeline = "";
  paintTimeline();
}
async function keepTimelineStep(was, live, at) {
  if (!tl.recording) return;
  if (!live || live.cue?.kind !== "song" || live.cue.song !== tl.recording.song) { cancelTimelineRecord(); timelineFault("Recording stopped because the song changed"); return; }
  at = Math.round(at ?? await engineTime());
  if (live.index > (was?.index ?? -1)) tl.recording.cues.push({ at_ms: at, slide: live.index });
  else tl.recording.cues = tl.recording.cues.filter((cue) => cue.slide <= live.index);
  app.drawn.timeline = "";
  paintTimeline();
}
async function recordTimeline() {
  const song = await loadTimelineSong(); if (!song) return;
  if (tl.recording) {
    const recorded = tl.recording;
    if (tl.song?.id !== recorded.song) { cancelTimelineRecord(); return timelineFault("Recording stopped because the song changed"); }
    const timeline = currentTimeline();
    const kept = timeline.cues.filter((cue) => cue.action);
    timeline.cues = [...recorded.cues, ...kept].sort((a, b) => a.at_ms - b.at_ms);
    if (!(await saveTimeline(timeline))) return;
    tl.recording = null;
    await timelineSend({ area: "live", type: "timeline_pause" });
    app.drawn.timeline = ""; paintTimeline();
    return;
  }
  tl.recording = { song: song.id, cues: [{ at_ms: 0, slide: 0 }] };
  if (!song.timeline?.cues?.length) {
    const timeline = currentTimeline();
    timeline.cues = [{ at_ms: 0, slide: 0 }];
    if (!(await saveTimeline(timeline))) { tl.recording = null; return; }
  }
  if (await timelineSend({ area: "live", type: "show_cue", cue: { kind: "song", song: song.id }, slide: 0 })) { tl.recording = null; paintTimeline(); return; }
  if (await timelineSend({ area: "live", type: "timeline_play" })) { tl.recording = null; paintTimeline(); return; }
  const reading = (await invoke("live").catch(() => null))?.timeline;
  if (!reading?.playing) { tl.recording = null; timelineFault("The timeline didn't start"); paintTimeline(); return; }
  timelineFault(null);
  app.drawn.timeline = ""; paintTimeline();
}
async function openTimeline() {
  if (tl.recording && tl.recording.song !== timelineSongId()) cancelTimelineRecord();
  await loadTimelineSong();
  const sounds = (await invoke("media").catch(() => ({ media: [] }))).media?.filter((media) => media.kind === "audio") ?? [];
  $("#tlClock").replaceChildren(el("option", { value: "free" }, "Free-running clock"), el("option", { value: "ltc" }, "LTC timecode"), el("option", { value: "mtc" }, "MTC timecode"), ...sounds.map((media) => el("option", { value: media.id }, media.name ?? media.id)));
  app.drawn.timeline = ""; paintTimeline(); $("#sheetTimeline").showModal();
}
$("#timelineBtn")?.addEventListener("click", openTimeline);
$("#tlPlay")?.addEventListener("click", () => timelineSend({ area: "live", type: "timeline_play" }));
$("#tlPause")?.addEventListener("click", () => timelineSend({ area: "live", type: "timeline_pause" }));
$("#tlSeek")?.addEventListener("click", () => timelineSend({ area: "live", type: "timeline_seek", position_ms: Math.max(0, Math.round(Number($("#tlSeekTo").value) || 0)) }));
$("#tlLoop")?.addEventListener("click", () => timelineSend({ area: "live", type: "timeline_loop", on: !timelineReading()?.looping }));
$("#tlClock")?.addEventListener("change", setClock);
$("#tlRecord")?.addEventListener("click", recordTimeline);
$("#tlCancel")?.addEventListener("click", () => { cancelTimelineRecord(); timelineSend({ area: "live", type: "timeline_pause" }); });
$("#tlAdd")?.addEventListener("click", async () => { const timeline = currentTimeline(); timeline.cues.push({ at_ms: Math.round(await engineTime()), slide: liveCue()?.index ?? 0 }); saveTimeline(timeline); });
$("#tlSave")?.addEventListener("click", () => saveTimeline(currentTimeline()));
$("#sheetTimeline")?.addEventListener("close", () => { if (tl.recording) cancelTimelineRecord(); });
