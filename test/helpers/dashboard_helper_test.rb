require "test_helper"

# The words the redesigned dashboard's calendar and strip put in front of a player (DashboardHelper), checked on stand-in numbers.
class DashboardHelperTest < ActionView::TestCase
  Needed = Struct.new(:state, :minutes, :chosen_minutes, :eta_date, :ends_on)
  Plan = Struct.new(:needed, :hours_to_go) do
    def reached? = false
  end
  Prize = Struct.new(:name)

  test "the raised lead names the program's end when there is one, and never ends on a bare 'by'" do
    prize = Prize.new("T-shirt")
    with_end = Plan.new(Needed.new(:raised, 90, 60, Date.new(2026, 12, 30), Date.new(2026, 12, 31)), 5)
    assert_includes calendar_lead(with_end, prize).last, "which would not make it by 31 Dec."
    without_end = Plan.new(Needed.new(:raised, 90, 60, Date.new(2026, 12, 30), nil), 5)
    second = calendar_lead(without_end, prize).last
    assert_includes second, "which would not make it. 1 hour 30 minutes a day is the least that does."
    assert_not_includes second, " by ."
  end
end
