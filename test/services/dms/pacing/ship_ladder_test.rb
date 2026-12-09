require "test_helper"
require_relative "../../../support/pacing_helper"

class Dms::Pacing::ShipLadderTest < ActiveSupport::TestCase
  include PacingHelper

  SAT = Time.utc(2026, 12, 12, 14, 0) # a Saturday

  setup do
    seed_pacing
    @user = pacing_player
    travel_to SAT
  end

  teardown { travel_back }

  test "smoke: the ship clock and the line come from the presenter and the game config" do
    coded(@user, from: SAT - 5.hours, minutes: 275)
    state = Dms::Pacing::State.new(@user, now: SAT)
    assert_equal 275 * 60, state.ship_clock
    assert state.can_ship?
  end
end
