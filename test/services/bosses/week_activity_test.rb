require "test_helper"
require_relative "../../support/bosses_helper"

# The frozen figure the multiplier reads: everybody's shipped seconds in one Friday-to-Thursday week, written once.
class Bosses::WeekActivityTest < ActiveSupport::TestCase
  include BossesHelper

  WEEK = Game::Weeks.for(Date.new(2026, 11, 17)) # Nov 13 to Nov 19, week 1
  AFTER = Time.utc(2026, 11, 24, 12)

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
    make_boss
  end

  def seconds_for(week = WEEK) = Bosses::WeekActivity.seconds_for(week)

  test "it sums the submitted and approved ships of every player and every boss, at approved hours when there are some" do
    ship_damage(@user, 3 * HOUR, on: Time.utc(2026, 11, 14, 9))
    ship_damage(@other, 2 * HOUR, on: Time.utc(2026, 11, 18, 9), status: "approved", approved_seconds: HOUR)
    ship_damage(@other, 7 * HOUR, on: Time.utc(2026, 11, 15, 9), boss: nil) # in no boss at all (a legacy ship): still shipped hours
    travel_to(AFTER) { assert_equal 3 * HOUR + HOUR + 7 * HOUR, seconds_for }
  end

  test "drafts, withdrawn and rejected ships do not count" do
    ship_damage(@user, 9 * HOUR, on: Time.utc(2026, 11, 14, 9), status: "draft")
    ship_damage(@user, 9 * HOUR, on: Time.utc(2026, 11, 14, 9), status: "withdrawn")
    ship_damage(@user, 9 * HOUR, on: Time.utc(2026, 11, 14, 9), status: "rejected")
    travel_to(AFTER) { assert_equal 0, seconds_for }
  end

  test "Friday 00:00:00 UTC is in the week and the next Friday 00:00:00 is the next week" do
    ship_damage(@user, 1, on: Time.utc(2026, 11, 12, 23, 59, 59)) # Thursday night before
    ship_damage(@user, 10, on: Time.utc(2026, 11, 13, 0, 0, 0))
    ship_damage(@user, 100, on: Time.utc(2026, 11, 19, 23, 59, 59))
    ship_damage(@user, 1_000, on: Time.utc(2026, 11, 20, 0, 0, 0))
    travel_to(AFTER) do
      assert_equal 110, seconds_for
      assert_equal 1_000, seconds_for(WEEK.next)
    end
  end

  test "the figure is frozen on first use: lowering hours afterwards changes nothing" do
    ship = ship_damage(@user, 10 * HOUR, on: Time.utc(2026, 11, 14, 9), status: "approved", approved_seconds: 10 * HOUR)
    travel_to(AFTER) do
      assert_equal 10 * HOUR, seconds_for
      assert_equal 1, WeekActivity.where(week_starts_on: WEEK.starts_on).count

      Ship.where(id: ship.id).update_all(approved_seconds: HOUR)
      ship_damage(@other, 5 * HOUR, on: Time.utc(2026, 11, 15, 9))
      assert_equal 10 * HOUR, seconds_for
      assert_equal 1, WeekActivity.where(week_starts_on: WEEK.starts_on).count
    end
  end

  test "a figure already stored wins, so two racing ships agree on one number" do
    ship_damage(@user, 10 * HOUR, on: Time.utc(2026, 11, 14, 9))
    WeekActivity.create!(week_starts_on: WEEK.starts_on, shipped_seconds: 123)
    travel_to(AFTER) { assert_equal 123, seconds_for }
    assert_equal 1, WeekActivity.count
  end

  test "an empty week is frozen at zero" do
    travel_to(AFTER) { assert_equal 0, seconds_for }
    assert_equal [ 0 ], WeekActivity.where(week_starts_on: WEEK.starts_on).pluck(:shipped_seconds)
  end

  test "a week before the event is zero and nothing is stored for it" do
    ship_damage(@user, 10 * HOUR, on: Time.utc(2026, 11, 8, 9))
    travel_to(AFTER) { assert_equal 0, seconds_for(WEEK.previous) }
    assert_equal 0, WeekActivity.count
  end

  test "a week that has not ended is summed but never frozen" do
    ship_damage(@user, HOUR, on: Time.utc(2026, 11, 14, 9))
    travel_to(Time.utc(2026, 11, 16, 12)) do
      assert_equal HOUR, seconds_for
      ship_damage(@other, HOUR, on: Time.utc(2026, 11, 16, 10))
      assert_equal 2 * HOUR, seconds_for
    end
    assert_equal 0, WeekActivity.count
  end

  test "what is stored is a week and a number: no user, no name" do
    assert_equal %w[week_starts_on shipped_seconds created_at].sort, WeekActivity.column_names.sort
  end
end
