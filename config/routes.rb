Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check
  get "manifest" => "rails/pwa#manifest", as: :pwa_manifest # /manifest.json: name, icons and colours for "add to home screen"

  root "landing#show"

  get "dashboard", to: "dashboard#show"
  # "Your orders" is a pop-up on the dashboard (orders/_dialog), not a page: /dashboard?orders=1 opens it (modal_controller.js reads the parameter). Every
  # link to the list uses this, and every old address of the list page (/shop/orders, /orders) redirects here through OrdersController.
  direct(:your_orders) { { controller: "/dashboard", action: "show", orders: "1" } }
  # The landing page's two visitor events (a call-to-action press, a section scrolled into view), sent by its JavaScript.
  post "landing/events", to: "landing_events#create", as: :landing_events, format: false
  post "dashboard/guide", to: "dashboard#guide", as: :dashboard_guide
  # The commit pop-up's buttons (CommitsController): pick the repository to look in, check GitHub again, and (development only) add a fake commit. Each goes back to the dashboard with the pop-up open.
  post "dashboard/commit/check", to: "commits#check", as: :check_commits
  # The page's own once-a-minute check while a commit is due (commit-watch controller): asks GitHub again (at most once per player per 55 seconds) and says whether the commit step is still due.
  get "dashboard/commit/poll", to: "commits#poll", as: :poll_commits
  post "dashboard/commit/fake", to: "commits#fake", as: :fake_commit
  post "dashboard/commit/repo", to: "commits#repo", as: :commit_repo
  # A public repository GitHub leaves out of that list (an organisation's), pasted as a link or owner/name.
  post "dashboard/commit/repo_paste", to: "commits#repo_paste", as: :commit_repo_paste
  # The same pop-up for a player who does not use GitHub: say so, paste the project's git link, press "I've committed".
  post "dashboard/commit/opt_out", to: "commits#opt_out", as: :commit_opt_out
  post "dashboard/commit/link", to: "commits#link", as: :commit_link
  post "dashboard/commit/committed", to: "commits#committed", as: :committed_commit
  # The dashboard tour (coach marks, flag `dashboard_tour`) is over, finished or skipped: remembered on the player so it starts by itself only once.
  post "dashboard/tour", to: "dashboard#tour", as: :dashboard_tour
  # How long the dashboard took in the player's browser (dashboard_timing_controller.js): timings only, written as one log line.
  post "dashboard/timing", to: "dashboard_timings#create", as: :dashboard_timing, format: false
  # The live boss stage (signed in and onboarded): the fighters, the boss's health and the sentences, as JSON for boss_fighters_controller.js.
  get "boss/fighters", to: "boss_fighters#show", as: :boss_fighters, format: false
  post "signup_leads", to: "signup_leads#create", format: false
  get "onboarding", to: "onboardings#show", format: false
  # People coming from another Hack Club YSWS (YswsImport::PROGRAMS: Crescent, Terra) keep building here: /<program> is the announcement link and its
  # landing page; the rest is the choice they make after signing in (YswsImportsController, the program in the path). The routes of each program
  # are named after it (crescent_projects_path, terra_rules_path ...). Everything below /<program> sits above the /:ref catch-all (/terra is also
  # a referral slug, and this landing wins).
  YswsImport::PROGRAMS.each do |program|
    get program, to: "ysws_landings#show", as: program, defaults: { program: program }, format: false
    scope program, controller: "ysws_imports", as: program, defaults: { program: program }, format: false do
      get "projects", action: :projects
      get "pick", action: :pick
      post "ships/:id", action: :choose, as: :choose, constraints: { id: /\d{1,12}/ }
      post "new", action: :start_new, as: :new
      get "rules", action: :rules
      post "rules", action: :agree
      post "import", action: :import
      post "import/dismiss", action: :dismiss_import, as: :dismiss_import
      get "welcome", action: :welcome
      get "screenshots/:id", action: :screenshot, as: :screenshot, constraints: { id: /\d{1,12}/ }
    end
  end
  scope "onboarding/:step", constraints: { step: Regexp.union(OnboardingsController::STEPS + OnboardingsController::REMOVED_STEPS) }, format: false do
    get "", to: "onboardings#step", as: :onboarding_step
    patch "", to: "onboardings#update"
  end

  # Signed-in, onboarded users only; every lookup is scoped to the current user (others' ids are a 404).
  patch "projects/active", to: "active_projects#update", as: :active_projects # the "Active project" radio group on the projects page; before the :id routes so "active" is not read as an id
  resources :projects, except: %i[show update] do
    collection do
      get :link # linking with no project yet: the picker, and linking makes the project (named from the Hackatime project)
      patch :link, action: :save_link
    end
    member do
      patch :activate
      get :link # the short page: just the name and the Hackatime project
      patch :link, action: :save_link
    end
    resources :hackatime_links, only: %i[create destroy]
    # The edit page: one field (or the Hackatime list) read, changed and saved alone, inside its own Turbo Frame (ProjectFieldsController).
    resources :fields, controller: "project_fields", param: :field, only: %i[show edit update], constraints: { field: /name|hackatime|repo_url|demo_url|about/ }, format: false
    resources :ships, only: %i[new create]
    get :ship_checks, to: "ship_checks#show", format: false # the ship form's automatic checks (JSON)
    resources :link_suggestions, only: [] do
      member do
        patch :accept
        patch :decline
      end
    end
  end

  # The shop (signed in and onboarded). Orders are always looked up through current_user (others' ids are a 404).
  get "shop", to: "shop#index"
  patch "shop/goal", to: "shop#goal", as: :shop_goal, format: false
  get "shop/items/:key", to: "shop#show", as: :shop_item, constraints: { key: /[a-z0-9_]{1,60}/ }
  # A pop-up's "Redeem" with choices: keeps the picks in the session for the item page (ShopController#choose). PATCH, like Set as goal, because both buttons share one form.
  patch "shop/items/:key/choose", to: "shop#choose", as: :shop_item_choose, format: false, constraints: { key: /[a-z0-9_]{1,60}/ }
  # The address card of a checkout, loaded into a lazy turbo-frame (the frame's content only; no-store, behind sign-in; ShopAddressesController).
  get "shop/addresses", to: "shop_addresses#show", as: :shop_addresses, format: false
  patch "shop/ship_to", to: "ship_to#update", as: :shop_ship_to, format: false # the Armoury's "Ship to": which address the grid shows items for
  get "shop/sticker", to: "sticker_claims#new", as: :new_shop_sticker
  post "shop/sticker", to: "sticker_claims#create", as: :shop_sticker
  # The ship event's limited sticker: the same page and claim as the free sticker above. Not inside a flag constraint (that one asks about nobody, so it
  # would 404 staff who see the flag through the `admins` group): the controller answers 404 while `ship_event` is off for the person.
  get "shop/event_sticker", to: "event_sticker_claims#new", as: :new_shop_event_sticker
  post "shop/event_sticker", to: "event_sticker_claims#create", as: :shop_event_sticker
  # An item's picture. Public (the landing page shows it too), same-origin, cached privately and revalidated by ETag.
  get "shop/items/:key/image", to: "shop_item_images#show", as: :shop_item_image, format: false, constraints: { key: /[a-z0-9_]{1,60}/ }
  # A choice's own picture ("White"), the same way; players see it only while the choice is offered (ShopOptionImagesController).
  get "shop/items/:key/options/:group_key/:option_key/image", to: "shop_option_images#show", as: :shop_option_image, format: false,
                                                              constraints: { key: /[a-z0-9_]{1,60}/, group_key: /[a-z0-9_]{1,40}/, option_key: /[a-z0-9_]{1,40}/ }
  # A quest's picture (flag `quests`; signed in only).
  get "quests/:id/image", to: "quest_images#show", as: :quest_image, format: false, constraints: { id: /\d+/ }
  # "Set active" on the dashboard's quest rows (flag `quests`, checked by the controller): POST marks a quest active, DELETE takes the mark off.
  post "quests/:quest_id/active", to: "active_quests#create", as: :quest_active, format: false, constraints: { quest_id: /\d+/ }
  delete "quests/:quest_id/active", to: "active_quests#destroy", format: false, constraints: { quest_id: /\d+/ }
  # A boss's own picture (a staff upload). Public (the landing page and dashboard show the boss), same-origin, cached privately and revalidated by ETag.
  get "bosses/:id/art", to: "boss_arts#show", as: :boss_art, format: false, constraints: { id: /\d+/ }
  # GET /shop/orders is the "Your orders" pop-up's frame (a Turbo Frame request for "orders"); any other GET of it, and the old /orders addresses,
  # redirect to the pop-up on the dashboard (/orders/:id to that order's page). Through the controller, so sign-in and onboarding are checked first.
  get "orders(/*rest)", to: "orders#moved", as: nil, format: false
  scope "shop" do
    resources :orders, only: %i[index show create] do
      member do
        patch :cancel
        # The delivery address of a physical order: pick one of the Hack Club Auth addresses just loaded (GET), and save it (PATCH).
        get :address
        patch "address", action: :update_address, as: :update_address
        # The choices (colour, size) on an order that has not been sent: the form (GET) and the change (PATCH).
        get :options
        patch "options", action: :update_options, as: :update_options
      end
    end
  end

  # Ships (signed in and onboarded only): a user sees and changes only their own; others' ids are a 404. There is no list page:
  # each project's ship history is on the projects page, and /ships (old bookmarks) sends people there through the controller,
  # so the login and onboarding rules apply first. A 302, so a browser does not remember it if the page ever comes back;
  # unnamed, so no `ships_path` helper exists.
  get "ships", to: "ships#moved", as: nil, format: false
  resources :ships, only: %i[show edit update] do
    member { patch :withdraw }
  end
  # The ticks on the dashboard's list of what the reviewer asked for; each one saves as it is made.
  patch "ships/:ship_id/todos", to: "ship_todos#update", as: :ship_todos, format: false, constraints: { ship_id: /\d+/ }

  # Ship screenshots (flag `ship_screenshots`: the routes do not exist while it is off). The owner and staff only; others get a 404.
  constraints Features::Constraint.new(:ship_screenshots) do
    get "ships/:ship_id/images/:position", to: "ship_images#show", as: :ship_image, format: false,
                                           constraints: { ship_id: /\d+/, position: /[1-5]/ }
    # Adding a screenshot to one's own ship while it waits for review (only while the Unified YSWS push is on: its rows need one).
    post "ships/:ship_id/images", to: "ship_images#create", as: :ship_images, format: false, constraints: { ship_id: /\d+/ }
  end

  # The one Settings page (signed in and onboarded; only the current user's own choices): Notifications (#notifications) and Profile
  # (#profile). The old pages' addresses still work: GET /settings/notifications redirects here and GET /hackatime to the dashboard, where
  # Hackatime is connected (it has no Settings section); PATCH /settings/notifications, DELETE /hackatime and the /auth/hackatime/* OAuth
  # routes keep their own addresses.
  resource :settings, only: :show, controller: "settings", format: false
  patch "settings/profile", to: "settings#update_profile", as: :settings_profile, format: false
  namespace :settings do
    resource :notifications, only: %i[show update]
    resource :time_zone, only: :update
  end

  # Player profiles (signed in and onboarded). /players/:slug opens any player's page by its opaque address (anything
  # else is one plain 404); /profile is my own page.
  get "profile", to: "profiles#mine", as: :profile, format: false
  get "players/:slug", to: "profiles#show", as: :player, format: false, constraints: { slug: %r{[^/]{1,64}} }
  # The player's picture (the re-encoded Slack picture, SlackProfiles): signed in only, and one plain 404 for everything that is not a player with a picture.
  get "players/:slug/avatar", to: "player_avatars#show", as: :player_avatar, format: false, constraints: { slug: %r{[^/]{1,64}} }

  # The weekly merch track (flag `merch_track`): the routes exist only while it is on, otherwise a plain 404. A week is named by its Friday
  # (an ISO date), so a stale tab that posts an old numeric boss id gets a 404 and never claims a different week.
  constraints Features::Constraint.new(:merch_track) do
    get "merch", to: "merch#index", as: :merch
    post "merch/weeks/:starts_on/claim", to: "merch_claims#create", as: :merch_claim, constraints: { starts_on: /\d{4}-\d{2}-\d{2}/ }
  end

  # The feedback page (flag `nps`, and only that: it works while Orpheus, `nps_prompt`, is off). GET /feedback is the form, POST /feedback sends
  # it; a signed-in, onboarded person can write here any time, and the 1 to 10 question is on it only while a prompt is due for them
  # (FeedbackController, Nps::Feedback). The Slack DM survey and its /feedback/<token> page were removed 2026-12-02: an old link is still a
  # plain 404.
  constraints Features::Constraint.new(:nps) do
    get "feedback", to: "feedback#show", as: :feedback, format: false
    post "feedback", to: "feedback#create", format: false
  end

  # The in-app NPS prompt (flag `nps_prompt`: the routes do not exist while it is off; the controller needs `nps` too). Always the signed-in
  # person's own answer; staff and test players get a 404. Orpheus calls both with fetch (JSON), a plain form post works without JavaScript.
  constraints Features::Constraint.new(:nps_prompt) do
    post "nps", to: "nps_responses#create", as: :nps_responses, format: false
    post "nps/dismiss", to: "nps_responses#dismiss", as: :nps_dismiss, format: false
  end

  # Teams, the "team bonus" (flag `team`): the routes do not exist while it is off. Always the signed-in person's own crew;
  # /team/join/<token> is the team's general link (opening it asks to join) (a plain 404 for any token that does not work). Admin list at /admin/teams.
  constraints Features::Constraint.new(:team) do
    resource :team, only: %i[show] do
      delete :leave
    end
    get "team/join/:token", to: "team_joins#show", as: :team_join, constraints: { token: Team::TOKEN_FORMAT_PATH }
    post "team/join/:token", to: "team_joins#create", constraints: { token: Team::TOKEN_FORMAT_PATH }
    # A join request's address (GET sends a member to the team pop-up; PATCH is the pop-up's Accept and Decline).
    get "team/requests/:token", to: "team_requests#show", as: :team_request, constraints: { token: %r{[^/]+} }
    patch "team/requests/:token", to: "team_requests#update", constraints: { token: %r{[^/]+} }
    # The invite pop-up: new_crew_invite_path is the page (and the Turbo Frame "crew_invite" its pop-up loads); link gives the team's link (starting the team when there is none).
    resources :crew_invites, path: "team/invites", only: %i[new] do
      post :link, on: :collection
    end
    namespace :admin do
      resources :teams, only: %i[index destroy]
    end
  end

  # Plinko, the daily toy: the routes exist only while the `plinko` flag is on (a plain 404 otherwise; the controllers
  # check the flag too). Signed in and onboarded only. Drops are JSON and decided on the server (projects/battletown/specs/contract.md).
  constraints Features::Constraint.new(:plinko) do
    resource :plinko, only: :show, controller: "plinko" do
      patch :leaderboard
      post :nickname
    end
    post "plinko/drops", to: "plinko_drops#create", as: :plinko_drops
  end

  # Email notifications (flag `email`; the routes do not exist while it is off). The signed token is the credential: GET
  # shows a confirmation page and changes nothing, POST unsubscribes (the button, and the RFC 8058 one-click request
  # from mail providers, which carries no CSRF token: the one POST in the app besides /api/privacy that skips it).
  # Keep above the /:ref catch-all.
  constraints Features::Constraint.new(:email) do
    scope "email/unsubscribe/:token", constraints: { token: /[A-Za-z0-9_-]{1,300}/ } do
      get "", to: "email_unsubscribes#show", as: :email_unsubscribe, format: false
      post "", to: "email_unsubscribes#create", format: false
    end
  end

  # The links in an engine DM (Dms): /m/:token?b=<n> counts a click and redirects. The DmSend's random token is the credential. Keep above the /:ref catch-all.
  scope "m/:token", constraints: { token: /[A-Za-z0-9_-]{16,100}/ }, format: false do
    get "", to: "dm_links#show", as: :dm_link
  end

  # Battletown has no terms or privacy text of its own (Legal::URL is Hack Club's global page). The old addresses stay as
  # permanent redirects to that fixed address, so old links and old emails still work; nothing from the request is copied.
  get "privacy", to: redirect(Legal::URL, status: 301), format: false
  get "terms", to: redirect(Legal::URL, status: 301), format: false
  # The docs: /docs is the first page and /docs/<slug> the others (only known slugs match). coding_time_docs is the older name
  # for the coding-time page, which the landing FAQ and the sign-up pledge link to.
  get "docs", to: "pages#docs", as: :docs, format: false
  get "docs/coding-time", to: "pages#docs", defaults: { page: "coding-time" }, as: :coding_time_docs, format: false
  get "docs/:page", to: "pages#docs", as: :docs_section, constraints: { page: Regexp.union(DocsHelper::SLUGS - [ "start" ]) }, format: false

  get "auth/:provider/callback", to: "sessions#create", constraints: { provider: "hack_club" }
  # Hackatime account linking, additive to sign-in: the callback never signs anyone in (HackatimeConnectionsController).
  get "auth/hackatime/callback", to: "hackatime_connections#create"
  # GitHub account linking for the dashboard's commit marks (GithubConnectionsController). In development with no GitHub app the POST is answered by the fake.
  get "auth/github/callback", to: "github_connections#create"
  delete "auth/github/disconnect", to: "github_connections#destroy", as: :disconnect_github
  post "auth/github", to: "github_connections#fake" if Rails.configuration.x.github.dev_fake
  get "auth/failure", to: "sessions#failure"
  # Straight after Hack Club sign-in, when there is no working Hackatime link yet: posts itself on to Hackatime's OAuth.
  get "sign-in/hackatime", to: "sessions#hackatime_step", as: :sign_in_hackatime
  resource :hackatime, only: [ :show, :destroy ], controller: "hackatime_connections"
  delete "logout", to: "sessions#destroy"
  post "dev_login", to: "sessions#dev_login"
  get "dev_login", to: "sessions#dev_login", as: :dev_login_link # development only: a link that signs in, then goes to ?to=/local/path

  # Development-only tools (404 everywhere else, enforced in the controller).
  namespace :dev do
    resource :hours, only: %i[show create], controller: "hours"
    resource :coins, only: :create, controller: "coins"
    resource :styleguide, only: :show, controller: "styleguide"
    # The Tailwind + Basecoat theme preview (development only, its own layout; nothing else uses Basecoat yet).
    resource :basecoat, only: :show, controller: "basecoat"
    # The dashboard's event simulator panel: simulated players "sim!..." that ship, and the numbers back (JSON, development only).
    resource :simulator, only: [], controller: "simulator" do
      get :status, action: :numbers
      post :create_players
      post :ship
      post :defeat
      post :reset
    end
  end

  # The feature-flag console (Flipper UI): admins only, a plain 404 for everyone else. Keep it above the /:ref catch-all.
  constraints Features::AdminConstraint.new do
    mount Features::AuditedConsole.new(Flipper::UI.app(Flipper)) => "/admin/flipper", as: :flipper_ui
  end

  # Staff-only, read-only; a non-admin gets a 404. Keep above the /:ref catch-all (a referral slug can never be "admin").
  namespace :admin do
    root "dashboard#show"
    # The sections of the dashboard that load as lazy Turbo Frames (and open on their own without JavaScript).
    get "overview/:section", to: "dashboard#section", as: :overview, constraints: { section: /hours|people|pipeline|program/ }, format: false
    # The old metrics and funnel pages are sections of the dashboard now.
    # (Through the controller, so a visitor who is not staff still gets the same 404 as any other admin path.)
    get "metrics", to: "dashboard#metrics", as: :metrics, format: false
    get "funnel", to: "dashboard#funnel", as: :funnel, format: false
    # Analytics tables (visitor and participant funnels, per-day numbers, events, jobs, table sizes) and their CSV/JSON (.csv?report=daily).
    # Aggregates only; the POST only drops the cached numbers.
    resource :analytics, only: :show, controller: "analytics"
    post "analytics/refresh", to: "analytics#refresh", as: :analytics_refresh, format: false
    # The audit trail (read-only) and user management. Writes live under users/:user_id and are throttled (rack_attack.rb).
    get "audit", to: "audit#index", as: :audit
    # Aggregates for the external stats page (queues, daily active people, approved projects per day): JSON only.
    get "stats", to: "stats#show", as: :stats, defaults: { format: :json }, format: false
    # Image storage in R2: counts only, read-only (nothing to audit).
    get "r2", to: "r2#show", as: :r2, format: false
    # The push of approved ships to the Unified YSWS Projects DB: counts and ids, shown whatever its flag says. The two POSTs change Battletown's own
    # outbox only (never Airtable) and write the audit row first.
    get "unified", to: "unified#show", as: :unified, format: false
    # The ship event (a limited sticker for shipping hours): write it, see the counts, give the sticker by hand. Shown whatever the `ship_event` flag says.
    resource :ship_event, only: %i[show create update], controller: "ship_events", format: false do
      post :grants
    end
    post "unified/retry", to: "unified#retry_failed", as: :unified_retry, format: false
    post "unified/resolve", to: "unified#resolve", as: :unified_resolve, format: false
    post "unified/send_with_reason", to: "unified#send_with_reason", as: :unified_send_with_reason, format: false
    # Each program's matches (/admin/crescent, /admin/terra): find someone's ships by the email they used there and attach them to a Battletown
    # account by hand; the lookup's status.
    YswsImport::PROGRAMS.each do |program|
      resource :ysws_imports, only: %i[show create], controller: "ysws_imports", path: program, as: "#{program}_imports", defaults: { program: program } do
        post :sync, on: :collection
        # Terra only: staff paste the program's own list of who took part (YswsParticipant).
        post :participants, on: :collection if YswsImport::PARTICIPANT_PROGRAMS.include?(program)
      end
    end
    # Staff only: simulated time on your OWN account (StaffSimulation), never anyone else's, so no :id. Under /admin/users so that prefix's
    # write throttle covers it (rack_attack.rb); the users' own routes take digits only, so the literal segment never meets them.
    resource :simulated_time, path: "users/simulated-time", only: %i[show create destroy], controller: "simulated_times", format: false do
      post :fill
    end
    resources :users, only: %i[index show], constraints: { id: /\d{1,12}/ } do
      scope constraints: { user_id: /\d{1,12}/ } do
        resource :hours_adjustment, path: "hours", only: %i[new create], controller: "user_hours_adjustments" do
          post :confirm
        end
        resource :coin_adjustment, path: "coins", only: %i[new create], controller: "user_coin_adjustments" do
          post :confirm
        end
        resources :notes, only: :create, controller: "user_notes"
      end
    end
    constraints(Features::Constraint.new(:plinko)) { resource :plinko, only: :show, controller: "plinko" }
    # Email row counts per week (flag `email`: the route does not exist while it is off).
    constraints Features::Constraint.new(:email) do
      resource :email, only: :show, controller: "email_notifications"
    end
    # The boss chain: the chain page and its history, and "Start the chain" (POST, only when no boss is live). A boss row is frozen once it has
    # spawned, so there is no edit and no delete. Everything below stays under /admin/bosses so the one Rack::Attack rule for that prefix
    # (its size cap and write throttle) covers it; the literal paths come before any :id and every id is digits only.
    resources :bosses, only: %i[index create], format: false
    # The picture library: several files in one upload, a thumbnail for staff, a description and an on/off switch for each, delete while unused.
    resources :boss_images, path: "bosses/images", only: %i[index show create update destroy], format: false, constraints: { id: /\d+/ }
    # The list of silly names: one text box, one name a line, saved all at once. DELETE is the separate, confirmed "Remove all names".
    resource :boss_names, path: "bosses/names", only: %i[show update destroy], format: false
    # What the next boss gets: its health and its base rate.
    resource :boss_settings, path: "bosses/settings", only: :update, format: false
    constraints Features::Constraint.new(:nps) do
      get "nps", to: "nps#index", as: :nps
      post "nps/:id/reveal", to: "nps#reveal", as: :nps_reveal, constraints: { id: /\d+/ }
      # The Airtable push's outbox (Battletown's own table, never Airtable): put refused answers back in the queue, settle one that may or
      # may not have landed. Both write the audit row first.
      post "nps/airtable_retry", to: "nps#airtable_retry", as: :nps_airtable_retry
      post "nps/airtable_resolve", to: "nps#airtable_resolve", as: :nps_airtable_resolve
    end
    # Quest authoring is NOT behind the `quests` flag: staff write the daily quests before they go live to players, so these routes exist
    # whether the flag is on or off. They sit in the admin namespace behind Admin::BaseController's staff check (a 404 for everyone else) and
    # change nothing a player sees; every player-facing quest path (dashboard block, ship picker, active quests, images) stays gated.
    # The schedule (index) shows each upcoming day with its quests; a quest is written one at a time (new/create) or a week at once (bulk), and can be
    # changed or deleted until its day has gone live (the model refuses it afterwards).
    resources :quests, only: %i[index new create edit update destroy] do
      collection do
        get :bulk, action: :new_bulk
        post :bulk, action: :create_bulk
      end
    end
    # Orders: the queue, one order's page and its writes (each an Orders::* service). The CSV export is a POST (CSRF, audited).
    resources :orders, only: %i[index show] do
      collection do
        post :export
        post :send_to_theseus # send every waiting letter-mail order (the free sticker) to Theseus's batch queue and mark each fulfilled
        get :pick_list # counts per combination of choices for one item: a packing aid, no names
      end
      member do
        patch :options # change the choices on an unsent order (settles the price difference through the coin ledger)
        patch :hold
        patch :release
        patch :ship
        patch :fulfil
        patch :cancel
        patch :refund
        patch :tracking
        patch :paid # what Hack Club actually paid for it (staff only)
        post :note
        # Opens the full shipping address for this one response, after writing it to the audit trail. A POST, never a GET.
        post "address/reveal", action: :reveal_address, as: :reveal_address
      end
    end
    # The review queue. next, skip and claim move the soft review lock only (Ships::Claim); approve and reject are the decisions.
    resources :ships, only: %i[index show] do
      collection do
        post "next", action: :review_next, as: :next
      end
      member do
        patch :approve
        patch :reviewer_ai
        patch :reviewer_figures
        patch :lift_cutoff
        patch :reviewer_lapse_split
        post :lapse_afk
        patch :reject
        patch :request_changes
        patch :reopen
        patch :draft
        patch :snapshot
        get :activity
        get :readme
        get :fraud
        post :fraud, action: :recheck_fraud, as: :recheck_fraud
        post :skip
        post :claim
        post :presence
        post :release
      end
    end
    # Staff project review: a queue, one project with its history, and four writes (all POST). No flag: it changes nothing for teens.
    resources :projects, only: %i[index show], constraints: { id: /\d+/ } do
      member do
        post :ok
        post :flag
        post :clear
        post :note
      end
    end
    # The shop catalogue (Prize / ShopItem): list, add, edit, archive and restore, reorder. Items are found by their key and
    # never deleted. Orange admin pages like the rest of /admin.
    get "shop", to: "shop_items#index", as: :shop_items, format: false
    post "shop", to: "shop_items#create", format: false
    get "shop/new", to: "shop_items#new", as: :new_shop_item, format: false
    scope "shop/:key", constraints: { key: /[a-z0-9_]{1,60}/ }, format: false do
      get "edit", to: "shop_items#edit", as: :edit_shop_item
      patch "", to: "shop_items#update", as: :shop_item
      patch "archive", to: "shop_items#archive", as: :archive_shop_item
      patch "restore", to: "shop_items#restore", as: :restore_shop_item
      patch "move", to: "shop_items#move", as: :move_shop_item
      # What it costs Hack Club (staff only): the costs per region, the countries it ships to and the tier; and "use the suggested price".
      patch "costs", to: "shop_item_costs#update", as: :shop_item_costs
      patch "price", to: "shop_item_costs#apply_price", as: :apply_shop_item_price
      # Colour, size and the like for this item (plans/shop-options.md, section 7). Every segment is lowercase letters, digits and underscores,
      # so the one Rack::Attack rule for /admin/shop (its write throttle) covers every path here. Archive and restore, never delete, once an order used one.
      get "options", to: "shop_option_groups#index", as: :shop_item_options
      scope "options/groups" do
        post "", to: "shop_option_groups#create", as: :shop_option_groups
        scope ":group_key", constraints: { group_key: /[a-z0-9_]{1,40}/ } do
          patch "", to: "shop_option_groups#update", as: :shop_option_group
          delete "", to: "shop_option_groups#destroy", as: :delete_shop_option_group
          patch "archive", to: "shop_option_groups#archive", as: :archive_shop_option_group
          patch "restore", to: "shop_option_groups#restore", as: :restore_shop_option_group
          post "options", to: "shop_options#create", as: :shop_options
          scope "options/:option_key", constraints: { option_key: /[a-z0-9_]{1,40}/ } do
            patch "", to: "shop_options#update", as: :shop_option
            delete "", to: "shop_options#destroy", as: :delete_shop_option
            patch "archive", to: "shop_options#archive", as: :archive_shop_option
            patch "restore", to: "shop_options#restore", as: :restore_shop_option
            patch "move", to: "shop_options#move", as: :move_shop_option
          end
        end
      end
    end
    # Short links (/<slug> redirects with utm_* tags): list, add, edit. Never deleted: switch one off instead (it then 404s).
    resources :short_links, only: %i[index new create edit update], format: false, constraints: { id: /\d+/ }
    # Engine DMs (Dms): the messages, their variants and A/B test, the preview and "send test to me". Never deleted: switch one off.
    resources :messages, only: %i[index new create edit update], format: false, constraints: { id: /\d+/ } do
      collection do
        post :preview
        get :players
      end
      member do
        patch :toggle
        post :start_test
        patch :pick_winner
        patch :clear_winner
        post :send_test
      end
    end
    # Personal tokens for the admin MCP server: make one (shown once), see yours, revoke one.
    resources :tokens, only: %i[index create destroy], format: false, constraints: { id: /\d+/ }
    # The admin MCP server (AdminMcp): Streamable HTTP, stateless, so POST only. A bearer token from /admin/tokens, not the session.
    post "mcp", to: "mcp#create", as: :mcp, format: false
    match "mcp", to: "mcp#unsupported", via: %i[get delete], format: false
    # The weekly merch track queue (flag `merch_track`).
    constraints Features::Constraint.new(:merch_track) do
      get "merch", to: "merch_claims#index", as: :merch_claims
      patch "merch/:id/fulfill", to: "merch_claims#fulfill", as: :fulfill_merch_claim, constraints: { id: /\d+/ }
      patch "merch/:id/cancel", to: "merch_claims#cancel", as: :cancel_merch_claim, constraints: { id: /\d+/ }
      patch "merch/:id/resolve_week", to: "merch_claims#resolve_week", as: :resolve_week_merch_claim, constraints: { id: /\d+/ }
    end
    constraints Features::Constraint.new(:ship_screenshots) do
      post "ships/:ship_id/images", to: "ship_images#create", as: :ship_images, format: false, constraints: { ship_id: /\d+/ }
      patch "ships/:ship_id/images/order", to: "ship_images#reorder", as: :ship_images_order, format: false, constraints: { ship_id: /\d+/ }
      delete "ships/:ship_id/images/:position", to: "ship_images#destroy", as: :ship_image, format: false,
                                                constraints: { ship_id: /\d+/, position: /[1-5]/ }
    end
  end

  # Slack's Interactivity request URL (config/slack/manifest.yml): a button press in a message the bot sent. Signed by Slack, no session. Keep above the /:ref catch-all.
  post "slack/interactions", to: "slack_interactions#create", as: :slack_interactions, format: false

  # Hack Club's data-deletion service (projects/battletown/specs/privacy-api.md): bearer-token authenticated, JSON only. The catch-all
  # answers other verbs and paths under /api/privacy with JSON. Keep above the /:ref catch-all.
  post "api/privacy/delete", to: "api/privacy#delete", format: false
  post "api/privacy/export", to: "api/privacy#export", format: false
  match "api/privacy/*path", to: "api/privacy#fallback", via: :all, format: false

  # Staff-made short links (/admin/short_links): /<slug> redirects to a page with utm_* tags. Only an existing, active link matches, so
  # every other path falls through to the referral route below and then the normal 404. Short link slugs can never equal a route's first
  # segment or a referral slug (ShortLink validates that), so this never shadows anything above.
  get ":slug", to: "short_links#show", as: :short_link, format: false,
               constraints: ->(request) { request.path_parameters[:slug].to_s.match?(ShortLink::SLUG_FORMAT) && ShortLink.active_scope.exists?(slug: request.path_parameters[:slug]) }

  # Must stay last: /<slug> records a known referral source (e.g. /haven), anything else is a 404.
  get ":ref", to: "referrals#show", as: :referral, constraints: { ref: /[a-z0-9_-]{1,32}/ }
end
