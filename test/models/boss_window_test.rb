require "test_helper"
require_relative "../support/bosses_helper"

# A boss's window is the pair of instants it takes hits (Boss#window): its scheduled Friday to its Thursday's end, or, once the boss
# before it fell, from the instant it spawned; and a fallen boss stops at the instant its successor spawned.
class BossWindowTest < ActiveSupport::TestCase
  include BossesHelper

  TUESDAY = Time.utc(2026, 11, 17, 14, 30)
  NEXT_FRIDAY = FRIDAY + 7

  setup do
    @a = make_boss
    @b = make_boss(starts_on: NEXT_FRIDAY, name: "Next")
  end

  # A refused statement aborts the surrounding test transaction, so each attempt runs in a savepoint.
  def assert_db_rejects(error = ActiveRecord::StatementInvalid, &block)
    assert_raises(error) { Boss.transaction(requires_new: true, &block) }
  end

  def spawn_pair!
    @a.update_columns(defeated_at: TUESDAY - 1.minute)
    @a.update_columns(closed_at: TUESDAY)
    @b.update_columns(spawned_at: TUESDAY)
  end

  test "a boss that never spawned early nor closed has exactly its calendar week as its window" do
    assert_equal Time.utc(2026, 11, 13)...Time.utc(2026, 11, 20), @a.window
    assert_equal Time.utc(2026, 11, 13), @a.window_starts_at
    assert_equal Time.utc(2026, 11, 20), @a.window_ends_at
    assert_not @a.spawned_early?
  end

  test "an early boss starts at the spawn instant and keeps its end; a closed boss ends at the spawn" do
    spawn_pair!
    assert_equal TUESDAY...Time.utc(2026, 11, 27), @b.reload.window
    assert_equal Time.utc(2026, 11, 13)...TUESDAY, @a.reload.window
    assert_predicate @b, :spawned_early?
    assert_equal Date.new(2026, 11, 17), @b.occupied_from
    assert_equal NEXT_FRIDAY, @b.starts_on
  end

  test "live_at is half open: the start instant is in, a microsecond before is out, the end instant is out" do
    start = Time.utc(2026, 11, 13)
    finish = Time.utc(2026, 11, 20)
    assert_empty Boss.live_at(start - 0.000001)
    assert_equal [ @a.id ], Boss.live_at(start).pluck(:id)
    assert_equal [ @a.id ], Boss.live_at(finish - 0.000001).pluck(:id)
    assert_equal [ @b.id ], Boss.live_at(finish).pluck(:id)
  end

  test "live_at follows a spawn: before it the fallen boss, from it the new one" do
    spawn_pair!
    assert_equal [ @a.id ], Boss.live_at(TUESDAY - 0.000001).pluck(:id)
    assert_equal [ @b.id ], Boss.live_at(TUESDAY).pluck(:id)
    assert_equal [ @b.id ], Boss.live_at(Time.utc(2026, 11, 22)).pluck(:id), "an early boss is live over the days it skipped, the gap Friday included"
  end

  test "queued is the bosses that have not started, earliest first, and a spawned, defeated or started boss is not in it" do
    third = make_boss(starts_on: NEXT_FRIDAY + 7, name: "Third")
    now = Time.utc(2026, 11, 16)
    assert_equal [ @b.id, third.id ], Boss.queued(now).pluck(:id)
    spawn_pair!
    assert_equal [ third.id ], Boss.queued(TUESDAY).pluck(:id), "the spawned boss left the queue"
    assert_empty Boss.queued(Time.utc(2026, 12, 20)), "a boss whose Friday has come is not queued, it is live on schedule"
  end

  test "phase says queued, live, defeated or escaped" do
    assert_equal :queued, @b.phase(now: Time.utc(2026, 11, 16))
    assert_equal :live, @a.phase(now: Time.utc(2026, 11, 16))
    assert_equal :escaped, @a.phase(now: Time.utc(2026, 11, 20))
    @a.update_columns(defeated_at: TUESDAY)
    assert_equal :defeated, @a.phase(now: TUESDAY + 1.hour)
    assert_equal :defeated, @a.phase(now: Time.utc(2026, 12, 1)), "a boss that fell stays defeated, not escaped"
  end

  test "an early boss has begun and started at once, a queued one has not" do
    now = Time.utc(2026, 11, 16)
    assert_not @b.begun?(now: now)
    spawn_pair!
    assert @b.reload.begun?(now: now)
    assert @b.started?(now: now)
  end

  test "the spawn columns cannot be changed once set, and an early start cannot be after the scheduled one" do
    spawn_pair!
    @b.reload.spawned_at = TUESDAY + 1.hour
    assert_not @b.valid?
    assert_includes @b.errors[:spawned_at], "can't be changed once set"
    @a.reload.closed_at = TUESDAY + 1.hour
    assert_not @a.valid?
    @a.reload.closed_at = nil
    assert_not @a.valid?
    late = make_boss(starts_on: NEXT_FRIDAY + 14, name: "Late")
    late.spawned_at = NEXT_FRIDAY.in_time_zone("UTC") + 15.days
    assert_not late.valid?
    assert_includes late.errors[:spawned_at], "can't be after the boss's scheduled start"
  end

  test "a new week cannot be added inside an early boss's window: the Fridays it jumped over are not free" do
    jumper = make_boss(starts_on: NEXT_FRIDAY + 28, name: "Jumper") # Fri 18 Dec
    jumper.update_columns(spawned_at: (NEXT_FRIDAY + 14).in_time_zone("UTC") + 3.days) # spawned Mon 7 Dec
    inside = Boss.new(name: "Inside", art_key: "placeholder", starts_on: NEXT_FRIDAY + 21, ends_on: NEXT_FRIDAY + 27, hp_seconds: 3600) # Fri 11 Dec
    assert_not inside.valid?
    assert_includes inside.errors[:base], "These dates overlap another boss"
    weeks = Bosses::FreeWeeks.new(Boss.without_art_content.chronological.to_a, today: Date.new(2026, 11, 16))
    assert_not weeks.free?(NEXT_FRIDAY + 21), "Fri 11 Dec is inside the early boss"
    assert weeks.free?(NEXT_FRIDAY + 7), "a Friday before it is still free"
  end

  test "an edit to a boss that spawned early is not blocked by the overlap rule" do
    spawn_pair!
    @b.reload.name = "Renamed"
    assert @b.save
  end

  test "the database refuses a spawn after the scheduled start, a closed boss that did not fall, a closed time before the defeat, and an empty window" do
    assert_db_rejects { @b.update_columns(spawned_at: NEXT_FRIDAY.in_time_zone("UTC") + 1.second) }
    assert_db_rejects { @a.update_columns(closed_at: TUESDAY) } # not defeated
    @a.update_columns(defeated_at: TUESDAY)
    assert_db_rejects { @a.update_columns(closed_at: TUESDAY - 1.second) }
    assert_db_rejects { @a.update_columns(closed_at: Time.utc(2026, 11, 21)) } # after its own end
    assert_db_rejects { @a.update_columns(defeated_at: Time.utc(2026, 11, 12), closed_at: Time.utc(2026, 11, 13)) } # an empty window
    assert_nil @a.reload.closed_at
  end

  test "the database refuses two bosses live at the same instant" do
    spawn_pair!
    assert_db_rejects(ActiveRecord::ExclusionViolation) { @a.update_columns(closed_at: nil) }
    assert_db_rejects(ActiveRecord::ExclusionViolation) { @b.update_columns(spawned_at: TUESDAY - 1.hour) }
  end
end
