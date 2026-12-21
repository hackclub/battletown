require "test_helper"

# The one needed-hours rule (Pace::Needed): pure sums, so everything here is plain numbers and dates.
class Pace::NeededTest < ActiveSupport::TestCase
  N = Pace::Needed
  TODAY = Date.new(2026, 12, 10)
  ENDS = Date.new(2026, 12, 31) # 22 days left, today included
  HOUR = 3600

  def needed(hours, chosen: 60, today: TODAY, ends_on: ENDS, **options)
    N.call(seconds_left: hours * HOUR, chosen_minutes: chosen, today: today, ends_on: ends_on, **options)
  end

  test "the grid is the saveable paces" do
    assert_equal User::PACES, N::GRID
    assert_equal [ 15, 30, 45, 60, 90, 120, 180, 240, 300 ], N::GRID
  end

  test "reached: nothing left to earn needs nothing, whatever the pace or the date" do
    result = needed(0)
    assert_equal :reached, result.state
    assert_nil result.minutes
    assert_nil result.eta_date
    assert result.chosen_reaches
    assert_equal :reached, needed(-5).state, "never negative"
    assert_equal :reached, needed(0, today: ENDS + 3).state, "even after the program is over"
  end

  test "on the chosen pace: it is used while it gets the prize there, even with a slower one on the grid" do
    result = needed(18, chosen: 60) # 18 hours in 22 days: 60 a day is 18 days
    assert_equal [ :on_chosen, 60, true, 22 ], [ result.state, result.minutes, result.chosen_reaches, result.days_left ]
    assert_equal TODAY + 17, result.eta_date, "today is day one"
    assert_equal ENDS, result.ends_on

    assert_equal [ :on_chosen, 120 ], needed(18, chosen: 120).then { |r| [ r.state, r.minutes ] }, "a faster pace than needed stays the chosen one"
    assert_equal [ :on_chosen, 45 ], needed(16, chosen: 45).then { |r| [ r.state, r.minutes ] }, "16 hours at 45 a day is 22 days: exactly in time"
  end

  test "raised: a chosen pace that is too slow gives way to the lowest grid pace that works" do
    result = needed(18, chosen: 30) # 36 days at 30 a day
    assert_equal :raised, result.state
    assert_equal 60, result.minutes, "18 h in 22 days is 49.1 a day: not 45, so 60"
    assert_not result.chosen_reaches
    assert_equal 30, result.chosen_minutes
    assert_equal TODAY + 17, result.eta_date

    assert_equal 45, needed(16, chosen: 15).minutes, "16 h in 22 days is 43.6 a day: 45 is on the grid"
    assert_equal 90, needed(30, chosen: 60).minutes
    assert_equal 15, needed(5, chosen: nil).minutes, "no pace chosen: the lowest that works"
  end

  test "out of reach: nothing on the grid works, and the biggest pace stands in" do
    result = needed(120, chosen: 60) # 6.5 hours a day needed
    assert_equal [ :out_of_reach, 300, false ], [ result.state, result.minutes, result.chosen_reaches ]
    assert_equal TODAY + 23, result.eta_date, "24 days at 300 a day: past the end of the program"
  end

  test "boundary: exactly reaching on the last day" do
    # 22 days at 60 a day is exactly 22 hours: the prize lands on the last day itself
    exact = needed(22, chosen: 60)
    assert_equal :on_chosen, exact.state
    assert_equal ENDS, exact.eta_date

    one_more_minute = N.call(seconds_left: 22 * HOUR + 1, chosen_minutes: 60, today: TODAY, ends_on: ENDS)
    assert_equal [ :raised, 90 ], [ one_more_minute.state, one_more_minute.minutes ], "a second more than 22 hours needs a 23rd day at 60"
    assert_equal ENDS + 1, N.eta(22 * HOUR + 1, 60, from: TODAY)
  end

  test "boundary: the last day of the program has one day to do it" do
    result = needed(2, chosen: 60, today: ENDS)
    assert_equal 1, result.days_left
    assert_equal [ :raised, 120 ], [ result.state, result.minutes ]
    assert_equal ENDS, result.eta_date
    assert_equal :out_of_reach, needed(6, chosen: 60, today: ENDS).state
  end

  test "boundary: after the program ends nothing reaches" do
    result = needed(1, chosen: 60, today: ENDS + 1)
    assert_equal 0, result.days_left
    assert_equal [ :out_of_reach, 300, false ], [ result.state, result.minutes, result.chosen_reaches ]
    assert_not N.reaches?(HOUR, 300, 0)
    assert_not N.reaches?(HOUR, 300, -4)
    assert_equal [], N.reaching(seconds_left: HOUR, today: ENDS + 9, ends_on: ENDS)
  end

  test "no end date: the stand-in length stands in, and with no length at all every pace reaches" do
    stand_in = Onboarding::DailyTime.program_config[:program_length_stand_in_days]
    result = needed(30, chosen: 60, ends_on: nil)
    assert_equal stand_in, result.days_left
    assert_nil result.ends_on
    assert_equal [ :on_chosen, 60 ], [ result.state, result.minutes ], "30 hours in the 30 stand-in days is exactly 60 a day"
    assert_equal :raised, needed(31, chosen: 60, ends_on: nil).state
    assert_equal stand_in, N.program_days(today: TODAY, ends_on: nil)

    assert N.reaches?(10_000 * HOUR, 15, nil), "no length at all: no limit"
    unlimited = N.call(seconds_left: 1000 * HOUR, chosen_minutes: 15, days_left: nil, today: TODAY)
    assert_equal [ :on_chosen, 15 ], [ unlimited.state, unlimited.minutes ]
  end

  test "reaches? compares the days a pace needs with the days left, and never divides by nothing" do
    assert N.reaches?(10 * HOUR, 60, 10)
    assert_not N.reaches?(11 * HOUR, 60, 10)
    [ 0, -5, nil, "60" ].each { |minutes| assert_not N.reaches?(HOUR, minutes, 10), minutes.inspect }
  end

  test "eta counts today as day one, or tomorrow once today is done" do
    assert_equal TODAY, N.eta(30 * 60, 60, from: TODAY), "half an hour at an hour a day: today"
    assert_equal TODAY + 4, N.eta(5 * HOUR, 60, from: TODAY)
    assert_equal TODAY + 5, N.eta(5 * HOUR, 60, from: TODAY, today_done: true)
    assert_nil N.eta(0, 60, from: TODAY)
    assert_nil N.eta(HOUR, 0, from: TODAY)
    assert_nil N.eta(HOUR, nil, from: TODAY)
  end

  test "reaching: the grid paces that work, the whole grid with nothing to earn" do
    assert_equal [ 60, 90, 120, 180, 240, 300 ], N.reaching(seconds_left: 18 * HOUR, today: TODAY, ends_on: ENDS).select { |m| m >= 60 }
    assert_equal [ 45, 60, 90, 120, 180, 240, 300 ], N.reaching(seconds_left: 16 * HOUR, today: TODAY, ends_on: ENDS)
    assert_equal N::GRID, N.reaching(seconds_left: 0, today: TODAY, ends_on: ENDS)
    assert_equal [ 100 ], N.reaching(seconds_left: HOUR, today: TODAY, ends_on: ENDS, grid: [ 100 ])
  end

  test "lowest: the smallest grid pace in the days, nil when none or when nothing is left" do
    assert_equal 60, N.lowest(18 * HOUR, 22)
    assert_nil N.lowest(120 * HOUR, 22)
    assert_nil N.lowest(0, 22)
    assert_nil N.lowest(HOUR, 0)
    assert_equal 15, N.lowest(HOUR, nil)
    assert_equal 30, N.lowest(HOUR * 5, 10, grid: [ 300, 30, 60 ]), "any order"
  end

  test "options: what reaches, the one pace just short of it, and the player's own, with the dates" do
    rows = N.options(seconds_left: 18 * HOUR, chosen_minutes: 30, today: TODAY, ends_on: ENDS)
    assert_equal [ 30, 45, 60, 90, 120, 180, 240, 300 ], rows.map(&:minutes)
    by = rows.index_by(&:minutes)
    assert_not by[30].reaches
    assert by[30].chosen
    assert_not by[45].reaches, "45 a day is 24 days: one pace short of the cheapest that works"
    assert by[60].reaches
    assert by[60].effective
    assert_equal [ false ], rows.reject { |row| row.minutes == 60 }.map(&:effective).uniq
    assert_equal TODAY + 17, by[60].eta_date
    assert_equal TODAY + 23, by[45].eta_date, "a date past the end for a pace that will not make it"

    only_chosen_slower = N.options(seconds_left: 18 * HOUR, chosen_minutes: 60, today: TODAY, ends_on: ENDS)
    assert_equal [ 45, 60, 90, 120, 180, 240, 300 ], only_chosen_slower.map(&:minutes)
    assert_equal [ 60 ], only_chosen_slower.select(&:chosen).map(&:minutes)

    assert_equal [ 300 ], N.options(seconds_left: 130 * HOUR, chosen_minutes: 300, today: TODAY, ends_on: ENDS).map(&:minutes), "chosen is the biggest and nothing reaches: just it"
    assert_equal [ 300 ], N.options(seconds_left: 130 * HOUR, chosen_minutes: nil, today: TODAY, ends_on: ENDS).map(&:minutes), "nothing reaches: the biggest, too slow"
    assert_equal [], N.options(seconds_left: 0, chosen_minutes: 60, today: TODAY, ends_on: ENDS), "nothing to choose when it is all earned"
  end

  test "onboarding results are unchanged: the wrappers give what the old sums gave, for a fresh prize at full price" do
    dt = Onboarding::DailyTime
    random = Random.new(2026)
    old_reachable = lambda do |hours, minutes, days|
      next false unless minutes.is_a?(Numeric) && minutes.positive?
      next true unless days
      next false unless days.positive?

      (hours.to_r * 60 / minutes).ceil <= days
    end
    400.times do
      hours = [ random.rand(1..160), random.rand(1..1600) / 10.0, Rational(random.rand(1..500), 7) ].sample(random: random)
      ends = [ nil, TODAY + random.rand(-3..60) ].sample(random: random)
      days = dt.card_days(today: TODAY, ends_on: ends)
      raw = days&.positive? ? (hours.to_r * 60 / days).ceil : nil

      assert_equal dt::PACES.select { |m| old_reachable.call(hours, m, days) }, dt.offered_paces(hours, today: TODAY, ends_on: ends), "#{hours} h, #{ends}"
      expected = raw && dt::PACES.find { |pace| raw <= pace }
      actual = dt.minutes_a_day(hours, today: TODAY, ends_on: ends)
      expected ? assert_equal(expected, actual, "#{hours} h, #{ends}") : assert_nil(actual, "#{hours} h, #{ends}")
      dt::PACES.each { |m| assert_equal old_reachable.call(hours, m, days), dt.reachable?(hours, m, today: TODAY, ends_on: ends), "#{hours} h at #{m}" }
      assert_equal TODAY + ((hours.to_r * 60 / 60).ceil - 1), Onboarding::Story.date_at(hours, 60, from: TODAY), "#{hours} h"
    end
  end

  test "the onboarding pace for a time frame is the smallest stop that earns it, else the biggest" do
    story = Onboarding::Story
    stops = Onboarding::DailyTime::PACES
    assert_equal 60, story.pace_for("month", 30, stops, ends_on: ENDS, today: TODAY)
    assert_equal 300, story.pace_for("month", 400, stops, ends_on: ENDS, today: TODAY), "more than the biggest stop: the biggest"
  end
end
