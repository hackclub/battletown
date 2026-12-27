require "test_helper"
require_relative "../support/fighters_helper"
require_relative "../support/profiles_helper"
require_relative "../support/unshipped_hours_helper"

# GET /boss/fighters: the live stage's JSON (boss_fighters_controller.js polls it).
class BossFightersEndpointTest < ActionDispatch::IntegrationTest
  include FightersHelper
  include ProfilesHelper
  include UnshippedHoursHelper

  # Throttle keys are Time.now.to_i / period: freeze time at the start of a window so the 13 requests share one.
  WINDOW_START = Time.utc(2030, 1, 1, 12, 0, 0)

  setup do
    @user = users(:onboarded)
    @today = Time.current.utc.to_date
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    @boss = make_boss(hp: 100, hp_per_hour_milli: 1_000) # 100 HP at x1: a shipped hour is 1%
  end

  teardown { reset_omniauth }

  def live(key, **args) = fighter(key, now: Time.current, **args)

  def json = JSON.parse(response.body)

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  test "signed out goes home, not onboarded goes to onboarding" do
    get boss_fighters_path
    assert_redirected_to root_path

    sign_in_as users(:new_user)
    get boss_fighters_path
    assert_redirected_to onboarding_path
  end

  test "only GET exists" do
    sign_in_as @user
    post boss_fighters_path
    assert_response :not_found
  end

  test "the shape: the boss, the health, the sentences, the counts and the circles' public bits" do
    ada = live("ada", seconds: 7200, name: "Ada")
    ship_damage(ada, 3600 * 10, on: Time.current)
    closed = live("closed", seconds: 1800)
    sign_in_as @user
    get boss_fighters_path

    assert_response :success
    assert_equal "application/json", response.media_type
    assert_includes response.headers["Cache-Control"], "private"
    assert_equal %w[arena_text art boss_id boss_name community_text crew damage_percent damage_text fighters health_percent health_text hp_left hp_per_hour hp_text hp_total own_key preview preview_text preview_tip shippers state sticker summary total], json.keys.sort
    assert_equal [ "in_progress", @boss.name, 90, "90/100", 2, 1 ], json.values_at("state", "boss_name", "health_percent", "health_text", "total", "shippers")
    assert_equal [ 100, 90, "1", "90 of 100 HP left", 10 ], json.values_at("hp_total", "hp_left", "hp_per_hour", "hp_text", "damage_percent")
    assert_match(/2 people coded in the last day\. 1 of them shipped\./, json["arena_text"])
    assert_match(/Boss at 90% health/, json["summary"])
    assert_equal "Ship a project to land your first hit.", json["damage_text"]

    named, other = json["fighters"]
    assert_equal %w[avatar_url detail hint initial key label motion name path size status title tone tier you].sort, named.keys.sort
    assert_equal [ "Ada", "Ada", "A", "ship", 4, "https://hackclub.enterprise.slack.com/team/#{ada.slack_id}", false ], named.values_at("name", "title", "initial", "tier", "size", "path", "you")
    assert_equal "Ada: coded about 2 h in the last day.", named["label"]
    handle = PublicProfile.handle_for(closed.public_slug)
    assert_equal [ handle, handle.first, "https://hackclub.enterprise.slack.com/team/#{closed.slack_id}", "idle", nil ], other.values_at("name", "initial", "path", "tier", "hint")
    assert_kind_of Integer, other["tone"]
  end

  test "each circle's own rhythm is in it, fixed by its key and the same on every poll" do
    10.times { |index| live("mover#{index}", seconds: 1800 + index) }
    sign_in_as @user
    get boss_fighters_path
    first = json["fighters"].to_h { |fighter| [ fighter["key"], fighter["motion"] ] }
    get boss_fighters_path
    again = json["fighters"].to_h { |fighter| [ fighter["key"], fighter["motion"] ] }

    assert_equal 10, first.size
    assert_equal first, again, "the same person keeps the same rhythm"
    first.each do |key, motion|
      assert_equal Bosses::FighterMotion.for_key(key).stringify_keys, motion
      assert_equal Bosses::FighterMotion::STEPS.keys.map(&:to_s), motion.keys
    end
    assert_equal 10, first.values.uniq.size, "nobody moves like anybody else"
  end

  test "no ids, emails, real names, Slack ids or exact minutes are in it" do
    ada = live("ada", seconds: 7260, name: "Ada")
    other = live("closed", seconds: 1860)
    sign_in_as @user
    get boss_fighters_path

    # `hp_per_hour` is a display string ("1"), which would look like the id of the first user created in a fresh database.
    body = response.body.sub(/"hp_per_hour":"[^"]*"/, "")
    [ "private.example.org", "Real Name", "ident!", ada.hca_uid, ada.email, "\"#{ada.id}\"", "\"#{other.id}\"" ].each do |secret|
      assert_not_includes body, secret
    end
    # Exact minutes as whole numbers only: a random key or address can contain "31" or "121" inside its letters and digits. Fields that are
    # not about anyone's minutes but can be any number are left out of the scan: the boss's id (a counter that reaches 31 in a fresh
    # database) and name (a date, and "2026-12-31" is one), the picture's size, and each circle's key, tone, size and motion (all
    # derived from the key). A fighter's own display name may be a random nickname such as "Brave Wren 31", so the names (and labels
    # that quote them) are left out too.
    names = json["fighters"].flat_map { |fighter| [ fighter["name"], fighter["title"] ] }.compact.uniq
    shown = json.except("boss_id", "boss_name", "art", "own_key")
    shown["fighters"] = shown["fighters"].map { |fighter| fighter.except("key", "name", "title", "tone", "size", "motion") }
    scanned = names.reduce(JSON.generate(shown)) { |text, name| text.gsub(name, "") }
    %w[7260 121 1860 31].each { |number| assert_no_match(/(?<![\w])#{number}(?![\w])/, scanned, "the number #{number} shows up") }
    assert_not_includes json["fighters"].flat_map(&:values).map(&:to_s), @user.id.to_s
  end

  test "your own circle is marked, and only in your own answer" do
    @user.update!(profile_name: "Me")
    code_ago(@user, 3600, now: Time.current)
    live("other", seconds: 1800)
    sign_in_as @user
    get boss_fighters_path

    mine = json["fighters"].find { |circle| circle["you"] }
    assert_equal "You", mine["title"]
    assert_equal 1, json["fighters"].count { |circle| circle["you"] }
  end

  test "a teammate who coded but was left out of the twelve is in the poll's `crew`, with what they coded, and nobody else's team is" do
    Flipper.enable(:team)
    mate = fighter("mate", seconds: 1920, name: "Mate", now: Time.current) # 32 minutes: less than all thirteen below
    team = Teams::Crew.create!(user: @user)
    Teams::Crew.join!(user: mate, token: team.invite_token)
    13.times { |index| live("busy#{index}", seconds: 3600 + (index * 600)) }

    sign_in_as @user
    get boss_fighters_path
    assert_equal 1, json["crew"].size
    mate_circle = json["crew"].first
    assert_equal "Mate: coded about 30 min in the last day.", mate_circle["label"]
    assert_equal "coded about 30 min in the last day", mate_circle["detail"]
    assert_not_includes json["fighters"].map { |circle| circle["key"] }, mate_circle["key"], "the twelve do not hold them"

    other = users(:new_user)
    other.update_columns(onboarded_at: Time.current, onboarding_step: 6)
    sign_in_as other
    get boss_fighters_path
    assert_equal [], json["crew"], "somebody with no team is told nothing about another team"
  end

  test "nobody is left out of the twelve: `crew` is empty and costs no query" do
    Flipper.enable(:team)
    mate = fighter("mate", seconds: nil)
    team = Teams::Crew.create!(user: @user)
    Teams::Crew.join!(user: mate, token: team.invite_token)
    3.times { |index| live("few#{index}", seconds: 3600) }
    sign_in_as @user
    get boss_fighters_path
    assert_equal [], json["crew"]
  end

  test "nobody coded: no circles, and the arena sentence says so (no separate visible text)" do
    sign_in_as @user
    get boss_fighters_path

    assert_equal [ [], 0, 0 ], json.values_at("fighters", "total", "shippers")
    assert_not json.key?("quiet_text")
    assert_match(/\ANobody has coded in the last day\. Be the first to hit it\./, json["arena_text"])
  end

  test "on an empty database it still answers, with state none" do
    @boss.destroy
    sign_in_as @user
    get boss_fighters_path

    assert_response :success
    assert_equal [ "none", nil, nil ], json.values_at("state", "boss_id", "hp_text")
  end

  test "after a defeat the very next poll serves the successor at full health, with the viewer's own key and sentence for it" do
    BossName.create!(name: "Next Wyrm")
    ship_damage(users(:new_user), 100 * HOUR)
    assert Bosses::CheckDefeat.call(@boss)
    sign_in_as @user
    get boss_fighters_path

    successor = Boss.live.first
    assert_equal [ successor.id, "Next Wyrm", "in_progress", 100, "#{successor.hp}/#{successor.hp}" ], json.values_at("boss_id", "boss_name", "state", "health_percent", "health_text")
    assert_equal Bosses::Fighters.key_for(@user.id, successor), json["own_key"]
    assert_equal "Ship a project to land your first hit.", json["damage_text"]
    assert_match %r{\A/assets/}, json["art"]["url"]
  end

  test "the damage sentence is your own HP: what you dealt, never anyone else's" do
    ship_damage(@user, 2 * HOUR, multiplier_milli: 10_000)
    ship_damage(users(:new_user), 3 * HOUR, multiplier_milli: 10_000)
    sign_in_as @user
    get boss_fighters_path

    assert_equal "You've dealt 20 HP.", json["damage_text"]
    assert_equal [ 50, 50, 50, "50 of 100 HP left", "50/100" ], json.values_at("damage_percent", "health_percent", "hp_left", "hp_text", "health_text")
    assert_not_includes response.body, "30 HP"
  end

  test "an unchanged answer is a bodyless 304 by ETag, a changed one is a new 200" do
    live("first", seconds: 1800, name: "Ada")
    sign_in_as @user
    get boss_fighters_path
    etag = response.headers["ETag"]
    assert_predicate etag, :present?

    get boss_fighters_path, headers: { "If-None-Match" => etag }
    assert_response :not_modified
    assert_empty response.body

    live("second", seconds: 1800)
    get boss_fighters_path, headers: { "If-None-Match" => etag }
    assert_response :success
    assert_not_equal etag, response.headers["ETag"]
    assert_equal 2, json["total"]
  end

  test "a hit on the boss changes the ETag: a different HP left is a new answer, not a 304" do
    sign_in_as @user
    get boss_fighters_path
    etag = response.headers["ETag"]
    ship_damage(users(:new_user), HOUR)

    get boss_fighters_path, headers: { "If-None-Match" => etag }
    assert_response :success
    assert_not_equal etag, response.headers["ETag"]
    assert_equal 99, json["hp_left"]
  end

  test "the lighter segment is in the poll: present for one player's hours, null without, and the old keys are untouched" do
    sign_in_as @user
    get boss_fighters_path
    assert json.key?("preview")
    assert_nil json["preview"]
    assert_nil json["preview_text"]
    assert_nil json["preview_tip"]
    plain = json.except("preview", "preview_text", "preview_tip")

    unshipped_project("solo", seconds: 6 * HOUR) # one player, 6 hours at 1 HP an hour on a 100 HP boss
    get boss_fighters_path
    assert_equal({ "percent" => 6, "hp" => 6, "would_defeat" => false }, json["preview"])
    assert_equal %w[hp percent would_defeat], json["preview"].keys.sort, "an aggregate only"
    assert_not_includes response.body, "pvsolo"
    assert_not_includes response.body, "Real Name solo"
    assert_match(/about 6 more HP, 6% of its health\./, json["preview_text"])
    assert_equal "6 HP coded, not shipped yet", json["preview_tip"]
    assert_equal plain, json.except("preview", "preview_text", "preview_tip", "summary").merge("summary" => plain["summary"]), "nothing else moved"
    assert_not_includes response.body, "private.example.org"
  end

  test "the segment is capped at what is left of the boss" do
    unshipped_projects(3, seconds: 12 * HOUR) # 36 hours: far more than the 10 HP left
    ship_damage(users(:new_user), 90 * HOUR)
    sign_in_as @user
    get boss_fighters_path

    assert_equal({ "percent" => 10, "hp" => 10, "would_defeat" => true }, json["preview"])
    assert_equal 100, json["damage_percent"] + json["preview"]["percent"]
  end

  test "a change in the segment alone is a new answer, not a 304" do
    unshipped_projects(3)
    sign_in_as @user
    get boss_fighters_path
    etag = response.headers["ETag"]
    get boss_fighters_path, headers: { "If-None-Match" => etag }
    assert_response :not_modified

    unshipped_project("fourth", seconds: 4 * HOUR) # the boss has taken no hit and nobody new is fighting: only the segment moved
    get boss_fighters_path, headers: { "If-None-Match" => etag }
    assert_response :success
    assert_not_equal etag, response.headers["ETag"]
    assert_equal 10, json["preview"]["percent"]
  end

  test "fifty polls cost one aggregate query between them" do
    unshipped_projects(3)
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    sign_in_as @user
    count = 0
    counter = ->(*, payload) { count += 1 if payload[:sql].include?("per_project") }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { 50.times { get boss_fighters_path } }
    assert_equal 1, count
  ensure
    Rails.cache = original
  end

  test "the answer is per person: another player has another ETag" do
    @user.update!(profile_name: "Me")
    code_ago(@user, 1800, now: Time.current)
    sign_in_as @user
    get boss_fighters_path
    mine = response.headers["ETag"]

    other = live("other", seconds: 1800, name: "Zed")
    sign_in_as other
    get boss_fighters_path
    assert_not_equal mine, response.headers["ETag"]
    assert_equal [ "You" ], json["fighters"].select { |circle| circle["you"] }.pluck("title")
    assert_equal [ "Me" ], json["fighters"].reject { |circle| circle["you"] }.pluck("title")
  end

  test "a bounded number of queries however many people coded" do
    sign_in_as @user
    get boss_fighters_path
    baseline = count_queries { get boss_fighters_path }

    20.times { |index| live("many#{index}", seconds: 1800 + index) }
    more = count_queries { get boss_fighters_path }
    assert_operator more, :<=, baseline, "baseline #{baseline}, with 20 people #{more}"
  end

  # --- the throttle: 12 a minute per signed-in person ---

  test "12 requests a minute per person, then 429 with a JSON body and Retry-After; another person has their own allowance" do
    other = live("throttle-other", seconds: nil)
    travel_to WINDOW_START do
      sign_in_as @user
      Rack::Attack.enabled = true
      Rack::Attack.cache.store.clear
      12.times do
        get boss_fighters_path
        assert_response :success
      end
      get boss_fighters_path, headers: { "Accept" => "application/json" }
      assert_response :too_many_requests
      assert_equal "rate_limited", json["error"]
      assert_predicate response.headers["Retry-After"], :present?

      sign_in_as other
      get boss_fighters_path
      assert_response :success
    end
  ensure
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = false
  end
end
