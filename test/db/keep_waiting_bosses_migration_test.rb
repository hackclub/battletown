require "test_helper"
require_relative "../support/bosses_helper"
require Rails.root.join("db/migrate/20261130120000_add_spawn_to_bosses")

# The data step of AddSpawnToBosses: a boss that fell before the early spawn existed and whose week is still open is closed at its natural end,
# so the first hackatime:sync after the deploy does not spawn next week's boss over it.
class KeepWaitingBossesMigrationTest < ActiveSupport::TestCase
  include BossesHelper

  TUESDAY = Time.utc(2026, 11, 17, 14, 30)

  def run_step = Boss.connection.execute(AddSpawnToBosses.keep_waiting_bosses_sql(Time.current))

  test "a boss defeated this week keeps its window and no longer counts as waiting for a successor" do
    fallen = make_boss
    queued = make_boss(starts_on: FRIDAY + 7, name: "Queued")
    fallen.update_columns(defeated_at: TUESDAY)

    travel_to(TUESDAY + 1.hour) do
      run_step
      assert_equal (THURSDAY + 1).in_time_zone("UTC"), fallen.reload.closed_at
      assert_equal Time.utc(2026, 11, 13)...Time.utc(2026, 11, 20), fallen.window, "the window is exactly what it was"
      assert_nil Bosses::Spawn.fill_vacancy, "nothing spawns early over it"
      assert_nil queued.reload.spawned_at
    end
  end

  test "bosses that are not defeated, whose week is over, or that already spawned or closed are left alone" do
    standing = make_boss
    over = make_boss(starts_on: FRIDAY - 14, name: "Over")
    over.update_columns(defeated_at: FRIDAY - 10)
    standing_before = standing.reload.attributes

    travel_to(TUESDAY) { run_step }

    assert_equal standing_before, standing.reload.attributes
    assert_nil over.reload.closed_at, "a week that is already over keeps NULL, as every boss before the feature does"
  end

  test "it is safe to run twice" do
    fallen = make_boss
    fallen.update_columns(defeated_at: TUESDAY)
    travel_to(TUESDAY + 1.hour) do
      run_step
      closed = fallen.reload.closed_at
      run_step
      assert_equal closed, fallen.reload.closed_at
    end
  end
end
