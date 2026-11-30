require "test_helper"
require_relative "../../support/bosses_helper"

# HARD REQUIREMENT of the early spawn: history does not change. A boss's damage window used to be its calendar week (the dates it was
# created with, as UTC instants); it is now Boss#window, which reads two nullable columns that every existing boss has NULL. This test keeps a
# private copy of the OLD formulas, verbatim, and checks that for every boss that has never spawned early nor been closed (every boss that
# exists today) the new code gives exactly the old answer: the same ships, the same damage (community and per person), the same Boss slayer
# counts, the same "live boss" at every hour, including the boundary instants and ships submitted after a defeat but inside the week.
# It then spawns a different pair and checks that the old bosses are untouched by it.
class Bosses::WindowParityTest < ActiveSupport::TestCase
  include BossesHelper

  SECONDS = Bosses::Damage::SECONDS

  # ---- the old formulas, copied from before the change ----

  def old_week_times(boss) = boss.starts_on.in_time_zone("UTC")...(boss.ends_on + 1).in_time_zone("UTC")

  def old_ships_in(boss) = Ship.where(status: Ship::WINDOW_STATUSES, submitted_at: old_week_times(boss))

  def old_damage(boss) = Bosses::BossMath.damage(old_ships_in(boss).sum(Arel.sql(SECONDS)))

  def old_damage_for_user(boss, user) = Bosses::BossMath.damage(old_ships_in(boss).where(user_id: user.id).sum(Arel.sql(SECONDS)))

  def old_slain_count(user, slayer_seconds)
    Boss.where.not(defeated_at: nil)
        .joins(Boss.sanitize_sql_array([ "INNER JOIN ships ON ships.user_id = ? AND ships.status IN (?) AND ships.submitted_at >= bosses.starts_on " \
                                        "AND ships.submitted_at < (bosses.ends_on + 1)", user.id, Ship::WINDOW_STATUSES ]))
        .group("bosses.id").having("SUM(#{SECONDS}) >= ?", slayer_seconds).count.size
  end

  def old_current(date) = Boss.without_art_content.covering(date).first || :none

  # ---- the data ----

  setup do
    Bosses::Seed.call
    @bosses = Boss.chronological.to_a
    @users = [ users(:onboarded), users(:new_user), User.create!(hca_uid: "ident!parity-#{SecureRandom.hex(4)}", time_zone: "UTC", created_at: 1.year.ago) ]
    # Two bosses have fallen, one of them with ships that landed after the defeat but inside its week.
    @bosses[0].update_columns(defeated_at: Time.utc(2026, 11, 15, 9))
    @bosses[1].update_columns(defeated_at: Time.utc(2026, 11, 24, 18))
    build_ships
  end

  def build_ships
    @bosses.each_with_index do |boss, index|
      from = boss.starts_on.in_time_zone("UTC")
      to = (boss.ends_on + 1).in_time_zone("UTC")
      instants = [ from, from + 1.second, from - 0.000001, from + 3.days, to - 1.second, to - 0.000001, to, to + 1.second ]
      instants.each_with_index do |at, n|
        user = @users[(index + n) % @users.size]
        ship_damage(user, 1_000 + (n * 111) + (index * 7), on: at)
        ship_damage(user, 5_000 * (n + 1), on: at + 1.minute, status: "approved", approved_seconds: 2_000 * (n + 1)) if n.even?
        ship_damage(user, 300, on: at, status: %w[rejected withdrawn draft].sample(random: Random.new(n))) if n < 4
      end
      # After the defeat but inside the week: counted for that boss, as it has always been.
      ship_damage(@users[0], 1_800 * 3, on: boss.starts_on.in_time_zone("UTC") + 5.days) if index < 2
    end
    ship_damage(@users[1], 777, on: @bosses.first.starts_on.in_time_zone("UTC") - 1.second) # one second before the first boss
  end

  def assert_parity(bosses, label)
    bosses.each do |boss|
      assert_equal old_week_times(boss), boss.reload.window, "#{label}: window of #{boss.name}"
      assert_equal old_ships_in(boss).order(:id).pluck(:id), Bosses::Damage.ships_in(boss).order(:id).pluck(:id), "#{label}: ships in #{boss.name}"
      assert_equal old_damage(boss), Bosses::Damage.for(boss), "#{label}: damage of #{boss.name}"
      @users.each { |user| assert_equal old_damage_for_user(boss, user), Bosses::Damage.for_user(boss, user), "#{label}: #{boss.name} damage of one player" }
    end
    [ 1, 1_800, 3_600, 10_000, 20_000, 100_000 ].each do |threshold|
      @users.each do |user|
        assert_equal old_slain_count(user, threshold), Bosses::Damage.slain_count(user, slayer_seconds: threshold), "#{label}: slain count at #{threshold}"
      end
    end
  end

  def hourly_instants
    start = (@bosses.first.starts_on - 2).in_time_zone("UTC")
    stop = (@bosses.last.ends_on + 3).in_time_zone("UTC")
    (start.to_i..stop.to_i).step(3600).map { |epoch| Time.at(epoch).utc }
  end

  test "every seeded boss has exactly the old window, ships, damage and slayer counts" do
    assert_equal 4, @bosses.size
    @bosses.each { |boss| assert_nil [ boss.spawned_at, boss.closed_at ].compact.first }
    assert_operator Ship.where(status: Ship::WINDOW_STATUSES).count, :>, 20
    assert_parity(@bosses, "seeded")
  end

  test "the live boss at every hour of the run is the boss whose calendar week it is, and Current.for is unchanged" do
    hourly_instants.each do |at|
      assert_equal Boss.covering(at.to_date).pluck(:id), Boss.live_at(at).pluck(:id), "live_at #{at.iso8601}"
    end
    (@bosses.first.starts_on - 3..@bosses.last.ends_on + 3).each do |date|
      assert_equal old_current(date), Bosses::Current.for(date), "Current.for #{date}"
      assert_equal old_current(date), Bosses::Current.at(date.in_time_zone("UTC") + 9.hours), "Current.at #{date}"
    end
  end

  test "the boundary instants: a ship at the start belongs to the boss, one a microsecond before to the one before, at the end to the next" do
    first, second = @bosses
    at_start = ship_damage(@users[0], 10, on: second.starts_on.in_time_zone("UTC"))
    before = ship_damage(@users[0], 10, on: second.starts_on.in_time_zone("UTC") - 0.000001)
    assert_includes Bosses::Damage.ships_in(second).pluck(:id), at_start.id
    assert_not_includes Bosses::Damage.ships_in(first).pluck(:id), at_start.id
    assert_includes Bosses::Damage.ships_in(first).pluck(:id), before.id
    assert_not_includes Bosses::Damage.ships_in(second).pluck(:id), before.id
  end

  test "spawning a different pair of bosses leaves the old ones exactly as they were" do
    first_new = make_boss(starts_on: Date.new(2026, 12, 11), hp_seconds: 3_600, name: "New one")
    second_new = make_boss(starts_on: Date.new(2026, 12, 18), hp_seconds: 3_600, name: "New two")
    kill = ship_damage(@users[0], 3_600, on: Time.utc(2026, 12, 12, 10))
    travel_to(Time.utc(2026, 12, 12, 10, 0, 1)) { Bosses::CheckDefeat.for_ship(kill) }

    assert_predicate first_new.reload, :defeated?
    assert_not_nil second_new.reload.spawned_at, "the new pair really did spawn"
    assert_equal first_new.closed_at, second_new.spawned_at

    assert_parity(@bosses, "after a spawn elsewhere") # every seeded boss: every number the same as before
    # The boss that fell and closed is cut at the spawn instant, and only it.
    assert_equal first_new.starts_on.in_time_zone("UTC"), first_new.window.begin
    assert_equal first_new.closed_at, first_new.window.end
  end
end
