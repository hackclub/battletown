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
end
