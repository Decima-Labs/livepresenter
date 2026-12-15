/* What doesn't fit on the screen showing now: a control or label whose words wrap, words cut off or
   squeezed past their box, a control past the window's edge or under another, and a panel that scrolls
   sideways. Every line is plain script, joined into one, so no line comments. */
window.__fit = () => {
  const CONTROL = "button, .btn, .chip, select, [role=tab], .seg-ctl > *, .modes > *, h1, h2, h3, .lab, label, th, .k, .t";
  const LEAF = "button, .btn, .chip, select, input, textarea, kbd, h1, h2, h3, .lab, label, .k, .v, .t, .m, .small";
  const PROSE = "#shelf .item:not(.tile), #shelf .item:not(.tile) *, #plDockRows .item, #plDockRows .item *, #shelf button.seg, #shelf button.seg *, .card, .card *, .slide, .slide *, .frame, .frame *, .sr, .sr *, .toast, .toast *, .pop, .pop *, #elist .erow, #elist .erow *";
  /* A headless window may never tick a colour's transition, so each one is run to its end before reading colours. */
  for (const a of document.getAnimations()) if (a instanceof CSSTransition) a.finish();
  const dialog = [...document.querySelectorAll("dialog[open]")].pop();
  const card = document.querySelector("#welcome:not([hidden])");
  const scope = dialog || card;
  const shown = (e) => {
    if (scope && !scope.contains(e)) return false;
    if (!e.getClientRects().length || e.closest(".sr, details:not([open]) > :not(summary)")) return false;
    for (let a = e; a && a !== document.body; a = a.parentElement) {
      const cs = getComputedStyle(a);
      if (cs.visibility === "hidden" || cs.display === "none" || Number(cs.opacity) === 0) return false;
    }
    const r = e.getBoundingClientRect();
    return r.width > 0 && r.height > 0;
  };
  /* The part of a box its clipping ancestors let through, and whether one that hides overflow cut it. */
  const clipped = (e, q) => {
    let box = { left: q.left, top: q.top, right: q.right, bottom: q.bottom };
    let cut = false;
    for (let a = e.parentElement; a && a !== document.documentElement; a = a.parentElement) {
      const cs = getComputedStyle(a);
      if (cs.overflowX === "visible" && cs.overflowY === "visible") continue;
      const r = a.getBoundingClientRect();
      const scrolls = /auto|scroll/.test(cs.overflowX + cs.overflowY);
      const inside = { left: Math.max(box.left, r.left), top: Math.max(box.top, r.top), right: Math.min(box.right, r.right), bottom: Math.min(box.bottom, r.bottom) };
      if (!scrolls && (inside.right < box.right - 2 || inside.left > box.left + 2)) cut = true;
      box = inside;
      if (box.right - box.left < 1 || box.bottom - box.top < 1) return { box: null, cut };
    }
    return { box, cut };
  };
  const words = (e) => ((e.tagName === "SELECT" ? e.selectedOptions[0]?.text : e.innerText) || e.value || e.getAttribute("aria-label") || "").trim().replace(/\s+/g, " ").slice(0, 48);
  const name = (e) => {
    if (e.id) return "#" + e.id;
    const host = e.closest("[id]");
    const cls = [...e.classList].slice(0, 2).map((c) => "." + c).join("");
    return (host && host !== e ? "#" + host.id + " " : "") + e.tagName.toLowerCase() + cls;
  };
  const runs = (e) => {
    const out = [];
    const walk = document.createTreeWalker(e, NodeFilter.SHOW_TEXT);
    for (let n = walk.nextNode(); n; n = walk.nextNode()) {
      if (!n.textContent.trim() || n.parentElement.closest(CONTROL) !== e || n.parentElement.closest("kbd, svg, .sr, [hidden], " + PROSE)) continue;
      if (titled(n.parentElement, getComputedStyle(n.parentElement))) continue;
      const range = document.createRange();
      range.selectNodeContents(n);
      out.push([...range.getClientRects()].filter((q) => q.width > 1));
    }
    return out;
  };
  /* A name cut short with an ellipsis in a list row, a title or under a tile's picture is fine when hovering shows
     it whole; a button's own label never is. */
  const titled = (e, cs) => cs.textOverflow === "ellipsis" && !e.matches("button, .btn, .chip, select")
    && (e.closest("[title]")?.title ?? "").replace(/\s+/g, " ").includes(words(e));
  const ruler = document.createElement("canvas").getContext("2d");
  const problems = new Set();
  const say = (kind, e) => problems.add(kind + " " + name(e) + ' "' + words(e) + '"');
  const all = [...(scope || document.body).querySelectorAll("*")].filter(shown);
  for (const e of all) {
    const cs = getComputedStyle(e);
    const own = clipped(e, e.getBoundingClientRect());
    if (!own.box) continue;
    if (e.matches("button, summary, label, .btn, [role=button], [role=tab], [role=menuitem]") && words(e) && (cs.webkitUserSelect || cs.userSelect) !== "none") say("selectable", e);
    if (e.matches(CONTROL) && !e.matches(PROSE)) {
      const gap = parseFloat(cs.fontSize) * 0.6;
      const lines = runs(e);
      if (lines.some((rects) => rects.some((q) => Math.abs(q.top - rects[0].top) > gap))) say("wraps", e);
      const box = e.getBoundingClientRect();
      const flat = lines.flat();
      if (cs.overflowX === "visible" && flat.some((q) => q.right > box.right + 2 || q.left < box.left - 2)) say("spills", e);
      if (!titled(e, cs) && flat.some((q) => clipped(e, q).cut)) say("cut", e);
      const hidden = flat.some((q) => {
        const seen = clipped(e, q).box;
        if (!seen) return false;
        const y = (seen.top + seen.bottom) / 2;
        return [seen.left + 2, (seen.left + seen.right) / 2, seen.right - 2].some((x) => {
          const top = document.elementFromPoint(x, y);
          return top && !e.contains(top) && !top.contains(e) && !top.closest(".toast, .pop");
        });
      });
      if (hidden) say("covered", e);
    }
    /* A form control draws its words itself, so there's no text to measure: its words are cut when its padding leaves
       less room than a line of them. */
    if (e.matches("select, input:not([type=range], [type=checkbox], [type=radio], [type=color], [type=file])") && words(e)) {
      const room = e.clientHeight - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom);
      if (room < parseFloat(cs.fontSize) * 1.15) say("cut", e);
      /* The words it draws: a select's choice, a number, or the hint while it's empty. Typed text scrolls, so it's left out. */
      const drawn = e.tagName === "SELECT" ? e.selectedOptions[0]?.text : e.type === "number" ? e.value || e.placeholder : e.value ? "" : e.placeholder;
      if (drawn) {
        ruler.font = [cs.fontStyle, cs.fontWeight, cs.fontSize, cs.fontFamily].join(" ");
        const width = e.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
        if (ruler.measureText(drawn).width > width + 1) say("cut", e);
      }
    }
    /* A control or its label with no gap from the words before it on the same line, such as "CCLIFrom". Nodes that
       draw nothing, such as an empty status line, are stepped over, and words an element cuts short, such as a
       clamped row of lyrics, count only inside its box. A control with no fill or border starts where its words do. */
    if (e.matches("button, .btn, select, input, label")) {
      const box = e.getBoundingClientRect();
      const bare = cs.backgroundColor === "rgba(0, 0, 0, 0)" && !parseFloat(cs.borderLeftWidth);
      const start = box.left + (bare ? parseFloat(cs.paddingLeft) : 0);
      for (let n = e.previousSibling; n; n = n.previousSibling) {
        if (!n.textContent.trim() && n.nodeType === Node.TEXT_NODE) continue;
        const range = document.createRange();
        range.selectNodeContents(n);
        let last = [...range.getClientRects()].filter((q) => q.width > 1).pop();
        if (!last) continue;
        if (n.nodeType === Node.ELEMENT_NODE) {
          const own = n.getBoundingClientRect();
          last = { top: Math.max(last.top, own.top), bottom: Math.min(last.bottom, own.bottom), right: Math.min(last.right, own.right) };
        }
        if (last.bottom > box.top && last.top < box.bottom && start - last.right < 4) say("touches the words before it", e);
        break;
      }
    }
    /* WebKit draws a select, slider or tick box left to its own look as the Mac's, ignoring the app's tokens. */
    if (e.matches("select, input[type=range], input[type=checkbox], input[type=radio]") && (cs.webkitAppearance || cs.appearance) !== "none") say("drawn by the Mac", e);
    const hides = cs.overflowX === "hidden" || cs.overflowX === "clip" || cs.textOverflow === "ellipsis";
    if (hides && e.scrollWidth > e.clientWidth + 1 && e.clientWidth > 0 && words(e) && !e.matches(PROSE) && !titled(e, cs)) say("cut", e);
    if (/auto|scroll/.test(cs.overflowX) && e.scrollWidth > e.clientWidth + 1 && !e.matches("textarea, input, " + PROSE)) say("scrolls sideways", e);
    if (e.matches(LEAF) && cs.position !== "fixed") {
      const r = e.getBoundingClientRect();
      if (r.right > innerWidth + 1 || r.left < -1) say("off the window", e);
    }
    /* The top toolbar is read at a glance from across a desk mid-service, so its words and icons keep to a floor. */
    if (e.matches("#tools .tool") && (parseFloat(cs.fontSize) < 13 || (e.querySelector("svg")?.getBoundingClientRect().width || 0) < 22)) say("too small to read", e);
  }
  const leaves = all.filter((e) => e.matches(LEAF) && !e.querySelector(LEAF) && getComputedStyle(e).position !== "fixed" && !e.closest(PROSE))
    .map((e) => [e, clipped(e, e.getBoundingClientRect()).box]).filter(([, box]) => box);
  for (let i = 0; i < leaves.length; i++) {
    const [ea, a] = leaves[i];
    for (let j = i + 1; j < leaves.length; j++) {
      const [eb, b] = leaves[j];
      const w = Math.min(a.right, b.right) - Math.max(a.left, b.left);
      const h = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top);
      /* A popover floats over the page by design, so only what it holds is measured against itself. */
      const floats = (e) => e.closest(".pop, .brightpop, [role=menu]");
      if (w > 2 && h > 2 && !ea.contains(eb) && !eb.contains(ea) && floats(ea) === floats(eb))
        problems.add("overlaps " + name(ea) + ' "' + words(ea) + '" and ' + name(eb) + ' "' + words(eb) + '"');
    }
  }
  /* A sheet, the welcome card and each boxed Setup card have one main action, so at most one primary button. */
  const mains = new Map();
  for (const e of all.filter((e) => e.matches(".btn.primary"))) {
    const group = e.closest("dialog, #welcome, .boxed");
    if (group) mains.set(group, [...(mains.get(group) || []), e]);
  }
  for (const [group, buttons] of mains) if (buttons.length > 1) problems.add("primary buttons " + buttons.length + " in " + name(group));
  /* An item's actions sit in one place for every kind of item: on their own row under its title, starting where the
     title starts, so a short title never pulls them up beside it. */
  for (const head of document.querySelectorAll("#cuePane .itemhead")) {
    const acts = head.querySelector(".actions");
    const title = head.querySelector(".titlerow");
    if (!shown(head) || !acts || !shown(acts) || !title) continue;
    const a = acts.getBoundingClientRect();
    const t = title.getBoundingClientRect();
    if (a.top < t.bottom - 1 || Math.abs(a.left - t.left) > 1) say("actions beside the title", acts);
  }
  /* A Library row shows its whole title, says nothing every song would say, and is no taller than its lines; a
     playlist's header folds it away and its items sit indented under it. */
  for (const row of document.querySelectorAll("#shelf .item:not(.tile):not(.track)")) {
    if (!shown(row)) continue;
    const t = row.querySelector(".t");
    const m = row.querySelector(".m");
    if (t && t.scrollWidth > t.clientWidth + 1) say("title cut short", t);
    if (m && /^Song( · |$)/.test(m.textContent.trim())) say("says Song", m);
    if (!(m && shown(m) && (m.textContent.trim() || row.matches(".is-live"))) && t && row.getBoundingClientRect().height - t.getBoundingClientRect().height > 20) say("row taller than its title", row);
  }
  for (const head of document.querySelectorAll("#shelf .seg[data-playlist]")) {
    if (!shown(head)) continue;
    if (!head.matches("button[aria-expanded]")) say("playlist doesn't fold", head);
    const first = document.querySelector("#shelf .item[data-playlist='" + head.dataset.playlist + "']");
    if (first && shown(first) && first.getBoundingClientRect().left < head.getBoundingClientRect().left + 8) say("items not indented", first);
  }
  /* A Setup pane keeps a row's help under its label on the left, names each field with a label rather than its
     placeholder, spaces its cards evenly and numbers its steps without a gap. */
  for (const pane of document.querySelectorAll(".spane")) {
    if (!shown(pane)) continue;
    for (const row of pane.querySelectorAll(".kvlist > div")) {
      if (!shown(row)) continue;
      const r = row.getBoundingClientRect();
      const walk = document.createTreeWalker(row, NodeFilter.SHOW_TEXT);
      for (let n = walk.nextNode(); n; n = walk.nextNode()) {
        const host = n.parentElement;
        if (n.textContent.trim().length < 25 || !host.matches(".v") || !(host.querySelector("button, .btn, select, input") || (!host.id && /\.$/.test(n.textContent.trim()))) || !shown(host)) continue;
        const range = document.createRange();
        range.selectNodeContents(n);
        const q = range.getClientRects()[0];
        if (q && q.left > r.left + r.width * 0.35) { say("help off to the right", host); break; }
      }
    }
    for (const e of pane.querySelectorAll("input[placeholder], textarea[placeholder]")) {
      if (!shown(e)) continue;
      const named = e.id && [...document.querySelectorAll("label[for='" + e.id + "']")].some(shown);
      const beside = [...(e.closest(".kvlist > div, .field")?.querySelectorAll(".k, label") || [])].some(shown);
      if (!named && !beside) say("named only by its placeholder", e);
    }
    const gaps = [];
    let above = null;
    for (const e of [...pane.children].filter((c) => shown(c) && !c.matches(".err, [role=status]:not(.boxed)"))) {
      if (e.matches("h1, h2, p.lead")) { above = null; continue; }
      if (above) gaps.push(Math.round(e.getBoundingClientRect().top - above.getBoundingClientRect().bottom));
      above = e;
    }
    if (gaps.length && Math.max(...gaps) - Math.min(...gaps) > 2) problems.add("uneven gaps " + gaps.join("/") + " in " + name(pane));
    const steps = [...pane.querySelectorAll(".k")].filter(shown).map((e) => /^(\d+) · /.exec(e.textContent.trim())?.[1]).filter(Boolean).map(Number);
    if (steps.some((n, i) => n !== i + 1)) problems.add("steps go " + steps.join(", ") + " in " + name(pane));
  }
  /* A popover or menu sits wholly in the window and in each box that clips it, a scrolling one too: what's past a
     scroller's left or top edge can't be scrolled to, as Brightness's screen names once were. */
  for (const e of document.querySelectorAll(".pop, .brightpop, [role=menu]")) {
    if (!shown(e)) continue;
    const r = e.getBoundingClientRect();
    let off = r.left < -1 || r.top < -1 || r.right > innerWidth + 1 || r.bottom > innerHeight + 1;
    for (let a = e.parentElement; !off && getComputedStyle(e).position !== "fixed" && a && a !== document.documentElement; a = a.parentElement) {
      const cs = getComputedStyle(a);
      if (cs.overflowX === "visible" && cs.overflowY === "visible") continue;
      const q = a.getBoundingClientRect();
      off = r.left < q.left - 1 || r.right > q.right + 1 || r.top < q.top - 1 || (!/auto|scroll/.test(cs.overflowY) && r.bottom > q.bottom + 1);
    }
    if (off) problems.add("popover cut " + name(e));
  }
  /* A panel marked data-whole, such as the Clear panel, and an open sheet's title bar and buttons row must be wholly
     in sight without scrolling. */
  for (const e of document.querySelectorAll("[data-whole], dialog[open] > header, dialog[open] > footer")) {
    if (!shown(e)) continue;
    const r = e.getBoundingClientRect();
    const seen = clipped(e, r).box;
    if (!seen || seen.bottom < r.bottom - 1 || seen.top > r.top + 1 || r.bottom > innerHeight + 1) problems.add("out of sight " + name(e));
  }
  /* Every scroll column keeps the same scrollbar gutter on every OS, the --s-5 token wide, whether it scrolls or not. */
  const gutter = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--s-5"));
  for (const e of document.querySelectorAll(".scroll, .livecol, .bintiles, .binpane, .insp, .snav, dialog.sheet > .body")) {
    if (!shown(e)) continue;
    const cs = getComputedStyle(e);
    const kept = Math.round(e.offsetWidth - e.clientWidth - parseFloat(cs.borderLeftWidth) - parseFloat(cs.borderRightWidth));
    if (kept !== gutter) problems.add("scrollbar gutter " + kept + "px, not " + gutter + "px, " + name(e));
  }
  /* A button's words stand out from its own fill: 4.5:1, or 3:1 while it can't be pressed, so a dimmed button still
     reads. The fill and words are each laid over what's behind, at the opacity of the button and its holders. In a
     light window, a field is filled no darker than the panel it sits on, as a Mac text field is, so it doesn't look
     switched off. */
  const rgba = (c) => { const n = (c.match(/[\d.]+/g) || []).map(Number); return n.length < 3 ? [0, 0, 0, 0] : [n[0], n[1], n[2], n.length > 3 ? n[3] : 1]; };
  const over = (top, under, a) => top.slice(0, 3).map((v, i) => v * a + under[i] * (1 - a));
  const behind = (e) => {
    const fills = [];
    for (let a = e; a; a = a.parentElement) {
      const c = rgba(getComputedStyle(a).backgroundColor);
      if (c[3] > 0) fills.push(c);
      if (c[3] >= 1) break;
    }
    return fills.reverse().reduce((under, c) => over(c, under, c[3]), [255, 255, 255]);
  };
  const lum = (c) => { const f = (v) => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }; return .2126 * f(c[0]) + .7152 * f(c[1]) + .0722 * f(c[2]); };
  const ratio = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + .05) / (y + .05); };
  for (const e of all) {
    if (!e.matches("button.btn") || !words(e)) continue;
    let fade = 1;
    for (let a = e; a; a = a.parentElement) fade *= Number(getComputedStyle(a).opacity);
    const room = e.parentElement ? behind(e.parentElement) : [255, 255, 255];
    const own = rgba(getComputedStyle(e).backgroundColor);
    const fill = over(over(own, room, own[3]), room, fade);
    const ink = rgba(getComputedStyle(e).color);
    const shown = over(over(ink, over(own, room, own[3]), ink[3]), room, fade);
    if (ratio(shown, fill) < (e.disabled ? 3 : 4.5)) say("words too faint", e);
  }
  if (getComputedStyle(document.documentElement).colorScheme === "light")
    for (const e of all) {
      if (!e.matches("input.input, select.input, textarea.input") || !e.parentElement) continue;
      if (lum(behind(e)) + .02 < lum(behind(e.parentElement))) say("filled darker than its panel", e);
    }
  /* Words read at 4.5:1 on what's behind them, or 3:1 when large, except on a control that can't be pressed. In a light
     window a boxed card is filled 1.15:1 apart from the page, so it stands out without a border to find it by. */
  const faint = new Set();
  for (const e of all) {
    if (e.closest("button:disabled, input:disabled, select:disabled, [aria-disabled=true], svg") || (e.closest(".slide") && !e.closest(".empty")) || !shown(e)) continue;
    if (![...e.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim())) continue;
    let fade = 1;
    for (let a = e; a; a = a.parentElement) fade *= Number(getComputedStyle(a).opacity);
    const room = behind(e);
    const ink = rgba(getComputedStyle(e).color);
    const seen = over(over(ink, room, ink[3]), room, fade);
    const style = getComputedStyle(e);
    const big = parseFloat(style.fontSize) >= 24 || (parseFloat(style.fontSize) >= 18.6 && Number(style.fontWeight) >= 700);
    if (ratio(seen, room) < (big ? 3 : 4.5) && !faint.has(style.color)) { faint.add(style.color); say("words too faint " + ratio(seen, room).toFixed(2), e); }
  }
  if (getComputedStyle(document.documentElement).colorScheme === "light")
    for (const e of document.querySelectorAll(".boxed")) {
      if (!shown(e) || !e.parentElement) continue;
      if (ratio(behind(e), behind(e.parentElement)) < 1.15) { say("card blends into the page", e); break; }
    }
  /* Controls side by side in one row stand the same height, as a Mac toolbar's do: a field next to its button, a
     picker next to its toggle. */
  const SIZED = ".btn, input.input, select.input, .tog, .chip, .seg-ctl, .check";
  for (const row of new Set(all.filter((e) => e.matches(SIZED)).map((e) => e.parentElement))) {
    const kids = [...row.children].filter((e) => e.matches(SIZED) && shown(e) && !e.matches(".input.big, textarea"));
    for (let i = 1; i < kids.length; i++) {
      const a = kids[i - 1].getBoundingClientRect(), b = kids[i].getBoundingClientRect();
      const level = Math.abs((a.top + a.bottom) / 2 - (b.top + b.bottom) / 2) < 4;
      if (level && Math.abs(a.height - b.height) > 2) say("uneven row " + Math.round(a.height) + "/" + Math.round(b.height), kids[i]);
    }
  }
  /* Words an operator reads never name a file path, a library or the engine's insides; a folder reads as Finder names it; an address meant to be
     copied sits in a code element. */
  const DEV = /\/Users\/|\.dylib\b|\bshim\b|\bengine\b|\bABI\b/i;
  const plain = document.createTreeWalker(scope || document.body, NodeFilter.SHOW_TEXT);
  for (let n = plain.nextNode(); n; n = plain.nextNode()) {
    const host = n.parentElement;
    if (!DEV.test(n.textContent) || host.closest("code, script, style, .sr, [hidden]") || !shown(host)) continue;
    say("developer words", host);
  }
  /* A column with more below than shows fades at its bottom edge, so the operator knows it scrolls. */
  for (const e of all.filter((e) => e.matches(".livecol"))) {
    const more = e.scrollHeight - e.clientHeight - e.scrollTop > 1;
    if (more && getComputedStyle(e).webkitMaskImage === "none" && getComputedStyle(e).maskImage === "none") say("scrolls with no sign", e);
  }
  /* A sheet's list of stored things says so when it has none, rather than leaving a blank column. */
  for (const nav of all.filter((e) => e.matches(".laylist"))) {
    const rows = nav.querySelector("div[id$=List]");
    const said = [...nav.querySelectorAll(".empty-state")].some(shown);
    if (rows && !rows.children.length && !said) say("empty list says nothing", nav);
  }
  /* A box chosen on a slide's black canvas stands out from it 3:1, in light mode too. */
  for (const box of all.filter((e) => e.matches(".lbox[aria-pressed=true]"))) {
    const canvas = box.parentElement;
    if (ratio(rgba(getComputedStyle(box).borderTopColor), behind(canvas)) < 3) say("chosen box lost on the canvas", box);
  }
  /* A list in an open sheet with nothing in it yet says what goes there, rather than leaving a gap. */
  if (dialog) for (const list of dialog.querySelectorAll(".kvlist")) {
    if (list.hidden || list.children.length || list.textContent.trim()) continue;
    if ([...list.parentElement.children].some((e) => e !== list && e.matches(".empty-state, [role=status]") && shown(e) && e.textContent.trim())) continue;
    if (getComputedStyle(list, "::before").content === "none") say("empty list says nothing", list);
  }
  /* Words are set in the UI's face, as a Mac sets them; monospace is for figures that line up, such as times and counts,
     and for code and addresses. */
  for (const e of all) {
    if (e.closest("code") || !/mono/i.test(getComputedStyle(e).fontFamily.split(",")[0])) continue;
    const own = e.matches("textarea, input") ? e.value || e.placeholder : [...e.childNodes].filter((n) => n.nodeType === 3).map((n) => n.textContent).join("");
    if (/\p{L}{3}/u.test(own) && !/^[a-z]+:\/\//.test(own.trim())) say("words set in monospace", e);
  }
  /* A button says what it does; a bare address such as example.com is a place, not an action. */
  for (const b of all.filter((e) => e.matches("button"))) {
    if (/^[\w-]+(\.[\w-]+)+(\/\S*)?$/.test(b.textContent.trim())) say("address as a button label", b);
  }
  /* A Setup list of stored things has a heading saying what they are. */
  for (const list of all.filter((e) => e.matches("#backupList, #bibleList"))) {
    const head = list.previousElementSibling;
    if (!head || !head.matches("h2, h3") || !shown(head)) say("list with no heading", list);
  }
  /* About shows the app's icon, as a Mac's About does. */
  for (const pane of all.filter((e) => e.matches("#pane-about"))) {
    if (![...pane.querySelectorAll("svg.appicon, img.appicon")].some(shown)) say("About has no icon", pane);
  }
  /* In a row marked data-one, such as the Looks, the one chosen is filled 1.5:1 apart from the rest, so it reads from
     across a desk without hunting for its lamp. */
  for (const row of document.querySelectorAll("[data-one]")) {
    if (!shown(row)) continue;
    const on = row.querySelector("[aria-pressed=true]");
    const off = row.querySelector("[aria-pressed=false]");
    if (on && off && ratio(behind(on), behind(off)) < 1.5) say("chosen doesn't stand out", on);
  }
  /* A label under a control sits a group's gap below it, so it reads with what it names, not with what's above. */
  for (const l of all.filter((e) => e.matches(".lab"))) {
    let above = l.previousElementSibling;
    while (above && !shown(above)) above = above.previousElementSibling;
    const gap = above ? l.getBoundingClientRect().top - above.getBoundingClientRect().bottom : Infinity;
    if (gap > -1 && gap < 11) say("crammed under the control above", l);
  }
  /* A label beside a control lines up with its first row, not the middle of a stack under it. */
  for (const l of all.filter((e) => e.matches(".optrow > label"))) {
    const first = [...l.parentElement.querySelectorAll("select, button, input")].find(shown);
    if (!first) continue;
    const a = l.getBoundingClientRect();
    const b = first.getBoundingClientRect();
    if (Math.abs((a.top + a.bottom) / 2 - (b.top + b.bottom) / 2) > 2) say("not level with its control", l);
  }
  /* A message's preview names each blank not typed in yet, so it never shows a hole such as "Parent of , please". */
  const prev = document.querySelector("#msgPrev");
  if (prev && shown(prev)) for (const blank of document.querySelectorAll("#msgFields input[data-blank]")) {
    if (!blank.value.trim() && !prev.textContent.includes(blank.dataset.blank)) say("preview leaves a hole for", blank);
  }
  /* A menu keeps each choice to one line, as a Mac menu does, and widens or cuts the name short instead. */
  for (const s of document.querySelectorAll(".menu-item > span")) {
    if (!shown(s)) continue;
    const range = document.createRange();
    range.selectNodeContents(s);
    if (new Set([...range.getClientRects()].map((q) => Math.round(q.top))).size > 1) say("menu choice wraps", s.parentElement);
  }
  /* Segmented controls stacked in one Setup card's value column line up on both edges, so neither looks squeezed. */
  const segs = all.filter((e) => e.matches(".v > .seg-ctl") && shown(e));
  const home = (e) => e.closest(".boxed, section");
  for (let i = 1; i < segs.length; i++) for (let j = 0; j < i; j++) {
    const a = segs[j].getBoundingClientRect(), b = segs[i].getBoundingClientRect();
    if (home(segs[i]) === home(segs[j]) && Math.abs(a.right - b.right) < 2 && Math.abs(a.width - b.width) > 4) say("not as wide as the segmented control beside it", segs[i]);
  }
  /* The dock asks for a slide click only while there are slides to click. */
  const hint = document.querySelector(".dock > .small");
  if (hint && !scope && shown(hint) && ![...document.querySelectorAll("#cueSlides > *")].some(shown)) say("asks for a slide click with no slides", hint);
  /* A web address is a button or a copyable code, never loose in the words. */
  const texts = document.createTreeWalker(scope || document.body, NodeFilter.SHOW_TEXT);
  for (let n = texts.nextNode(); n; n = texts.nextNode()) {
    if (/\bhttps?:\/\//.test(n.textContent) && !n.parentElement.closest("code, kbd, input, textarea, [contenteditable]") && shown(n.parentElement)) say("shows a raw web address", n.parentElement);
  }
  /* Each control has a name to be read out and a role that allows its state; a click target is a control, not a bare
     box. A field's hint reads at 4.5:1 on the field, as typed words do. */
  const CONTROLS = "button, a[href], input:not([type=hidden]), select, textarea, summary, [contenteditable=true], [tabindex]:not([tabindex='-1']), [role=button], [role=tab], [role=option], [role=slider], [role=switch], [role=checkbox], [role=menuitem], [role=link]";
  const ROLES = { "aria-selected": ["option", "tab", "gridcell", "row", "treeitem"], "aria-pressed": ["button"], "aria-checked": ["checkbox", "radio", "switch", "menuitemcheckbox", "menuitemradio", "option"] };
  const roleOf = (e) => e.getAttribute("role") || (e.matches("button, summary, input[type=button], input[type=submit]") ? "button" : e.matches("a[href]") ? "link"
    : e.matches("input[type=checkbox]") ? "checkbox" : e.matches("input[type=radio]") ? "radio" : e.matches("input[type=range]") ? "slider" : e.matches("select") ? "combobox"
    : e.matches("input, textarea, [contenteditable=true]") ? "textbox" : "");
  const spoken = (e) => {
    const by = (e.getAttribute("aria-labelledby") || "").split(/\s+/).filter(Boolean).map((id) => document.getElementById(id)?.textContent ?? "").join(" ");
    const labels = e.labels ? [...e.labels].map((l) => l.textContent).join(" ") : "";
    const inner = e.matches("input, select, textarea, [contenteditable=true]") ? "" : e.textContent + [...e.querySelectorAll("img[alt], [aria-label]")].map((i) => i.alt || i.getAttribute("aria-label")).join(" ");
    return [e.getAttribute("aria-label"), by, labels, inner, e.title, e.placeholder].filter(Boolean).join(" ").trim();
  };
  const unheard = (e) => !!e.closest("[aria-hidden=true], [inert]");
  for (const e of all) {
    if (!shown(e) || unheard(e)) continue;
    if (e.matches(CONTROLS)) {
      if (!spoken(e)) say("has no name", e);
      for (const [state, roles] of Object.entries(ROLES)) if (e.hasAttribute(state) && !roles.includes(roleOf(e))) say(state + " on a " + (roleOf(e) || "box"), e);
    } else {
      for (const state of Object.keys(ROLES)) if (e.hasAttribute(state)) say(state + " on a box", e);
      if (getComputedStyle(e).cursor === "pointer" && !e.closest(CONTROLS + ", label") && ![...e.children].some((c) => getComputedStyle(c).cursor === "pointer")) say("clicks with no role", e);
    }
    if (e.matches("input[placeholder]:not([value]), textarea[placeholder]") && !e.value && !e.disabled) {
      const hint = rgba(getComputedStyle(e, "::placeholder").color);
      if (ratio(over(hint, behind(e), hint[3]), behind(e)) < 4.5) say("hint too faint " + ratio(over(hint, behind(e), hint[3]), behind(e)).toFixed(2), e);
    }
  }
  /* With Reduce Motion on, nothing in the operator window moves: the sheet's reduced-motion rules are applied for a
     moment and every transition and animation must then end at once. */
  const still = document.createElement("style");
  still.textContent = [...document.styleSheets].flatMap((s) => { try { return [...s.cssRules]; } catch { return []; } })
    .filter((r) => r instanceof CSSMediaRule && /prefers-reduced-motion:\s*reduce/.test(r.media.mediaText))
    .flatMap((r) => [...r.cssRules].map((c) => c.cssText)).join("\n");
  document.head.append(still);
  const secs = (v) => Math.max(0, ...v.split(",").map((t) => parseFloat(t) * (t.trim().endsWith("ms") ? 0.001 : 1)));
  for (const e of all) {
    const cs = getComputedStyle(e);
    if (secs(cs.transitionDuration) + secs(cs.transitionDelay) > 0.001 || (cs.animationName !== "none" && secs(cs.animationDuration) > 0.001)) say("moves with Reduce Motion on", e);
  }
  still.remove();
  /* A sheet opens with nothing ringed: never on its close button. */
  if (dialog && document.activeElement?.matches("[data-close]")) say("takes the first focus", document.activeElement);
  return [...problems].sort();
};

/* Every page an operator reaches: the Run view on each shelf with an item open, an item's options, the slide editor
   and Type words,
   each Setup pane, every sheet that opens without picking a file, and the welcome card. Each one gets
   what __fit finds, and with keep, its markup with input values written in, each canvas's picture as a
   data-png PNG and each picture held in a blob as a data URL, so it renders as seen. */
window.__tour = async (d, keep) => {
  const pages = {};
  const html = {};
  const shut = () => {
    for (const s of document.querySelectorAll("dialog[open]")) s.close();
    document.querySelector("#welcome").hidden = true;
    closeItemOpts();
    closeMenu(false);
    closeSyncPop?.();
    for (const x of document.querySelectorAll("details[open]")) x.open = false;
  };
  const click = (s) => {
    const e = d.$(s);
    if (!e || e.hidden || e.disabled) throw new Error("nothing to click at " + s);
    e.click();
  };
  const look = async (name, act) => {
    shut();
    try { await act(); } catch (e) { pages[name] = ["does not open: " + e.message]; return; }
    await d.hold(400);
    pages[name] = window.__fit();
    if (keep) {
      for (const e of document.querySelectorAll("input, textarea")) e.type === "checkbox" || e.type === "radio" ? e.toggleAttribute("checked", e.checked) : e.setAttribute("value", e.value);
      for (const e of document.querySelectorAll("select")) for (const o of e.options) o.toggleAttribute("selected", o.selected);
      const drawn = [...document.querySelectorAll("canvas")];
      for (const c of drawn) {
        const small = document.createElement("canvas");
        small.width = 480;
        small.height = Math.round((480 * c.height) / c.width) || 270;
        small.getContext("2d").drawImage(c, 0, 0, small.width, small.height);
        c.setAttribute("data-png", small.toDataURL("image/png"));
      }
      const held = [...document.querySelectorAll("img[src^='blob:']")].filter((i) => i.naturalWidth);
      for (const i of held) {
        const copy = document.createElement("canvas");
        copy.width = Math.min(480, i.naturalWidth);
        copy.height = Math.round((copy.width * i.naturalHeight) / i.naturalWidth);
        copy.getContext("2d").drawImage(i, 0, 0, copy.width, copy.height);
        i.dataset.blob = i.getAttribute("src");
        i.setAttribute("src", copy.toDataURL("image/png"));
      }
      html[name] = document.documentElement.outerHTML;
      for (const c of drawn) c.removeAttribute("data-png");
      for (const i of held) { i.setAttribute("src", i.dataset.blob); delete i.dataset.blob; }
    }
  };
  const shelf = async (name) => {
    setMode("run");
    click("#shelves [data-shelf=" + name + "]");
    await d.hold(200);
  };
  await look("run playlists", async () => { await shelf("playlists"); click("#shelf .item"); });
  await look("run songs", async () => { await shelf("songs"); click("#shelf .item"); });
  await look("run bible", async () => { await shelf("bibles"); click("#shelf .item"); });
  await look("run media", async () => { await shelf("media"); click("#shelf .item"); });
  await look("run audio", async () => { await shelf("audio"); click("#shelf .item"); });
  await look("run themes", () => shelf("themes"));
  await look("item menu", async () => {
    await shelf("playlists");
    const row = d.$("#shelf .item:not(.plhead)"), r = row.getBoundingClientRect();
    row.dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true, clientX: r.left + 24, clientY: r.top + 12 }));
  });
  await look("item options", async () => { await shelf("playlists"); click("#shelf .item"); await d.hold(200); click("#itemOptsBtn"); });
  await look("brightness", async () => { setMode("run"); click("#brightness > summary"); });
  await look("transitions", async () => { setMode("run"); click("#moves > summary"); });
  await look("theme menu", async () => { await shelf("themes"); click("#shelf .theme"); });
  await look("library sync", async () => { setMode("run"); openSyncPop(); });
  await look("editor", async () => { await shelf("songs"); click("#shelf .item"); await d.hold(200); click("#editBtn"); });
  closeEditor();
  await look("type words", async () => { await shelf("playlists"); click("#wordsBtn"); });
  setMode("setup");
  for (const b of d.$$(".snav [data-pane]")) await look("setup " + b.dataset.pane, () => { setMode("setup"); b.click(); });
  setMode("run");
  /* The Lower third sheet is looked at with a name typed, so its preview is checked drawn. */
  const lower = async () => { d.$("#lowerName").value = "Pastor Dan Smith"; d.$("#lowerSecond").value = "Lead Pastor"; await openLower(); };
  const blank = async () => { d.$("#lowerName").value = ""; d.$("#lowerSecond").value = ""; await openLower(); };
  const sheets = { messages: openPage, "lower thirds empty": blank, "lower thirds": lower, "new playlist": () => openPlaylistSheet(null),
    "new song": openNewSong, "new service": openServiceSheet, import: () => click("#importBtn"), shortcuts: openShortcuts,
    duplicates: openDuplicates, timers: openTimers, layouts: openLayouts, "stage layouts": openStageLayouts, macros: openMacros, theme: () => editTheme(app.themes.find((t) => t.id === "lyrics") ?? app.themes[0]), welcome: openWelcome };
  for (const [name, open] of Object.entries(sheets)) await look(name, open);
  shut();
  return { pages, html };
};
