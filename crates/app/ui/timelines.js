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
  tl.song = id ? (tl.song?.id === id ? tl.song : await invoke("song", { id }).catch(() => null)) : null;
  return tl.song;
}

function paintTimeline() {
  if (!$("#sheetTimeline")?.open) return;
  const reading = app.live?.timeline;
  const up = app.link === "up";
  for (const id of ["tlPlay", "tlPause", "tlSeek", "tlLoop"]) $(`#${id}`).disabled = !up || !reading;
  $("#tlRecord").disabled = !up || !tl.song;
  $("#tlSave").disabled = !tl.song || tl.busy;
  $("#tlPlay").setAttribute("aria-pressed", String(!!reading?.playing));
  $("#tlLoop").setAttribute("aria-pressed", String(!!reading?.looping));
  $("#tlTime").textContent = reading ? `${(reading.position_ms / 1000).toFixed(2)} s` : "Put the song up to play its timeline";
  const clock = tl.song?.timeline?.clock;
  $("#tlClock").value = clock?.kind === "audio" ? clock.media : clock?.kind === "timecode" ? clock.source : "free";
  const cues = tl.song?.timeline?.cues ?? [];
  const key = JSON.stringify([tl.song?.id, cues, reading, tl.recording]);
  if (app.drawn.timeline === key) return;
  app.drawn.timeline = key;
  $("#tlCues").replaceChildren(...cues.map((cue, at) => {
    const row = el("div", { className: "tlcue" });
    const time = el("input", { className: "input sm", type: "number", min: "0", value: String(cue.at_ms), "aria-label": "Cue time in milliseconds" });
    time.addEventListener("change", () => editCue(at, { at_ms: Math.max(0, Math.round(Number(time.value) || 0)) }));
    const slide = el("input", { className: "input sm", type: "number", min: "0", value: cue.slide ?? "", "aria-label": "Slide counting from 0" });
    slide.addEventListener("change", () => editCue(at, { slide: slide.value === "" ? undefined : Math.max(0, Math.round(Number(slide.value) || 0)) }));
    const action = el("input", { className: "input sm grow", value: cue.action ? JSON.stringify(cue.action) : "", placeholder: "Action JSON", "aria-label": "Action as a live command" });
    action.addEventListener("change", () => {
      if (!action.value.trim()) return editCue(at, { action: undefined });
      try { editCue(at, { action: JSON.parse(action.value) }); } catch { sheetError($("#tlErr"), { detail: "The action isn't a command" }); }
    });
    const drop = el("button", { className: "btn sm", type: "button" }, "Remove");
    drop.addEventListener("click", () => dropCue(at));
    row.append(time, slide, action, drop);
    return row;
  }));
}

function currentTimeline() {
  const held = tl.song?.timeline;
  return held ? { clock: { kind: "free" }, looping: false, cues: [], ...held, cues: [...(held.cues ?? [])] } : { clock: { kind: "free" }, looping: false, cues: [] };
}

async function saveTimeline(timeline) {
  const song = tl.song;
  if (!song) return;
  tl.busy = true;
  try {
    const next = { ...song };
    if (timeline && (timeline.cues.length || timeline.clock?.kind !== "free" || timeline.looping)) next.timeline = timeline;
    else delete next.timeline;
    tl.song = await invoke("song_replace", { song: next, opened: song, back: false });
    if (app.edit?.song.id === song.id) app.edit.song = tl.song;
    sheetError($("#tlErr"), null);
  } catch (fault) { sheetError($("#tlErr"), fault); }
  tl.busy = false;
  app.drawn.timeline = "";
  paintTimeline();
}

function editCue(at, change) {
  const timeline = currentTimeline();
  const cue = { ...timeline.cues[at], ...change };
  if (cue.slide == null) delete cue.slide;
  if (cue.action == null) delete cue.action;
  timeline.cues[at] = cue;
  timeline.cues.sort((a, b) => a.at_ms - b.at_ms);
  saveTimeline(timeline);
}

function dropCue(at) {
  const timeline = currentTimeline();
  timeline.cues.splice(at, 1);
  saveTimeline(timeline);
}

async function setClock() {
  const timeline = currentTimeline();
  const value = $("#tlClock").value;
  timeline.clock = value === "free" ? { kind: "free" } : value === "ltc" || value === "mtc" ? { kind: "timecode", source: value } : { kind: "audio", media: value };
  await saveTimeline(timeline);
}

async function engineTime() {
  return (await invoke("live").catch(() => null))?.timeline?.position_ms ?? 0;
}

async function recordTimeline() {
  const song = await loadTimelineSong();
  if (!song) return;
  if (tl.recording) {
    const times = tl.recording;
    tl.recording = null;
    $("#tlRecord").textContent = "Record times";
    const timeline = currentTimeline();
    timeline.cues = times.map((at_ms, slide) => ({ at_ms, slide }));
    await saveTimeline(timeline);
    await send({ area: "live", type: "timeline_pause" });
    return;
  }
  tl.recording = [0];
  $("#tlRecord").textContent = "Save times";
  await send({ area: "live", type: "show_cue", cue: { kind: "song", song: song.id }, slide: 0 });
  await send({ area: "live", type: "timeline_play" });
}

async function openTimeline() {
  await loadTimelineSong();
  const sounds = (await invoke("media").catch(() => ({ media: [] }))).media?.filter((media) => media.kind === "audio") ?? [];
  $("#tlClock").replaceChildren(el("option", { value: "free" }, "Free-running clock"), el("option", { value: "ltc" }, "LTC timecode"), el("option", { value: "mtc" }, "MTC timecode"), ...sounds.map((media) => el("option", { value: media.id }, media.name ?? media.id)));
  app.drawn.timeline = "";
  paintTimeline();
  $("#sheetTimeline").showModal();
}

$("#timelineBtn")?.addEventListener("click", openTimeline);
$("#tlPlay")?.addEventListener("click", () => send({ area: "live", type: "timeline_play" })); $("#tlPause")?.addEventListener("click", () => send({ area: "live", type: "timeline_pause" }));
$("#tlSeek")?.addEventListener("click", () => send({ area: "live", type: "timeline_seek", position_ms: Math.max(0, Math.round(Number($("#tlSeekTo").value) || 0)) }));
$("#tlLoop")?.addEventListener("click", () => send({ area: "live", type: "timeline_loop", on: !app.live?.timeline?.looping }));
$("#tlClock")?.addEventListener("change", setClock);
$("#tlRecord")?.addEventListener("click", recordTimeline);
$("#tlAdd")?.addEventListener("click", async () => { const timeline = currentTimeline(); timeline.cues.push({ at_ms: Math.round(await engineTime()), slide: liveCue()?.index ?? 0 }); saveTimeline(timeline); });
$("#tlSave")?.addEventListener("click", () => saveTimeline(currentTimeline()));
$("#nextBtn")?.addEventListener("click", async () => { if (tl.recording) tl.recording.push(Math.round(await engineTime())); }, true);
