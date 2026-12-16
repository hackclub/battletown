"""One function per slug: SHOTS[slug](playwright, storage_state, m), m being dashboard_capture (helpers). Each reaches its state through the app."""
BAND = ".stage__next"

def mid_day():
    """Part-way through a day: 1h20m coded since the last ship, the 1h commit found (a commit at 1h05)."""
    return [(65, 150), (15, 10)], [140]

def with_state(m, rows, commits=()):
    m.clear_quests(); m.coding(rows, commits)

def band_clip(c, pad=16):
    """From the band's top edge to 16 CSS px under its lowest thing (the time pill under the bar). The window is 1000 tall so the scene's own fighter circle does not reach over the band."""
    a = c.pg.locator(".stage__next").first.bounding_box(); now = c.pg.locator(".ship-now").first.bounding_box()
    return dict(x=a["x"], y=a["y"], width=a["width"], height=now["y"] + now["height"] + pad - a["y"])

def overview(p, state, m):
    rows, commits = mid_day(); with_state(m, rows, commits)
    c = m.Ctx(p, 1280, 800, state=state); c.go("/dashboard"); c.shot("dashboard-overview", max_w=1400); c.b.close()
    m.ALT["dashboard-overview"] = "The whole dashboard part-way through a day: coins and the week strip on top, the streak, the boss with its health bar and the team around it, today's three quests on the right and the progress bar along the bottom."

def bar_marks(p, state, m):
    rows, commits = mid_day(); with_state(m, rows, commits)
    c = m.Ctx(p, 760, 1000, state=state); c.go("/dashboard")
    c.shot("bar-marks", clip=band_clip(c), max_w=1600); c.b.close()
    m.ALT["bar-marks"] = "The progress bar on the dashboard at 1 hour 20 minutes, with a gold Streak mark at 15 minutes, a gold Commit mark at 1 hour, empty Commit marks at 2 and 3 hours and a Ship mark at 4 hours 30 minutes."

def commit_due(p, state, m):
    with_state(m, [(65, 5)], [])
    c = m.Ctx(p, 760, 1000, state=state); c.go("/dashboard")
    c.shot("commit-due", clip=band_clip(c), max_w=1600); c.b.close()
    m.ALT["commit-due"] = "The progress bar at 1 hour 5 minutes: the Commit mark at 1 hour has turned pink and says due, because an hour has passed with no commit found."

# bar-fills is rendered, never screen-recorded: ONE REAL, FULLY SETTLED PAGE PER VIDEO FRAME (a recording of a page that reloads shows half-loaded frames, and dissolving
# between stills ghosts the time pill). The coded time is seeded in seconds, so the fill moves a little further in every frame (the bar's value is in seconds).
BAR_FRAMES = 240                                  # distinct frames of movement, at 30 fps = 8 s
BAR_FROM, BAR_TO = 8.0, 269.5                     # minutes coded: the first frame, and the last (the fill ends at the Ship mark, just before the mark itself is reached)
BAR_EASE_IN, BAR_EASE_OUT = 15, 21                # frames: 0.5 s ease in, 0.7 s ease out, constant speed between
BAR_HOLD_FIRST, BAR_HOLD_LAST = 18, 45            # frames: 0.6 s on the first picture, 1.5 s on the last
BAR_COMMITS = [80, 140, 200]                      # minutes of coding at which the player's commit lands: each Commit mark is pink (due) for 20 minutes of coding (about 17 frames), then gold

def bar_schedule():
    n = BAR_FRAMES; v = [min(1.0, (k + 0.5) / BAR_EASE_IN, (n - 1 - k + 0.5) / BAR_EASE_OUT) for k in range(n - 1)]
    scale = (BAR_TO - BAR_FROM) / sum(v); pos = [BAR_FROM]
    for x in v: pos.append(pos[-1] + x * scale)
    return pos

SETTLE = """async()=>{await document.fonts.ready;
  const im=[...document.images].filter(i=>i.getClientRects().length);await Promise.all(im.map(i=>i.complete&&i.naturalWidth?0:new Promise(r=>{i.onload=i.onerror=r;setTimeout(r,4000)})));
  document.querySelectorAll('dialog[open]').forEach(d=>d.close());
  for(let k=0;k<40;k++){const run=document.getAnimations().filter(a=>a.playState==='running'&&a.effect&&a.effect.getComputedTiming().iterations!==Infinity);if(!run.length)break;await new Promise(r=>setTimeout(r,100))}
  await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));return true}"""
BAR_ASSERT = """()=>{const band=document.querySelector('.stage__next');if(!band)return 'no band';
  const vis=e=>{const r=e.getBoundingClientRect(),cs=getComputedStyle(e);return r.width>0&&r.height>0&&cs.visibility!=='hidden'&&cs.display!=='none'&&cs.opacity!=='0'};
  const labels=[...band.querySelectorAll('.ship-mark__label')];if(labels.length!==5)return 'labels '+labels.length;
  const want=['Streak','Commit','Commit','Commit','Ship'];
  for(let i=0;i<5;i++){if(!vis(labels[i]))return 'label hidden '+i;if(!labels[i].textContent.includes(want[i]))return 'label text '+i}
  const xs=labels.map(l=>l.getBoundingClientRect().left);for(let i=1;i<5;i++)if(!(xs[i]>xs[i-1]+20))return 'labels not placed '+xs.join(',');
  if(!vis(band.querySelector('progress'))||!vis(band.querySelector('.ship-now'))||!vis(band.querySelector('.project-switch__button')))return 'bar hidden';
  if([...document.querySelectorAll('dialog')].some(d=>d.open))return 'dialog open';
  if([...document.querySelectorAll('.event-simulator,.stage__dev-form')].some(vis))return 'dev chrome visible';
  if(band.querySelector('.ship-cta'))return 'ship button in band';
  return 'ok'}"""
BAR_GEOM = """()=>{const q=s=>document.querySelector(s).getBoundingClientRect();const b=q('.stage__next'),c=q('.stage__next .project-switch__button'),n=q('.ship-now');return {x:b.x,y:b.y,w:b.width,h:b.height,chip:c.y-b.y,pill:n.bottom-b.y}}"""
# layout aids only (no state changes): no pop-up can show (a ship or commit dialog would dim the page), the development-only bars stay hidden, and the yellow "Ship within ..."
# note (it shows from about 4 hours and makes the band 12 px taller, which would move the whole band under a fixed crop) is hidden, because this clip is about the bar filling
BAR_STYLE = "dialog{display:none!important}.event-simulator,.stage__dev-form,[class*=simulat],[class*=debug]{display:none!important}.stage__next .alert{display:none!important}"

def bar_fills(p, state, m):
    pos = bar_schedule(); c = m.Ctx(p, 760, 1000, state=state); pg = c.pg; frames = []; clip = None
    c.c.add_init_script("document.addEventListener('DOMContentLoaded',()=>{const s=document.createElement('style');s.textContent=%r;document.head.appendChild(s)})" % BAR_STYLE)
    c.go("/dashboard")   # a first load, so the page exists for the commit check request
    for n, t in enumerate(pos):
        commits = [t - cp + 2 for cp in BAR_COMMITS if t >= cp]     # minutes ago, the coding row having been recorded 2 minutes ago
        m.coding([(t, 2)], commits)
        if commits: m.check_again(pg)
        for attempt in range(6):
            c.go("/dashboard", wait=False); pg.evaluate(SETTLE); pg.wait_for_timeout(120)
            res = pg.evaluate(BAR_ASSERT); g = pg.evaluate(BAR_GEOM)
            if res == "ok" and clip is None:
                # the crop: the band's top edge down to just under the time pill, with the same gap under the pill as above the project chip
                clip = dict(x=g["x"], y=g["y"], width=g["w"], height=g["pill"] + g["chip"]); print("crop", clip, flush=True)
            if res == "ok" and (abs(g["y"] - clip["y"]) > 0.5 or abs(g["pill"] + g["chip"] - clip["height"]) > 0.5): res = "band moved %s" % g
            if res == "ok": break
            print("retake", n, round(t, 2), res, flush=True)
        else:
            raise SystemExit("could not settle at frame %d (%.1f min): %s" % (n, t, res))
        f = m.TMP / ("bf_%03d.png" % n); pg.screenshot(path=str(f), clip=clip); frames.append(f)
        if n % 20 == 0: print("frame", n, round(t, 2), flush=True)
    c.b.close()
    m.frames_to_mp4("bar-fills", [frames[0]] * (BAR_HOLD_FIRST - 1) + frames + [frames[-1]] * (BAR_HOLD_LAST - 1))
    m.ALT["bar-fills"] = "Screen recording: the progress bar fills smoothly from 8 minutes coded to the Ship mark at 4 hours 30 minutes. The Streak mark turns gold at 15 minutes, and each Commit mark turns pink (due) once its hour has passed with no commit and gold once a commit is found."

FULL = ([(65, 210), (60, 120), (60, 60), (90, 5)], [180, 105, 50])   # 4h35m coded, all three commits found

def sheet(c, dialog):
    return c.box(dialog)

def commit_popup(p, state, m):
    with_state(m, [(65, 5)], [])
    m.sql("delete from github_connections where user_id=1")
    c = m.Ctx(p, 760, 900, state=state); c.go("/dashboard?commit=1"); c.pg.wait_for_timeout(600)
    m.popup_shot(c, "#commit-dialog", "commit-popup")
    # put GitHub back the way a player would: the dialog's own button (the development fake connects at once)
    c.pg.locator("#commit-dialog button:has-text('Connect GitHub')").click(); c.pg.wait_for_load_state("load"); c.b.close()
    m.ALT["commit-popup"] = "The Commit pop-up for a player whose commits cannot be seen yet: three steps (Connect GitHub, Pick your repo, Commit), a Connect GitHub button and an I don't use GitHub choice underneath."

def ship_prompt(p, state, m):
    with_state(m, *FULL); c = m.Ctx(p, 760, 900, state=state); c.go("/dashboard"); m.check_again(c.pg); c.go("/dashboard"); c.pg.wait_for_timeout(800)
    m.popup_shot(c, "#ship-dialog", "ship-prompt"); c.b.close()
    m.ALT["ship-prompt"] = "The Time to ship pop-up for Space Farm, with the line about the coding since the last ship, two reward cards (about how many coins once approved and about how many HP off the boss when you ship) and a pink Ship button."

def ship_now_warning(p, state, m):
    with_state(m, [(65, 270), (60, 180), (60, 120), (60, 60), (65, 5)], [240, 150, 100])
    c = m.Ctx(p, 760, 900, state=state); c.go("/dashboard"); m.check_again(c.pg); c.go("/dashboard"); c.pg.wait_for_timeout(800)
    c.shot("ship-now-warning", clip=sheet(c, "#ship-dialog")); c.b.close()
    m.ALT["ship-now-warning"] = "The Time to ship pop-up after 5 hours 10 minutes of coding, with a Ship now line saying that shipping often keeps reviews quick and that from 10 hours each hour earns less."

def streak_freeze(p, state, m):
    with_state(m, *mid_day()); c = m.Ctx(p, 760, 800, state=state); c.go("/dashboard"); c.pg.locator(".streak-chip").click(); c.pg.wait_for_timeout(900)
    m.popup_shot(c, "#streak-dialog", "streak-freeze"); c.b.close()
    m.ALT["streak-freeze"] = "The streak pop-up on day 4: a gold bar towards the next streak days, today's bonus of 6.7%, the line that today has counted and a green badge saying 1 freeze ready, with a sentence about how a freeze saves a streak."

def quests_panel(p, state, m):
    with_state(m, *mid_day()); c = m.Ctx(p, 1280, 800, state=state); c.go("/dashboard")
    c.click(".stage__quest-rows .quest-list li:nth-child(2) button"); c.pg.wait_for_timeout(1200)
    c.shot("quests-panel", clip=c.box(".stage__quest-rows", pad=4)); c.b.close()
    m.ALT["quests-panel"] = "Today's three quests on the dashboard, an easy +5%, a medium +10% and a hard +15% one, with the medium one set active."

def quest_set_active(p, state, m):
    with_state(m, *mid_day()); c = m.Ctx(p, 1280, 800, video=True, state=state); c.go("/dashboard")
    box = c.box(".stage__quest-rows", pad=14); c.mark(); c.pg.wait_for_timeout(900)
    c.click(".stage__quest-rows .quest-list li:nth-child(1) button"); c.pg.wait_for_timeout(1400)
    c.click(".stage__quest-rows .quest-list li:nth-child(3) button"); c.pg.wait_for_timeout(1400)
    box = c.box(".stage__quest-rows", pad=14)
    c.finish("quest-set-active", (box["x"], box["y"], box["width"], box["height"]), poster_at=0.4)
    m.ALT["quest-set-active"] = "Screen recording: pressing Set active on the easy quest and then on the hard quest, each row switching to its active look."

def team_invite(p, state, m):
    c = m.Ctx(p, 760, 900, dsf=2)
    c.go("/dev_login?email=mira@example.com&to=/settings", wait=False)
    m.sql("update users set display_name='Alex Kim', email='alex.kim@example.com', slack_id='U0ALEXKIM' where hca_uid='dev-mira'")
    c.go("/dashboard?crew=1"); c.pg.wait_for_timeout(1500)
    c.shot("team-invite", clip=c.box("#crew-invite-dialog")); c.b.close()
    m.ALT["team-invite"] = "The team pop-up for a player with no team yet: the player's own circle next to an empty plus slot, a line about the +5% earned on days you and a teammate both code, and an invite link with a Copy button."

def team_members(p, state, m):
    with_state(m, *mid_day()); c = m.Ctx(p, 760, 900, state=state); c.go("/dashboard?crew=1"); c.pg.wait_for_timeout(1500)
    m.popup_shot(c, "#crew-invite-dialog", "team-members"); c.b.close()
    m.ALT["team-members"] = "The team pop-up for a team of three: Sam (you), Maya and Kai, a badge saying 3 of 5 people, the line about earning +5% on days you and a teammate both code, and the team's invite link."

def boss_bar(p, state, m):
    with_state(m, *mid_day()); c = m.Ctx(p, 1280, 800, state=state); c.go("/dashboard")
    top = c.box(".stage__top"); band = c.box(".stage__next")
    c.shot("boss-bar", clip=dict(x=0, y=0, width=1280, height=band["y"]+19)); c.b.close()
    m.ALT["boss-bar"] = "The boss with its health bar, where the lighter pink segment shows the damage the unshipped hours would do if shipped now, and the circles of the players fighting it."

def daily_goal(p, state, m):
    with_state(m, *mid_day()); c = m.Ctx(p, 900, 1400, state=state); c.go("/dashboard")
    c.click(".week-day__cell >> nth=3"); c.pg.wait_for_timeout(1300)
    m.popup_shot(c, ".cal__panel", "daily-goal"); c.b.close()
    m.ALT["daily-goal"] = "The Your pace pop-up that opens from the week strip: the weeks to the end of the program, the pace chart and a slider to choose how long to code each day."

def settings_notifications(p, state, m):
    c = m.Ctx(p, 1000, 1900, state=state); c.go("/settings")
    m.popup_shot(c, ".notification-settings__form", "settings-notifications"); c.b.close()
    m.ALT["settings-notifications"] = "The Notifications part of Settings: Send me a Slack message for, with a switch for each kind of message, a Battletown DMs switch and an Only coin and streak alerts switch."

def boss_hit(p, state, m):
    with_state(m, *mid_day()); c = m.Ctx(p, 1280, 800, video=True, state=state); c.go("/dashboard")
    top = c.box(".stage__top"); band = c.box(".stage__next"); c.mark(); c.pg.wait_for_timeout(1500)
    # another player's ship lands on the boss: the development simulator's own request, then the refresh event its panel sends (a live push does the same on production)
    c.pg.evaluate("""async()=>{const t=document.querySelector('meta[name=csrf-token]').content;
      await fetch('/dev/simulator/ship',{method:'POST',headers:{'X-CSRF-Token':t,'Content-Type':'application/x-www-form-urlencoded'},body:'mode=count&count=2&hours_min=2&hours_max=3'});
      window.dispatchEvent(new CustomEvent('boss:refresh'))}""")
    c.pg.wait_for_timeout(3500)
    c.finish("boss-hit", (0, 0, 1280, band["y"]+19), poster_at=0.4)
    m.ALT["boss-hit"] = "Screen recording: the boss's health bar drops, with fighter circles around it, when other players' ships land on the boss."

# boss-bar, team-invite, quests-panel and ship-now-warning were taken off the docs pages and out of the manifest: they are not in this list on purpose.
SHOTS = {"dashboard-overview": overview, "bar-fills": bar_fills, "commit-due": commit_due, "commit-popup": commit_popup, "ship-prompt": ship_prompt,
         "streak-freeze": streak_freeze, "quest-set-active": quest_set_active, "team-members": team_members, "daily-goal": daily_goal, "boss-hit": boss_hit}
# Not in the docs (too tall for what it adds): settings_notifications is kept above but no longer in the run list.
_UNUSED = {"bar-marks": bar_marks}
