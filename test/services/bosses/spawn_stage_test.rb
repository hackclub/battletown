require "test_helper"
require_relative "../../support/fighters_helper"
require_relative "../../support/ship_images_helper"

# What the stage shows around a spawn: which boss is current, the presenter's words and payloads, and the live broadcast.
class Bosses::SpawnStageTest < ActiveSupport::TestCase
  include FightersHelper
  include ShipImagesHelper

  TUESDAY = Time.utc(2026, 11, 17, 14, 30)
  NEXT_FRIDAY = FRIDAY + 7

  setup do
    @user = users(:onboarded)
    @a = make_boss(hp_seconds: 3_600, name: "Alpha")
    @b = make_boss(starts_on: NEXT_FRIDAY, hp_seconds: 7_200, name: "Bravo")
    @pubsub = ActionCable.server.pubsub
    @pubsub.clear
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  teardown do
    Rails.cache = @original_cache
    @pubsub.clear
  end

  def kill_a(at: TUESDAY)
    ship = ship_damage(@user, 3_600, on: at)
    travel_to(at + 1.second) { Bosses::CheckDefeat.for_ship(ship) }
  end

  def present(now:, user: @user) = Bosses::Presenter.new(user: user, today: now.utc.to_date, now: now)

  # ---- Current ----

  test "stage_boss: the live boss, the fallen one while it waits, the successor after the spawn, the afterglow boss after the week" do
    assert_equal @a, Bosses::Current.stage_boss(today: Date.new(2026, 11, 16), now: TUESDAY - 1.day)
    @b.destroy!
    kill_a
    waiting = Bosses::Current.stage_boss(today: TUESDAY.to_date, now: TUESDAY + 1.hour)
    assert_equal [ @a.id, true ], [ waiting.id, waiting.defeated? ]
    assert_equal @a.id, Bosses::Current.at(TUESDAY + 1.hour).id
    assert_equal @a.id, Bosses::Current.stage_boss(today: Date.new(2026, 11, 20), now: Time.utc(2026, 11, 20, 8)).id, "the afterglow"
    assert_nil Bosses::Current.stage_boss(today: Date.new(2026, 12, 20), now: Time.utc(2026, 12, 20, 8))
    assert_equal :none, Bosses::Current.at(Time.utc(2026, 12, 20))
  end

  test "stage_boss with only a date asks for that day's start, which is how every date-only caller found its boss before" do
    assert_equal @a, Bosses::Current.stage_boss(today: FRIDAY, now: Time.utc(2030, 1, 1))
    assert_equal @b, Bosses::Current.stage_boss(today: NEXT_FRIDAY, now: Time.utc(2030, 1, 1))
    assert_equal @a, Bosses::Current.for(FRIDAY)
    assert_equal :none, Bosses::Current.for(FRIDAY - 1)
  end

  test "after a spawn the stage boss is the new one, and a date-only caller on that day still sees the day's start" do
    kill_a
    assert_equal @b, Bosses::Current.stage_boss(today: TUESDAY.to_date, now: TUESDAY + 1.hour)
    assert_equal @a, Bosses::Current.stage_boss(today: TUESDAY.to_date, now: Time.utc(2030, 1, 1)), "00:00 that day: the fallen boss was live then"
  end

  test "weekly things stay on the calendar: on the day an early boss is live, 'this boss week' is still the calendar week's boss row" do
    kill_a
    assert_equal @b, Bosses::Current.at(TUESDAY + 1.hour)
    assert_equal @a, Boss.covering(TUESDAY.to_date).first, "quests and the merch track read Boss.covering, the Friday-to-Thursday week"
    assert_equal @b, Boss.covering(NEXT_FRIDAY).first, "the early boss's own week (and its merch row) opens on its scheduled Friday"
    assert_equal [ FRIDAY, THURSDAY ], [ @a.reload.starts_on, @a.ends_on ], "no date was moved"
    assert_equal [ NEXT_FRIDAY, NEXT_FRIDAY + 6 ], [ @b.reload.starts_on, @b.ends_on ]
  end

  # ---- Presenter ----

  test "the fallen boss with nobody queued says the next boss is on its way, until the week ends" do
    @b.destroy!
    kill_a
    waiting = present(now: TUESDAY + 1.hour)
    assert_equal :defeated, waiting.state
    assert_equal "The next boss is on its way.", waiting.next_boss_text
    assert waiting.slayer_still_possible? || waiting.user_slayer?
    assert_nil present(now: Time.utc(2026, 11, 20, 9)).next_boss_text, "week over: the afterglow card has other words"
  end

  test "after the spawn the stage is the new boss at full health, with its own days and no leftovers from the old one" do
    kill_a
    presenter = present(now: TUESDAY + 1.hour)
    assert_equal [ :in_progress, "Bravo", 100, "Full health" ], [ presenter.state, presenter.boss_name, presenter.health_percent, presenter.health_text ]
    assert_nil presenter.next_boss_text
    assert_equal 10, presenter.days_left, "it keeps its own Thursday: from Tuesday 17 to Thursday 26"
    assert_equal "10 days left", presenter.days_left_text, "the end is named once, in the summary"
    assert_match(/\ABoss at full health, no hits yet, about \d+ hours to go\. Ends Thursday 26 November\.\z/, presenter.summary)
    assert_predicate presenter, :early?
    assert_equal 0, presenter.contributed_seconds_this_week
    assert_equal "Ship a project to land your first hit.", presenter.contributed_text
    assert_nil presenter.previous_escaped_name, "the boss before it fell, it did not get away"
  end

  test "damage_ratio and overkill belong to the fallen boss, never carried to the new one" do
    ship_damage(@user, 9_000, on: TUESDAY)
    travel_to(TUESDAY + 1.second) { Bosses::CheckDefeat.for_ship(Ship.order(:id).last) }
    assert_equal 5_400, Bosses::BossMath.overkill(Bosses::Damage.for(@a.reload), @a.hp_seconds)
    assert_equal 0, present(now: TUESDAY + 1.minute).overkill_seconds
  end

  test "both payloads say which boss it is and how to draw it; only the personal one carries the viewer's key" do
    kill_a
    live = present(now: TUESDAY + 1.hour).live_payload
    public = present(now: TUESDAY + 1.hour, user: nil).public_payload
    [ live, public ].each do |payload|
      assert_equal [ @b.id, "Bravo" ], [ payload[:boss_id], payload[:boss_name] ]
      art = payload[:art]
      assert_match %r{\A/assets/design/boss-weekly-[0-9a-f]+\.webp\z}, art[:url]
      assert_equal [ true, 1000, 965 ], [ art[:cutout], art[:width], art[:height] ]
      assert_not_empty art[:alt]
    end
    assert_equal Bosses::Fighters.key_for(@user.id, @b), live[:own_key]
    assert_not public.key?(:own_key)
  end

  test "an uploaded picture is served from the boss's own art path, with its version and its own size and alt text" do
    @b.attach_art(ShipImages::Processor.call(upload_file(png_bytes(64, 32)), config: Bosses::ArtConfig.current))
    @b.art_alt = "A big red thing"
    @b.save!
    kill_a
    art = present(now: TUESDAY + 1.hour).public_payload[:art]
    assert_match %r{\A/bosses/#{@b.id}/art\?v=[0-9a-f]{12}\z}, art[:url]
    assert_equal [ 64, 32, "A big red thing", false ], art.values_at(:width, :height, :alt, :cutout)
  end

  # ---- Live ----

  test "every broadcast goes out on the one stage stream, whichever boss is on it" do
    assert_equal "boss_stage", Bosses::Live.stream_for(@a)
    assert_equal "boss_stage", Bosses::Live.stream_for(@b)
    assert_equal "boss_stage", Bosses::Live::STREAM
  end

  test "the kill that spawns the next boss broadcasts the new boss at full health, once, on the stage stream" do
    ship = ship_damage(@user, 3_600, on: TUESDAY)
    travel_to(TUESDAY + 1.second) do
      defeated = Bosses::CheckDefeat.for_ship(ship)
      assert defeated
      Bosses::Live.ship_submitted(ship, defeated: defeated)
    end
    sent = @pubsub.broadcasts("boss_stage").map { |raw| JSON.parse(raw) }
    assert_equal 1, sent.size
    message = sent.first
    assert_equal [ @b.id, "Bravo", 100, "in_progress" ], message.values_at("boss_id", "boss_name", "health_percent", "state")
    assert_equal "Full health", message["health_text"]
    assert_equal [], message["fighters"].select { |fighter| fighter["tier"] == "ship" }, "everybody is a non-shipper for the new boss"
    assert_nil message["next_boss_text"]
    assert_not message.key?("own_key")
    assert_empty @pubsub.broadcasts("boss_stage:#{@a.id}"), "no per-boss streams any more"
  end

  test "a fallen boss with nobody queued is broadcast as waiting, then the added boss is broadcast by Live.spawned" do
    @b.destroy!
    ship = ship_damage(@user, 3_600, on: TUESDAY)
    travel_to(TUESDAY + 1.second) { Bosses::Live.ship_submitted(ship, defeated: Bosses::CheckDefeat.for_ship(ship)) }
    waiting = JSON.parse(@pubsub.broadcasts("boss_stage").last)
    assert_equal [ @a.id, "defeated", "The next boss is on its way." ], waiting.values_at("boss_id", "state", "next_boss_text")

    added = make_boss(starts_on: NEXT_FRIDAY, name: "Added", hp_seconds: 9_000)
    travel_to(TUESDAY + 2.hours) { Bosses::Live.spawned(Bosses::Spawn.fill_vacancy) }
    message = JSON.parse(@pubsub.broadcasts("boss_stage").last)
    assert_equal [ added.id, "in_progress", 100 ], message.values_at("boss_id", "state", "health_percent")
  end

  test "the landing page's cached boss bar is dropped when a boss falls or spawns" do
    Rails.cache.write(LandingHelper::BOSS_CACHE_KEY, { live: true, percent: 50, text: "old", label: "old" })
    ship = ship_damage(@user, 3_600, on: TUESDAY)
    travel_to(TUESDAY + 1.second) { Bosses::Live.ship_submitted(ship, defeated: Bosses::CheckDefeat.for_ship(ship)) }
    assert_nil Rails.cache.read(LandingHelper::BOSS_CACHE_KEY)
  end

  test "with the kill switch on, a spawn still tells the pages to go back to polling" do
    with_feature(:live_updates_paused) do
      ship = ship_damage(@user, 3_600, on: TUESDAY)
      travel_to(TUESDAY + 1.second) { Bosses::Live.ship_submitted(ship, defeated: Bosses::CheckDefeat.for_ship(ship)) }
    end
    assert_equal [ { "type" => "paused" } ], @pubsub.broadcasts("boss_stage").map { |raw| JSON.parse(raw) }
  end

  test "the new boss's crowd starts fresh: its circles are keyed by it, the old boss's keys are gone" do
    fighter("hero", seconds: 3_600, ago: 1.hour, now: TUESDAY + 1.second, name: "Hero")
    ship = ship_damage(@user, 3_600, on: TUESDAY)
    travel_to(TUESDAY + 1.second) { Bosses::Live.ship_submitted(ship, defeated: Bosses::CheckDefeat.for_ship(ship)) }
    keys = JSON.parse(@pubsub.broadcasts("boss_stage").last)["fighters"].map { |fighter| fighter["key"] }
    hero = User.find_by!(hca_uid: "ident!hero")
    assert_includes keys, Bosses::Fighters.key_for(hero.id, @b)
    assert_not_includes keys, Bosses::Fighters.key_for(hero.id, @a)
  end

  # ---- FreeWeeks ----

  test "the queue helpers list the unstarted bosses in spawn order and say when it is empty" do
    third = make_boss(starts_on: NEXT_FRIDAY + 7, name: "Third")
    bosses = Boss.without_art_content.chronological.to_a
    weeks = Bosses::FreeWeeks.new(bosses, today: Date.new(2026, 11, 16))
    assert_equal [ @b.id, third.id ], weeks.queued.map(&:id)
    assert_equal @b.id, weeks.next_up.id
    assert_not weeks.queue_empty?

    weeks = Bosses::FreeWeeks.new(bosses, today: NEXT_FRIDAY + 10)
    assert weeks.queue_empty?
    assert_nil weeks.next_up
    assert Bosses::FreeWeeks.new([], today: FRIDAY).queue_empty?
  end

  test "a spawned or fallen boss is not in the queue" do
    kill_a
    bosses = Boss.without_art_content.chronological.to_a
    assert Bosses::FreeWeeks.new(bosses, today: TUESDAY.to_date).queue_empty?
  end
end
