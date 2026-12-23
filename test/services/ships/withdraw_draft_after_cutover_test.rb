require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/ships_test_support"

# Throwing away a draft stamps `submitted_at` on a ship that never had a boss (ships_submitted_at_check wants it on every non-draft ship). The
# contract release (plan 9.4) must therefore look for ships that COUNT (submitted or approved) without a boss, the exact rows its new
# ships_boss_on_new_ships_check refuses, and not for "any ship with a submitted_at": a discarded draft must never block release 2.
class Ships::WithdrawDraftAfterCutoverTest < ActiveSupport::TestCase
  include BossesHelper
  include ShipsTestSupport

  CUTOVER = Time.utc(2026, 11, 20, 12)

  # The release's precondition, and its check, as the plan words them.
  RELEASE_2_PRECONDITION = "status IN ('submitted','approved') AND boss_id IS NULL AND submitted_at >= '2026-11-20 12:00:00'".freeze
  RELEASE_2_CHECK = "status NOT IN ('submitted','approved') OR boss_id IS NOT NULL OR submitted_at < '2026-11-20 12:00:00'".freeze

  test "a draft thrown away after the cutover is withdrawn, has no boss, and does not trip release 2's precondition or its check" do
    make_boss
    user = users(:onboarded)
    draft = ship_damage(user, HOUR, status: "draft")
    travel_to CUTOVER + 1.day do
      assert Ships::Withdraw.call(ship: draft)
    end

    draft.reload
    assert_equal "withdrawn", draft.status
    assert_not_nil draft.submitted_at, "ships_submitted_at_check requires it, which is why the precondition cannot look at submitted_at alone"
    assert_nil draft.boss_id
    assert_empty Ship.where(RELEASE_2_PRECONDITION), "the precondition counts only ships that submit or approve without a boss"
    assert_empty Ship.where.not(RELEASE_2_CHECK), "the check the release adds accepts the withdrawn draft"
  end

  test "the precondition still catches what it is for: a submitted ship without a boss after the cutover" do
    make_boss
    orphan = ship_damage(users(:onboarded), HOUR, on: CUTOVER + 1.day, boss: nil)

    assert_equal [ orphan ], Ship.where(RELEASE_2_PRECONDITION).to_a
    assert_equal [ orphan ], Ship.where.not(RELEASE_2_CHECK).to_a
  end
end
