// Recording a screen with the sound mix to a movie on this Mac: Setup › Record & stream, and the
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

async function loadRecord() {
  try {
    app.recorder = await invoke("record");
  } catch (fault) {
    app.recorder = { fault };
  }
  renderRecord();
}

function renderRecord() {
  const rec = app.recorder;
  if (!rec) return;
  const going = rec.fault ? null : rec.recording;
  $("#recPill").hidden = !going;
  if (going) put($("#recPillTime"), `REC ${recordClock(going.seconds)}`);
  if (rec.fault) {
    put($("#recDisk"), faultText(rec.fault));
    return;
  }
  put($("#recFolder"), rec.folder);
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
  put(last, rec.problem ? `Stopped on its own: ${rec.problem}` : rec.last_file ? `Last recording: ${rec.last_file}` : "");
}

async function recordToggle() {
  const btn = $("#recBtn");
  const going = app.recorder?.recording;
  btn.disabled = true;
  $("#recErr").hidden = true;
  try {
    app.recorder = going
      ? await invoke("record_stop")
      : await invoke("record_start", { start: { feed: $("#recFeed").value, format: $("#recFormat").value } });
  } catch (fault) {
    put($("#recErr"), faultText(fault));
    $("#recErr").hidden = false;
  }
  btn.disabled = false;
  renderRecord();
}

$("#recBtn").addEventListener("click", recordToggle);
setInterval(() => {
  recordTick += 1;
  if ((app.mode === "setup" && app.pane === "record") || app.recorder?.recording || recordTick % 5 === 0) loadRecord();
}, 1000);
loadRecord();
