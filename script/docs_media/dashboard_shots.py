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

def bar_fills(p, state, m):
    with_state(m, [(8, 8)], [])
    c = m.Ctx(p, 760, 1000, video=True, state=state)
    # layout aid only: hold the band at its final (with Ship button) height so the fixed crop never reaches the scene above it
    c.c.add_init_script("document.addEventListener('DOMContentLoaded',()=>{const s=document.createElement('style');s.textContent='.stage__next{min-height:304px!important}';document.head.appendChild(s)})")
    c.go("/dashboard")
    pg = c.pg
    def step(rows, commits, hold=750):
        m.coding(rows, commits); m.check_again(pg) if commits else None; pg.reload(wait_until="load"); pg.wait_for_timeout(hold)
    c.mark(); pg.wait_for_timeout(700)
    step([(20, 3)], [])
    step([(65, 5)], [])
    step([(65, 5)], [1])
    step([(65, 210), (60, 120), (60, 60), (90, 5)], [180, 105, 50], hold=900)
    c.click("#ship-dialog .ship-modal__not-now"); pg.wait_for_timeout(900)
    a = pg.locator(".stage__next").first.bounding_box()
    c.finish("bar-fills", (a["x"], a["y"], a["width"], a["height"]), poster_at=0.4, speed=1.25)
    m.ALT["bar-fills"] = "Screen recording: the progress bar fills through a session, from 8 minutes coded, past the Streak mark, to a pink due Commit mark, a gold Commit mark after a commit, and finally the Ship mark at 4 hours 30 minutes with the Ship button under the bar."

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
_UNUSED = {"settings-notifications": settings_notifications, "bar-marks": bar_marks}
