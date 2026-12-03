"use strict";
const $ = (id) => document.getElementById(id);
let polling = null;

async function call(path, method = "GET") {
  const init = { method, credentials: "same-origin" };
  if (method === "POST") {
    init.headers = { "Content-Type": "application/json" };
    init.body = "{}";
  }
  return fetch(path, init);
}

function signedOut() {
  clearInterval(polling);
  polling = null;
  $("remote").hidden = true;
  $("signin").hidden = false;
  $("pin").focus();
}

function show(now) {
  $("signin").hidden = true;
  $("remote").hidden = false;
  $("live").textContent = now.live ?? "Nothing is live";
  $("next").textContent = now.next ?? "—";
  const known = now.slide != null && now.slides != null && now.slide < now.slides;
  $("where").textContent = known ? `· ${now.slide + 1} of ${now.slides}` : "";
  $("controls").hidden = now.role !== "control";
  if (!polling) polling = setInterval(refresh, 1500);
}

async function answer(response) {
  if (response.status === 401) return signedOut();
  const body = await response.json().catch(() => ({}));
  if (!response.ok) {
    $("err").textContent = body.error ?? body.detail ?? "That didn't work";
    return;
  }
  $("err").textContent = "";
  show(body);
}

async function refresh() {
  try {
    const response = await call("/state");
    if (response.status === 401) return signedOut();
    if (response.ok) show(await response.json());
  } catch {
    $("err").textContent = "Can't reach the booth";
  }
}

$("signin").addEventListener("submit", async (event) => {
  event.preventDefault();
  const response = await fetch("/login", {
    method: "POST",
    credentials: "same-origin",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ pin: $("pin").value }),
  });
  if (response.ok) {
    $("pin").value = "";
    $("signinErr").textContent = "";
    return refresh();
  }
  const body = await response.json().catch(() => ({}));
  $("signinErr").textContent = body.error ?? "Couldn't pair this phone";
});

for (const [id, path] of [["back", "/back"], ["forward", "/next"], ["clear", "/clear"]]) {
  $(id).addEventListener("click", async () => answer(await call(path, "POST")));
}

refresh();
