# Feature flags, on Flipper (https://www.flippercloud.io/docs). Every new feature ships switched OFF and stays dark
# (no rows, no messages, no coins, nothing shown) until the owner turns it on at /admin/flipper (admins only).
#
#   Features.enabled?(:team)                # everyone
#   Features.enabled?(:team, current_user)  # when an actor makes sense (the `admins` group lets staff dogfood a flag)
#
# An unknown name raises ArgumentError, so a typo fails loudly instead of quietly staying off. No flipper_features
# row or gate means off. If the flag store cannot be read (database down, tables not migrated yet) a flag counts as
# off and the problem is logged: a flagged-off feature must never be the thing that takes a page down.
# See projects/battletown/specs/contract.md ("Feature flags").
module Features
  # The known flags, each with a short label. Add a new flag here, then gate its routes, pages, jobs and messages.
  KNOWN = {
    team: "Team bonus",
    quests: "Quests",
    returning: "Returning-user bonus",
    plinko: "Plinko",
    ship_screenshots: "Ship screenshots",
    merch_track: "Weekly merch track",
    # The earning-boosts card on the dashboard (streak track and button, free-merch and team rows, their pop-ups, the flame on the goal bar) and the coin
    # breakdown in the ship-approved message and email. Off: the dashboard and those messages are exactly as before (the streak multiplier chip, one total).
    earning_boosts: "Earning boosts on the dashboard",
    # The dashboard tour: coach marks that start once on a player's first dashboard visit after onboarding, and a "Tour" item in the gear menu that replays it.
    # Off: no tour markup, no menu item (the seen-endpoint only ever sets a timestamp).
    dashboard_tour: "Dashboard tour (coach marks)",
    # The redesigned dashboard (app/views/dashboard/v2): the day strip and prize cell on top, the project's progress bar with its marks, the ship pop-up and the
    # calendar panel. Off: the dashboard is exactly as before (DashboardController renders dashboard/show, and nothing v2 is queried or drawn).
    dashboard_v2: "New dashboard (redesign)",
    email: "Email notifications",
    nps: "NPS survey",
    # Orpheus, the in-app NPS prompt (needs `nps`). The survey is in-app only: there is no Slack message.
    nps_prompt: "NPS prompt in the app (Orpheus)",
    # The push of survey answers to Airtable (needs `nps`). Off: no outbox rows, no requests; waiting rows stay.
    nps_airtable: "NPS push to Airtable",
    # Staged survey timing (needs `nps_prompt` to show anything): Orpheus asks when a player reaches a stage (Nps::Asks) instead of 24 hours after onboarding
    # and every 3 days. Off: the clock is exactly as it was. Asks are opened in the background either way; only showing them is behind this flag.
    nps_stages: "NPS asks by stage (played, stuck, closing)",
    # The push of approved ships to the YSWS submission base in Airtable (Save Point's path into Unified), create only (UnifiedYsws::Push). Off: no outbox rows, no requests;
    # waiting rows stay. The staff page /admin/unified shows its state either way.
    unified_airtable: "Approved ships push to the Unified YSWS DB",
    # The sync of players to the Loops users table in Airtable (Loops::UserSync): email, name, current project, last ship and last sign-in, which Hack Club's
    # email-tools turns into Loops contact values and events. Off: no requests and no cron job; nothing is sent, and the staleness monitor does not expect the task.
    loops_sync: "Player sync to Loops (through Airtable)",
    # Choices (colour, size) on shop items. Off: players see none and orders ignore them; staff still set them up and read the pick list.
    shop_options: "Shop item options",
    eligibility_gate: "Eligibility gate",
    # Terra's milestone bonus (YswsImport::Milestone): 15 coins, once, when a person on Terra's own list (loaded at /admin/terra) reaches 10 approved hours here. Off: nothing is
    # paid, by the approval handler or the catch-up scan; the staff page still takes the list and shows the count.
    # The whole Terra path (YswsImport.live?("terra")): the /terra landing and its attribution, the /terra/* screens, matching a person to their Terra ships at sign-in, the
    # dashboard import card and every Terra line a player can read. Off: /terra goes to the normal landing, /terra/* is a 404, sign-in matches nobody to Terra and nobody is
    # sent to a Terra screen; nothing already imported is touched, and the staff pages (/admin/terra) work as ever. Crescent is never affected. Ships off.
    terra_path: "Terra path (landing, sign-in match, import screens, dashboard card)",
    terra_bonus: "Terra milestone bonus (15 coins at 10 hours)",
    # The analytics kill switch: ON means paused. It ships off, which is tracking running (config/analytics.yml); flip it at /admin/flipper
    # if anything looks like a privacy problem, and collection stops within 30 seconds.
    analytics_paused: "Analytics paused (kill switch)",
    # The live-stage kill switch: ON means paused. It ships off, which is live updates running (Bosses::Live pushes the boss stage to every open
    # dashboard); flip it at /admin/flipper and every dashboard goes back to asking every 30 seconds, within a few seconds.
    live_updates_paused: "Live stage updates paused (kill switch)",
    # The ship event (ShipEvent): the progress bar and prize cell on the dashboard, the claim page and the claim of its limited sticker. Off: nothing is
    # shown, nothing is claimable and the claim routes answer 404; no ship_events row is read for a player. The staff page /admin/ship_event works either way.
    ship_event: "Ship event (limited sticker for shipping hours)",
    # Where NEW uploaded images go (ship screenshots, boss and shop pictures, Slack pictures): off means Postgres, as always; on means the private R2 bucket
    # (ImageStore). Reads follow each row, so switching it never strands a picture. On with R2 not configured refuses uploads (see /admin/r2).
    r2_storage: "Store new images in R2 (Cloudflare) instead of Postgres",
    # The pre-ship warnings (Ships::Warnings::Live): a commit nudge and an AI badge on the dashboard, notes on the ship form about a thin README and a playable link that is only code,
    # and two BLOCKS: a repository holding only a zip locks Submit, and a project whose Hackatime time another program already counted replaces the form with a card (both are
    # also refused by the server at submit). Off: none of it is drawn, asked or enforced, and no GitHub call is made for it. Ships off.
    preship_warnings: "Pre-ship warnings (commits, AI, README, playable link, zip, double dipping)",
    # Only the dashboard's AI badge and its card, from the pre-ship warnings: it asks one detector (ai_share: Hackatime's AI figure, and the repository's commit messages and file
    # list through GitHub, in a background job, remembered) and never draws a note on the ship form or refuses a ship. `preship_warnings` includes it. Ships off.
    preship_ai_warning: "Dashboard AI warning only (badge and card)",
    # Fraudy, Hack Club's Fraud Squad: the review page's Hackatime check shows how unusual each Hackatime project's heartbeats look (Ships::FraudCheck), asked for when a
    # ship is submitted and again when a reviewer opens it. Needs FRAUDY_TOKEN as well. Off (or no token): no request, no cache entry, nothing on the page.
    fraud_check: "Fraudy check on the review page",
    # Another program's earlier claim on the same work moves the time a Hackatime name counts from (Ships::DoubleClaimFloor, HackatimeNameFloor). Off: no cutoff is
    # found, applied or read, and every window is what it was before.
    double_claim_floor: "Leave out time another program already counted",
    # Needs `double_claim_floor`. Time a project already shipped to another program is left out BEFORE it is shown (Ships::ShippedElsewhere): the dashboard, the ship form, the coins
    # and the hours a ship records all start from the trimmed figure, with no warning or note about double claims. Off: nothing is looked up ahead of a ship, and the cutoff after
    # submit (Ships::DoubleClaimFloor) works as before.
    trim_shipped_elsewhere: "Leave out time shipped elsewhere before it is shown"
  }.freeze
  NAMES = KNOWN.keys.freeze
  # Flags that start on for staff (the `admins` group) the first time they are registered, so staff see the feature without a trip to /admin/flipper.
  # Everyone else still gets it off. It happens once: after the flag exists, switching it off (or changing its gates) at /admin/flipper sticks.
  ON_FOR_ADMINS = %i[dashboard_v2].freeze

  class << self
    def enabled?(name, actor = nil)
      Flipper.enabled?(validate!(name), actor)
    rescue ActiveRecord::ActiveRecordError => error
      Rails.logger.error("Features: could not read flag #{name}: #{error.class}")
      false
    end

    # Reads several flags in one query for the rest of the request (Flipper's per-request memo), for a page that knows which ones it will ask
    # about: `Features.preload(:email, :returning)` then each `enabled?` costs nothing. Never fails the page: a read error leaves each flag to
    # be read (and to fail safe) on its own.
    def preload(*names)
      Flipper.preload(names.map { |name| validate!(name) })
      nil
    rescue ActiveRecord::ActiveRecordError => error
      Rails.logger.error("Features: could not preload flags: #{error.class}")
      nil
    end

    # The flag's symbol, or ArgumentError for a name that is not in KNOWN.
    def validate!(name)
      key = name.to_s.to_sym
      raise ArgumentError, "unknown feature #{name.inspect}; known: #{NAMES.join(', ')}" unless KNOWN.key?(key)

      key
    end

    # Makes every known flag appear in the Flipper UI (a feature with no gates is off) and, for the flags in ON_FOR_ADMINS, switches them on for
    # the `admins` group the first time they are added. Idempotent, and a no-op when the flag tables do not exist yet (db:prepare, schema load,
    # assets:precompile) or the database is unreachable.
    def register_known!
      return unless ActiveRecord::Base.connection.data_source_exists?("flipper_features")

      stored = Flipper.adapter.features
      NAMES.each do |name|
        fresh = stored.exclude?(name.to_s)
        Flipper.add(name)
        Flipper.enable_group(name, :admins) if fresh && ON_FOR_ADMINS.include?(name)
      end
    rescue ActiveRecord::ActiveRecordError => error
      Rails.logger.warn("Features: flags not registered: #{error.class}")
    end
  end
end
