require "test_helper"
require_relative "../../support/fighters_helper"

# What the stage shows around a spawn: which boss is current, the presenter's words and payloads, and the live broadcast. The next boss exists
# the moment the last one falls (the same transaction), so there is never a fallen boss resting on the stage and nothing to wait for.
class Bosses::SpawnStageTest < ActiveSupport::TestCase
  include FightersHelper

  TUESDAY = Time.utc(2026, 11, 17, 14, 30)

  setup do
    @user = users(:onboarded)
    @a = make_boss(hp: 1, hp_per_hour_milli: 1_000, name: "Alpha", spawned_at: TUESDAY - 3.days) # one shipped hour at x1 kills it
    BossName.create!(name: "Bravo")
    BossSetting.current.update!(next_hp: 2, next_hp_per_hour_milli: 1_000)
    @pubsub = ActionCable.server.pubsub
    @pubsub.clear
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  teardown do
    Rails.cache = @original_cache
    @pubsub.clear
  end

  # Ships an hour that brings Alpha down, the way a real submit does it (attached, then settled under the chain lock). Returns the ship.
  def kill_a(at: TUESDAY)
    ship = ship_damage(@user, 3_600, on: at)
    travel_to(at + 1.second) { Bosses::Assign.settle(ship, now: at + 1.second) }
    ship
  end

  def successor = Boss.live.first

  def present(now:, user: @user) = Bosses::Presenter.new(user: user, now: now)

  # ---- the live boss ----

  test "the stage boss is the live one; after the defeat it is the successor in the same instant, never the fallen one" do
    assert_equal @a, Bosses::Current.live
    assert_equal :in_progress, present(now: TUESDAY).state

    kill_a
    assert_predicate @a.reload, :defeated?
    assert_equal "Bravo", successor.name
    assert_equal successor, Bosses::Current.live
    assert_equal @a.ended_at, successor.spawned_at, "no gap and no overlap"
    assert_equal @a, Bosses::Current.at(@a.ended_at - 0.000001), "history still knows who was live then"
    assert_equal successor, Bosses::Current.at(@a.ended_at)
    assert_equal successor.id, present(now: TUESDAY + 1.hour).boss_id
  end

  # ---- Presenter ----

  test "after the spawn the stage is the new boss at full health: its own HP, no leftovers from the old one, and a note about both" do
    kill_a
    presenter = present(now: TUESDAY + 1.hour)

    assert_equal [ :in_progress, "Bravo", 100, "Full health" ], [ presenter.state, presenter.boss_name, presenter.health_percent, presenter.health_text ]
    assert_equal [ 2, 2, "2 of 2 HP left" ], [ presenter.hp_total, presenter.hp_left, presenter.hp_text ]
    assert_equal [ 0, 0 ], [ presenter.damage_percent, presenter.contributed_seconds ], "the ship that killed Alpha counts for Alpha only"
    assert_equal "Ship a project to land your first hit.", presenter.contributed_text
    assert_equal "Alpha was defeated. Bravo has appeared.", presenter.spawn_note
  end

  test "the ship that kills a boss never carries over: the successor takes only what is shipped after" do
    ship_damage(@user, 5 * 3_600, on: TUESDAY) # five hours on a one-hour boss
    travel_to(TUESDAY + 1.second) { Bosses::Assign.settle(Ship.order(:id).last, now: TUESDAY + 1.second) }
    assert_equal 0, Bosses::Damage.for(successor)

    ship_damage(@user, 3_600, on: TUESDAY + 2.minutes)
    assert_equal [ 50, 1 ], [ present(now: TUESDAY + 3.minutes).damage_percent, present(now: TUESDAY + 3.minutes).contributed_hp ]
  end

  test "both payloads say which boss it is and how to draw it; only the personal one carries the viewer's key" do
    kill_a
    live = present(now: TUESDAY + 1.hour).live_payload
    public = present(now: TUESDAY + 1.hour, user: nil).public_payload
    [ live, public ].each do |payload|
      assert_equal [ successor.id, "Bravo" ], [ payload[:boss_id], payload[:boss_name] ]
      art = payload[:art]
      assert_match %r{\A/assets/design/boss-weekly-[0-9a-f]+\.webp\z}, art[:url]
      assert_equal [ true, 1000, 965 ], [ art[:cutout], art[:width], art[:height] ]
      assert_not_empty art[:alt]
    end
    assert_equal Bosses::Fighters.key_for(@user.id, successor), live[:own_key]
    assert_not public.key?(:own_key)
  end

  test "a library picture is what the successor wears: served from its own art path, with its version, size and alt text" do
    image = make_boss_image(alt: "A big red thing", width: 64, height: 32)
    kill_a # the only enabled picture is the pool
    art = present(now: TUESDAY + 1.hour).public_payload[:art]

    assert_equal image.id, successor.boss_image_id
    assert_match %r{\A/bosses/#{successor.id}/art\?v=#{image.sha256.first(12)}\z}, art[:url]
    assert_equal [ 64, 32, "A big red thing", false ], art.values_at(:width, :height, :alt, :cutout)
  end

  test "with an empty library the successor wears the built-in picture, and with an empty name list it is Boss N" do
    BossName.delete_all
    kill_a

    assert_nil successor.boss_image_id
    assert_equal [ "Boss 2", "bosses/placeholder.webp" ], [ successor.name, successor.art_path ]
    payload = present(now: TUESDAY + 1.hour).public_payload
    assert_equal [ "Boss 2", true ], [ payload[:boss_name], payload[:art][:cutout] ]
  end

  # ---- Live ----

  test "every broadcast goes out on the one stage stream, whichever boss is on it" do
    kill_a
    assert_equal "boss_stage", Bosses::Live.stream_for(@a)
    assert_equal "boss_stage", Bosses::Live.stream_for(successor)
    assert_equal "boss_stage", Bosses::Live::STREAM
  end

  test "the kill that spawns the next boss broadcasts the new boss at full health, once, on the stage stream" do
    ship = kill_a
    travel_to(TUESDAY + 1.second) { Bosses::Live.ship_submitted(ship, defeated: true) }
    sent = @pubsub.broadcasts("boss_stage").map { |raw| JSON.parse(raw) }

    assert_equal 1, sent.size
    message = sent.first
    assert_equal [ successor.id, "Bravo", 100, "in_progress" ], message.values_at("boss_id", "boss_name", "health_percent", "state")
    assert_equal [ 2, 2, "Full health" ], message.values_at("hp_total", "hp_left", "health_text")
    assert_equal [], message["fighters"].select { |fighter| fighter["tier"] == "ship" }, "everybody is a non-shipper for the new boss"
    assert_not message.key?("next_boss_text")
    assert_not message.key?("own_key")
    assert_empty @pubsub.broadcasts("boss_stage:#{@a.id}"), "no per-boss streams any more"
  end

  test "a boss started by something other than a ship (the safety net, the Start button) is broadcast by Live.spawned" do
    @a.update!(ended_at: TUESDAY, defeated_at: TUESDAY) # a chain left without a live boss
    started = Bosses::Spawn.ensure_live(now: TUESDAY + 1.hour)
    travel_to(TUESDAY + 2.hours) { Bosses::Live.spawned(started) }

    message = JSON.parse(@pubsub.broadcasts("boss_stage").last)
    assert_equal [ started.id, "in_progress", 100 ], message.values_at("boss_id", "state", "health_percent")
  end

  test "the landing page's cached boss bar is dropped when a boss falls or spawns" do
    Rails.cache.write(LandingHelper::BOSS_CACHE_KEY, { live: true, percent: 50, text: "old", label: "old" })
    ship = kill_a
    travel_to(TUESDAY + 1.second) { Bosses::Live.ship_submitted(ship, defeated: true) }
    assert_nil Rails.cache.read(LandingHelper::BOSS_CACHE_KEY)
  end

  test "with the kill switch on, a defeat still tells the pages to go back to polling" do
    with_feature(:live_updates_paused) do
      ship = kill_a
      travel_to(TUESDAY + 1.second) { Bosses::Live.ship_submitted(ship, defeated: true) }
    end
    assert_equal [ { "type" => "paused" } ], @pubsub.broadcasts("boss_stage").map { |raw| JSON.parse(raw) }
  end

  test "the new boss's crowd starts fresh: its circles are keyed by it, the old boss's keys are gone" do
    fighter("hero", seconds: 3_600, ago: 1.hour, now: TUESDAY + 1.second, name: "Hero")
    ship = kill_a
    travel_to(TUESDAY + 1.second) { Bosses::Live.ship_submitted(ship, defeated: true) }
    keys = JSON.parse(@pubsub.broadcasts("boss_stage").last)["fighters"].map { |fighter| fighter["key"] }
    hero = User.find_by!(hca_uid: "ident!hero")

    assert_includes keys, Bosses::Fighters.key_for(hero.id, successor)
    assert_not_includes keys, Bosses::Fighters.key_for(hero.id, @a)
  end
end
