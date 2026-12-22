#!/bin/bash
# Proves: Launches the engine on a scratch home and a scratch keychain, pointed at a stand-in Planning Center on
# loopback, connected, with songs, pictures, a timer and a translation in the library, and the operator app headless
# against it, through `app_drive.sh`. In Setup › Planning Center, Pull into a playlist opens one Fill from the library
# sheet without anything filled yet, sitting clear of the window's top: it says how many placeholders matched and how many need the operator, each row
# saying what fills it and how it was found, the song the library hasn't got offered from the plan's lyrics and the
# file attached to the sermon in Planning Center. In Run, a long title still to fill keeps to one line with its Not in library badge clear of
# it. Ticking the lyrics offer counts that song in, and Fill fills every match in one step,
# closes the sheet, counts the attached file as filled while it is still coming from Planning Center, and keeps
# Fill from the library… for the sermon, whose file never arrives, which its row then says with the reason. While
# Planning Center can't say what's attached to the sermon, the sheet names it. Then, in Run
# with a song of the playlist live, clicking the placeholder still to fill opens it with what it needs, so it can be
# filled mid-service, while the song stays on the screens; reaching it with the arrow keys instead says so in a small
# hint in its row and keeps the song open beside the live column; with nothing live the arrow keys open it as before.
# Paths: ^crates/app/
# Paths: ^crates/app/ui/app\.css$
# Paths: ^crates/engine/src/server/planning_center_fill\.rs$
loop=app-planning-center-fill
usage="usage: scripts/verify/app-planning-center-fill.sh [--bin <dir>]: starts the engine against a stand-in Planning Center and the operator app headless, pulls a plan, and fills its placeholders from one summary sheet"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const box=(e)=>e?.getBoundingClientRect();return {tag,sheetTop:$("#sheetFillAll")?.open?Math.round(box($("#sheetFillAll")).top):null,welcome:(()=>{const r=$$("#shelf .item").find(i=>i.querySelector(".t")?.textContent.startsWith("Welcome"));const t=r?.querySelector(".t"),b=box(r?.querySelector(".warn-badge"));if(!t||!b||!box(t).height)return "";const tb=box(t);return Math.round(tb.height/parseFloat(getComputedStyle(t).lineHeight))+" line, badge "+(b.top>=tb.bottom-0.5||b.left>=tb.right-0.5?"clear of":"over")+" the title"})(),link:$("#link").dataset.state||"",pane:v("#pane-pco"),plans:$$("#pcoPlans > div").length,sheet:!!$("#sheetFillAll")?.open,said:$("#fillAllSaid")?.textContent||"",rows:$$("#fillAllList > div").map(r=>r.dataset.state+"|"+r.querySelector(".k").textContent+"|"+r.querySelector(".v").textContent),lyrics:v("#fillAllLyricsRow"),offer:$("#fillAllLyricsSaid")?.textContent||"",go:$("#fillAllGo")?.textContent||"",goOff:!!$("#fillAllGo")?.disabled,err:v("#fillAllErr")?$("#fillAllErr").textContent:"",toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",again:v("#pcoFill"),done:v("#pcoDone")?$("#pcoDone").textContent:"",mode:app.mode,kind:app.pick?.cue?.kind||"",at:app.pick?.from?.at??-1,live:app.live?.cue?.song||"",hint:$("#shelf .item[data-at=\"8\"] .row-hint")?.textContent||"",why:$("#shelf .item[data-at=\"8\"] .file-why")?.textContent||"",empty:v("#cueEmpty")?$("#cueEmptyHead").textContent:"",slides:$$("#cueSlides .card").length}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }

keychain="$scratch/scratch.keychain-db"
app_id="app0123456789abcdef"
secret="pco_pat_$(python3 -I -c "import secrets; print(secrets.token_hex(16))")"
server_pid=""
trap 'stop_pid "$server_pid"; security delete-keychain "$keychain" 2>/dev/null; cleanup' EXIT
scratch_keychain "$keychain"
setup_to "$scratch/secret" printf '%s\n' "$secret"
setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"

# The stand-in Planning Center's plan: music, a countdown, three songs (one the library hasn't got, with lyrics), a
# reading, the welcome, a video and the sermon, with a file attached that the stand-in can't serve.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, sys
scratch, app_id, secret = sys.argv[1:4]
good = "Basic " + base64.b64encode(f"{app_id}:{secret}".encode()).decode()

def res(kind, id, **attributes):
    return {"type": kind, "id": id, "attributes": attributes}

def item(id, title, kind="item", song=None, arrangement=None):
    rel = {"song": {"data": {"type": "Song", "id": song} if song else None},
           "arrangement": {"data": {"type": "Arrangement", "id": arrangement} if arrangement else None}}
    return {"type": "Item", "id": id, "attributes": {"title": title, "item_type": kind, "sequence": int(id)}, "relationships": rel}

plan = res("Plan", "9100", title="Advent 2", dates="December 7, 2026", sort_date="2026-12-07T10:00:00Z")
ROUTES = {
    "/services/v2": {"data": res("Organization", "1", name="Grace Church")},
    "/services/v2/service_types": {"data": [res("ServiceType", "111", name="Sunday Morning")]},
    "/services/v2/service_types/111/plans": {"data": [plan]},
    "/services/v2/service_types/111/plans/9100": {"data": plan},
    "/services/v2/service_types/111/plans/9100/items": {
        "data": [item("1", "Walk-in music"), item("2", "Countdown"), item("3", "Harbour Song", "song", "s2"),
                 item("4", "Morning Light", "song", "s1"), item("5", "Steady Ground", "song", "s3", "a3"),
                 item("6", "Scripture: John 3:16-17"), item("7", "Welcome & announcements"),
                 item("8", "Mission moment video"), item("9", "Sermon")],
        "included": [res("Song", "s1", title="Morning Light", ccli_number=7000001),
                     res("Song", "s2", title="Harbour Song", ccli_number=7000002),
                     res("Song", "s3", title="Steady Ground", ccli_number=7000003),
                     res("Arrangement", "a3", name="Default", sequence=["Verse 1"], lyrics="VERSE 1\nMade-up steady words for the loop")],
    },
    "/services/v2/service_types/111/plans/9100/items/9/attachments": {"data": [{"type": "Attachment", "id": "909", "attributes": {
        "filename": "Sermon outline.png", "file_size": 2048, "content_type": "image/png", "downloadable": True, "linked_url": None}}]},
}

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        here = f"http://127.0.0.1:{self.server.server_address[1]}"
        if self.headers.get("Authorization") != good or not self.path.endswith("/attachments/909/open"):
            return self.json(404, {"errors": [{"status": "404"}]})
        self.json(200, {"data": {"type": "AttachmentActivity", "id": "1", "attributes": {"attachment_url": f"{here}/files/909"}}})

    def json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.split("?")[0]
        status, body = (200, ROUTES[path]) if path in ROUTES else (404, {"errors": [{"status": "404"}]})
        if path.endswith("/attachments") and os.path.exists(f"{scratch}/unlisted"):
            status = 500
        if self.headers.get("Authorization") != good:
            status, body = 401, {"errors": [{"status": "401", "title": "Unauthorized"}]}
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(f"{scratch}/port.tmp", "w") as port:
    port.write(str(server.server_address[1]))
os.rename(f"{scratch}/port.tmp", f"{scratch}/port")
server.serve_forever()
PY
setup python3 -I - "$scratch" <<'PY'
import json, struct, sys, zlib
scratch = sys.argv[1]
raw = b"".join(b"\x00" + b"\x20\x40\x80" * 64 for _ in range(36))
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
open(f"{scratch}/picture.png", "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 64, 36, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
for id, title, ccli in [("harbour", "Harbour (Live)", 7000002), ("morning-light", "Morning light!", None)]:
    song = {"id": id, "title": title, "sections": [{"id": "verse-1", "text": "Made-up words for testing"}]}
    if ccli:
        song["ccli"] = ccli
    json.dump(song, open(f"{scratch}/{id}.json", "w"))
PY
python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" LIVEPRESENTER_PLANNING_CENTER_URL="http://127.0.0.1:$(cat "$scratch/port")" LIVEPRESENTER_KEYCHAIN="$keychain" LIVEPRESENTER_PLANNING_CENTER_EVERY_S=3600
setup_to /dev/null "$cli" planning-center connect --app-id "$app_id" < "$scratch/secret"
for song in harbour morning-light; do
  setup_to /dev/null "$cli" song add "$scratch/$song.json"
done
for name in "Walk-in Mix" "Announcements" "Mission Moment" "Sermon notes" "Sermon slides"; do
  setup_to /dev/null "$cli" media import "$scratch/picture.png" --id "$(printf '%s' "$name" | tr 'A-Z ' 'a-z-')" --name "$name.png"
done
setup_to /dev/null "$cli" timer add countdown "Countdown" --countdown 5:00
kinds() { "$cli" playlist show planning-center-9100 < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(c["kind"] for c in json.load(sys.stdin)["items"]))'; }
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
dom='for(const i of d.$$("input"))i.toggleAttribute("checked",i.checked);d.report({tag:"dom-'
dom_end='",html:document.documentElement.outerHTML,w:innerWidth,h:innerHeight});'

ask pulled 'await d.until(s=>s.link==="up");d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=pco]").click();await d.until(s=>s.pane&&s.plans===1);d.$("#pcoPlans [data-plan=\"9100\"] button").click();await d.until(s=>s.sheet&&s.said.includes("matched"));'"${dom}fill-sheet${dom_end}"
[ "$(ui pulled said)" = "6 matched, 1 needs you" ] && [ "$(ui pulled go)" = "Fill 6" ] && [ "$(ui pulled goOff)" = False ] \
  && ok "Pull into a playlist opens one sheet saying 6 matched, 1 needs you, with one Fill 6" || fail "the sheet after pulling: $(cat "$evidence/pulled.json")"
[ "$(ui pulled rows)" = '["matched|Walk-in music|Walk-in Mix.png · closest name", "matched|Countdown|Countdown · closest name", "lyrics|Steady Ground|Not in the library. The plan has its lyrics.", "matched|Scripture: John 3:16-17|John 3:16-17 LOOP · Bible passage", "matched|Welcome & announcements|Announcements.png · closest name", "matched|Mission moment video|Mission Moment.png · closest name", "matched|Sermon|Sermon outline.png · file attached in Planning Center"]' ] \
  && ok "each row says what fills it and how, the lyrics song and the file attached to the sermon" || fail "the sheet's rows: $(ui pulled rows)"
[ "$(ui pulled lyrics)" = True ] && [ "$(ui pulled offer)" = "Make the song the library hasn't got from the plan's lyrics" ] \
  && ok "it offers to make the song from the plan's lyrics" || fail "the lyrics offer: $(cat "$evidence/pulled.json")"
[ "$(kinds)" = "placeholder placeholder song song placeholder placeholder placeholder placeholder placeholder" ] \
  && ok "and nothing but the two songs the pull matched is filled before Fill" || fail "the sheet filled before asked: $(kinds)"

[ "$(ui pulled sheetTop)" -ge 20 ] 2> /dev/null && ok "the sheet sits $(ui pulled sheetTop) px below the window's top, not flush" || fail "the sheet's top: $(ui pulled sheetTop)"
ask badged 'd.$("#sheetFillAll").close();d.$(".modes [data-mode=run]").click();d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.welcome!=="");'"${dom}badged${dom_end}"
[ "$(ui badged welcome)" = "1 line, badge clear of the title" ] \
  && ok "a long title waiting to be filled keeps to one line, the Not in library badge clear of it" || fail "the Welcome row: $(ui badged welcome)"
setup touch "$scratch/unlisted"
ask unlisted 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=pco]").click();await d.until(s=>s.pane);d.$("#pcoFill").click();await d.until(s=>s.sheet&&s.said.includes("matched"));'
[ "$(ui unlisted said)" = "5 matched, 2 need you" ] && [[ "$(ui unlisted err)" == *"attached to Sermon"* ]] \
  && ok "when Planning Center can't say what's attached to the sermon, the sheet offers the rest and names it" || fail "with the sermon's files unlisted: $(cat "$evidence/unlisted.json")"
setup rm "$scratch/unlisted"
ask refill 'd.$("#sheetFillAll").close();d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=pco]").click();await d.until(s=>s.pane);d.$("#pcoFill").click();await d.until(s=>s.sheet&&s.said.includes("matched"));'

ask lyrics 'd.$("#fillAllLyrics").click();await d.until(s=>s.go==="Fill 7");'"${dom}fill-lyrics${dom_end}"
[ "$(ui lyrics said)" = "7 matched, 0 need you" ] \
  && ok "ticking the lyrics offer counts that song in: 7 matched, 0 need you" || fail "with the lyrics offer: $(cat "$evidence/lyrics.json")"

ask filled 'd.$("#fillAllGo").click();await d.until(s=>!s.sheet&&s.toast!=="");'"${dom}fill-done${dom_end}"
[ "$(kinds)" = "media timer song song song scripture media media placeholder" ] \
  && ok "Fill fills every match in one step, the lyrics song too" || fail "after Fill: $(kinds)"
[ "$(ui filled toast)" = "Filled 7 of 7 (1 file is still coming from Planning Center)." ] && [ "$(ui filled again)" = True ] \
  && ok "it closes the sheet, counts the sermon's file as filled while it comes, and keeps Fill from the library… for it" || fail "after Fill: $(cat "$evidence/filled.json")"

ask undelivered 'd.$(".modes [data-mode=run]").click();d.$("#shelves [data-shelf=playlists]").click();const end=Date.now()+75000;for(;;){try{await d.until(s=>s.why!=="");break}catch(e){if(Date.now()>end)throw e}};'"${dom}file-why${dom_end}"
[[ "$(ui undelivered why)" == "The file attached in Planning Center didn't come in: "* ]] \
  && ok "the sermon's row says its file didn't come in, and why" || fail "the sermon's file: $(cat "$evidence/undelivered.json")"

row='d.$("#shelf .item[data-playlist=\"planning-center-9100\"][data-at=\"AT\"]").click()'
down='document.dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowDown",bubbles:true,cancelable:true}))'
ask clicked 'for(const x of d.$$("dialog[open]"))x.close();d.$(".modes [data-mode=run]").click();d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.mode==="run"&&d.$$("#shelf .item[data-playlist=\"planning-center-9100\"]").length===9);'"${row/AT/2}"';await d.until(s=>s.kind==="song"&&s.slides>0);d.$("#cueSlides .card").click();await d.until(s=>s.live==="harbour");'"${row/AT/8}"';await d.until(s=>s.kind==="placeholder");'
[ "$(ui clicked empty)" = "Not in the library" ] && [ "$(ui clicked at)" = 8 ] && [ "$(ui clicked live)" = harbour ] && [ -z "$(ui clicked hint)" ] \
  && ok "clicking the placeholder with a song live opens it with what it needs, the song still on the screens" || fail "the placeholder clicked mid-service: $(cat "$evidence/clicked.json")"
ask hinted "${row/AT/7}"';await d.until(s=>s.at===7&&s.slides>0);'"$down"';await d.until(s=>s.hint!=="");'"${dom}placeholder-hint${dom_end}"
[ "$(ui hinted hint)" = "Nothing to show yet, so Next skips it. Fill it when nothing's live." ] \
  && ok "the arrow keys reaching the placeholder with a song live say so in a hint in its row" || fail "the placeholder reached by key mid-service: $(cat "$evidence/hinted.json")"
[ "$(ui hinted at)" = 7 ] && [ -z "$(ui hinted empty)" ] && [ "$(ui hinted live)" = harbour ] \
  && ok "and the item open beside the live song stays open, with no Not in the library page" || fail "the placeholder reached by key mid-service opened at $(ui hinted at), page '$(ui hinted empty)', live '$(ui hinted live)'"
ask idle 'd.$("#clearAll").click();await d.until(s=>s.live==="");'"${row/AT/7}"';await d.until(s=>s.at===7);'"$down"';await d.until(s=>s.kind==="placeholder");'
[ "$(ui idle empty)" = "Not in the library" ] \
  && ok "with nothing live, the arrow keys open the placeholder with what it needs, as before" || fail "the placeholder reached by key with nothing live: $(cat "$evidence/idle.json")"

finish
