"""Records the docs screenshots and recordings of the dashboard and the game from a LOCAL development copy with fake data.
usage: dashboard_capture.py [slug ...]      (no slug: all). See dashboard.md. Headless; never touches production.
Run with: uvx -q --from 'playwright==1.65.3' --with 'playwright==1.65.3' --with pillow python -I script/docs_media/dashboard_capture.py"""
import json, os, subprocess, sys, time, shutil, glob
from pathlib import Path
from playwright.sync_api import sync_playwright
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
PORT = os.environ.get("DOCS_PORT", "3197")
DB = os.environ.get("DOCS_DB", "battletown_docs_media_dash")
BASE = os.environ.get("DOCS_BASE", "http://battletown.test")   # mapped to 127.0.0.1:PORT below, so no "localhost:3197" shows in invite links
IMG = ROOT / "app/assets/images/docs"; VID = ROOT / "app/assets/videos/docs"
TMP = Path(os.environ.get("DOCS_TMP", "/tmp/docs_media_dash")); TMP.mkdir(parents=True, exist_ok=True)
IMG.mkdir(parents=True, exist_ok=True); VID.mkdir(parents=True, exist_ok=True)
MANIFEST = ROOT / "config/docs_media/dashboard.yml"
ARGS = ["--mute-audio", "--hide-scrollbars", f"--host-resolver-rules=MAP battletown.test 127.0.0.1:{PORT}"]
FIX = "update users set display_name='Sam Rivera', email='sam.rivera@example.com', slack_id='U0SAMRIVERA' where id=1"
HIDE = "<style>.event-simulator,.stage__dev-form{display:none!important}</style>"
POINTER = """(()=>{const d=document.createElement('div');d.style.cssText='position:fixed;z-index:2147483647;width:18px;height:18px;margin:-9px 0 0 -9px;border-radius:50%;background:rgba(255,255,255,.85);border:3px solid #0d1b4c;pointer-events:none;left:-50px;top:-50px;transition:transform .08s';
const add=()=>document.documentElement.appendChild(d);document.readyState==='loading'?document.addEventListener('DOMContentLoaded',add):add();
addEventListener('mousemove',e=>{d.style.left=e.clientX+'px';d.style.top=e.clientY+'px'},true);addEventListener('mousedown',()=>d.style.transform='scale(.7)',true);addEventListener('mouseup',()=>d.style.transform='',true)})();"""
HIDE_JS = "document.addEventListener('DOMContentLoaded',()=>document.head.insertAdjacentHTML('beforeend','%s'))" % HIDE
READY = """async()=>{await document.fonts.ready;const im=[...document.images].filter(i=>i.getClientRects().length);await Promise.all(im.map(i=>i.complete&&i.naturalWidth?0:new Promise(r=>{i.onload=i.onerror=r;setTimeout(r,5000)})));await new Promise(r=>setTimeout(r,900))}"""
meta = {}

def sql(q): subprocess.run(["psql", DB, "-q", "-c", q], check=True, capture_output=True)

# ---- state of today's coding on space game: rows of (minutes, recorded N minutes ago); commits as minutes ago -------------------------
def coding(rows, commits=()):
    sql("delete from hour_entries where user_id=1 and idempotency_key like 'seed:today%'")
    for i, (mins, ago) in enumerate(rows):
        sql(f"insert into hour_entries(user_id,local_date,seconds,hackatime_project,source,idempotency_key,note,recorded_at) select 1,(now() at time zone 'America/New_York')::date,{mins*60},'space-game','manual','seed:today-{i}','docs seed',(now() at time zone 'utc')-interval '{ago} minutes'")
    msgs = ["Add watering can", "Crops grow over time", "Fix planet rotation", "Add seed shop"]
    d = ROOT / "tmp/dev_fake_commits"; d.mkdir(parents=True, exist_ok=True)
    (d / "1.json").write_text(json.dumps([{"message": msgs[i % 4], "at": time.time() - m * 60, "author": "dev-user"} for i, m in enumerate(sorted(commits, reverse=True))]))
def check_again(pg):
    """The commit pop-up's "Check again" request, so the one-minute GitHub cache holds the new commits (state set-up, never on screen)."""
    pg.evaluate("fetch('/dashboard/commit/check',{method:'POST',headers:{'X-CSRF-Token':document.querySelector('meta[name=csrf-token]').content}})")
    pg.wait_for_timeout(400)
def clear_quests(): sql("delete from active_quests where user_id=1")
def schedule_full(): coding([(65, 210), (60, 120), (60, 60), (90, 10)], commits=[180, 105, 50])

def convert(png, slug, max_w=1400):
    im = Image.open(png).convert("RGB")
    if im.width > max_w: im = im.resize((max_w, round(im.height * max_w / im.width)), Image.LANCZOS)
    out = IMG / f"{slug}.webp"; q = 86
    while True:
        im.save(out, "WEBP", quality=q, method=6)
        if out.stat().st_size < 250_000 or q <= 55: break
        q -= 6
    meta[slug] = dict(kind="shot", width=im.width, height=im.height); print(slug, im.size, out.stat().st_size // 1024, "KB q", q, flush=True)

def frames_to_mp4(slug, frames, fps=30, crf=22):
    """Frames are real settled pictures, one per video frame (repeats make a hold). No dissolves: the last frame is the poster."""
    import shutil
    fr = TMP / f"{slug}_frames"; shutil.rmtree(fr, ignore_errors=True); fr.mkdir()
    for k, f in enumerate(frames): shutil.copyfile(f, fr / f"f{k:04d}.png")
    w, h = Image.open(frames[0]).size; w -= w % 2; h -= h % 2
    out = VID / f"{slug}.mp4"
    subprocess.run(["/opt/homebrew/bin/ffmpeg", "-y", "-loglevel", "error", "-framerate", str(fps), "-i", str(fr / "f%04d.png"), "-vf", f"crop={w}:{h}:0:0", "-an", "-c:v", "libx264", "-crf", str(crf), "-preset", "slow", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(out)], check=True)
    Image.open(frames[-1]).convert("RGB").save(IMG / f"{slug}-poster.webp", "WEBP", quality=88, method=6)
    meta[slug] = dict(kind="video", width=w // 2, height=h // 2); print(slug, "file", (w, h), "display", (w // 2, h // 2), out.stat().st_size // 1024, "KB", len(frames), "frames", flush=True)

MAT_PX = 24   # CSS px of flat mat on every side of a pop-up

def mat_color():
    """The progress band's own purple: one pixel from the flat area under the bar in the bar picture (bar-marks.webp), the same color for every pop-up."""
    f = IMG / "bar-marks.webp"
    if not f.exists(): return (96, 90, 142)   # the value sampled from that picture; bar-marks is no longer part of the docs, so the constant stands in
    im = Image.open(f).convert("RGB"); return im.getpixel((30, im.height - 8))

CAPTURE_ONLY = """html,body{background:transparent!important}
::backdrop{background:transparent!important;backdrop-filter:none!important}
.cal__veil{display:none!important}
body *{visibility:hidden!important}
%(sel)s,%(sel)s *{visibility:visible!important}"""

def popup_shot(c, sel, slug):
    """A pop-up alone with transparent corners, centered on a flat mat of the band's purple, 24 CSS px on every side.
    The injected style (removed again at once) only hides what is behind and around the pop-up; its own content is untouched."""
    pg = c.pg
    pg.evaluate("css=>{const s=document.createElement('style');s.id='capture-only';s.textContent=css;document.head.appendChild(s)}", CAPTURE_ONLY % dict(sel=sel))
    pg.wait_for_timeout(300)
    bb = pg.locator(sel).first.bounding_box()
    f = TMP / f"{slug}.png"
    pg.screenshot(path=str(f), omit_background=True, clip=dict(x=bb["x"] - MAT_PX, y=bb["y"] - MAT_PX, width=bb["width"] + 2 * MAT_PX, height=bb["height"] + 2 * MAT_PX))
    pg.evaluate("document.getElementById('capture-only').remove()")
    top = Image.open(f).convert("RGBA"); mat = Image.new("RGBA", top.size, mat_color() + (255,)); mat.alpha_composite(top)
    mat.convert("RGB").save(f)
    convert(f, slug, 1600)

class Ctx:
    def __init__(self, p, w, h, video=False, dsf=2, state=None):
        self.b = p.chromium.launch(headless=True, args=ARGS)
        kw = dict(bypass_csp=True, viewport={"width": w, "height": h}, device_scale_factor=dsf)
        if state: kw["storage_state"] = state
        if video: kw.update(record_video_dir=str(TMP / "vid"), record_video_size={"width": w, "height": h})
        self.c = self.b.new_context(**kw); self.c.add_init_script(HIDE_JS)
        if video: self.c.add_init_script(POINTER)
        self.pg = self.c.new_page(); self.video = video; self.dsf = dsf; self.t0 = time.time(); self.trim = 0.0
    def go(self, path, wait=True):
        self.pg.goto(BASE + path, wait_until="load", timeout=90000)
        if wait: self.pg.evaluate(READY)
    def shot(self, slug, target=None, clip=None, pad=0, max_w=1400):
        f = TMP / f"{slug}.png"
        if clip is None and target is not None:
            bb = self.pg.locator(target).first.bounding_box(); clip = dict(x=max(bb["x"]-pad,0), y=max(bb["y"]-pad,0), width=bb["width"]+2*pad, height=bb["height"]+2*pad)
        self.pg.screenshot(path=str(f), clip=clip) if clip else self.pg.screenshot(path=str(f))
        convert(f, slug, max_w)
    def box(self, target, pad=0):
        bb = self.pg.locator(target).first.bounding_box(); return dict(x=max(bb["x"]-pad,0), y=max(bb["y"]-pad,0), width=bb["width"]+2*pad, height=bb["height"]+2*pad)
    def mark(self): self.trim = max(time.time() - self.t0 - 0.2, 0)   # the recording starts here
    def move(self, x, y, steps=18): self.pg.mouse.move(x, y, steps=steps)
    def click(self, target):
        bb = self.pg.locator(target).first.bounding_box(); self.move(bb["x"]+bb["width"]/2, bb["y"]+bb["height"]/2); self.pg.wait_for_timeout(350); self.pg.mouse.down(); self.pg.wait_for_timeout(120); self.pg.mouse.up()
    def finish(self, slug, crop, poster_at=0.3, crf=24, speed=1.0):
        """crop = (x, y, w, h) in CSS px of the video frame."""
        self.pg.wait_for_timeout(700); v = self.pg.video; self.pg.close(); self.c.close(); src = v.path(); self.b.close()
        x, y, w, h = [int(round(n)) for n in crop]; w -= w % 2; h -= h % 2
        up = 2 if w < 500 else 1   # a small component is scaled up so it shows at a readable size
        import re
        info = subprocess.run(["/opt/homebrew/bin/ffmpeg", "-i", src], capture_output=True, text=True).stderr
        hh, mm, ss = re.search(r"Duration: (\d+):(\d+):([\d.]+)", info).groups()
        length = (int(hh) * 3600 + int(mm) * 60 + float(ss) - self.trim) / speed
        if length > 11.5: speed *= length / 11.5   # a recording is at most about 12 seconds: speed it up rather than cut a state
        out = VID / f"{slug}.mp4"
        subprocess.run(["/opt/homebrew/bin/ffmpeg", "-y", "-loglevel", "error", "-ss", f"{self.trim:.2f}", "-i", src, "-vf", f"crop={w}:{h}:{x}:{y}" + (f",setpts=PTS/{speed}" if speed != 1.0 else "") + ",fps=25" + (f",scale={w*up}:{h*up}:flags=lanczos" if up > 1 else "") + ",format=yuv420p", "-an", "-c:v", "libx264", "-crf", str(crf), "-preset", "slow", "-movflags", "+faststart", str(out)], check=True)
        pf = TMP / f"{slug}-poster.png"
        subprocess.run(["/opt/homebrew/bin/ffmpeg", "-y", "-loglevel", "error", "-ss", str(poster_at), "-i", str(out), "-frames:v", "1", str(pf)], check=True)
        Image.open(pf).convert("RGB").save(IMG / f"{slug}-poster.webp", "WEBP", quality=88, method=6)
        meta[slug] = dict(kind="video", width=w * up, height=h * up); print(slug, (w * up, h * up), out.stat().st_size // 1024, "KB", flush=True)

def login(p):
    s = TMP / "state.json"; ctx = Ctx(p, 1100, 800, dsf=1)
    ctx.go("/dev_login?to=/settings", wait=False); sql(FIX); ctx.c.storage_state(path=str(s)); ctx.b.close(); return str(s)

ALT = {}
def write_manifest():
    old = {}
    if MANIFEST.exists():
        import re
        cur = None
        for line in MANIFEST.read_text().splitlines():
            if re.match(r"^[\w-]+:", line): cur = line[:-1]; old[cur] = {}
            elif cur and ":" in line: k, v = line.strip().split(": ", 1); old[cur][k] = json.loads(v) if v.startswith('"') or v.isdigit() else v
    for slug, m in meta.items(): old[slug] = dict(kind=m["kind"], width=m["width"], height=m["height"], alt=ALT.get(slug) or old.get(slug, {}).get("alt", "TODO"))
    MANIFEST.parent.mkdir(parents=True, exist_ok=True)
    MANIFEST.write_text("".join(f"{s}:\n  kind: {m['kind']}\n  width: {m['width']}\n  height: {m['height']}\n  alt: {json.dumps(m['alt'])}\n" for s, m in sorted(old.items())))

sys.path.insert(0, str(Path(__file__).resolve().parent))
from dashboard_shots import SHOTS  # noqa: E402  (the per-slug steps live in dashboard_shots.py)
if __name__ == "__main__":
    want = sys.argv[1:] or list(SHOTS)
    with sync_playwright() as p:
        state = login(p)
        for slug in want:
            print("==", slug, flush=True)
            SHOTS[slug](p, state, sys.modules[__name__])
            write_manifest()
