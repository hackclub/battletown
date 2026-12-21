# Loops: player sync through Airtable

Battletown never calls Loops. It keeps one row per player current in the **Users** table of Battletown's own Airtable base, and Hack Club's
[email-tools](https://github.com/hackclub/email-tools) (which polls the bases it is told to) turns every `Loops - …` column into a value, or for a timestamp
column an event, on the Loops contact with that email. This is how Stardance does it (`Airtable::UserSyncJob`, the `_users` table of its "Stardance - YSWS"
base), and the only route Hack Club allows: the handbook's [Loops - Airtable Integration](https://docs.hackclub.com/handbook/loops/loops-airtable-integration)
says "Direct use of the Loops API is strictly forbidden", and to sync data from Postgres into Airtable first.

Code: `Loops::UserSync` (`app/services/loops/user_sync.rb`), `rake loops:sync` (cron, every 5 minutes), feature flag `loops_sync`, config
`loops_users:` in `config/airtable.yml`. The upsert is `Airtable::Client#sync_contacts`, the one place the app upserts; `test/services/airtable/create_only_test.rb`
pins it to this table, these nine fields and Email as the key.

## What goes to Loops

The app writes these nine plain columns of the `Users` table (the sync's only fields; the config maps each to a field id). One more column, a formula, is **never written** by the app and is listed after the table:

| Airtable column (exact name) | Type | In Loops | What it holds |
| --- | --- | --- | --- |
| `Email` | Single line text (see below) | the contact | The player's email, lowercased. The key rows are matched on. |
| `first_name` | Single line text | (feeds the formula below) | The player's first name from Hack Club Auth (`users.first_name`, the `given_name` claim, kept at every sign-in). **Blank until they have signed in since names were stored**: the display name is never used in its place (it can be a handle). A blank cell leaves the name Loops already has. |
| `last_name` | Single line text | (feeds the formula below) | Their last name (`users.last_name`, the `family_name` claim). |
| `Loops - Override - battletownCurrentProject` | Single line text | a value, `{battletownCurrentProject}` in campaigns | The name of the player's active project; blank when they have none. `Override`, so a blank clears it instead of leaving the old name. |
| `Loops - battletownLastShippedAt` | Date, with time (UTC) | the event `battletownLastShippedAt` | When they last sent a ship in (`submitted_at` of their newest ship that is not a draft or withdrawn). |
| `Loops - battletownLastSignedInAt` | Date, with time (UTC) | the event `battletownLastSignedInAt` | Their last sign-in through Hack Club Auth (`users.last_signed_in_at`). |
| `Loops - battletownStartedCodingAt` | Date, with time (UTC) | the event `battletownStartedCodingAt` | The first time Hackatime time arrived on a project they linked (the first ledger row, so when we first saw it, not when they typed the code). **Blank for someone who has never coded on a connected project.** Staff-simulated, manual and unlinked time never count. |
| `Loops - Override - battletownUnshippedProject` | Single line text | a value, `{battletownUnshippedProject}` | The live (not archived) project they have coded the most on that is not on any ship yet; blank when nothing is waiting, so it clears once they ship. |
| `Loops - Override - battletownUnshippedHours` | Number, 1 decimal place | a value, `{battletownUnshippedHours}` | Those hours: exactly what pressing Ship would put on a ship (`Ships::Window`, the figure the ship page and the reminder DMs use; a staff member's simulated time is left out). Blank when nothing is waiting. |

**Never coded on a connected project** is a Loops segment: has *not* done the event `battletownStartedCodingAt` (the handbook's own use of events: "people who signed up but haven't created a project yet"). It is set once and never changes, so it is also a clean first-time milestone for the question below. It reaches Airtable within one run of the first Hackatime time arriving, and when they link or unlink a project.

**Coded and not shipped** is a Loops segment on `battletownUnshippedHours` being greater than 0 (and `battletownLastShippedAt` for how long ago they last shipped). These two are
values, not events, so unlike the timestamps they carry no "does a changed value fire again" question. They are refreshed when someone ships, links or unlinks a Hackatime project,
or signs in, and otherwise at the 24-hour refresh, so the hours can be up to a day behind what they have coded since. If working them out fails for a player, those two fields are left
out of that player's row (Loops keeps what it had) and the rest still goes.

**`Loops - Special - setFullName` is a formula, like Stardance's:** `TRIM(CONCATENATE({first_name}, " ", {last_name}))`. The app never writes it (Airtable refuses a write to a
computed column); `email-tools` reads it and, per its README, uses AI to split the full name into the contact's first and last name. It is made already, so it is not one of the nine.

**The Email column's type.** Airtable's upsert docs say the merge field "must be one of the following types: number, text, long text, single select,
multiple select, date": Email is not on the list. Stardance's `_users` table does upsert on an Email-typed column in production, so it evidently works, but make
it **single line text** here, which is safe under either reading. email-tools only needs a column called "Email" (any letter case).

**"Shipped in the last day" is a timestamp, not a yes/no.** The handbook and email-tools both ask for timestamps, and a boolean would go stale at the 24-hour
mark until the next sync. The handbook says a timestamp column "is synced to Loops as an event" (its example is `Loops - highSeasSignupAt` becoming the event
`highSeasSignupAt`), used to "email subsets of users", so "shipped in the last day" is a Loops segment on the event `battletownLastShippedAt` within the last 1 day.
These events also flow into Hack Club's Unified Analytics warehouse (`marts_unified.events`, about every 6 hours).

**Not documented, so test it on one contact before turning the flag on for everyone:** whether a timestamp that already synced and then changes to a newer value
fires a new event in Loops, or does nothing. The handbook's own examples are one-off milestones (`...SignupAt`, `...FirstShipAt`), and this column changes every
time they ship or sign in. A backfill also sends every existing player's timestamps at once, and events in the shared warehouse are not easy to take back.

Names follow the handbook's required rules: camelCase, prefixed with the program's name (`battletown`).

**Who is sent:** players with an email who have not switched email off (`email_opted_out_at`, the Settings switch that exists while the `email` flag is on, so
while that flag is off nobody has it set and it excludes nobody) and are not staff or test players (`User.analytics_included`: the stored flag and the live lists).
Someone who switches email off later simply stops being updated; their Loops contact is theirs to unsubscribe there. Nothing here deletes a row.

## Two more columns Stardance has, that the app does not write

Stardance's `_users` table also has these, made in Airtable and not written by code. You will probably want both, or nobody lands on a Loops list. The handbook
documents the list column (`Loops List - <Name>` set to a Loops list id); its consent rule is that anyone added to a program's list "must have signed up for that program"
and that CSV import must never be used, so only put the list id in the formula for real Battletown players (every row here is one):

| Column | Type | What it does |
| --- | --- | --- |
| `Loops - battletownSignUpAt` | **Created time** | Stamped by Airtable when the row is first made: the contact's sign-up time. email-tools' docs say to always have a `<program>SignUpAt` at minimum. |
| `Loops List - Battletown` | **Formula** returning a Loops mailing list id | Adds the contact to that list (it never re-subscribes someone who unsubscribed). `Loops List - Stardance` is exactly this. The id is a Loops list id such as `cm96o4ubl02b30i1n6l1jctbb`: make the list in Loops first. |

## Turning it on (the owner's steps)

The code does nothing until every id below is filled in, so these can be done in any order. Nothing in the app creates or changes Airtable columns.

1. **The columns are made** (2026-12-12): the nine above, and the setFullName formula, exist in the `Users` table of the base `appLrhe5U9KVflXZJ` (table `tbl6bqzTHBkHzcCIB`), as plain fields, and their ids
   are in `config/airtable.yml` under `loops_users.fields`, so the sync is configured. The table's sample columns (`Name`, `Notes`, `Assignee`, `Status`, `Attachments`) are
   untouched; the sync never uses them. The two optional columns above (`Loops - battletownSignUpAt`, `Loops List - Battletown`) are NOT made yet.
   - Making a `Loops - …` column is what makes email-tools create the matching value or event in Hack Club's Loops team, so those exist now. Nothing is in them until the sync runs.
2. (Done with step 1.)
3. **Tell email-tools to poll the base** (`appLrhe5U9KVflXZJ`). Neither the handbook nor the email-tools README says how a base is added (the README only lists "Select specific
   Airtable bases to sync"), so ask its maintainers. The base already carries `Loops - …` formula columns on the submissions table, so it may already be on the list.
4. **The token**: `AIRTABLE_TOKEN` must be able to write records to the base (`data.records:write`, plus `data.records:read`, which an upsert needs).
5. **Schedule it and turn the flag on.** The schedule now lives in `config/recurring.yml` and runs inside Puma (Solid Queue, `ScheduledTaskJob`) once `SOLID_QUEUE_IN_PUMA=1` is set on the
   web deployment; until then, and for any task not listed there, it is an Orchard cron job (production keeps the async adapter for every other job). The job `loops-sync` (`./bin/rails loops:sync`, every 5 minutes) is in the cron table and YAML of the deploy runbook in the agent wiki
   (`projects/battletown/runbooks/deploy.md`). `config/job_schedule.yml` only tells the staleness monitor to expect it once `loops_sync` is on. Create the job, then turn the flag
   on at `/admin/flipper`. With the flag on and no job, nothing runs; with the job and the flag off, it returns at once.
6. **Backfill happens by itself**: every player starts due (`users.loops_synced_at` is NULL), so a run sends 200 of them every 5 minutes, never-sent first.
   Everyone is sent again every 24 hours as a backstop (`refresh_hours`).

Check: a run prints `loops:sync sent=… duplicates=… failed=… requests=… halted=… not_configured=…`, and `halted` above 0 exits non-zero so the staleness monitor goes red.
`not_configured=1` means a field id (or the base or table id) is still blank; no token also counts as a halt. The log has counts only, never an email, name or project.

## How a row stays current

A change that matters sets `users.loops_synced_at` to NULL, which puts that player first in the next run: a sign-in (`User#record_sign_in!`, from
`ApplicationController#sign_in`), a ship sent in, withdrawn or otherwise changing status, a Hackatime project linked or unlinked, a new, renamed, named-from-Hackatime or deleted active project, a new name or
email from Hack Club Auth, or switching email off. Anything no hook saw (the one `update_columns` in `imported_ship.rb`) arrives at the 24-hour refresh.

A batch is *claimed* (stamped) and only then read, so a change before the claim is in what is read and a change after it nulls the stamp again: it is never lost.

A run stops at once on anything that says "stop" (no token, a refused token, a missing table, a changed field, a rate limit, Airtable down, a dead network) and gives the
claim back, so the next run sends the same players. A batch Airtable refuses for a value is retried one player at a time, and a player it still refuses is left for the
next 24-hour refresh (counted as `failed`) so one bad row never blocks the rest. Five refusals in a row mean the table is wrong (a column of the wrong type, say), not the
players: that stops the run too and turns it red.

## Things to know

- Names reach `users` only at sign-in (the claims come with the sign-in token), so existing players get theirs the next time they sign in, and until then their two name cells are blank.
- Two players with the same email become one row (the one who signed in last speaks for it): all of a due player's namesakes are claimed and read together.
- The 5 requests a second Airtable allows per base is shared with the approved-ships push, so the sync stays at 2 (`min_interval_seconds: 0.5`).
- email-tools' own limit toward Loops is 10 requests a second for the whole Hack Club team; a big first backfill is paced by the 200-players-per-run cap rather than by this app.
- `Loops - Special - setFullName` and `Loops - Override - …` are **not in the handbook**: they come from the email-tools README, and Stardance's and this base's live tables use them.
  The README says a null cell does not overwrite an existing Loops value and only `Override` copies it over, which is why the project column is the `Override` kind and the two
  timestamps are not. Stardance writes blanks into plain columns and its comments say they clear. Nothing documents it either way: check on the first real run.
- **Deleting a player** is not covered by Hack Club's docs either: the privacy notice describes deletion of data Hack Club holds, and nothing says a deletion reaches a
  program's Airtable or Loops copies. The app has no delete, so it stays a manual step in Airtable and Loops.
- **Data minimisation.** Hack Club's privacy notice commits to collecting only what is needed. Real first and last names are the most sensitive thing this adds; email-tools
  already gets them for the submissions table, but the handbook does not name names as a field to sync.
