// Recording a screen with the sound LivePresenter plays to a movie on this Mac: Setup › Record & stream, and the
// pill by On Air that shows how long it has been going wherever the operator is. A recording
// started from the CLI or a remote shows within a few seconds.

let recordTick = 0;

function recordClock(seconds) {
  const h = Math.floor(seconds / 3600);
  const m = Math.floor(seconds / 60) % 60;
  const s = seconds % 60;
  return `${h}:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}`;
}

function recordBytes(bytes) {
  if (bytes >= 1e12) return `${(bytes / 1e12).toFixed(1)} TB`;
  if (bytes >= 1e9) return `${(bytes / 1e9).toFixed(1)} GB`;
  if (bytes >= 1e6) return `${Math.round(bytes / 1e6)} MB`;
  return `${Math.max(1, Math.round(bytes / 1e3))} KB`;
}

// A recording or stream that stopped by itself stays named by On Air and in the status bar, in every mode, until the
// operator clicks it or another starts, so the loss is found during the service rather than after it.
const stops = {
  record: { name: "Recording", line: "", key: "", seen: "" },
  stream: { name: "Stream", line: "", key: "", seen: "" },
};

// Takes what the engine last said of one, and says whether to warn that it stopped.
function stoppedItself(stop, going, status) {
  stop.key = `${status.problem} ${status.last_file}`;
  if (going) stop.seen = "";
  stop.line = !going && status.problem && stop.seen !== stop.key ? `${stop.name} stopped: ${status.problem}` : "";
  const lines = Object.values(stops).map((each) => each.line).filter(Boolean);
  const button = $("#stoppedOut");
  button.hidden = !lines.length;
  put(button.querySelector("[data-text]"), lines.join(" · "));
  button.title = [...lines, "Opens Setup › Record & stream"].join("\n");
  if (lines.length) announce("stopped", lines.join(". "), true);
  else heard.delete("stopped");
  return stop.line !== "";
}

// Says a recording or stream starting and ending; one that stopped by itself has already been said, with why.
function sayRun(kind, text, stopped) {
  if (stopped) heard.set(kind, text);
  else announce(kind, text);
}

$("#stoppedOut").addEventListener("click", () => {
  if (locked()) return;
  for (const stop of Object.values(stops)) stop.seen = stop.key;
  setMode("setup");
  showPane("record");
  renderRecord();
  renderStream();
});

async function loadRecord() {
  try {
    app.recorder = await invoke("record");
  } catch (fault) {
    app.recorder = { fault };
  }
  renderRecord();
}

// How long the disk has room for, once that is under an hour: less than a service may take.
function shortOfRoom(going) {
  const left = going?.seconds_left;
  if (left == null || left >= 3600) return "";
  return left < 60 ? "under a minute left" : `${Math.floor(left / 60)} min left`;
}

function renderRecord() {
  const rec = app.recorder;
  if (!rec) return;
  const going = rec.fault ? null : rec.recording;
  const stopped = stoppedItself(stops.record, going, rec);
  $("#recPill").hidden = !(going || stopped);
  const short = shortOfRoom(going);
  $("#recPill").dataset.state = stopped ? "stopped" : short ? "short" : "";
  if (going || stopped) put($("#recPillTime"), stopped ? "REC stopped" : [`REC ${recordClock(going.seconds)}`, short].filter(Boolean).join(" · "));
  if (short) announce("short", "Recording: the disk has room for under an hour", true);
  else if (!going) heard.delete("short");
  if (rec.fault) {
    put($("#recDisk"), faultText(rec.fault));
    return;
  }
  sayRun("record", going ? "Recording started" : "Recording stopped", stopped);
  put($("#recFolder"), rec.folder);
  const away = $("#recFolderErr");
  away.hidden = !rec.folder_problem;
  put(away, rec.folder_problem ? `Recordings go to the Movies folder for now: ${rec.folder_problem}` : "");
  $("#recMovies").hidden = !rec.chosen_folder;
  $("#recMovies").disabled = Boolean(going);
  $("#recChoose").disabled = Boolean(going);
  // Free space moves with everything else on the Mac, so it's written only while the pane shows it;
  // opening the pane reads it afresh.
  if (app.mode === "setup" && app.pane === "record") put($("#recDisk"), rec.disk_free_bytes == null ? "Free space unknown" : `${recordBytes(rec.disk_free_bytes)} free`);
  const btn = $("#recBtn");
  put(btn, going ? "Stop" : "Record");
  btn.setAttribute("aria-pressed", String(Boolean(going)));
  $("#recFeed").disabled = Boolean(going);
  $("#recFormat").disabled = Boolean(going);
  if (going) {
    $("#recFeed").value = going.feed;
    $("#recFormat").value = going.format;
  }
  put($("#recTime"), recordClock(going ? going.seconds : 0));
  put(
    $("#recSize"),
    going
      ? [
          `${recordBytes(going.bytes)} so far`,
          going.encoder,
          `${going.frames_held} held`,
        ].join(" · ")
      : "",
  );
  const last = $("#recLast");
  last.hidden = !(rec.last_file || rec.problem);
  put(last, going && rec.problem ? rec.problem : rec.problem ? `Stopped on its own: ${rec.problem}` : rec.last_file ? `Last recording: ${rec.last_file}` : "");
}

async function recordDo(work) {
  $("#recErr").hidden = true;
  try {
    app.recorder = await work();
  } catch (fault) {
    put($("#recErr"), faultText(fault));
    $("#recErr").hidden = false;
  }
  renderRecord();
}

async function recordToggle() {
  const btn = $("#recBtn");
  const going = app.recorder?.recording;
  btn.disabled = true;
  await recordDo(() => (going
    ? invoke("record_stop")
    : invoke("record_start", { start: { feed: $("#recFeed").value, format: $("#recFormat").value } })));
  btn.disabled = false;
}

$("#recBtn").addEventListener("click", recordToggle);
$("#recMovies").addEventListener("click", () => recordDo(() => invoke("record_folder_set", { choice: { folder: null } })));
$("#recChoose").addEventListener("click", () => recordDo(async () => {
  const folder = await (window.__drive?.pickFolder ?? (() => invoke("pick_record_folder")))();
  return folder ? invoke("record_folder_set", { choice: { folder } }) : app.recorder;
}));
setInterval(() => {
  recordTick += 1;
  if ((app.mode === "setup" && app.pane === "record") || app.recorder?.recording || recordTick % 5 === 0) loadRecord();
}, 1000);
loadRecord();
