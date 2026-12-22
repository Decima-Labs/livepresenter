"use strict";

// The church's own clear buttons: each takes the layers it names off in one press, such as everything
// but the logo. They are kept in the engine's settings, so the CLI and every app on the engine share them.

const cgs = {
  // The group being made or changed; `opened` is it as stored, or null for a new one.
  draft: null,
  opened: null,
  busy: false,
};
const CLEAR_GROUP_LAYERS = { slide: "Words", media: "Picture or video", props: "Props", message: "Message", lower_third: "Lower third", audio: "Music" };
const CLEAR_GROUP_ICONS = {
  eraser: "M4 15.5 12.5 7l5.5 5.5L13 17.5H8zM9.5 20H20",
  words: "M3 5h18v14H3zM7 10h10M7 14h7",
  picture: "M3 5h18v14H3zM3 16l5-5 4 4 3-3 6 6",
  star: "M12 3.5l2.5 5.2 5.7.7-4.2 3.9 1.1 5.6L12 16.1l-5.1 2.8 1.1-5.6-4.2-3.9 5.7-.7z",
  message: "M4 6h16v10H8l-4 4z",
  music: "M9 17V6l10-2v11M9 17a2.5 2.5 0 1 1-2.5-2.5H9M19 15a2.5 2.5 0 1 1-2.5-2.5H19",
  person: "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 20c1.5-3.5 4.5-5 8-5s6.5 1.5 8 5",
  moon: "M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z",
};

function clearGroups() {
  return app.settings?.clear_groups ?? [];
}

function clearGroupIcon(icon) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("class", "i");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
  path.setAttribute("d", CLEAR_GROUP_ICONS[icon] ?? CLEAR_GROUP_ICONS.eraser);
  svg.append(path);
  return svg;
}

function clearGroupWhat(group) {
  const names = group.layers.map((layer) => (CLEAR_GROUP_LAYERS[layer] ?? layer).toLowerCase());
  return `Takes off ${names.length > 1 ? `${names.slice(0, -1).join(", ")} and ${names.at(-1)}` : names[0]}`;
}

// The live column's row of clear groups, drawn again only when the groups change; each is off while
// nothing is up to clear.
function renderClearGroupRow(nothingUp) {
  const row = $("#clearGroupRow");
  const groups = clearGroups();
  const key = JSON.stringify(groups);
  if (row.dataset.key !== key) {
    row.dataset.key = key;
    row.replaceChildren(...groups.map((group) => {
      const button = el("button", { type: "button", className: "layer", title: clearGroupWhat(group) }, clearGroupIcon(group.icon), el("span", {}, group.name));
      button.addEventListener("click", () => clearAll(group.layers));
      return button;
    }));
  }
  for (const button of row.children) button.disabled = nothingUp;
  $("#clearGroupHint").hidden = groups.length > 0;
}

function newClearGroup() {
  cgs.opened = null;
  cgs.draft = { name: "", icon: "eraser", layers: [] };
  $("#cgName").value = "";
  sheetError($("#cgFormErr"), null);
  renderClearGroupSheet();
}

function changeClearGroup(at) {
  cgs.opened = clearGroups()[at];
  cgs.draft = structuredClone(cgs.opened);
  $("#cgName").value = cgs.draft.name;
  sheetError($("#cgFormErr"), null);
  renderClearGroupSheet();
  $("#cgName").focus();
}

function openClearGroups() {
  if (app.link !== "up") return;
  sheetError($("#cgErr"), null);
  $("#sheetClearGroups").showModal();
  newClearGroup();
}

function renderClearGroupSheet() {
  if (!$("#sheetClearGroups").open || !cgs.draft) return;
  const groups = clearGroups();
  const up = app.link === "up" && !cgs.busy;
  emptyInto("cg", groups.length ? null : ["No clear groups yet", "Name one below, choose what it takes off, and it joins the live column."]);
  const key = JSON.stringify([groups, up]);
  const list = $("#cgList");
  if (list.dataset.key !== key) {
    list.dataset.key = key;
    list.replaceChildren(...groups.map((group, at) => {
      const act = (text, run, off) => el("button", { className: "btn sm", type: "button", disabled: !up || off, ariaLabel: `${text} ${group.name}`, onclick: run }, text);
      return el("div", {},
        clearGroupIcon(group.icon),
        el("div", { className: "grow" }, el("div", { className: "k" }, group.name), el("div", { className: "v" }, clearGroupWhat(group))),
        act("Up", () => keepClearGroups(clearGroupsMoved(groups, at, -1)), at === 0),
        act("Down", () => keepClearGroups(clearGroupsMoved(groups, at, 1)), at === groups.length - 1),
        act("Edit", () => changeClearGroup(at)),
        act("Delete", () => deleteClearGroup(group, at)));
    }));
  }
  const draft = cgs.draft;
  $("#cgFormLab").textContent = cgs.opened === null ? "New clear group" : `Change ${cgs.opened.name}`;
  redraw($("#cgLayers"), ...Object.entries(CLEAR_GROUP_LAYERS).map(([layer, name]) => {
    const button = el("button", { className: "check", type: "button", onclick: () => {
      draft.layers = draft.layers.includes(layer) ? draft.layers.filter((one) => one !== layer) : [...draft.layers, layer];
      renderClearGroupSheet();
    } }, name);
    button.dataset.layer = layer;
    button.setAttribute("aria-pressed", String(draft.layers.includes(layer)));
    return button;
  }));
  redraw($("#cgIcons"), ...Object.keys(CLEAR_GROUP_ICONS).map((icon) => {
    const button = el("button", { type: "button", ariaLabel: icon, onclick: () => { draft.icon = icon; renderClearGroupSheet(); } }, clearGroupIcon(icon));
    button.dataset.icon = icon;
    button.setAttribute("aria-pressed", String(draft.icon === icon));
    return button;
  }));
  $("#cgCancel").hidden = cgs.opened === null;
  $("#cgSave").textContent = cgs.opened === null ? "Save clear group" : "Save changes";
  $("#cgSave").disabled = !up || !$("#cgName").value.trim() || !draft.layers.length;
}

function clearGroupsMoved(groups, at, by) {
  const order = [...groups];
  [order[at], order[at + by]] = [order[at + by], order[at]];
  return order;
}

// A group deleted while it is being changed leaves the form for a new one.
async function deleteClearGroup(group, at) {
  if (!await keepClearGroups(clearGroups().filter((one) => !sameGroup(one, group)))) return;
  if (cgs.opened && sameGroup(cgs.opened, group)) newClearGroup();
  toast(`Deleted ${group.name}`, () => {
    const groups = clearGroups();
    keepClearGroups([...groups.slice(0, at), group, ...groups.slice(at)]);
  });
}

function sameGroup(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}

// Keeps the whole list in the engine's settings.
async function keepClearGroups(groups, box = $("#cgErr")) {
  cgs.busy = true;
  sheetError($("#cgErr"), null);
  sheetError($("#cgFormErr"), null);
  renderClearGroupSheet();
  let kept = false;
  try {
    await saveSettings({ clear_groups: groups });
    kept = true;
  } catch (fault) {
    sheetError(box, fault);
  }
  cgs.busy = false;
  renderClears();
  renderClearGroupSheet();
  return kept;
}

async function saveClearGroup() {
  if ($("#cgSave").disabled) return;
  const group = { ...cgs.draft, name: $("#cgName").value.trim() };
  const groups = clearGroups();
  if (cgs.opened && !groups.some((one) => sameGroup(one, cgs.opened))) {
    return sheetError($("#cgFormErr"), { detail: `${cgs.opened.name} was changed or deleted elsewhere since you opened it, so it wasn't saved.` });
  }
  const list = cgs.opened ? groups.map((one) => (sameGroup(one, cgs.opened) ? group : one)) : [...groups, group];
  if (await keepClearGroups(list, $("#cgFormErr"))) newClearGroup();
}

$("#clearGroupsBtn").addEventListener("click", openClearGroups);
$("#cgSave").addEventListener("click", saveClearGroup);
$("#cgCancel").addEventListener("click", newClearGroup);
$("#cgName").addEventListener("input", renderClearGroupSheet);
$("#cgName").addEventListener("keydown", (event) => { if (event.key === "Enter") saveClearGroup(); });
// Drawn once now: the live column first drew before this file loaded.
renderClearGroupRow($("#clearAll").disabled);
