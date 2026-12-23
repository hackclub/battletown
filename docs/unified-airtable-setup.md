# Setting up Battletown's YSWS submission base

Approved ships go to Unified the way Save Point's do. Battletown creates one row per approved ship in **its own** Airtable base. That base's automation copies each ticked row into the Unified YSWS Projects DB (`app3A5kJwYqxMLOgh`, table "Approved Projects").

Battletown's push code (`app/services/unified_ysws/push.rb`, flag `unified_airtable`) is ready. It does nothing until this base exists and its ids are in `config/airtable.yml` under `unified_submissions:`. While any id is blank, `/admin/unified` shows a banner and approved ships wait.

Battletown never creates, renames or deletes a field, table or automation. A person makes the base once, by hand, as described below.

The field list is a copy of Save Point's base, read (read only) on 2026-12-03: `YSWS - Save Point`, `appDr5w0pu1HalQbs`, table "YSWS Project Submission" `tblvPYnH7OouAeFkC`. Field names are exact, including capitals, spaces and the " - " dashes.

## 1. The base

- Name: **YSWS - Battletown**, in the same workspace as the other YSWS program bases.
- Easiest route: ask the Unified YSWS admins for the current YSWS program template, or duplicate Save Point's base **without records**. That copies every field, the formulas and the automation. Then:
  - the `Battletown Ship ID` column is optional and the live table does not have it (nothing may be added to it): see the key row in section 2;
  - delete Save Point's extra tables ("Users", "Projects", "Orders"). Battletown sends nothing to them.
- Otherwise, build it by hand from sections 2 and 3.

## 2. Table "YSWS Project Submission"

| # | Field name (exact) | Type and options | Battletown fills it? |
|---|---|---|---|
| 1 | `Code URL` (primary field) | URL | yes: the ship's repo link |
| 2 | `Playable URL` | URL | yes: the ship's demo link (a ship without one waits for a person) |
| 3 | `How did you hear about this?` | Long text | no (template field) |
| 4 | `What are we doing well?` | Long text | no (template field) |
| 5 | `How can we improve?` | Long text | no (template field) |
| 6 | `First Name` | Single line text | yes: Hack Club Auth, at push time |
| 7 | `Last Name` | Single line text | yes: Hack Club Auth, at push time |
| 8 | `Email` | Email | yes: Hack Club Auth primary email, at push time |
| 9 | `Screenshot` | Attachment | yes: a one-hour signed link to the ship's first screenshot in R2, which Airtable copies |
| 10 | `Description` | Long text, **rich text formatting on** | yes: the ship's description, Markdown escaped |
| 11 | `GitHub Username` | Single line text | **no**: Hack Club Auth has no GitHub username, and the repo owner may be someone else |
| 12 | `Address (Line 1)` | Single line text | yes: Hack Club Auth primary address |
| 13 | `Address (Line 2)` | Single line text | yes, when there is one |
| 14 | `City` | Single line text | yes |
| 15 | `State / Province` | Single line text | yes, when there is one |
| 16 | `Country` | Single line text | yes: two-letter code (`US`) |
| 17 | `ZIP / Postal Code` | Single line text | yes |
| 18 | `Birthday` | Date, format "Local" | yes: Hack Club Auth, at push time |
| 19 | `Optional - Override Hours Spent` | Number, 1 decimal place (as Save Point; the stored value keeps 2) | yes: the ship's approved hours |
| 20 | `Optional - Override Hours Spent Justification` | Long text. Field description: "This field overrides the Justification fields! If it's blank, the Justification fields will be combined and submitted as the justification in the Unified; if it has text, that text will be submitted as the justification, and the Justification fields will be ignored." | no: left blank on purpose, as Save Point does |
| 21 | `Automation - Unified Justification` | Formula, see below | (formula) |
| 22 | `Justification - Hackatime Project Name(s) + Date Range(s)` | Long text | yes: `space-farm 11/20/2026-11/24/2026, ...` |
| 23 | `Justification - Submitter Hackatime ID` | Single line text | yes, when the player linked Hackatime |
| 24 | `Justification - Lapse Links, comma-separated` | Long text | no |
| 25 | `Justification - Specific Technical Features` | Long text | yes, optional: the reviewer's "Specific technical features" box on approval (`justification_technical` in `config/airtable.yml`; leave the id blank and it is simply not sent) |
| 26 | `Justification - Deflation Justification` | Long text | yes, when fewer hours were approved than coded |
| 27 | `Justification - Alternate Tracking Method` | Long text | yes, optional, only when Lapse time was counted on the ship: how many hours of Lapse recordings counted as art, as coding, and not at all (`justification_alternate` in `config/airtable.yml`; leave the id blank and it is simply not sent) |
| 28 | `Justification - Additional Justification` | Long text | yes: who reviewed (their first name) and when, the hours approved, then commits for the ship, AI, art and Lapse figures and "No deflation was applied." when nothing was cut, as a second paragraph; the Battletown reference sentence is the last paragraph |
| 29 | `Optional - Override Duplicate Justification` | Long text | yes, when the code URL or playable link is already in Unified (an earlier record), an earlier Battletown ship of it was approved, or another program's record may include this ship's time (then the facts and the reviewer's typed reason) |
| 30 | `Optional - Override Age Justification` | Long text | no |
| 31 | `Automation - Submit to Unified YSWS` | Checkbox, icon "check", colour green (bright) | yes: **ticked** when the row is created, if the row is complete, because `tick_submit` is true in `config/airtable.yml` (the setting now, since 2026-12-14: the base's automation copies the row at once); unticked when `tick_submit` is false or the row is incomplete (a person then ticks it in Airtable) |
| 32 | `Automation - Error` | Long text | no (the automation writes it) |
| 33 | `Automation - First Submitted At` | Date and time, "Local", 12 hour | no (the automation writes it) |
| 34 | `Automation - Last Updated At` | Date and time, "Local", 12 hour | no (the automation writes it) |
| 35 | `Automation - YSWS Record ID` | Single line text | no (the automation writes it) |
| 36 | `Loops - Special - setFullName` | Formula: `CONCATENATE({First Name}, " ", {Last Name})` | (formula) |
| 37 | `Loops - birthday` | Formula: `{Birthday}` | (formula) |
| 38 | `Loops - Special - setFullAddress` | Formula: `CONCATENATE({Address (Line 1)}, ", ", {Address (Line 2)}, ", ", {City}, ", ", {State / Province}, ", ", {ZIP / Postal Code}, ", ", {Country})` | (formula) |
| 39 | `Automation - Status` | Formula: `IF({Automation - Submit to Unified YSWS}, "1.5–Processing", IF({Automation - Error}, "0–Error – See Notes", IF({Automation - First Submitted At}, "2–Submitted", "1–Pending Submission")))` | (formula) |
| 40 | `Battletown Ship ID` (optional) | Single line text | only if you add it and map `ship_id`: `ship-<id>`. This is Battletown's exact key: after an unclear failure, the push looks a row up by it before ever creating another. **Without the column** (the live table), the key is the last sentence of `Justification - Additional Justification`, `Battletown reference: ship-<id>-bt.`, and the push searches that field for `ship-<id>-bt` instead. |

`Automation - Unified Justification` formula (Save Point's, with field names in place of ids):

```
IF({Optional - Override Hours Spent Justification}, {Optional - Override Hours Spent Justification}, CONCATENATE("[HACKATIME]\nHackatime ID: ", {Justification - Submitter Hackatime ID}, "\nHackatime Projects: ", {Justification - Hackatime Project Name(s) + Date Range(s)}, IF({Justification - Lapse Links, comma-separated}, "\nLapse Links: " & {Justification - Lapse Links, comma-separated}, ""), "\n\n[SPECIFIC TECHNICAL FEATURES]\n", {Justification - Specific Technical Features}, IF({Justification - Deflation Justification}, "\n\n[DEFLATION JUSTIFICATION]\n " & {Justification - Deflation Justification}, ""), IF({Justification - Alternate Tracking Method}, "\n\n[ALTERNATE TRACKING METHOD]\n" & {Justification - Alternate Tracking Method}, ""), IF({Justification - Additional Justification}, "\n\n[ADDITIONAL JUSTIFICATION]\n" & {Justification - Additional Justification}, "")))
```

## 3. Table "YSWS Config"

Two fields, `Key` (primary, single line text) and `Value` (single line text), and one row:

| Key | Value |
|---|---|
| `YSWS Program (Airtable ID)` | `rech8dLRbNGPINPAE` (the "Battletown" record in Unified's YSWS Programs table, the one the NPS rows already link to) |

## 4. The automation (owned by the Unified YSWS admins)

Save Point's base has an automation that sends ticked rows to Unified. **I could not read it**: automations were off limits, and the repo does not show it. What the fields show about its behaviour:

- **Trigger:** a row whose `Automation - Submit to Unified YSWS` is ticked (`Automation - Status` shows "1.5–Processing").
- **Action:** creates the Approved Projects record in the Unified YSWS Projects DB:
  - linked to the program in "YSWS Config";
  - with the row's fields;
  - with `Automation - Unified Justification` as the justification.
- **On success:** unticks the box, fills `Automation - First Submitted At`, `Automation - Last Updated At` and `Automation - YSWS Record ID`.
- **On error:** writes `Automation - Error`.

Ask the Unified YSWS admins to add or enable this automation for "YSWS - Battletown" (it comes with their template). They decide what it checks. Save Point's notes say it refuses a row whose code URL or playable link is already in Unified unless `Optional - Override Duplicate Justification` has text, and Battletown fills that field.

## 5. The token

One token, `AIRTABLE_TOKEN` (already set on Orchard for the NPS push), needs:

- `data.records:read` and `data.records:write` on **YSWS - Battletown**: write creates rows, read is the exact lookup (by `Battletown Ship ID`, or by the reference sentence in Additional Justification) after an unclear failure;
- `data.records:read` and `data.records:write` on **Unified YSWS Projects DB** `app3A5kJwYqxMLOgh` (already there for NPS). The ship push and the approval check only **read** this base: one search per ship (code URL, playable link or the player's email) sent as a POST of the filter in the body to the table's `listRecords` path, which only reads, so the email never travels in a URL. The client refuses every other request with that config, and every write.

No `schema.bases:*` scope: nothing here reads or changes a schema.

## 6. Ids to paste into `config/airtable.yml` → `unified_submissions:`

- `base_id`: the `app...` of YSWS - Battletown;
- `table_id`: the `tbl...` of "YSWS Project Submission";
- `fields:` the `fld...` id of each field. A field's id is in its "Edit field" panel, or in the API docs for the base. The ids were read from the live base on 2026-12-14 and are filled in.

| config key | field |
|---|---|
| `ship_id` | Battletown Ship ID (optional; left blank on purpose, see section 2) |
| `code_url` | Code URL |
| `playable_url` | Playable URL |
| `first_name` | First Name |
| `last_name` | Last Name |
| `email` | Email |
| `screenshot` | Screenshot |
| `description` | Description |
| `github_username` | GitHub Username |
| `address_line_1` | Address (Line 1) |
| `address_line_2` | Address (Line 2) |
| `city` | City |
| `state` | State / Province |
| `country` | Country |
| `zip` | ZIP / Postal Code |
| `birthday` | Birthday |
| `hours` | Optional - Override Hours Spent |
| `justification_hackatime` | Justification - Hackatime Project Name(s) + Date Range(s) |
| `justification_hackatime_id` | Justification - Submitter Hackatime ID |
| `justification_deflation` | Justification - Deflation Justification |
| `justification_additional` | Justification - Additional Justification |
| `duplicate_justification` | Optional - Override Duplicate Justification |
| `justification_alternate` | Justification - Alternate Tracking Method (optional) |
| `justification_technical` | Justification - Specific Technical Features (optional) |
| `submit_to_unified` | Automation - Submit to Unified YSWS |

Every key must be listed; `ship_id`, `justification_alternate` and `justification_technical` may be blank. `tick_submit` (true now) decides whether a complete row is created ticked: true makes the automation copy it at once (an incomplete row is still never sent), false leaves every row unticked for a person to tick in Airtable. Fields Battletown never fills (GitHub Username) still need their id, so the config is complete. Ship the config change as a normal PR.

## 7. Before turning it on

1. Image storage in R2 is on (flag `r2_storage`), and old ship pictures are moved with `r2:backfill`. A ship whose first screenshot is still in Postgres cannot be linked to, and waits for a person.
2. Screenshot uploads are on (flag `ship_screenshots`). With both that flag and `unified_airtable` on:
   - the ship form says the first screenshot goes to Hack Club with an approved ship;
   - a ship cannot be submitted without a screenshot uploaded under that note;
   - a player can add one to a ship that is already waiting for review.

   Consent is bound to the notice the player actually saw. The notice's forms carry its version (`screenshot_consent_version` in `config/airtable.yml`), and a picture counts as consented only when that version comes back while the push is on. An old tab or a page restored from the browser's cache does not count. The owner's ship page marks the one picture that will be sent ("Goes to Hack Club if approved"); the others say "Not shared".

   Screenshots uploaded earlier, under "Only you and the Battletown review team can see these", are **never** sent. A ship with only those waits on `/admin/unified` as `screenshot_needs_consent`, and the review page tells reviewers so.
3. `bin/rails unified:backfill` (dry run) prints how many approved ships would be queued.
4. Turn on `unified_airtable` at `/admin/flipper`, add the cron line `bin/rails unified:push` every 5 minutes, and watch `/admin/unified`.
5. If you want earlier approvals too: `APPLY=1 bin/rails unified:backfill` (optionally `SINCE=YYYY-MM-DD`).

## Possible double claims (read only)

A record in the Unified YSWS DB from another program (not linked to Battletown's own program record) is a **possible double claim** for a ship when it is tied to the ship (the same code URL, the same playable link, or the same person, by email, whose "Override Hours Spent Justification" or "Description" names one of the ship's Hackatime projects as a whole word) and could include the ship's time (approved on or after the first day of the ship's window; with no approval date its created date; with neither, possible).

- Review: `Ships::ApprovalBlockers` adds the overridable blocker `double_claim` (naming each record, with a link to it) or, when the search could not run, `double_claim_unchecked`. The verdict (record ids, program names, dates, hours, which tie matched; never an email or text) is cached for 5 minutes per ship, 30 seconds when unchecked. The check made from the review path (the review page, the approve request) waits at most 3 seconds to connect and 6 to read (`review_open_timeout_seconds`, `review_read_timeout_seconds`); the push and the audit use 5 and 20. No token (a local or preview server) is a blocker only in production; every other reason it could not run blocks everywhere. The search reads at most 100 records (`lookup_max_records`) and does not page: when it fills that or Airtable sends an offset, Originality and the audit say "more than 100 records matched; only the first 100 were read". `Ships::Originality` shows the same result, and how many other records of the player were approved elsewhere since the window began.
- Push: with the reviewer's reason on the ship the duplicate justification states the facts and "Reviewer's reason for approving: ..." (no "not claimed again" sentence); without one the row is not sent and goes to a person as `possible_double_claim` on `/admin/unified`, where "Reason to send anyway" and "Send with this reason" keep the reason on the ship (`approval_overrides["double_claim"]`), write the same `ship_approval_overridden` audit row an approval does, and put the row back in the queue. A reason typed only for `double_claim_unchecked` does not count for this. A record approved before the window began keeps the automatic sentence.
- `bin/rails unified:audit_double_claims` runs the check read only for every submitted or approved ship and prints one line per ship (no email, no name).
