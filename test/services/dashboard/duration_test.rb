require "test_helper"

# Dashboard::Duration: the plain-words length of time the dashboard uses (it moved here from the boss card, which now speaks in HP).
class Dashboard::DurationTest < ActiveSupport::TestCase
  test "whole hours and minutes, rounded down, never more time than there is" do
    assert_equal "less than a minute", Dashboard::Duration.human(0)
    assert_equal "less than a minute", Dashboard::Duration.human(59)
    assert_equal "1 minute", Dashboard::Duration.human(60)
    assert_equal "1 minute", Dashboard::Duration.human(119)
    assert_equal "1 hour", Dashboard::Duration.human(3_600)
    assert_equal "2 hours 5 minutes", Dashboard::Duration.human((2 * 3_600) + (5 * 60) + 59)
    assert_equal "3 hours 1 minute", Dashboard::Duration.human((3 * 3_600) + 61)
  end

  test "compact: whole minutes rounded down, never below zero, the padded form for the ship bar" do
    assert_equal "0m", Dashboard::Duration.compact(59)
    assert_equal "0m", Dashboard::Duration.compact(-30)
    assert_equal "31m", Dashboard::Duration.compact(31 * 60 + 59)
    assert_equal "1h", Dashboard::Duration.compact(3_600)
    assert_equal "1h 15m", Dashboard::Duration.compact(3_600 + 15 * 60)
    assert_equal "2h 5m", Dashboard::Duration.compact(2 * 3_600 + 5 * 60)
    assert_equal "2h 05m", Dashboard::Duration.compact(2 * 3_600 + 5 * 60, pad: true)
    assert_equal "4h 30m", Dashboard::Duration.compact(4.5 * 3_600, pad: true)
  end
end
