# NPS timing plan (trimmed version)

2026-12-15. Armand chose the trimmed version. It is built on branch `feat/nps-stage-timing` and merges only after he has seen it.

## What stays the same

The question, the 1 to 10 scale, the two text boxes, the rule that a score needs text, the Orpheus bubble, the /feedback page, and what is sent to the shared Airtable table.

## What changes

Today the question is due 24 hours after onboarding, then every 3 days. The plan replaces the clock with **asks**. An ask opens when a player reaches a stage. Each stage is asked once per player.

| Stage (key) | Opens when |
|---|---|
| Played (`played`) | 2 hours of counted coding time, on at least 2 different local dates |
| Stuck before shipping (`stuck`) | 5 hours of counted time and no ship submitted |
| Closing (`closing`) | The last 4 days of the program, for any player who has a "Played" ask |

Rules:

- **Gap.** At least 7 days between the last answer or dismissal and the next ask. An ask that opens inside the gap waits for it to end. A "Closing" ask still inside the gap when the program ends is never shown.
- **Not on arrival.** Orpheus never appears on the first page of a visit.
- **"Not now".** One dismissal closes that ask. Nothing more appears until the player reaches another stage.
- **"Stuck" goes away once they ship.** If the player submits a ship while a "Stuck" ask is open or waiting, it closes without being asked.
- **An answer on /feedback** while an ask is open counts as answering that ask.
- **People who already answered.** If they meet the "Played" threshold, their last answer counts as the "Played" ask.
- **/feedback** stays open to everyone at any time.

Dropped from the first plan: the ask after a first ship review, waiting for the daily goal to be met, holding back over a pending fix, and the come-back after a first "Not now".

## Stored with each answer

The stage that asked (empty for a /feedback answer with no open ask), counted coding seconds, ships submitted, and days since onboarding. These stay in Battletown's own table. Nothing new goes to Airtable.

## Admin page

- Per stage: asks opened, shown, answered, dismissed, closed without asking, still open; and the score with its count.
- A note above the trend once staged timing is live, giving the date of the first staged answer and saying scores before and after are not comparable.
- "Due now" is counted in SQL, not player by player.

## How it is built

1. **New table `nps_asks`**: user, stage, opened_at, closed_at, outcome (`answered`, `dismissed`, `moot`, `expired`). Unique on user and stage.
2. **Asks open where the facts change**, so no page pays for an hours query:
   - `Hours::Credit` (where `daily_goal_reached` fires) checks the "Played" and "Stuck" thresholds with `Hours::Totals`.
   - `Ships::Submit` closes a "Stuck" ask as moot.
   - A daily job opens "Closing" from `onboarding.program_ends_on`.
   - Asks open whether or not the flag is on. Only showing them is behind the flag.
3. **`Nps::Cadence.verdict` stays pure.** With the flag on it takes the oldest open ask and the state. Due since = the later of the ask's `opened_at` and the last close plus the gap. The window date is the local date of that moment, so `prompt_window_date`, the signed window token and the shown-event dedupe keep working.
4. **`NpsHelper#nps_orpheus`** adds the first-page check.
5. **`Nps::Dismiss`, `Nps::DayEntry`, `Nps::Feedback`** close the ask. `DayEntry` writes the four new columns on `nps_responses`.
6. **`config/game.yml`** `nps:` block gains the staged settings. The old interval and backoff settings stay for the flag-off path.
7. **Backfill task** `nps:backfill_asks`, safe to run twice.
8. **Flipper flag `nps_stages`** switches showing between old and new timing.
9. **Analytics events** `nps_prompt_shown`, `nps_answered`, `nps_prompt_dismissed` gain a `stage` property.
10. **Tests** for every rule above.

## Not in this part

- A Slack DM with a link to /feedback for qualified players who stopped visiting. Needs Armand's call and copy.
- The two DMs from the meeting (feedback acted on; low score with no text).
- Time on the website. The site does not record how long a visit lasts.

## Go-live steps (after Armand's yes)

1. Merge and deploy. Confirm `nps_asks` and the new columns exist on production.
2. Run `nps:backfill_asks` on production.
3. Check the admin page shows the stage counts.
4. Turn on `nps_stages`.
