require "test_helper"

class Ships::DeflationNoticeTest < ActiveSupport::TestCase
  H = 3600

  def notice(seconds, first_ship: false) = Ships::DeflationNotice.call(seconds: seconds, first_ship: first_ship)

  test "nothing before 4 hours, for either kind of ship" do
    [ false, true ].each do |first|
      n = notice(4 * H - 1, first_ship: first)
      assert_nil n.warning
      assert_empty n.notes
    end
  end

  test "from 4 hours the warning box says how long is left, worded by whether the full rate is at stake" do
    assert_equal "Ship within 1h more coding to keep the full 10 coins an hour. Hours past 5h earn less.", notice(4 * H).warning
    assert_equal "Ship within 1h more coding.", notice(4 * H, first_ship: true).warning
    assert_equal "Ship now, within 1m more coding to keep the full 10 coins an hour. Hours past 5h earn less.", notice(5 * H - 1).warning
    assert_equal "Ship within 31m more coding.", notice(4 * H + 29 * 60, first_ship: true).warning
    assert_equal "Ship now, within 30m more coding.", notice(4 * H + 30 * 60, first_ship: true).warning
    assert_equal "Ship within 45m more coding.", notice(4 * H + 15 * 60, first_ship: true).warning
    assert_empty notice(4 * H).notes
  end

  test "the warning is at 5 hours for every ship; a normal ship's already says what an hour earns" do
    assert_equal "Ship now! You've coded 5h since your last ship. Each extra hour earns fewer coins, down to 8 an hour.", notice(5 * H).warning
    assert_equal "Ship now! You've coded 5h 30m since your last ship. Each extra hour earns fewer coins, down to 8 an hour.", notice(5 * H + 1800).warning
    assert_empty notice(5 * H + 1800).notes, "the warning already says what an hour earns"
  end

  test "a normal ship past the fall earns a flat 8, and the quiet note says how to reset" do
    assert_equal "Ship now! You've coded 7h since your last ship. Each extra hour earns only 8 coins.", notice(7 * H).warning
    assert_equal [ "You're at 8 coins an hour now. Ship to reset to 10." ], notice(6 * H).notes
    assert_empty notice(6 * H - 1).notes
  end

  test "a first ship's 5 hour warning does not claim it earns less yet" do
    assert_equal "Ship now! You've coded 5h on this project. From 10h each hour earns less.", notice(5 * H, first_ship: true).warning
    assert_empty notice(10 * H, first_ship: true).notes, "exactly at the start of the fall it still earns the full rate"
  end

  test "inside a first ship's fall the note says what an hour earns, with the warning beside it" do
    n = notice(10 * H + 1800, first_ship: true)
    assert_equal "Ship now! You've coded 10h 30m on this project. Each extra hour earns fewer coins, down to 8 an hour.", n.warning
    assert_equal [ "You're earning about 9 coins an hour now, easing to 8 by 11h." ], n.notes
    assert_equal [ "You're at 8 coins an hour now. Ship to reset to 10." ], notice(11 * H, first_ship: true).notes
  end

  test "every number follows the config" do
    config = Game::Config.current.with(coins_per_hour: 20, deflation_start_seconds: 3 * H, first_ship_deflation_start_seconds: 6 * H,
                                       deflation_taper_seconds: 2 * H, ship_warning_seconds: 2 * H, deflation_multiplier_milli: 500)
    n = Ships::DeflationNotice.call(seconds: 4 * H, first_ship: false, config: config)
    assert_equal "Ship now! You've coded 4h since your last ship. Each extra hour earns fewer coins, down to 10 an hour.", n.warning
  end
end
