require "test_helper"
require_relative "../../support/fighters_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/unshipped_hours_helper"

class Bosses::LiveTest < ActiveSupport::TestCase
  include FightersHelper
  include ShipsTestSupport
  include UnshippedHoursHelper
  include ActiveJob::TestHelper

  # Fields that must never be in what goes to every open dashboard.
  PRIVATE = %w[email hca_uid slack_id display_name real_name user_id damage_text seconds minutes].freeze
  # The whole of a push, pinned: a stray key (above all a name or a per-person number) fails the test that uses it.
  PUSH_KEYS = %w[state boss_id boss_name art health_percent damage_percent health_text hp_total hp_left hp_per_hour hp_text summary community_text total shippers fighters preview preview_text preview_tip at].freeze

  setup do
    @today = Time.current.utc.to_date
    @boss = make_boss(hp: 2, hp_per_hour_milli: 1_000) # two shipped hours at x1 bring it down
    @stream = Bosses::Live.stream_for(@boss)
    @pubsub = ActionCable.server.pubsub
    @pubsub.clear
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @user = users(:onboarded)
  end

  teardown do
    Rails.cache = @original_cache
    @pubsub.clear
  end

  def sent = @pubsub.broadcasts(@stream).map { |raw| JSON.parse(raw) }

  def recent_fighter(key, name: nil)
    person = fighter(key, seconds: 1800, ago: 1.hour, now: Time.current, name: name)
    Rails.cache.clear
    @pubsub.clear
    clear_enqueued_jobs
    person
  end

  # ---- the payload ----

  test "the payload has what the stage shows everybody and nothing about a viewer or a private person" do
    named = recent_fighter("pub", name: "Sky")
    plain = recent_fighter("anon")
    Bosses::Live.publish(@boss)

    payload = sent.fetch(0)
    assert_equal %w[arena_text damage_text].sort & payload.keys, []
    assert_equal @boss.id, payload["boss_id"]
    assert_equal 100, payload["health_percent"]
    assert_equal "in_progress", payload["state"]
    assert_equal PUSH_KEYS.sort, payload.keys.sort, "a stray key, a name or a per-person number, fails here"
    assert_equal [ 2, 2, "1", "2 of 2 HP left", "2/2" ], payload.values_at("hp_total", "hp_left", "hp_per_hour", "hp_text", "health_text")
    assert_equal 2, payload["fighters"].size
    assert payload["at"].is_a?(Integer)
    assert_not payload["fighters"].any? { |fighter| fighter["you"] }, "nobody is marked `you` in a push"

    text = payload.to_json
    PRIVATE.each { |word| assert_no_match(/"#{word}"/, text) }
    [ named.email, named.hca_uid, named.display_name ].each { |value| assert_not_includes text, value }
    assert_not_includes text, "private.example.org"
    handle = PublicProfile.handle_for(plain.public_slug)
    assert_equal [ handle, "Sky" ].sort, payload["fighters"].map { |fighter| fighter["name"] }.sort, "everybody is named: a chosen name or a generated handle"
    assert_equal [ "https://hackclub.enterprise.slack.com/team/#{plain.slack_id}", "https://hackclub.enterprise.slack.com/team/#{named.slack_id}" ].sort, payload["fighters"].map { |fighter| fighter["path"] }.sort
  end

  test "the push's plate text is the HP left over the total, from full to down" do
    @boss.update!(hp: 500, hp_per_hour_milli: 10_000)
    Bosses::Live.publish(@boss)
    assert_equal [ "500/500", 100 ], sent.last.values_at("health_text", "health_percent")

    ship_damage(@user, 3 * HOUR, boss: @boss, multiplier_milli: 10_000) # 30 HP
    @pubsub.clear
    Rails.cache.clear
    Bosses::Live.publish(@boss)
    assert_equal [ "470/500", 94, 470 ], sent.last.values_at("health_text", "health_percent", "hp_left")

    ship_damage(@user, 50 * HOUR, boss: @boss, multiplier_milli: 10_000) # 500 more: well past the health, its defeat not recorded yet
    @pubsub.clear
    Rails.cache.clear
    Bosses::Live.publish(@boss)
    assert_equal "0/500", sent.last["health_text"]
  end

  test "a push is the same people and health the poll serves, apart from the viewer" do
    recent_fighter("one", name: "Ada")
    live = Bosses::Presenter.new(user: nil).public_payload
    poll = Bosses::Presenter.new(user: @user).live_payload
    assert_equal poll[:fighters].map { |fighter| fighter.except(:you, :title, :label, :hint) },
                 live[:fighters].map { |fighter| fighter.except(:you, :title, :label, :hint) }
    shared = %i[state boss_id boss_name art health_percent damage_percent health_text hp_total hp_left hp_per_hour hp_text summary community_text total shippers preview preview_text preview_tip]
    assert_equal poll.slice(*shared), live.slice(*shared)
  end

  test "the push carries the lighter segment, the same as the poll, and null when there is none" do
    Bosses::Live.publish(@boss)
    assert_nil sent.last["preview"], "nothing is unshipped"
    assert sent.last.key?("preview") && sent.last.key?("preview_text") && sent.last.key?("preview_tip")

    @pubsub.clear
    Rails.cache.clear
    @boss.update!(hp: 20)
    unshipped_projects(3, seconds: HOUR) # three hours at 1 HP an hour on a 20 HP boss: 3 HP, 15%
    Rails.cache.clear
    @pubsub.clear
    Bosses::Live.publish(@boss)
    push = sent.last
    assert_equal({ "percent" => 15, "hp" => 3, "would_defeat" => false }, push["preview"])
    assert_equal Bosses::Presenter.new(user: @user).live_payload.slice(:preview, :preview_text, :preview_tip).deep_stringify_keys, push.slice("preview", "preview_text", "preview_tip")
  end

  test "a ship drops the shared figure first, so its hours are never counted as damage and as unshipped in one broadcast" do
    projects = unshipped_projects(4, seconds: HOUR)
    Rails.cache.clear # writing the hours broadcast (and took the window) already
    Bosses::Preview.call(@boss) # caches the figure of the four projects
    @pubsub.clear
    ship = Ships::Submit.call(project: projects.first, attributes: ship_attrs, submit: true, now: Time.current)

    push = sent.last
    assert_equal 50, push["health_percent"], "one hour of two is on the boss now"
    assert_equal [ 3 * HOUR, 3 ], Rails.cache.read("bosses/preview/#{@boss.id}"), "recomputed from the three that are left"
    assert_equal({ "percent" => 50, "hp" => 1, "would_defeat" => true }, push["preview"])
    assert ship.persisted?
  end

  test "the arena sentence of a push is the shared parts of the personal one" do
    presenter = Bosses::Presenter.new(user: nil)
    assert_equal presenter.arena_text, [ presenter.community_text, presenter.contributed_text ].compact.join(" ")
  end

  # ---- throttle ----

  test "changes inside five seconds broadcast once and schedule one trailing broadcast" do
    recent_fighter("a")
    3.times { Bosses::Live.hours_changed }
    assert_equal 1, sent.size
    assert_enqueued_jobs 1, only: BroadcastBossStageJob

    perform_enqueued_jobs
    assert_equal 2, sent.size, "the trailing broadcast carries what changed meanwhile"
    3.times { Bosses::Live.hours_changed }
    assert_equal 2, sent.size, "the window the trailing one opened throttles again"
  end

  test "a change after the window broadcasts again" do
    recent_fighter("a")
    Bosses::Live.hours_changed
    travel 6.seconds do
      Bosses::Live.hours_changed
    end
    assert_equal 2, sent.size
  end

  test "nothing happens on an empty database" do
    @boss.destroy!
    assert_nothing_raised { Bosses::Live.hours_changed }
    assert_empty @pubsub.broadcasts(@stream)
    assert_no_enqueued_jobs
  end

  test "flush_pending sends what was waiting for the trailing job" do
    recent_fighter("a")
    Bosses::Live.hours_changed
    Bosses::Live.hours_changed # inside the window: marked
    assert_equal 1, sent.size
    stub_method(ActionCable.server.pubsub, :shutdown, -> { }) { Bosses::Live.flush_pending }
    assert_equal 2, sent.size
  end

  # ---- the ledger ----

  test "writing coded time broadcasts after the commit, never inside the transaction" do
    inside = nil
    HourEntry.transaction do
      HourEntry.create!(user: @user, local_date: @today, seconds: 1800, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8))
      inside = sent.size
    end
    assert_equal 0, inside
    assert_equal 1, sent.size
  end

  test "a broadcast that fails never fails the ledger write" do
    events = []
    subscriber = ActiveSupport::Notifications.subscribe("boss_live_failed.battletown") { |*, payload| events << payload }
    stub_method(ActionCable.server, :broadcast, ->(*) { raise "cable down" }) do
      assert_difference -> { HourEntry.count }, 1 do
        HourEntry.create!(user: @user, local_date: @today, seconds: 1800, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8))
      end
    end
    assert_equal [ "RuntimeError" ], events.map { |event| event[:error_class] }
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  # ---- ships ----

  def submit_real_ship(user, seconds, at: Time.current)
    project = make_project(user, name: "Live #{SecureRandom.hex(3)}", hackatime: "live-#{SecureRandom.hex(3)}")
    code(user, at.utc.to_date, seconds, hackatime: project.hackatime_links.first.hackatime_project)
    Rails.cache.clear
    @pubsub.clear
    Ships::Submit.call(project: project, attributes: ship_attrs, submit: true, now: at)
  end

  test "submitting a ship broadcasts the new stage once" do
    submit_real_ship(@user, 3_600)
    assert_equal 1, sent.size
    assert_equal 50, sent.first["health_percent"]
  end

  test "the rate the stage shows is the rate the next ship is stamped with, and a late change to last week does not move it" do
    @boss.update!(hp: 5_000, hp_per_hour_milli: 10_000)
    last_week = Time.utc(2026, 11, 14, 12)
    this_week = Time.utc(2026, 11, 25, 12)
    ship_damage(users(:new_user), 200 * HOUR, on: last_week, boss: @boss) # +40% on a base of 10: 14 HP an hour

    shown = Bosses::Presenter.new(user: nil, now: this_week).hp_per_hour
    ship = submit_real_ship(@user, HOUR, at: this_week)
    assert_equal "14", shown
    assert_equal shown, Bosses::Presenter.rate_text(ship.damage_multiplier_milli), "what the stage promises is what the ship got"

    ship_damage(users(:new_user), 300 * HOUR, on: last_week + 1.hour, boss: @boss) # approved late: the week's figure was frozen by the ship above
    assert_equal shown, Bosses::Presenter.new(user: nil, now: this_week).hp_per_hour
  end

  test "a defeating ship broadcasts at once, even inside the window, and the one push is about the successor at full health" do
    Rails.cache.write("bosses/live/lock/#{@boss.id}", 1, expires_in: 5.seconds)
    Rails.cache.write(LandingHelper::BOSS_CACHE_KEY, { live: true, percent: 50, text: "old", label: "old" })
    project = make_project(@user, name: "Big", hackatime: "big")
    code(@user, @today, 7_400, hackatime: "big")
    @pubsub.clear
    Ships::Submit.call(project: project, attributes: ship_attrs, submit: true, now: Time.current)

    successor = Boss.live.first
    assert_predicate @boss.reload, :defeated?
    assert_not_equal @boss.id, successor.id
    assert_equal 1, sent.size
    message = sent.first
    assert_equal [ successor.id, successor.name, "in_progress", 100, "#{successor.hp}/#{successor.hp}" ], message.values_at("boss_id", "boss_name", "state", "health_percent", "health_text")
    assert_equal [ successor.hp, successor.hp ], message.values_at("hp_total", "hp_left"), "its own HP, with nothing carried over from the boss before it"
    assert_equal [], message["fighters"].select { |fighter| fighter["tier"] == "ship" }, "everybody is a non-shipper for the new boss"
    assert_nil Rails.cache.read(LandingHelper::BOSS_CACHE_KEY), "the landing page's bar follows the new boss"
  end

  test "the trailing job scheduled for a boss that fell before it ran publishes the current boss, not the dead one" do
    recent_fighter("a")
    2.times { Bosses::Live.hours_changed } # the second one is inside the window: marked, with a trailing job for the boss that is live now
    assert_enqueued_jobs 1, only: BroadcastBossStageJob
    assert_equal 1, sent.size

    successor = nil
    Boss.transaction do
      assert Bosses::Chain.record_defeat(@boss)
      successor = Bosses::Spawn.after(@boss.reload, at: Time.current)
    end
    @pubsub.clear
    perform_enqueued_jobs

    assert_equal [ successor.id ], sent.map { |message| message["boss_id"] }
    assert_nil Rails.cache.read("bosses/live/dirty/#{@boss.id}"), "the dead boss's mark is cleared too"
    Bosses::Live.hours_changed
    assert_equal 1, sent.size, "and the window it opened throttles again"
  end

  test "flush with the id of a boss that no longer exists still sends the live one" do
    Bosses::Live.flush(@boss.id + 10_000)
    assert_equal [ @boss.id ], sent.map { |message| message["boss_id"] }
  end

  test "a broadcast error does not break the ship" do
    ship = nil
    stub_method(ActionCable.server, :broadcast, ->(*) { raise "cable down" }) { ship = submit_real_ship(@user, 3_600) }
    assert_predicate ship, :persisted?
    assert_predicate ship, :status_submitted?
  end

  test "a draft does not broadcast" do
    project = make_project(@user, name: "Draft", hackatime: "draft-one")
    code(@user, @today, 3_600, hackatime: "draft-one")
    @pubsub.clear
    Ships::Submit.call(project: project, attributes: ship_attrs, submit: false)
    assert_empty sent
  end

  # ---- the kill switch ----

  test "with the kill switch on, nothing is pushed but pages are told to go back to polling" do
    with_feature(:live_updates_paused) do
      Bosses::Live.hours_changed
      assert_equal [ { "type" => "paused" } ], sent
    end
  end
end
