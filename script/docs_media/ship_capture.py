"""Records the ship / review / Armoury media for the /docs page from a LOCAL development copy with fake data. See ship.md.
usage: ship_capture.py [slug ...]     (no slugs = all)
Headless Chromium through Playwright (pinned build), device scale factor 2, muted. Needs Pillow for WebP."""
import os, subprocess, sys, json, time, io
from pathlib import Path
from playwright.sync_api import sync_playwright
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
import human  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
BASE = os.environ.get("BASE", "http://localhost:3192")
IMG = REPO / "app/assets/images/docs"
VID = REPO / "app/assets/videos/docs"
TMP = REPO / "tmp/docs_media"
DB = "postgres:///battletown_docs_media_ship"
for d in (IMG, VID, TMP):
    d.mkdir(parents=True, exist_ok=True)

PERSONAS = {"mira": ("dev-none", "none@example.com"), "theo": ("dev-empty", "empty@example.com"), "noah": ("dev-terra-none", "terra-none@example.com")}
MANIFEST = {}

POINTER_JS = human.CURSOR_JS  # the macOS-style arrow overlay (stills hide it)
# Development-only chrome: the staff/dev tools and the Rails error console. Nothing a player sees.
HIDE_CSS = "#dashboard-simulator, .dev-bar, .simulator, [data-dev-only], #web-console-iframe {display:none !important}"


def rails(code=None, script=None, persona=None):
    env = dict(os.environ, DATABASE_URL=DB)
    if persona:
        env["PERSONA"] = persona
    cmd = "set -a; source ~/.local/share/battletown-preview/dev-encryption.env; set +a; cd %s && bin/rails runner %s" % (REPO, script or json.dumps(code))
    r = subprocess.run(["bash", "-c", cmd], env=env, capture_output=True, text=True)
    return r.stdout


def state_file(name):
    return TMP / f"state-{name}.json"


def login(browser, name):
    sub, email = PERSONAS[name]
    ctx = browser.new_context(viewport={"width": 1000, "height": 900})
    pg = ctx.new_page()
    pg.goto(f"{BASE}/dev_login?email={email}&to=/dashboard", wait_until="load", timeout=120000)
    rails(script="script/docs_media/ship_persona.rb", persona=sub)
    ctx.storage_state(path=str(state_file(name)))
    ctx.close()


def context(browser, name, w, h, video_dir=None, dsf=2):
    kw = dict(bypass_csp=True, viewport={"width": w, "height": h}, device_scale_factor=dsf, storage_state=str(state_file(name)))
    if video_dir:
        kw["record_video_dir"] = str(video_dir)
        kw["record_video_size"] = {"width": w * dsf, "height": h * dsf}
    ctx = browser.new_context(**kw)
    ctx.add_init_script(POINTER_JS)
    return ctx


def settle(pg, ms=1200):
    pg.add_style_tag(content=HIDE_CSS)
    pg.evaluate("document.fonts.ready")
    pg.evaluate("document.querySelectorAll('img[loading=lazy]').forEach(i => i.loading = 'eager')")
    try:
        pg.wait_for_function("[...document.images].every(i => i.complete || !i.getClientRects().length)", timeout=15000)
    except Exception:
        print("  (an image was still loading)", flush=True)
    pg.wait_for_timeout(ms)


def goto(pg, path):
    pg.goto(BASE + path, wait_until="load", timeout=120000)
    settle(pg)


def save_webp(img, slug, target=250_000):
    im = img if isinstance(img, Image.Image) else Image.open(io.BytesIO(img))
    im = im.convert("RGB")
    q = 85
    while True:
        out = IMG / f"{slug}.webp"
        im.save(out, "WEBP", quality=q, method=6)
        if out.stat().st_size <= target or q <= 55:
            break
        q -= 8
    return im.size


def shot(pg, slug, alt, selector=None, clip=None, full=False):
    pg.evaluate("(() => { const d = document.getElementById('__docs_pointer'); if (d) d.style.display = 'none'; })()")
    if selector:
        png = pg.locator(selector).first.screenshot()
    else:
        png = pg.screenshot(clip=clip, full_page=full or bool(clip))
    w, h = save_webp(png, slug)
    MANIFEST[slug] = dict(kind="shot", width=w, height=h, alt=alt)
    print(f"{slug}: {w}x{h} {(IMG / (slug + '.webp')).stat().st_size // 1024} KB", flush=True)


def glide(pg, loc, steps=18):
    loc.scroll_into_view_if_needed()
    b = loc.bounding_box()
    pg.mouse.move(b["x"] + b["width"] / 2, b["y"] + b["height"] / 2, steps=steps)
    pg.wait_for_timeout(250)


PACE = {"steps": 18, "after": 700}


def click(pg, loc):
    glide(pg, loc, steps=PACE["steps"])
    pg.mouse.down()
    pg.wait_for_timeout(90)
    pg.mouse.up()
    pg.wait_for_timeout(PACE["after"])


def to_mp4(webm, slug, alt, crop=None, poster_at=0.3, max_s=14.5, start=0, speed=1):
    mp4 = VID / f"{slug}.mp4"
    vf = (f"crop={crop}," if crop else "") + (f"setpts=PTS/{speed}," if speed != 1 else "") + "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p"
    crf = 28
    while True:
        subprocess.run(["/opt/homebrew/bin/ffmpeg", "-y", "-loglevel", "error", "-ss", str(start), "-i", str(webm), "-t", str(max_s * speed), "-an", "-vf", vf, "-c:v", "libx264", "-crf", str(crf), "-preset", "slow", "-movflags", "+faststart", str(mp4)], check=True)
        if mp4.stat().st_size <= 1_200_000 or crf >= 40:
            break
        crf += 3
    png = TMP / f"{slug}-poster.png"
    subprocess.run(["/opt/homebrew/bin/ffmpeg", "-y", "-loglevel", "error", "-ss", str(poster_at), "-i", str(mp4), "-frames:v", "1", str(png)], check=True)
    w, h = save_webp(Image.open(png), f"{slug}-poster")
    MANIFEST[slug] = dict(kind="video", width=w, height=h, alt=alt)
    print(f"{slug}: video {w}x{h} {mp4.stat().st_size // 1024} KB", flush=True)


def ship_id(project, status=None):
    q = f"s=Project.find_by!(name: '{project}').ships.order(:id); s=s.where(status: '{status}') if '{status}'.present?; puts s.last&.id"
    return rails(q).strip().splitlines()[-1]


def project_id(name):
    return rails(f"puts Project.find_by!(name: '{name}').id").strip().splitlines()[-1]


# ---------------------------------------------------------------------------------------------------------------------------------------------

def ship_pages(b):
    ctx = context(b, "mira", 700, 1000)
    pg = ctx.new_page()
    for slug, proj, status, alt in [
        ("ship-waiting", "Weather Bot", "submitted", "A ship's page while it waits for review: a yellow note says it is waiting and that hours logged from now go into the next ship, above what was sent and its screenshot."),
        ("ship-changes-needed", "Falling Blocks", "changes_needed", "A ship's page after a reviewer asked for changes: two to-dos from the reviewer, a line saying the hours are still the player's, and a Fix and ship again button."),
        ("ship-approved", "Moon Garden", "approved", "An approved ship's page with the result line: 7 hours approved, 70 base coins plus 4 streak bonus coins, 74 coins in all."),
        ("ship-approved-lowered", "Pixel Dungeon", "approved", "An approved ship where the reviewer approved 2 of the 3 hours coded; the page says so and gives the reviewer's reason about code taken from the tutorial."),
        ("ship-rejected", "Chat Widget", "rejected", "A rejected ship's page: the reviewer's reason, and a note that the project can't be shipped again and no coins were paid."),
    ]:
        goto(pg, f"/ships/{ship_id(proj, status)}")
        top = pg.locator(".page-header").first.bounding_box()
        end = pg.locator(".ship-facts" if slug == "ship-waiting" else ".ship-result").first.bounding_box()
        y0 = max(top["y"] - 12, 0)
        y1 = end["y"] + end["height"] + 14
        shot(pg, slug, alt, clip={"x": 0, "y": max(y0, 0), "width": 700, "height": y1 - max(y0, 0)})
    ctx.close()


def reset_fresh():
    rails("Ship.where(project: Project.where(name: ['space game','Star Tracker','Brick Breaker']), status: 'draft').destroy_all; "
          "Project.where(name: ['space game','Star Tracker','Brick Breaker']).update_all(repo_url: nil, demo_url: nil, based_on_tutorial: nil, tutorial_url: nil); ActiveQuest.delete_all")


SHOT = str(REPO / "script/docs_media/spacegame/gameplay-2.png")  # a real screenshot of the game, run in headless Chromium from its itch.io page
README_REPO = "https://github.com/NanoMars/space-game"  # Armand's real, public game repository, so the repository checks run against a real repo
FILL_TEXT = "added a ship you fly with wasd or arrows that shoots rockets"  # every claim is visible in gameplay-2.png (and the itch page): WASD and arrow-key hints, rockets, a ship
DESC = FILL_TEXT


def box(pg, sel_a, sel_b=None, to_top=False):
    a = pg.locator(sel_a).first.bounding_box()
    b = pg.locator(sel_b or sel_a).first.bounding_box()
    return a["x"], a["y"], max(a["x"] + a["width"], b["x"] + b["width"]), (b["y"] if to_top else b["y"] + b["height"])


def clip_between(pg, slug, alt, sel_a, sel_b=None, pad=10, full=False, below=0, to_top=False):
    x0, y0, x1, y1 = box(pg, sel_a, sel_b, to_top)
    if full:
        x0, x1 = 0, pg.viewport_size["width"]
        pad_x = 0
    else:
        x0 = max(x0 - pad, 0)
        pad_x = pad
    shot(pg, slug, alt, clip={"x": x0, "y": max(y0 - pad, 0), "width": x1 - x0 + pad_x, "height": y1 - y0 + 2 * pad + below})


def form_shot(b):
    reset_fresh()
    pid = project_id("space game")
    ctx = context(b, "mira", 992, 1700)
    pg = ctx.new_page()
    goto(pg, f"/projects/{pid}/ships/new")
    x0, y0, x1, y1 = box(pg, "#ship-form .ship-bar-line", ".ship-layout")
    shot(pg, "ship-form", "The ship form before anything is filled in: a Not done list (what you built, a screenshot, your code, a link to play it, the tutorial question) above a Done list (name, quests, coding time), and a What's left card with the hours and a greyed Submit button.",
         clip={"x": max(x0 - 16, 0), "y": y0 - 14, "width": x1 - x0 + 32, "height": y1 - y0 + 28})
    ctx.close()


def watch_saves(pg):
    pend = {"n": 0}
    pg.on("request", lambda r: pend.__setitem__("n", pend["n"] + 1) if r.method in ("POST", "PATCH") and "/ships" in r.url else None)
    pg.on("requestfinished", lambda r: pend.__setitem__("n", pend["n"] - 1) if r.method in ("POST", "PATCH") and "/ships" in r.url else None)
    pg.on("requestfailed", lambda r: pend.__setitem__("n", pend["n"] - 1) if r.method in ("POST", "PATCH") and "/ships" in r.url else None)
    return pend


def idle(pg, pend, quiet=700):
    """Wait until the form's autosave has finished (no ship save in flight for `quiet` ms)."""
    waited = 0
    while waited < 20000:
        pg.wait_for_timeout(100); waited += 100
        if pend["n"] > 0:
            quiet_for = 0
            continue
        quiet_for = locals().get("quiet_for", 0) + 100
        if quiet_for >= quiet:
            return


def fill_basics(pg, desc=DESC, repo=README_REPO, demo="https://hackclub.com", delay=18, slow=False, shot_file=SHOT):
    pend = watch_saves(pg)
    with pg.expect_file_chooser() as fc:
        click(pg, pg.locator(".ship-shot__add").first)
    fc.value.set_files(shot_file)
    pg.wait_for_timeout(5000)
    click(pg, pg.locator("#ship-form textarea[name='ship[description]']")); pg.keyboard.type(desc, delay=delay); pg.wait_for_timeout(3000)
    if pg.locator("#confirm-shots").is_visible():
        click(pg, pg.locator("#confirm-shots")); idle(pg, pend)
    click(pg, pg.locator("#ship-form input[name='project[repo_url]']")); pg.keyboard.type(repo, delay=delay)
    pg.wait_for_selector("#ship-item-code .ship-check", timeout=30000); pg.wait_for_timeout(2500)
    click(pg, pg.locator("#confirm-readme")); idle(pg, pend)
    click(pg, pg.locator("#ship-form input[name='project[demo_url]']")); pg.keyboard.type(demo, delay=delay); idle(pg, pend, 1200)
    click(pg, pg.locator("#confirm-playable")); idle(pg, pend)


# The picture uploaded in the recording: a real screenshot of Armand's game "space game" (https://nanomars.itch.io/space-game), taken by running its HTML5 build
# headless in Chromium (the page itself only has a title card).
UPLOAD_SHOT = str(REPO / "script/docs_media/spacegame/gameplay-2.png")
FILL_ALT = ("Screen recording: filling in the ship form for a game called space game. The pointer clicks the description box and a one-line description is "
            "typed, then it clicks Add screenshot and a screenshot of the game appears as a tile, then it clicks the code field, pastes the repository link "
            "and ticks the README box, and the to-do count drops.")


def fill_video(b):
    reset_fresh()
    pid = project_id("space game")
    ctx = context(b, "mira", 700, 900, dsf=1)
    pg = ctx.new_page()
    goto(pg, f"/projects/{pid}/ships/new")  # the one and only page load
    pg.wait_for_timeout(1500)
    pend = watch_saves(pg)
    h = human.Human(pg, start=(592.0, 478.0), seed=int(os.environ.get("SEED", "7")), composite=True)  # at rest, lower right of the form area
    rec = human.Recorder(pg, 700, 900, folder=str(TMP / "frames"))
    rec.start()
    t_start = time.time()
    h.rest(100, 200)  # the first frame holds about 0.3 s (with the pause before the first move)
    area = pg.locator("#ship-form textarea[name='ship[description]']")
    h.click(area, lower=True)  # aim in the lower half of the big box, so the pointer is not on the text
    chars, secs = h.type(FILL_TEXT)  # no typos; the pointer hides while typing, like macOS
    print(f"typing: {chars} characters in {secs:.2f} s = {chars / secs:.1f} characters a second", flush=True)
    assert area.input_value() == FILL_TEXT, area.input_value()
    pg.evaluate("document.activeElement && document.activeElement.blur()")  # the click on the tile would blur the box and start a save that finishes after the picture is chosen and would reset the tile (a form quirk): blur now and let it finish
    idle(pg, pend, 1000)  # a screenshot picked while the description is still saving can reset the tile (a form quirk): let the save finish first
    tile = pg.locator(".ship-shot__add").first
    with pg.expect_file_chooser() as fc:
        h.click(tile)
    print("cursor over the tile:", pg.evaluate("window.__cursorLog.slice(-3)"), flush=True)
    h.sleep(h.r.uniform(350, 500))  # in a real session a file picker would be open here; the pointer just stays where it clicked
    fc.value.set_files(UPLOAD_SHOT)
    pg.wait_for_selector(".ship-shot[data-state='saved'], .ship-shot[data-state='picked']", timeout=20000)
    idle(pg, pend, 1500)
    repo = pg.locator("#ship-form input[name='project[repo_url]']")
    h.click(repo)
    h.paste(README_REPO)
    pg.wait_for_selector("#ship-item-code .ship-check", timeout=30000)  # the check rows appear straight away; they finish later
    tick = pg.locator("#confirm-readme")
    h.click(tick)  # the pointer stays on the ticked box
    h.sleep(200)
    rec.stop()
    t_end = time.time()
    assert pg.locator(".ship-shot[data-state='saved']").count() == 1, "the screenshot tile was reset before the end"
    pg.wait_for_timeout(3000)
    print("repository check rows:", pg.locator("#ship-item-code .ship-check").all_inner_texts(), flush=True)
    cursor_log = pg.evaluate("window.__cursorLog")
    n = rec.encode_with_cursor(VID / "ship-form-fill.mp4", h, cursor_log, fps=60, hold_end=0.8)  # the cursor is composited at 60 fps; the last frame holds 0.8 s
    t0 = rec.frames[0][0]
    print("page frames delivered by the screencast:", len(rec.frames), "output frames:", n, "jump px at 60 fps:", round(human.max_pointer_jump(h.log, t0 + 0.3, t_end - 0.3, fps=60), 1), flush=True)
    import json as _json
    (TMP / "fill-moves.json").write_text(_json.dumps(dict(t_start=t0, moves=h.moves, cursor_log=cursor_log, log=[[round(t - t0, 4), round(x, 2), round(y, 2)] for t, x, y in h.log])))
    ctx.close()
    mp4 = VID / "ship-form-fill.mp4"
    png = TMP / "ship-form-fill-poster.png"
    subprocess.run(["/opt/homebrew/bin/ffmpeg", "-y", "-loglevel", "error", "-sseof", "-0.2", "-i", str(mp4), "-frames:v", "1", str(png)], check=True)
    w, hh = save_webp(Image.open(png), "ship-form-fill-poster")
    MANIFEST["ship-form-fill"] = dict(kind="video", width=w, height=hh, alt=FILL_ALT)
    print(f"ship-form-fill: video {w}x{hh} {mp4.stat().st_size // 1024} KB", flush=True)


def checks_and_tutorial(b):
    reset_fresh()
    pid = project_id("Star Tracker")
    ctx = context(b, "mira", 700, 1700)
    pg = ctx.new_page()
    goto(pg, f"/projects/{pid}/ships/new")
    pg.fill("#ship-form input[name='project[repo_url]']", README_REPO)
    pg.fill("#ship-form input[name='project[demo_url]']", "https://star-tracker.example.com")
    pg.wait_for_selector(".ship-check--fail", timeout=60000)
    pg.wait_for_timeout(1500)
    clip_between(pg, "ship-link-checks", "The code and playable-link parts of the ship form with live checks: the repository is public, has a README and has commits (ticks), while the README not having the playable link and the playable link not opening are marked as problems.", "#ship-item-code", "#ship-item-play")
    click(pg, pg.locator("input[name='project[based_on_tutorial]'][value='true']"))
    pg.fill("textarea[name='ship[made_it_own]']", "I followed a guide for the star chart math. I then added my own constellation art, a night mode and a search box that finds stars by name.")
    pg.wait_for_timeout(900)
    clip_between(pg, "ship-tutorial", "The tutorial question on the ship form answered Yes, I started from one, with the box asking what you changed or added to make it your own, filled in, and its hint about the minimum length.", "#ship-item-tutorial")
    ctx.close()


def quests_shot(b):
    reset_fresh()
    rails("u=User.find_by!(hca_uid: 'dev-none'); Quest.where(title: ['Weather report','Fortune cookie']).each{|q| ActiveQuest.find_or_create_by!(user: u, quest: q)}")
    pid = project_id("Brick Breaker")
    ctx = context(b, "mira", 700, 2200)
    pg = ctx.new_page()
    goto(pg, f"/projects/{pid}/ships/new")
    fill_basics(pg, desc="A breakout game where the ball changes color every time it hits a brick. Some bricks drop power-ups that make the paddle wider.", shot_file=str(TMP / "shots/falling-blocks-1.png"))
    click(pg, pg.locator("input[name='project[based_on_tutorial]'][value='false']"))
    pg.wait_for_timeout(900)
    clip_between(pg, "ship-quests", "Two quests attached to a ship: an empty box for each (What did you do for Weather report? +10%, and the Fortune cookie one, +15%) in the Not done list, and the quests shown as chips in the Done list.", "[id^='ship-item-quest-']:visible", "#ship-item-quests")
    ctx.close()


def onboarding_shots(b):
    ctx = b.new_context(bypass_csp=True, viewport={"width": 640, "height": 1000}, device_scale_factor=2)
    ctx.add_init_script(POINTER_JS)
    pg = ctx.new_page()
    goto(pg, "/onboarding")
    seen = set()
    for _ in range(14):
        pg.wait_for_timeout(1500)
        step = pg.url.rstrip("/").split("/")[-1].split("?")[0]
        print("  onboarding step:", step, flush=True)
        pg.screenshot(path=str(TMP / "ex" / f"ob-{step}.png"))
        if step == "schedule": print(pg.evaluate("[...document.querySelectorAll('main button, main a')].map(e => e.innerText.trim() + '|' + e.type + '|' + e.getAttribute('aria-disabled'))"), flush=True)
        if step == "prize" and "prize" not in seen:
            settle(pg, 1500)
            shot(pg, "onboarding-prize", "The prize step of onboarding: a grid of prizes, each with the hours of coding it takes to earn it, to pick from before signing up.", clip={"x": 0, "y": 0, "width": 640, "height": pg.locator("text=See all prizes").first.bounding_box()["y"] + pg.locator("text=See all prizes").first.bounding_box()["height"] + 12})
        if step == "celebrate":
            goto(pg, "/onboarding/signup")
            pg.wait_for_timeout(1500)
            step = pg.url.rstrip("/").split("/")[-1].split("?")[0]
            print("  after goto signup:", pg.url, flush=True)
        if step == "signup" and "signup" not in seen:
            settle(pg, 2000)
            pg.wait_for_timeout(1000)
            shot(pg, "onboarding-pledge", "The pledge step of onboarding: one sentence built from the answers given so far, a short line of rules, and a button to hold down to agree and sign up with Hack Club.", clip={"x": 0, "y": 0, "width": 640, "height": pg.locator("text=Free stickers when you sign up").first.bounding_box()["y"] + 80})
            break
        seen.add(step)
        rows = pg.locator("main label.choice:visible")
        pill = pg.locator("main .toggle input.choice__input")
        if rows.count():
            rows.first.click()
        elif pill.count():
            pill.first.check(force=True)
        pg.wait_for_timeout(600)
        sub = pg.locator("main button.btn--primary:has-text('Continue'):visible:not([aria-disabled=true])")
        if step in ("age", "prize", "coding_when"):
            pg.wait_for_timeout(2500)  # a pick on these steps sends itself
        elif sub.count():
            sub.first.click()
            pg.wait_for_load_state("load")
    ctx.close()


def bb(pg, sel, nth=0):
    loc = pg.locator(sel) if isinstance(sel, str) else sel
    return (loc.nth(nth) if isinstance(sel, str) else loc).bounding_box()


def strip(pg, slug, alt, y0, y1, w, x0=0):
    shot(pg, slug, alt, clip={"x": x0, "y": max(y0, 0), "width": w - x0, "height": y1 - max(y0, 0)})


def pages_shots(b):
    W = 640  # the docs text column is 640 CSS px wide, so a still this wide is shown at full size
    pid = project_id("space game")
    ctx = context(b, "mira", W, 1100)
    pg = ctx.new_page()
    goto(pg, "/projects")
    r = bb(pg, "li.ov-row", 5)  # space game
    top = bb(pg, "h1")
    strip(pg, "projects-list", "The Projects page: your projects in a list, the active one (Moon Garden) selected and marked with a Ship button, then states: waiting for review, Fix and ship again after changes were asked for, Rejected, and Continue the draft.", top["y"] - 16, r["y"] + r["height"] + 16, W)
    # The picker only says "One you already linked to another of your projects isn't listed" when Hackatime offered such a project. In development the
    # offered names are the player's own ledger names, so for this one picture the other projects' ledger names are set aside (restored right after):
    # the picker then lists only space-game, as it does for a player who codes on one project.
    rails("m = User.find_by!(hca_uid: 'dev-none'); File.write('tmp/docs_media/aside.json', HourEntry.where(user_id: m.id).where.not(hackatime_project: [nil, 'space-game']).pluck(:id, :hackatime_project).to_json); "
          "HourEntry.where(user_id: m.id).where.not(hackatime_project: [nil, 'space-game']).update_all(hackatime_project: nil)")
    goto(pg, f"/projects/{pid}/link")
    card = pg.locator("button:has-text('Save')").first.locator("xpath=ancestor::*[contains(@class,'card')][1]").bounding_box()
    strip(pg, "hackatime-link", "Linking a Hackatime project: a picker with a search box and your Hackatime projects as tick boxes (space-game ticked), a line saying which are chosen, and Save and Cancel buttons.", bb(pg, "h1")["y"] - 16, card["y"] + card["height"] + 16, W)
    rails("JSON.parse(File.read('tmp/docs_media/aside.json')).each { |id, name| HourEntry.where(id: id).update_all(hackatime_project: name) }")
    # The Armoury, with the December sale running (see ship.md: four prices set with bin/rails shop:sale:apply)
    goto(pg, "/shop")
    pg.wait_for_timeout(1500)
    ban = bb(pg, ".shop-sale-banner-wrap")
    rows = [bb(pg, "li.shelf-item", n) for n in range(0, 4)]
    # The plain "armoury" grid is no longer in the docs: armoury-sale shows the same shelf with its banner.
    strip(pg, "armoury-sale", "The Armoury while a sale runs: a Sale banner saying lower prices last until all ships sent by December 31 are reviewed, and the first row of prizes with their old prices crossed out beside the new ones.", 0, rows[1]["y"] + rows[1]["height"] + 20, W)
    goto(pg, "/shop/items/free_domain")
    pg.wait_for_timeout(1200)
    clip_between(pg, "armoury-item", "A prize's page in the Armoury: its picture and description, a Your coins table (price, what you have, what is left after), a note about how ordering works, and a Place order button.", "text=Back to the armoury", "button:has-text('Place order')", pad=14, full=True)
    goto(pg, "/dashboard?orders=1")
    pg.wait_for_timeout(2500)
    dlg = bb(pg, "dialog[open]")
    last = bb(pg, ".shop-order", 1)
    strip(pg, "orders", "The Your orders pop-up: your coin count, then each order with its prize, price, order date and status, one still Requested with a Cancel order button and one Shipped.", dlg["y"], last["y"] + last["height"] + 20, W, x0=max(dlg["x"], 0))
    ctx.close()
    ctx = context(b, "theo", W, 1300)
    pg = ctx.new_page()
    goto(pg, "/shop/items/free_domain")
    pg.wait_for_timeout(1200)
    clip_between(pg, "coins-locked", "A prize page for a player whose identity check is still pending: the coin table, then a note that spending is locked while Hack Club checks their identity, and a disabled order button.", "text=Back to the armoury", "button:has-text('Place order')", pad=14, full=True)
    goto(pg, "/shop/sticker")
    pg.wait_for_timeout(1500)
    card = pg.locator("text=A welcome sticker").first.locator("xpath=ancestor::*[contains(@class,'card')][1]").bounding_box()
    strip(pg, "sticker-claim", "The free sticker claim page: the sticker's picture, its name, a Posted to you tag and a line saying it is a welcome sticker, one per person.", 0, card["y"] + card["height"] + 20, W)
    ctx.close()
    ctx = context(b, "noah", 760, 900)
    pg = ctx.new_page()
    goto(pg, "/dashboard")
    pg.wait_for_timeout(2000)
    pill = bb(pg, ".sticker-gate__locked")
    lab = pg.locator("text=Quests").first.bounding_box()
    y0 = max(pill["y"] - 16, lab["y"] + lab["height"] + 3) if lab and lab["y"] < pill["y"] else pill["y"] - 16
    shot(pg, "sticker-progress", "The free sticker progress bar on the dashboard: Free sticker, 6 of 15 min, with a bar a third full.", clip={"x": pill["x"] - 16, "y": y0, "width": pill["width"] + 32, "height": pill["y"] + pill["height"] + 16 - y0})
    ctx.close()


GROUPS = {}


def main():
    want = sys.argv[1:]
    with sync_playwright() as p:
        b = p.chromium.launch(headless=True, args=["--mute-audio", "--hide-scrollbars"])
        for name in PERSONAS:
            if not state_file(name).exists() or "--relogin" in want:
                login(b, name)
        for key, fn in GROUPS.items():
            if not want or key in want:
                fn(b)
        b.close()
    old = {}
    mf = REPO / "config/docs_media/ship.yml"
    mf.parent.mkdir(parents=True, exist_ok=True)
    import re
    if mf.exists():
        cur = None
        for line in mf.read_text().splitlines():
            m = re.match(r"^(\S[^:]*):$", line)
            if m:
                cur = m.group(1); old[cur] = {}
            elif cur and (m := re.match(r"^  (\w+): (.*)$", line)):
                old[cur][m.group(1)] = m.group(2)
    for slug, d in MANIFEST.items():
        old[slug] = dict(kind=d["kind"], width=str(d["width"]), height=str(d["height"]), alt=json.dumps(d["alt"]))
    mf.write_text("".join(f"{s}:\n" + "".join(f"  {k}: {v}\n" for k, v in d.items()) for s, d in sorted(old.items())))


GROUPS["ship-pages"] = ship_pages
GROUPS["fill"] = fill_video
GROUPS["checks"] = checks_and_tutorial
GROUPS["quests"] = quests_shot
GROUPS["onboarding"] = onboarding_shots
GROUPS["pages"] = pages_shots
if __name__ == "__main__":
    main()
