require "test_helper"
require_relative "../../support/bosses_helper"

# The cutover's merch-claim backfill against a week somebody already holds. During the rolling deploy an old pod writes a claim with a boss
# and no week, and a new pod (which looks claims up by week and cannot see it) takes a second claim for the same person and week.
class Bosses::CutoverClaimConflictTest < ActiveSupport::TestCase
  include BossesHelper

  NOW = Time.utc(2026, 12, 1, 12)
  WEEK = Date.new(2026, 11, 27)

  def connection = ActiveRecord::Base.connection

  def legacy_boss(starts_on: WEEK)
    row = { name: "Legacy", hp: 500, hp_per_hour_milli: 1000, number: 1, spawned_at: starts_on.in_time_zone("UTC"), starts_on: starts_on,
            ends_on: starts_on + 6, hp_seconds: 500 * 3600, art_key: "placeholder", created_at: NOW, updated_at: NOW }
    quoted = row.values.map { |value| connection.quote(value) }.join(", ")
    Boss.find(connection.execute("INSERT INTO bosses (#{row.keys.join(', ')}) VALUES (#{quoted}) RETURNING id").getvalue(0, 0).to_i)
  end

  def claim(user, boss_id:, week:, item: "sticker")
    connection.execute("INSERT INTO merch_claims (user_id, boss_id, week_starts_on, item_key, item_name, status, claimed_at, created_at, updated_at) " \
                       "VALUES (#{user.id}, #{boss_id || 'NULL'}, #{week ? connection.quote(week) : 'NULL'}, #{connection.quote(item)}, 'Item', 'requested', now(), now(), now()) RETURNING id").getvalue(0, 0).to_i
  end

  def row(id) = connection.select_one("SELECT boss_id, week_starts_on, item_key, status FROM merch_claims WHERE id = #{id}")

  test "an old pod's claim and a new pod's claim for the same week do not make the cutover fail: the week holder keeps it, the duplicate is left as written and counted" do
    user = users(:onboarded)
    legacy = legacy_boss
    old_pod = claim(user, boss_id: legacy.id, week: nil, item: "sticker")
    new_pod = claim(user, boss_id: nil, week: WEEK, item: "hoodie")

    result = nil
    assert_nothing_raised { result = Bosses::Cutover.call(now: NOW) }

    assert_equal [ 0, 1 ], [ result.claims_backfilled, result.claims_conflicting ]
    assert_equal 1, Boss.live.count, "the chain still started"
    assert_equal [ nil, WEEK, "hoodie" ], row(new_pod).values_at("boss_id", "week_starts_on", "item_key"), "the claim that holds the week is untouched"
    assert_equal [ legacy.id, nil, "sticker" ], row(old_pod).values_at("boss_id", "week_starts_on", "item_key"), "the duplicate is kept as it was, nothing is lost"
  end

  test "a re-run with the conflict still there changes nothing and does not fail" do
    user = users(:onboarded)
    legacy = legacy_boss
    old_pod = claim(user, boss_id: legacy.id, week: nil)
    claim(user, boss_id: nil, week: WEEK)
    Bosses::Cutover.call(now: NOW)
    before = row(old_pod)

    result = Bosses::Cutover.call(now: NOW + 1.hour)

    assert_equal [ 0, 1 ], [ result.claims_backfilled, result.claims_conflicting ]
    assert_equal before, row(old_pod)
    assert_equal 2, connection.select_value("SELECT COUNT(*) FROM merch_claims WHERE user_id = #{user.id}").to_i, "neither claim was deleted"
  end

  test "claims without a conflict are still backfilled alongside a conflicting one, and other people's weeks do not collide" do
    user = users(:onboarded)
    other = users(:new_user)
    legacy = legacy_boss
    claim(user, boss_id: legacy.id, week: nil)
    claim(user, boss_id: nil, week: WEEK)
    fine = claim(other, boss_id: legacy.id, week: nil)

    result = Bosses::Cutover.call(now: NOW)

    assert_equal [ 1, 1 ], [ result.claims_backfilled, result.claims_conflicting ]
    assert_equal WEEK, row(fine)["week_starts_on"]
  end
end
