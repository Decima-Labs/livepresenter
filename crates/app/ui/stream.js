// Streaming the stream screen live with the sound LivePresenter plays: Setup › Record & stream, where the server
// and key are set, Go live starts it, and the health line says how it is going. In the show a
// STREAM pill by On Air says it is going, wherever it was started. The key field is only ever
// sent, never filled back in.

let streamTick = 0;

async function loadStream() {
  try {
    app.stream = await invoke("stream");
  } catch (fault) {
    app.stream = { fault };
  }
  renderStream();
}

function streamHealth(going) {
  const rate = `${going.kbps_sent} of ${going.kbps_target} kbps`;
  const dropped = `${going.frames_dropped} ${going.frames_dropped === 1 ? "frame" : "frames"} dropped`;
  const again = `${going.reconnects} ${going.reconnects === 1 ? "reconnect" : "reconnects"}`;
  const state = { live: "Live", connecting: "Connecting", reconnecting: "Reconnecting" }[going.state];
  // More than one frame in a hundred lost means the internet can't carry the stream.
  const slow = going.kbps_target > 2500 && going.frames_dropped > going.seconds * 0.3 ? " · Your internet can't keep up: end the stream and choose a lower quality" : "";
  return `${state} ${recordClock(going.seconds)} · ${rate} · ${dropped} · ${again}${slow}`;
}

function renderStream() {
  const str = app.stream;
  if (!str) return;
  const on = str.fault ? null : str.streaming;
  const stopped = stoppedItself(stops.stream, on, str);
  $("#strPill").hidden = !(on || stopped);
  $("#strPill").dataset.state = on ? on.state : stopped ? "stopped" : "";
  if (stopped) put($("#strPillTime"), "STREAM stopped");
  if (on) put($("#strPillTime"), on.state === "live" ? `STREAM ${recordClock(on.seconds)}` : `STREAM ${on.state}`);
  if (str.fault) {
    put($("#strHealth"), faultText(str.fault));
    return;
  }
  sayRun("stream", on ? `Stream ${on.state}` : "Stream ended", stopped);
  const going = str.streaming;
  const url = $("#strUrl");
  if (document.activeElement !== url && !url.dataset.dirty) url.value = str.url || "";
  $("#strKey").placeholder = str.key_kept ? "Kept in the Keychain" : "";
  $("#strForget").hidden = !str.key_kept;
  $("#strUrl").disabled = $("#strKey").disabled = $("#strSave").disabled = $("#strForget").disabled = $("#strKbps").disabled = $("#strFeed").disabled = Boolean(going);
  const btn = $("#strBtn");
  put(btn, going ? "End stream" : "Go live");
  btn.setAttribute("aria-pressed", String(Boolean(going)));
  btn.disabled = !going && !(str.url && str.key_kept);
  const health = $("#strHealth");
  health.dataset.state = going ? going.state : "";
  health.setAttribute("aria-live", going ? "off" : "polite");
  put(health, going ? streamHealth(going) + (going.state === "live" || !str.problem ? "" : ` · ${str.problem}`)
    : str.problem ? `Stopped: ${str.problem}` : str.url && str.key_kept ? "Ready to go live" : "Save a server and stream key to go live");
}

async function streamDo(command, args) {
  $("#strErr").hidden = true;
  try {
    app.stream = await invoke(command, args);
    return true;
  } catch (fault) {
    put($("#strErr"), faultText(fault));
    $("#strErr").hidden = false;
    return false;
  } finally {
    renderStream();
  }
}

$("#strUrl").addEventListener("input", () => { $("#strUrl").dataset.dirty = "1"; });
$("#strForm").addEventListener("submit", async (event) => {
  event.preventDefault();
  const key = $("#strKey");
  if (await streamDo("stream_set", { set: { url: $("#strUrl").value.trim(), key: key.value } })) {
    key.value = "";
    delete $("#strUrl").dataset.dirty;
  }
});
$("#strForget").addEventListener("click", () => streamDo("stream_forget"));
$("#strBtn").addEventListener("click", async () => {
  const btn = $("#strBtn");
  btn.disabled = true;
  await (app.stream?.streaming ? streamDo("stream_stop") : streamDo("stream_start", { start: { feed: $("#strFeed").value, kbps: Number($("#strKbps").value) } }));
});
for (const pick of [$("#strKbps"), $("#strFeed")]) {
  const kept = localStorage.getItem(pick.id);
  if ([...pick.options].some((option) => option.value === kept)) pick.value = kept;
  pick.addEventListener("change", () => localStorage.setItem(pick.id, pick.value));
}
setInterval(() => {
  streamTick += 1;
  if ((app.mode === "setup" && app.pane === "record") || app.stream?.streaming || streamTick % 5 === 0) loadStream();
}, 1000);
loadStream();
