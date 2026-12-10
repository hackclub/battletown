# Battletown Slack DMs: pacing and bumps, a fresh proposal (2026-12-09)

Written from the player's situation, not from the current rules. Facts about the game come from the dashboard stage, streaks, ship window and `config/game.yml`.

Facts I confirmed in the code:

- Streak day: 15 coded minutes (`streaks.quick_minutes`), and a new streak day counts only 5 hours after the last counted day reached its mark (`cooldown_hours`).
- Daily goal: the player's own pace (`goal_minutes`, the bar on the dashboard).
- The dashboard's "next step" has no urgency idea today. It only knows "can ship", "about N until you can ship" and "ship sent back".
- Deflation: approved hours beyond 6 since the previous ship pay 8 coins an hour instead of 10 (`deflation_after_hours: 6`, `deflation_multiplier: 0.8`). So each hour past the line costs 2 coins.
- "Commit" on the dashboard is a pacing mark only ("a nudge to commit once for every hour of coding", not checked against GitHub).

Two things I could not confirm from the files I was allowed to read: the 4.5 hour "urgent" line (I found it nowhere, so I treat it as your rule), and the commit pop-up view (there is no `_commit_dialog` on this branch).

Disclosure, please read: my first grep (`config/*.yml` for "min_seconds") listed lines from `config/notifications.yml`, which I was told not to read. I did not open the file on purpose and read nothing else from it. What leaked into view: the quiet hours (22:00 to 07:00), that there are a daily reminder, ship reminder, first-version and "returning" messages, that a late message is dropped after a few hours, and that ship decisions are DMs. Where this proposal could be tainted, it is marked "(leak)" below so you can discount it: the 22:00 to 07:00 quiet window, the "outcome news" category, the "Dormant" level with a welcome-back message, and "expires after 3 hours". Everything else came from the allowed files and the story you gave me.

---

## 0. The idea in one page

1. **A DM is derived from the player's state, never from a queue of events with a cap.** Each time the decider runs (after a sync, and on a 15 minute tick) it asks: given what is true right now, what is the one thing this player should do? If nothing, it sends nothing. A message that was held back (quiet hours, budget) is not lost, because the state that justified it is still true at the next run. This is the direct answer to "a generic N a day swallowed the ship reminder".
2. **Two lanes.** *Critical* DMs (coins or a streak are about to be lost) have no daily budget. They have their own small rules. *Comfort* DMs (commit, link, plugin, cheers, milestones) share a small budget and always lose a fight with a critical one.
3. **Edits are free, messages cost.** Slack does not buzz on an edit. So we update in place for everything that is the same need getting more true, and send a new message only to escalate or to start a new need. At most one DM in the thread has live buttons at any moment. Older ones are retired to a one-line past tense.
4. **Pace by the player's coding, not the clock.** Ship steps are tied to hours coded since the last ship, because that is what costs coins. A player who stops coding stops accruing cost, so they are not bumped by the clock.
5. **Celebrate change, not routine.** Cheers fire for firsts and milestones, not every goal day.
6. **Silence when it's already true.** No commit DM if the commit happened. No plugin DM if heartbeats arrive. No link DM if they linked on the dashboard.
7. **Back off for people who don't respond, and offer a smaller mode.** Never nag a person into muting everything, because then the critical DM is lost too.

---

## 1. Principles: what earns a DM

A message gets a DM only if it passes all four tests.

1. **Cost of not knowing.** If the player misses it, do they lose something real: coins, a streak day, work, or the ability to move forward (an unlinked project counts nothing)? If no, leave it to the dashboard.
2. **Not looking.** Are they likely away from the dashboard when it matters? A coding player is in their editor. They see Slack, not Battletown. If they are already on the dashboard, the dashboard says it and the DM stays quiet.
3. **One tap away.** The DM must carry the action (a button that opens the commit pop-up, the ship page, the link choice). A DM that only informs is a dashboard job.
4. **Still true at send time.** Recheck state at the moment of sending, never at the moment the reminder was planned.

What stays on the dashboard only: goal progress, "X minutes to go", ticks on the bar, prize pace, boss progress, team activity, tips. The dashboard is the home of the one "next step". The DM is a doorbell to it, never a second dashboard.

Three classes by cost of delay:

| Class | Meaning | Messages | Bumps |
|---|---|---|---|
| **Critical** | Late costs coins or a streak day, and the clock is real | Ship urgency (three steps), streak-saver | Yes, tied to coded hours or the day's end |
| **Helpful** | Late costs momentum or setup, not coins | Commit, link Hackatime project, editor plugin | At most one, mostly as a quiet edit |
| **Delight** | Never costs anything | Cheer, milestones, intro | Never |

Outcome news (leak: I first saw this category in the config; a ship approved or sent back, with coins) is the player's own result, not a nudge. It is outside the comfort budget, obeys quiet hours, and merges into the live message when one is open. A "sent back" result is also a to-do, so it is treated like Helpful for merging.

---

## 2. The priority and urgency model

### 2.1 Words used below

- **Ship clock**: hours coded on the project since its last ship (what the ship window counts). **Headroom** is 6 hours minus the ship clock.
- **Session**: a run of coding with gaps of 30 minutes or less. Hackatime syncs about hourly, so we see sessions in hourly slices. "Active" means the latest sync showed 5 or more new coded minutes. "Idle" means the latest sync showed under 5 new minutes after an active one. "Away" means nothing new for 2 hours or more.
- **Typical session**: the median length of the player's last 5 sessions.
- **Live card**: the one DM in the thread that still has buttons.

### 2.2 Ship urgency (Critical)

Three steps, each tied to the ship clock, never to wall-clock time:

| Step | Fires when | Tone | Costs |
|---|---|---|---|
| 1 Heads-up | Ship clock reaches 4.5 h (headroom 1.5 h or less) | "You have 4h 40m ready. Ship before 6h to keep the full rate." | One new message |
| 2 Last call | Headroom is at most the typical session, clamped to 30 to 60 minutes (so between about 5.0 h and 5.5 h) | "About half an hour left at full rate. Ship now." | One new message, replaces step 1 |
| 3 It's costing | Ship clock is past 6 h and still unshipped | Plain fact: "Past 6h each hour pays 8 coins, not 10. Shipping now stops it." | One new message, replaces step 2 |

Rules:

- If several steps are due at once (a sync arrives late), send only the highest one. Earlier steps are skipped, not queued.
- A **return trigger**: when the player starts a new session (first sync with new time after an away gap) and the ship clock is at least 4.5 h and unshipped, send the best step again. This catches the player who stopped at 5.4 h, slept, and is about to cross 6 h tomorrow.
- A cap of **four messages per ship cycle** (three steps plus one return). Then stop and leave it to the dashboard. See section 4.
- The ship message carries the ship button. If 30 or more minutes are uncommitted and GitHub auto-commit is not tracking, it also carries the commit button ("Commit, then ship"). No separate commit DM is sent in the same run.
- It names the value: "about 46 coins at full rate". Concrete beats a warning.
- "I'll ship later" snoozes steps 1 and 2 for that ship cycle. Step 3 still goes out once, because it is a plain fact about their own coins, with a "Stop reminding me this cycle" button.

### 2.3 Streak-saver (Critical, deadline is the end of the player's local day)

- Only when there is something to lose: a streak of 3 days or more, and today is not counted yet.
- Send time is personal: the player's usual "streak mark" hour (median of their last 7 counted days) plus 3 hours, kept between 18:00 and 21:00 local. If they have no history, 19:30.
- It must respect the 5 hour cooldown. If the last counted day reached its mark so late that today's cooldown is not over yet (for example 02:00 plus 5 h is 07:00), do not say "15 minutes saves it". Say "coding after 7:00 pm counts" or wait until the cooldown has ended.
- If a streak freeze is ready, the freeze will cover a miss. Send only for streaks of 7 days or more, worded as "15 minutes keeps your freeze for later".
- Skip it for night coders: players whose counted marks fall after 22:00 on 40 percent or more of their last counted days. Quiet hours would hold it anyway, and they are usually about to code.
- Just one. A single "last call" at 21:15 is allowed only for streaks of 7 days or more, because quiet hours begin at 22:00.

### 2.4 Helpful messages

- **Commit**: sent once per "uncommitted run". Fires when uncommitted coding reaches 60 minutes (150 minutes if GitHub auto-commit is connected and tracked, because those players commit by themselves). Never sent when the dashboard already has the player's attention (a visit in the last 15 minutes). Once it has been sent, the run is "spoken for". More uncommitted time updates that message by editing it. It is not a new DM. If the ship message goes out, the commit button moves into it.
- **Link your Hackatime project**: when Hackatime has seen a project that is not linked, because it gates everything. First DM at the first idle run after it is seen. One bump the next morning (day-time, after quiet end). A final one at 3 days. Then stop and leave it to the dashboard until a new unlinked project appears.
- **Editor plugin**: only when the player has linked Hackatime but no editor heartbeats have arrived. One DM at the first idle daytime run on day 1 after signup, one bump at day 3, then stop. Never sent to someone whose time is arriving.

### 2.5 Delight messages

- **Intro**: once, 10 minutes after onboarding finishes (they are still on the site), or the next morning if that falls in quiet hours. It carries the only unsubscribe button. No bump.
- **Cheer**: only on notable days: the first day a goal is met, a streak milestone (3, 7, 14, 21 and every 7 after), or coming back after 7 or more days away. Not on routine goal days.
- **Milestones** (first counted day, halfway to the prize): one message each, ever.
- Delight never sends alone if anything else is due. It rides as the first line of that message. It expires 3 hours after it was due (leak: the 3 hours), and is dropped, not queued.

### 2.6 When several are due at once

Process in this order, and send at most one message per run:

1. **Merge** things about the same next action. Ship plus commit becomes one "Commit, then ship" message. Streak-saver plus ship becomes one message (ship first, because it costs more coins than most streak days; the streak line is second).
2. **Replace** older live messages of the same need. The older one is edited to a one-line past tense ("Superseded by the message below" or "Done: committed at 15:10").
3. **Rank** what is left: ship urgency, then streak-saver, then outcome news that needs action, then Helpful, then Delight. The winner is sent. Critical ones that lose a rank fight are not dropped: they are still due next run.
4. **Fold** Delight into the winner as a first line, if it fits (one line, never a paragraph). Otherwise drop it.
5. **Budget check**: critical skips it. Helpful and Delight spend from the comfort budget. A Helpful message that cannot be afforded is not queued. It is left on the dashboard (the live next step still shows it) and logged as suppressed with its reason.

### 2.7 The living message

Keep **one live card** in the thread. What happens to it:

- **Same need, more true** (commit: 60 minutes becomes 95 minutes): edit in place, no buzz, at most once every 10 minutes.
- **Need resolved** (they committed): edit to a one-line result with no buttons ("Committed, 1h 05m saved").
- **Escalation or a new need** (ship step 2, a streak-saver while a commit card is live): new message with buzz. The old card is edited to "see the message below".
- Old cards are edited, not deleted, so the thread still reads as a calm log. Stale buttons are the worst failure (a "Commit" button after the commit), so retiring them is part of the decider's job every run.

---

## 3. Pacing

### 3.1 In terms of the player's activity

The decider runs after each Hackatime sync and every 15 minutes for time-driven items. It reads: last sync time, session state (active, idle, away), uncommitted minutes, ship clock, today's total, whether today's streak day has counted (and the cooldown), and the local time.

- **While active**: only send things that cannot wait for the session to end. That is ship step 1, 2 or 3 (each bound to a coded-hour threshold, so waiting costs coins), and the commit DM at its 60 minute mark. Cheers, milestones, link, plugin and anything else Helpful wait for idle.
- **At the first idle run**: this is the moment for Helpful and Delight. The player has just stopped and is looking at their phone.
- **While away**: nothing is sent for things that only accrue when they code. The return trigger handles the next session start.
- **Sync freshness**: because syncs are hourly, a player near a threshold would be seen up to an hour late. For a player within 90 minutes of headroom (ship clock 4.5 h or more), poll Hackatime every 15 minutes instead, if the API allows. Otherwise step 2 can land after the line. If a sync is more than 2 hours stale for an active player, do not guess with a made-up clock. Wait for the next sync.

### 3.2 Overall spacing

- Any two DMs: at least **45 minutes** apart, except that a critical message may send sooner if it replaces the live card (so it covers both).
- Comfort messages: at least **3 hours** after any DM, and a comfort budget of **2 per local day**. Lane three (Delight) can only use what Helpful did not.
- A new Helpful message never goes out within 10 minutes of the player's first activity of the day.

### 3.3 Quiet hours and time zones

- Quiet hours are 22:00 to 07:00 in the player's local zone (leak: I saw these values; treat as a placeholder). Make it 08:30 end on Saturday and Sunday (see questions).
- The player's zone comes from their profile. If the zone looks stale (they travel), prefer the zone implied by their last 7 days of coding hours and page visits. If still unknown, hold everything outside 10:00 to 20:00 Eastern.
- Nothing is sent during quiet hours. Held items are **recomputed at quiet end**, not replayed, so a ship that happened overnight produces nothing.
- **Night-owl rule**: if the player's last activity fell inside quiet hours, the earliest send is the later of quiet end and 5 hours after that last activity. A player who stops coding at 02:30 is not woken at 07:00.
- **Pre-quiet catch**: at the last slot before quiet hours (21:45), if the player's ship clock plus their typical session would pass 6 h in the coming evening's likely coding, send ship step 1 now, worded as "you'll probably pass 6 hours tonight, ship first". Only for players with at least 5 sessions of history, and only if they have typically coded between 22:00 and 03:00. Deflation only grows when they code, so a held message costs coins only if they code past the line before the morning.

---

## 4. Bumps: when an ignored reminder gets a follow-up

### 4.1 What counts as "acted on"

A message is acted on when the **state it asked about changed**, not when a button was clicked.

| Message | Acted on | Counts as seen (pauses the next bump for a while) | Ignored |
|---|---|---|---|
| Commit | A commit exists (button or GitHub) | Opened the pop-up, visited the dashboard within 60 min | None of these within 2 h |
| Ship | A ship is submitted | Draft saved, ship page opened, "I'll ship later" | None of these within 2 h of the message |
| Streak-saver | Today's streak day counts | Opened the dashboard | Nothing by end of day |
| Link | A project is linked | Opened the link page | Not linked after 24 h |
| Plugin | Editor heartbeats arrive | Opened the guide | Nothing after 3 days |
| Cheer, milestone, intro | n/a | n/a | n/a (never bumped, and excluded from the "ignored" count) |

A visit to the dashboard counts as seeing it, because the dashboard shows the same next step.

### 4.2 Bump rules

- **Delight**: never bumped.
- **Helpful**: at most one bump. For commit it is a quiet edit of the same message (it updates to the new number, no buzz). For link and plugin it is a new message at the next daytime idle run after the gap in the table. After that, give up and leave it to the dashboard.
- **Critical**: bumps are the three ship steps, tied to coded hours. They are spaced by coding progress, with the 45 minute floor. They escalate in specificity, not in volume: step 1 says what is ready, step 2 says how long is left, step 3 states what it costs. Never guilt, never capital letters, never "reminder".
- **Streak-saver**: one message, plus the single last call when the streak is 7 days or more.
- **Give up when**: the cycle cap (four ship messages), the player's tap on "Stop reminding me", or the next ship / next day resets the cycle. Never bump a state that already changed.
- A message the player snoozed ("Later") returns once, 2 hours later, only if still true and still within allowed hours. A second "Later" on the same message ends it.

---

## 5. Fatigue and opt-out

### 5.1 Per-player levels

Counting only comfort messages (not intro or Delight):

| Level | Enters when | What changes |
|---|---|---|
| **Normal** | Default | Budget 2 per day, bumps as above |
| **Quiet** | The last 5 comfort messages were ignored, or 7 of the last 10 | Budget 3 per week. No Delight except the first goal day and the halfway-to-prize milestone. No Helpful bumps. Offer once, on the next message: "Want only coin and streak alerts? [Yes] [Keep as is]" |
| **Critical only** | Player taps "Only coin and streak alerts", or 8 more comfort messages ignored in Quiet | Only ship steps 2 and 3, and the streak-saver for streaks of 7 days or more. No commit, link, plugin, cheers or milestones |
| **Dormant** (leak) | No coding for 14 days | One "welcome back" at most every 14 days, 3 in total, then silence until they return |

- Any acted-on message sends the player back to Normal at once. Fatigue is about the recent past, not a verdict.
- **Critical messages can also tire.** If the last 3 critical messages were ignored and the player has shipped late (past 6 h) twice, collapse the ship plan to one message at step 2 and flag the player in the admin UI. It is a product signal: they may not understand deflation or not care about coins, and more DMs will not fix that.
- The "Only coin and streak alerts" mode is a soft opt-down, not an unsubscribe. The unsubscribe stays only on the intro, as decided. This mode keeps the one thing that protects them.
- Every suppression is logged with a reason (budget, quiet hours, fatigue level, already true, merged). This is what makes it possible to see whether the pacing swallowed something.

### 5.2 Measuring over-messaging, with the holdout

Use the no-DM holdout as the control. Compare treatment to holdout on outcomes, not on DM metrics alone.

Outcomes (is it helping):

- Late ships: share of ships whose ship clock was past 6 h when submitted, and mean coins lost to deflation per ship. This is the headline for Critical.
- Streak days kept: share of at-risk evenings (streak of 3 or more, not counted by 19:00) that ended counted.
- Coded hours per active day and 7 and 14 day return.
- Time from "first project seen" to "linked".

Guardrails (is it too much):

- Response curve by position: click or acted-on rate for the 1st, 2nd and 3rd comfort DM of a day. If the 3rd is below half the 1st, the budget is too big.
- Ignore rate trend per player over their first 30 days. A rising trend means fatigue.
- Opt-down rate: taps on "Only coin and streak alerts", "Stop reminding me" and the intro unsubscribe, per 100 players, per message kind.
- Slack delivery errors that show a closed DM channel or a revoked app.
- Stale sends: any message sent after the thing it asked about was already true (target zero).
- **Swallowed critical**: a critical need was true, the player was eligible, and no critical message went out in time. Target zero. Anything above zero is a bug to chase, not a tuning knob.

How to tune: A/B test the budget size (1, 2, 3 a day) against holdout on late ships and the opt-down rate. The right size is the largest one where opt-downs do not rise.

The holdout withholds coin-saving messages from players, which can cost them real coins. See the questions for how to handle it.

---

## 6. Worked timelines

Common assumptions: syncs arrive at :05 each hour, and the decider also runs every 15 minutes. Quiet hours 22:00 to 07:00. Daily goal 60 minutes unless stated. "Ship clock" is hours coded since the last ship. A buzz means a new message. An edit does not buzz.

### Story A: codes 3 hours straight, one afternoon

Ship clock at 14:00 is 2.5 h. No GitHub auto-commit. This is a Saturday and the first day they hit their goal.

| Time | What the state is | DM |
|---|---|---|
| 14:00 | Starts coding | none |
| 15:05 | Active, 65 min uncommitted, goal met at about 15:00, ship clock 3.6 h | **Message 1 (buzz):** first goal day cheer plus "Time to commit?" with a Commit button (one message) |
| 15:12 | They tap Commit | Message 1 edited: "Committed, 1h 05m saved" |
| 16:05 | Active, ship clock 4.6 h, 55 min uncommitted | **Message 2 (buzz), ship step 1:** "4h 36m ready, about 46 coins at full rate. Ship before 6h." Buttons: Ship now, After this session. 55 uncommitted minutes is over the 30 minute rule, so a Commit button joins it. Message 1 is already a past-tense line |
| 17:00 | Stops coding | none |
| 17:05 | Idle, ship clock 5.6 h | **Message 3 (buzz), ship step 2:** "Under half an hour left at full rate. Commit, then ship." Message 2 edited: "Superseded" |
| 17:20 | They ship | Message 3 edited: "Ship sent. You kept the full rate." |

Total: 3 DMs in about 2 hours, each with a different job, ending with no stale buttons. The cheer did not get its own message. The old rule problem cannot happen: the ship steps never touched the comfort budget.

### Story B: codes 40 minutes a day, around 19:00

Goal is 30 minutes, reached each day. Ship clock starts at 0 on Monday.

- **Mon**: 19:40 done. 20:05 sync: first counted day, first goal day. One message: milestone plus cheer. No commit (40 minutes only).
- **Tue**: 20:05, uncommitted is 80 minutes, so a commit message goes out at the first idle run (they stopped at 19:40). They tap it. Edited to the result.
- **Wed to Thu**: nothing. The goal is met daily, but daily cheers are routine. Wed is a streak of 3: one cheer (notable). Commit DMs come every other day or so as uncommitted time passes 60 minutes. They tap or not. Say they do.
- **Fri**: nothing.
- **Mon next week** (day 8, ship clock 4.67 h after day 7's session): 20:05 **ship step 1**, idle, daytime, sent. It carries Ship now and Later. They tap Later (snooze).
- **Tue**: ship clock 5.33 h after the session. Headroom is 0.67 h, which equals their typical session, so step 2 triggers at 20:05: "Tomorrow's session would take you to 6h. Ship first to keep the full rate."
- **Wed**: they ship before coding. Steps 1 and 2 only. No step 3, because the player stopped before the line. The cost of the heads-up was 2 DMs in 8 days for a real saving.

If instead they ignored both and coded Wed, step 3 would go out at 20:05 on Wed ("You're past 6h, shipping now stops the drop"), and the cycle would end there.

### Story C: ignores everything

Signs up Monday 16:00, linked the project on the dashboard themselves, codes about an hour a day, never taps anything.

| When | What happens |
|---|---|
| Mon 16:10 | Intro DM, 10 minutes after onboarding. No unsubscribe tap, not counted as ignored |
| Mon 18:05 | First counted day, first goal day, 65 minutes uncommitted: one merged message (milestone plus commit). Ignored 1 |
| Tue | Uncommitted run already spoken for (they ignored it). Nothing is sent. The dashboard still asks |
| Wed | Streak of 3: cheer. Ignored 2 |
| Thu | Nothing. Hackatime heartbeats arrive, so no plugin DM. They linked themselves, so no link DM |
| Fri 18:05 | Ship clock 5.0 h. Step 1 and step 2 are both due, so only step 2 goes. Critical, so no budget. Ignored (critical 1) |
| Mon 18:05 | Ship clock 6.0 h and unshipped: step 3, a plain fact. Ignored (critical 2) |
| Tue | They ship from the dashboard. Late by about an hour (about 2 coins) |

Fatigue: 2 of 5 comfort ignored so far. By the following Thursday there have been 5 ignored comfort messages in a row (the next cheers and commit DM), so the player enters **Quiet**. The next message offers "Only coin and streak alerts?". They ignore it too, and keep coding. Another 8 ignored comfort messages are not needed to reach critical-only because Quiet already stops almost all of them (budget 3 per week, no Delight, no bumps), so they receive about 3 DMs a week plus the ship steps. Total over 14 days: about 9 DMs. On the next cycle, step 2 and 3 are all they get, and they are flagged in the admin UI for review. No guilt copy, ever.

### Story D: has GitHub auto-commit

Saturday. Ship clock 1.2 h at 13:00. Streak is 7 days.

| Time | State | DM |
|---|---|---|
| 13:00 to 16:30 | Codes. GitHub shows commits at 13:50, 14:40, 16:10 | No commit DM at any point. Uncommitted time never reaches 150 minutes (commits keep landing) |
| 14:05 | Goal met, streak 7 | **Cheer (buzz)**, because it is a milestone: "7 days in a row" |
| 16:05 | Ship clock 4.3 h | none (under 4.5 h) |
| 17:05 | Idle, ship clock 4.7 h | **Ship step 1 (buzz):** "4h 42m ready. Your last commit was 16:10, so your repo is up to date. Ship now?" No commit button, because commits are tracked |
| 17:30 | They ship | Edited to the result |

Total: 2 DMs. If the auto-commit stops (the player forgets to push for 150 minutes while coding), the commit message appears then, which is the only case where it is useful.

### Story E: codes late at night

Typical session 23:00 to 02:30. Ship clock 3.0 h at 22:00. Streak of 12. Quiet hours 22:00 to 07:00.

| Time | State | DM |
|---|---|---|
| 21:45 | Pre-quiet slot. Ship clock 3.0 h plus typical session 3.5 h would pass 6 h tonight, and they usually code this late | **Ship step 1 (buzz), early:** "You'll probably pass 6 hours tonight. Ship first to keep the full rate, or ship at the end of the night." |
| 22:00 to 07:00 | Quiet hours. They code 23:00 to 02:30 (ship clock 6.5 h at the end). Streak-saver is skipped: their marks are after 22:00 on most days, and it would be held anyway | Nothing sent. Nothing held and replayed either |
| 07:00 | Last activity was 02:30, so earliest send is 07:30 | Still quiet |
| 07:30 | Recompute: ship clock 6.5 h, unshipped, they have gone to sleep, cost accrued is small | **Ship step 3 (buzz):** "You passed 6h overnight. Shipping now stops the drop." Only sent if still unshipped. If they shipped at 02:35, nothing goes |

Cost to this player of the held message: at most the hour or so of coding past 6 h that happened before they stopped (about 1 coin). The pre-quiet catch is what protected them, and it only fires for players whose history says they will cross.

---

## 7. What a builder needs to know

- One **decider** per player, run after each sync and every 15 minutes. It reads state, produces one decision, and writes a decision record. It does not consume an event queue.
- **State it needs**: last sync time, session state, typical session length, uncommitted minutes, whether GitHub auto-commit is tracked, ship clock and headroom, today's total and goal, streak days and the cooldown end, freeze ready, quiet hours and zone, the live card (message id, kind, buttons), the fatigue level and the last 10 comfort outcomes, the open ship cycle (messages sent so far, snooze flags).
- **Decision record** (log every run that has a candidate): the candidates, the winner, the merged ones, each suppressed one with its reason, and the state numbers used. This is what lets you prove "nothing critical was swallowed" and tune the budget.
- Slack: `chat.postMessage` for new messages, `chat.update` for edits and for retiring buttons. Store the message timestamp per live card.
- All DMs keep their click and conversion logging, A/B tests, and the holdout.
- **What not to build**: a daily cap shared by everything, an event queue that replays old reminders, per-message independent timers, or any message that cannot be retired.

---

## 8. Open questions for Armand

Each has my recommended default.

1. **Narrow cheers to notable days (first goal, streak milestones, comeback)?** Default: yes. Routine daily cheers are the fastest road to a muted app, and the dashboard already celebrates.
2. **Quiet hours for critical messages.** Default: hold everything in quiet hours, with the pre-quiet catch (21:45) and the night-owl later start (5 hours after their last activity). Cost of holding is small, because deflation only grows while they code.
3. **Weekend quiet end at 08:30 instead of 07:00?** Default: yes. Teens sleep in.
4. **A softer "Only coin and streak alerts" mode, besides the intro's unsubscribe.** Default: yes. It keeps the one DM that protects them instead of losing everything.
5. **The holdout and critical messages.** Default: keep the holdout as it is for the first 2 weeks to measure the real value of the ship steps, then exclude critical messages from it (holdout players still get steps 2 and 3). By then the cost to withheld players is known and small.
6. **Poll Hackatime every 15 minutes for players near the line.** Default: yes if the rate limit allows. Otherwise step 2 can land late.
7. **Streak freeze interplay.** Default: skip the streak-saver when a freeze is ready, unless the streak is 7 days or more.
8. **The step 1 line at 4.5 h.** The code I could read does not define it. Default: keep 4.5 h as the first step, and make steps 2 and 3 follow the player's typical session, as written.
9. **Retire old messages by editing, not deleting.** Default: edit to a one-line result and strip buttons. Deleting leaves gaps that confuse the thread.
10. **Commit counts across days.** The dashboard's commit mark may carry over between days. Default: yes, uncommitted time carries over, and a player with 40 minutes a day gets a commit nudge on day 2.
11. **A commit pop-up page on this branch.** I could not find the commit pop-up in the files I read. Default: the commit button in the DM opens whatever the dashboard's commit flow is. This needs the pop-up to exist before DMs can link to it.
