# Onboarding: bare minimum, a team step, a dashboard tour

From Armand's card "Shorten onboarding to the bare minimum & improve onboarding generally" (due 2026-12-08 8 PM).
Status: interview in progress. Nothing built yet.

## Today's onboarding (origin/main, 2026-12-08)

| # | Screen | Asks or sets | What depends on it |
|---|--------|--------------|--------------------|
| 1 | Age | Teen or not | Eligibility gate; non-teens stop here |
| 2 | Pick a prize | `prize_key` | Dashboard prize, goal bar, plan date |
| 3 | "Have you coded a project before?" | `coding_experience` | Reassurance screen; the dashboard's guide pop-up (new coders only) |
| 4 | Reassurance (new coders only) | nothing | nothing |
| 5 | "When do you usually code?" | session answer only | Plan sentence wording |
| 6 | Daily-goal slider | `pace_minutes`, `coding_time`, `time_zone` | Daily goal bar, reminders, prize date |
| 7 | "What usually stops you from finishing?" (not first-timers) | session answer only | The answer screen after it |
| 8 | Answer to what stops you | nothing | nothing |
| 9 | Pledge, hold to sign with Hack Club | the account | everything |
| 10 | Hackatime (Step 2 of 2; no screen when it already works) | Hackatime link | Coding time, so the whole game |
| 11 | "How did you find Battletown?" (skipped with a referral link) | `heard_about` | Admin analytics only |
| 12 | Start a team (flag `team`) | Start a team or Skip; no way to join | Team bonus |
| 13 | "Enter Battletown" | nothing (mentions profile pages, which are hidden) | nothing |

Then the dashboard, where the guide pop-up ("Do you want to follow a guide for your project?") opens by itself for new coders, and the free sticker offer for others.

Known gaps:
- A team invite link (`/team/join/<token>`) needs a signed-in, onboarded player. A newcomer who opens a friend's link is sent to the landing page and the token is lost.
- The admin funnel (`OnboardingFunnel`, `participant_funnel`, `config/analytics.yml`) names the `age`, `prize`, `made`, `coding_when` and `stops_answer` steps; cutting screens must update it.
- `PHASE_PAGE` maps saved phase 2 to `made`; players mid-onboarding at deploy need a resume rule.
- The Crescent import path has its own order and is out of scope.

## Decisions

(filled in as Armand answers)

### 2026-12-08, Armand
- Cut: "Have you coded a project before?", the reassurance screen, "When do you usually code?", "What usually stops you from finishing?", "Here's how Battletown helps".
- The sign-up screen keeps its full plan page (heading, plan sentence, rules line, stickers), and the hold-to-sign button becomes a plain "Sign up with Hack Club" button. "Just a button" meant the button, not the page.
- Copy stays as it is until the removals are done; Armand rewrites it after.
- Prizes that need more than 5 hours a day to reach by Dec 31 are not offered in the onboarding prize picker (they stay in the shop). The "pick another prize" list on the daily-goal step goes.
- Open: the guide pop-up's audience now that nobody answers "coded before" (default: players with no linked Hackatime project).
- The daily-goal slider tops out at 5 hours a day (was 3).
- The slider offers only paces that reach the prize by Dec 31; to code less, pick a cheaper prize. 5 hours a day is the cap everywhere (onboarding, Change goal, Settings); coding past the goal still counts.
- "When do you usually code?" stays, but each answer names a time: "In the morning, around 7am", "After school, around 4pm", "In the evening, around 7pm", "Late at night, around 9pm". The time becomes the daily reminder time, and the plan sentence says "in the evening" again.
- The team step ("Code with a friend?") is option rows like every other question: Start a team, I have a team link (opens a box for the link; sending it asks that team to let you in), Not now. Lead: "A team earns +5% on days you both code." Shown to Armand 2026-12-08, not yet approved.
- The last step ("You're in!") has no profile note any more; Settings still explains the profile (2026-12-08).
- "Start a team" makes the team and stays on the step to invite people: the team pop-up's picture and invite link with Copy, then Continue (2026-12-08).

### Dashboard tour, 2026-12-08, Armand
- Form: coach marks. A small bubble points at one part of the dashboard at a time, with Next and Skip; the dashboard stays visible.
- When: once, by itself, on the first dashboard visit after onboarding (after the guide pop-up when that shows). A "Tour" item in the gear menu replays it.
- Stops: the goal bar with commits and ships (code until a commit mark, commit, repeat until the daily goal, then commit and ship); the boss and the prize; the streak and team plate; today's quests. A stop whose part is not on the page is skipped.
