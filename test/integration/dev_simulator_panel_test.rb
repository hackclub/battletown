require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/dev_simulator_test_support"
require_relative "../support/fighters_helper"

# The dashboard's event simulator: the panel is in the page only in development (with a local database), and its JSON endpoints
# are development-only, login-only, CSRF-protected and aggregate-only. Development is faked by swapping Rails.env around each request.
class DevSimulatorPanelTest < ActionDispatch::IntegrationTest
  include DevSimulatorTestSupport
  include FightersHelper

  # Every memoized config read from config/game.yml, whose `development:` section differs from `test:` (ships.project_time_from,
  # for one). Whatever a request loads under the faked environment is put back as it was, so nothing leaks into later tests.
  CONFIGS = %w[Ships Hours Bosses Game Teams Quests Eligibility Orders Notifications MerchTrack Nps ShipImages ShopItems AdminUsers Plinko].freeze

  def in_env(name)
    original = Rails.env
    memos = CONFIGS.to_h { |prefix| [ "#{prefix}::Config".constantize, "#{prefix}::Config".constantize.instance_variable_get(:@current) ] }
    Rails.env = name
    yield
  ensure
    Rails.env = original
    memos&.each { |config, memo| config.instance_variable_set(:@current, memo) }
  end

  setup do
    local_database!
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @user = users(:onboarded)
    @user.update_columns(created_at: (utc_today - 30).in_time_zone("UTC"), signed_up_on: utc_today - 30)
    @boss = make_current_boss(hp: 1000) # 1000 HP at 10 HP an hour: 100 shipped hours
  end

  teardown do
    restore_database_host!
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def json = JSON.parse(response.body)

  def dev_post(path, params = {}, env: "development")
    in_env(env) { post path, params: params.to_json, headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" } }
  end

  # --- the panel ---

  test "closed, the pill is capped in width and its readout is cut with an ellipsis, so a 60-letter boss name cannot grow it over the page" do
    css = Rails.root.join("app/assets/stylesheets/event_simulator.css").read
    closed = css[/^\.event-simulator:not\(\[open\]\) \{([^}]*)\}/, 1].to_s
    assert_match(/max-width:\s*calc\(100vw - \d+(\.\d+)?rem\)/, closed, "never wider than the screen (it shares the dev strip with the page's other controls)")
    readout = css[/^\.event-simulator__readout \{([^}]*)\}/, 1].to_s
    assert_match(/min-width:\s*0/, readout)
    assert_match(/overflow:\s*hidden/, readout)
    # Only the NAME is cut; "· 96% left" after it never shrinks, so a long name cannot push the health out of the pill.
    name = css[/^\.event-simulator__boss \{([^}]*)\}/, 1].to_s
    assert_match(/text-overflow:\s*ellipsis/, name)
    assert_match(/overflow:\s*hidden/, name)
    assert_match(/min-width:\s*0/, name)
    assert_match(/flex:\s*none/, css[/^\.event-simulator__health \{([^}]*)\}/, 1].to_s, "the health text keeps its whole width")
    script = Rails.root.join("app/javascript/controllers/event_simulator_controller.js").read
    assert_match(/event-simulator__boss/, script, "the readout puts the name in its own span")
    assert_match(/event-simulator__health/, script)
    assert_match(/white-space:\s*nowrap/, css[/^\.event-simulator__toggle \{([^}]*)\}/, 1].to_s, "one line")
  end

  test "the panel is in the dashboard in development, closed, with its labels and no inline script" do
    sign_in_as @user
    in_env("development") { get dashboard_path }

    assert_response :success
    assert_select "details.event-simulator[data-controller='event-simulator']", 1
    assert_select "details.event-simulator[open]", 0
    assert_select "details.event-simulator summary", text: /event simulator/
    assert_select "details.event-simulator summary [data-event-simulator-target=readout]", 1
    assert_select "details.event-simulator", text: /Browser only/
    assert_select "details.event-simulator", text: /Writes to your dev database/
    assert_select "details.event-simulator label", text: "on remove, also undo the latest boss defeat"
    assert_select "details.event-simulator", text: /queue|this week/i, count: 0
    [ "apply preview", "restore live values", "create players", "everyone ships", "random 30% ship", "defeat this boss", "remove simulated players" ].each do |label|
      assert_select "details.event-simulator button", text: label
    end
    assert_select "details.event-simulator input[type=range][name=damage][min='0'][max='100']", 1
    assert_select "details.event-simulator input[name=count][min='1'][max='200']", 1
    assert_select "details.event-simulator input[name=hours_min][value='1'][max='100']", 1
    assert_select "details.event-simulator input[name=hours_max][value='8'][max='100']", 1
    assert_select "details.event-simulator input[name=seconds][value='4'][min='2'][max='120']", 1
    assert_select "details.event-simulator input[type=radio][name=hit_size]", 3
    assert_select "details.event-simulator input[type=radio][name=hit_size][value='1'][checked]", 1
    %w[1 5 20].each { |factor| assert_select "details.event-simulator input[type=radio][name=hit_size][value='#{factor}']", 1 }
    assert_select "details.event-simulator [data-event-simulator-target=countdown][aria-hidden=true]", 1
    assert_select "details.event-simulator script", 0
    assert_select "details.event-simulator [style]", 0
    assert_select "details.event-simulator[data-event-simulator-ship-url-value='/dev/simulator/ship']", 1
    # The ids the panel rewrites are on the page.
    assert_select "progress#stage-boss-health", 1
    assert_select ".stage__plate", 2
    assert_select "#stage-boss-summary", 1
  end

  test "the live header (message and numbers) comes first in the open panel, the preview last" do
    sign_in_as @user
    in_env("development") { get dashboard_path }

    assert_select ".event-simulator__body > :first-child.event-simulator__live" do
      assert_select "[role=status][aria-live=polite][data-event-simulator-target=message]", 1
      assert_select "dl.event-simulator__numbers dd[data-event-simulator-target=stat]", 8
      %w[boss damage health hp multiplier players coded shipped].each { |key| assert_select "dd[data-stat='#{key}']", 1 }
    end
    assert_select ".event-simulator__body > form:last-child[aria-labelledby=simulator-preview-title]", 1
  end

  test "the panel is not in the page in test or production, or against a database that is not local" do
    sign_in_as @user

    get dashboard_path
    assert_response :success
    assert_select "details.event-simulator", 0
    assert_no_match(/event simulator/, response.body)

    in_env("production") { get dashboard_path }
    assert_select "details.event-simulator", 0

    DevSimulator.define_singleton_method(:effective_host) { "db.example.com" }
    in_env("development") { get dashboard_path }
    assert_response :success
    assert_select "details.event-simulator", 0
  end

  # --- the endpoints ---

  test "every endpoint is a 404 outside development, signed in or not" do
    sign_in_as @user
    %w[test production].each do |env|
      in_env(env) { get "/dev/simulator/status" }
      assert_response :not_found, env
      %w[create_players ship defeat reset].each do |action|
        dev_post("/dev/simulator/#{action}", { count: 3, mode: "all" }, env: env)
        assert_response :not_found, "#{env} #{action}"
      end
    end
    assert_equal 0, DevSimulator.players.count
  end

  test "signed-out visitors are sent to sign in" do
    in_env("development") { get "/dev/simulator/status" }
    assert_redirected_to root_path
    dev_post("/dev/simulator/create_players", { count: 3 })
    assert_redirected_to root_path
    assert_equal 0, DevSimulator.players.count
  end

  test "status is aggregates only" do
    sign_in_as @user
    in_env("development") { get "/dev/simulator/status" }

    assert_response :success
    status = json["status"]
    assert_equal @boss.name, status.dig("boss", "name")
    assert_equal 0, status["players"]
    assert_equal [ 1000, 1000, 0 ], status["boss"].values_at("hp", "hp_left", "damage_hp")
    assert_equal "10 HP an hour", status.dig("boss", "multiplier")
    assert_equal "Full health", status.dig("boss", "health_text")
    assert_not_includes status.keys, "queued_bosses"
  end

  test "create players, ship, and the boss takes damage; each answer carries the numbers to redraw the page" do
    sign_in_as @user

    dev_post("/dev/simulator/create_players", { count: 6 })
    assert_response :success
    assert_match(/6 created/, json["message"])
    assert_equal 6, json.dig("status", "players")
    assert_equal 6, json.dig("status", "people_coded")
    assert_equal 0, json.dig("status", "people_shipped")
    assert_equal 6, json.dig("status", "last", "created")

    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 2, hours_max: 2 })
    assert_response :success
    assert_equal 6, json.dig("status", "last", "shipped")
    assert_equal 120, json.dig("status", "boss", "damage_hp"), "12 hours at 10 HP an hour"
    assert_equal 12 * HOUR * 10, Bosses::Damage.for(@boss)
    assert_equal 880, json.dig("status", "boss", "hp_left")
    assert_equal "88% left", json.dig("status", "boss", "health_text")
    assert_equal 88, json.dig("status", "boss", "health_percent")
    assert_equal 120, json.dig("status", "last", "hit_hp")
    assert_match(/6 of 6 shipped\. 120 HP hit the boss\./, json["message"])
    assert_equal 6, json.dig("status", "simulated_ships_on_boss")
    assert_equal [ 6, 6 ], json["status"].values_at("people_coded", "people_shipped"), "everybody who shipped coded in the last day"
    assert_not_includes response.body, "sim!"

    dev_post("/dev/simulator/ship", { mode: "percent", percent: 50, hours_min: 1, hours_max: 1 })
    assert_equal 3, json.dig("status", "last", "shipped")
  end

  test "the dashboard shows the damage the simulator dealt (the same numbers the panel redraws)" do
    sign_in_as @user
    dev_post("/dev/simulator/create_players", { count: 4 })
    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 5, hours_max: 5 })

    in_env("development") { get dashboard_path }

    assert_select "progress#stage-boss-health[value='80']", 1
    assert_select ".stage__fan:not(.stage__fan--you)", 4
    assert_select ".stage__fan:not(.stage__fan--you) .stage__fighter", 4
    assert_select ".stage__fan--hit-ship", 4, "they all shipped"
    assert_match(/Boss at 80% health/, css_select("#stage-boss-summary").text)
  end

  test "the stage sees what an action did at once, not after the 20 second cache" do
    sign_in_as @user
    swap_cache do
      in_env("development") { get dashboard_path }
      assert_select ".stage__fan:not(.stage__fan--you)", 0

      dev_post("/dev/simulator/create_players", { count: 3 })
      in_env("development") { get dashboard_path }
      assert_select ".stage__fan:not(.stage__fan--you)", 3
      get boss_fighters_path
      assert_equal 3, json["total"]
    end
  end

  test "the panel hands the circles to the stage: it sends boss:refresh after each action and draws none itself" do
    js = Rails.root.join("app/javascript/controllers/event_simulator_controller.js").read
    assert_match(/new CustomEvent\("boss:refresh"\)/, js)
    assert_no_match(/stage__crowd|stage__fan|createElement\("li"\)/, js)
    assert_no_match(/people_coded_today|MAX_FANS/, js)
  end

  test "the panel speaks HP and one boss after another: no queue, no hours-to-go, no defeated or escaped state left in its script" do
    js = Rails.root.join("app/javascript/controllers/event_simulator_controller.js").read
    assert_match(/hit_hp/, js)
    assert_match(/boss\.hp_left/, js)
    assert_no_match(/queued_bosses|next_boss|hit_seconds|damage_seconds|hours_to_go|togo|escaped|this week/, js)
  end

  test "a hit of up to 100 hours per ship is allowed, and the answer says how many HP hit the boss" do
    sign_in_as @user
    @boss.update_columns(hp: 100_000)
    dev_post("/dev/simulator/create_players", { count: 2 })

    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 100, hours_max: 100 })

    assert_response :success
    assert_equal 2000, json.dig("status", "boss", "damage_hp"), "200 hours at 10 HP an hour"
    assert_equal 2000, json.dig("status", "last", "hit_hp")
    assert_equal 200 * HOUR, json.dig("status", "last", "seconds"), "the hours the ships hold, before the multiplier"
    assert_match(/2 of 2 shipped\. 2000 HP hit the boss\./, json["message"])
  end

  test "defaults to hours 1 to 8 when the panel sends none" do
    sign_in_as @user
    dev_post("/dev/simulator/create_players", { count: 3 })

    dev_post("/dev/simulator/ship", { mode: "all" })

    assert_response :success
    assert_includes (3 * HOUR)..(24 * HOUR), json.dig("status", "last", "seconds")
  end

  test "actions that change nothing say so plainly" do
    sign_in_as @user

    dev_post("/dev/simulator/ship", { mode: "all" })
    assert_response :unprocessable_content
    assert_equal "No players yet: create some first.", json["error"]

    dev_post("/dev/simulator/reset", {})
    assert_response :success
    assert_match(/Nothing to remove/, json["message"])

    dev_post("/dev/simulator/create_players", { count: 2 })
    dev_post("/dev/simulator/create_players", { count: 2 })
    assert_match(/Nothing changed/, json["message"])
    assert_equal 0, json.dig("status", "last", "created")
  end

  test "a ship that brings the boss down says the next boss has appeared, tells the panel a boss fell, and the next ships hit the new one" do
    sign_in_as @user
    @boss.update_columns(hp: 40) # 4 hours at 10 HP an hour
    dev_post("/dev/simulator/create_players", { count: 3 })

    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 2, hours_max: 2 })

    assert_response :success
    assert_equal true, json.dig("status", "last", "fell")
    assert_match(/The boss is defeated and Boss 2 has appeared!/, json["message"])
    assert_equal [ "Boss 2", "in_progress", 96 ], json["status"]["boss"].values_at("name", "state", "health_percent")
    assert_equal [ 500, 480, 20 ], json["status"]["boss"].values_at("hp", "hp_left", "damage_hp"), "default 500 HP, and the third ship (no overflow, a new hit) is its first 20 HP"
    assert_predicate @boss.reload, :defeated?

    dev_post("/dev/simulator/ship", { mode: "count", count: 1, hours_min: 2, hours_max: 2 })
    assert_equal false, json.dig("status", "last", "fell")
    assert_equal 40, json.dig("status", "boss", "damage_hp"), "the next hit is on Boss 2 as well"
  end

  test "with no boss at all, a ship starts the chain and hits the first boss" do
    sign_in_as @user
    dev_post("/dev/simulator/create_players", { count: 1 })
    Boss.delete_all

    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 1, hours_max: 1 })

    assert_response :success
    assert_equal 1, Boss.count
    assert_equal [ 500, 10 ], json["status"]["boss"].values_at("hp", "damage_hp")
  end

  test "a ship nobody can make says the boss took no damage" do
    sign_in_as @user
    dev_post("/dev/simulator/create_players", { count: 1 })
    Project::MAX_PER_USER.times { dev_post("/dev/simulator/ship", { mode: "all", hours_min: 1, hours_max: 1 }) }

    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 1, hours_max: 1 })

    assert_response :success
    assert_match(/Nobody shipped \(skipped 1 no project\)\. The boss took no damage\./, json["message"])
    assert_equal 0, json.dig("status", "last", "shipped")
  end

  test "a boss that falls from simulated ships stays down, and remove takes the players away" do
    sign_in_as @user
    @boss.update_columns(hp: 100) # 10 hours
    dev_post("/dev/simulator/create_players", { count: 6 })
    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 2, hours_max: 2 })

    assert_not_nil @boss.reload.defeated_at
    assert_equal 2, Boss.count

    dev_post("/dev/simulator/reset", {})
    assert_response :success
    assert_match(/Removed 6 simulated players\./, json["message"])
    assert_equal 0, json.dig("status", "players")
    assert_equal 0, DevSimulator.players.count
    assert_not_nil @boss.reload.defeated_at, "a reset alone never undoes a defeat"
  end

  test "defeat this boss: one ship for the health that is left, the next boss appears at once, and the answer says so" do
    sign_in_as @user
    dev_post("/dev/simulator/defeat")
    assert_response :unprocessable_content
    assert_equal "No players yet: create some first.", json["error"]

    dev_post("/dev/simulator/create_players", { count: 2 })
    dev_post("/dev/simulator/defeat")
    assert_response :success
    assert_equal "#{@boss.name} defeated. Boss 2 has appeared at full health.", json["message"]
    assert_equal [ "Boss 2", "in_progress", 100 ], json["status"]["boss"].values_at("name", "state", "health_percent")
    assert_equal 1000, json.dig("status", "last", "hit_hp")
    assert_equal true, json.dig("status", "last", "fell")
    assert_predicate @boss.reload, :defeated?
    assert_equal @boss.ended_at, Boss.find_by!(number: 2).spawned_at
    assert_equal 0, Bosses::Damage.for(Boss.find_by!(number: 2))

    dev_post("/dev/simulator/defeat") # the new boss falls too and the next one is already there
    assert_response :success
    assert_match(/Boss 2 defeated\. Boss 3 has appeared at full health\./, json["message"])
    assert_equal 1, Boss.live.count
  end

  test "reset with clear_defeat undoes the latest defeat, and says so" do
    sign_in_as @user
    @boss.update_columns(hp: 100)
    dev_post("/dev/simulator/create_players", { count: 6 })
    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 2, hours_max: 2 })
    assert_match(/The boss is defeated and Boss 2 has appeared!/, json["message"])

    dev_post("/dev/simulator/reset", { clear_defeat: true })

    assert_response :success
    assert_match(/Removed 6 simulated players and undid the latest boss defeat\./, json["message"])
    assert_nil @boss.reload.defeated_at
    assert_nil @boss.ended_at
    assert_equal [ @boss.name, "in_progress", 1 ], [ json.dig("status", "boss", "name"), json.dig("status", "boss", "state"), Boss.count ]
    assert_equal 0, json.dig("status", "boss", "damage_hp")
  end

  test "reset with clear_defeat says why when it cannot undo, and still removes the players" do
    sign_in_as @user
    dev_post("/dev/simulator/create_players", { count: 1 })
    dev_post("/dev/simulator/defeat")
    ship_damage(users(:onboarded), HOUR, boss: Bosses::Current.live)

    dev_post("/dev/simulator/reset", { clear_defeat: true })

    assert_response :success
    assert_match(/Removed 1 simulated players\. Boss 2 already has ships/, json["message"])
    assert_not_nil @boss.reload.defeated_at
  end

  test "out-of-range numbers are refused with a clear message and write nothing" do
    sign_in_as @user

    dev_post("/dev/simulator/create_players", { count: 5000 })
    assert_response :unprocessable_content
    assert_match(/players must be a whole number from 1 to 200/, json["error"])

    dev_post("/dev/simulator/create_players", { count: 2 })
    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 1, hours_max: 101 })
    assert_response :unprocessable_content
    assert_match(/hours per ship \(max\) must be a number from 1 to 100/, json["error"])
    dev_post("/dev/simulator/ship", { mode: "all", hours_min: 0.5, hours_max: 2 })
    assert_response :unprocessable_content
    assert_match(/hours per ship/, json["error"])
    dev_post("/dev/simulator/ship", { mode: "nonsense" })
    assert_response :unprocessable_content
    assert_equal 0, Ship.count
  end

  test "a database that is not local is refused with a clear message" do
    sign_in_as @user
    DevSimulator.define_singleton_method(:effective_host) { "db.example.com" }

    dev_post("/dev/simulator/create_players", { count: 2 })

    assert_response :unprocessable_content
    assert_match(/only writes to a database on this machine/, json["error"])
    assert_equal 0, User.where("hca_uid LIKE 'sim!%'").count
  end

  test "the writes are CSRF-protected" do
    sign_in_as @user
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    begin
      dev_post("/dev/simulator/create_players", { count: 2 })
      assert_response :unprocessable_content
      assert_equal 0, DevSimulator.players.count
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
  end

  test "real users are never touched" do
    sign_in_as @user
    before = @user.reload.attributes

    dev_post("/dev/simulator/create_players", { count: 3 })
    dev_post("/dev/simulator/ship", { mode: "all" })
    dev_post("/dev/simulator/reset", {})

    assert_equal before, @user.reload.attributes
    assert_equal 0, Ship.where(user: @user).count
  end
end
