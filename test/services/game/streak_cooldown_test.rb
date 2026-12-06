require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

# The streak cooldown (streaks.cooldown_hours): a day counts only when its quick mark came at least 5 hours after the previous counted
# day's mark. Pure calculator cases first, then Settle and Dashboard::Streaks reading the same DayMark rows.
class Game::StreakCooldownTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  Calc = Game::StreakCalculator
  QUICK = 900

  def at(day, hour, minute = 0) = Time.utc(2026, 11, day, hour, minute)

  def replay(*days) = Calc.replay(days.map { |seconds, mark| Calc::Day.new(raw_seconds: seconds, mark_at: mark) })

  test "the cooldown is five hours in config, next to the quick mark" do
    assert_equal 5 * 3600, Game::Config.current.cooldown_seconds
    assert_equal 15 * 60, Game::Config.current.quick_seconds
  end

  test "coding at 10am one day and 5pm the next keeps the streak" do
    results = replay([ QUICK, at(1, 10) ], [ QUICK, at(2, 17) ])
    assert_equal [ true, true ], results.map(&:quick_met)
    assert_equal [ 1, 2 ], results.map { |r| r.state.streak_15 }
  end

  test "11:45pm then 12:05am: the second day does not count" do
    results = replay([ QUICK, at(1, 23, 45) ], [ QUICK, at(2, 0, 5) ])
    assert_equal [ true, false ], results.map(&:quick_met)
    assert_equal [ 1, 1 ], results.map { |r| r.state.streak_15 }, "the miss is covered by the freeze, as any missed day"
    assert results.last.freeze_used
  end

  test "the second day counts from five hours after the first mark, and not a minute before" do
    assert replay([ QUICK, at(1, 23, 45) ], [ QUICK, at(2, 4, 45) ]).last.quick_met
    assert_not replay([ QUICK, at(1, 23, 45) ], [ QUICK, at(2, 4, 44) ]).last.quick_met
  end

  test "a day whose only coding is inside the cooldown is a missed day, with the freeze rules as usual" do
    results = replay([ QUICK, at(1, 23, 45) ], [ QUICK, at(2, 0, 30) ], [ QUICK, at(3, 0, 10) ])
    # Day 2 is blocked (freeze used). Day 3 is measured against day 1's mark (the last counted one), so it counts.
    assert_equal [ true, false, true ], results.map(&:quick_met)
    assert_equal [ 1, 1, 2 ], results.map { |r| r.state.streak_15 }
    assert_equal [ false, true, false ], results.map(&:freeze_used)
  end

  test "a blocked day with no freeze left resets the streak" do
    state = Calc::State.new(streak_15: 3, goal_streak: 0, freeze_available: false, days_since_freeze: 0, last_mark_at: at(1, 23, 45))
    result = Calc.step(state, Calc::Day.new(raw_seconds: 4000, mark_at: at(2, 0, 5)))
    assert_not result.quick_met
    assert_equal 0, result.state.streak_15
    assert result.goal_met, "the goal streak is not part of the cooldown"
  end

  test "a day with no mark instant satisfies the cooldown, and a counted day with none clears it for the next" do
    assert replay([ QUICK, at(1, 23, 45) ], [ QUICK, nil ]).last.quick_met
    assert_equal [ true, true ], replay([ QUICK, nil ], [ QUICK, at(2, 0, 5) ]).map(&:quick_met)
    assert_equal [ true, true ], Calc.replay([ QUICK, QUICK ]).map(&:quick_met), "bare seconds, as before"
  end

  test "a cooldown of zero turns it off" do
    config = Game::Config.current.with(cooldown_seconds: 0)
    days = [ Calc::Day.new(raw_seconds: QUICK, mark_at: at(1, 23, 45)), Calc::Day.new(raw_seconds: QUICK, mark_at: at(2, 0, 5)) ]
    results = Calc.replay(days, config: config)
    assert_equal [ true, true ], results.map(&:quick_met)
    assert_nil Calc.cooldown_ends_at(results.last.state, config: config)
  end

  test "cooldown_ends_at is the last counted mark plus five hours" do
    state = replay([ QUICK, at(1, 23, 15) ]).last.state
    assert_equal at(2, 4, 15), Calc.cooldown_ends_at(state)
    assert_nil Calc.cooldown_ends_at(Calc.initial_state)
  end

  test "a blocked day is a missed day even with a mark-sized total" do
    state = Calc::State.new(streak_15: 2, goal_streak: 0, freeze_available: false, days_since_freeze: 0, last_mark_at: at(1, 23, 15))
    assert_not Calc.step(state, Calc::Day.new(raw_seconds: 2400, blocked: true)).quick_met
  end

  def mark(date, time) = DayMark.create!(user: @user, local_date: date, reached_at: time, source: "sync")

  def settle_through(day) = Game::Settle.call(@user, through: Time.utc(2026, 11, day, 12))

  test "Settle and the dashboard snapshot agree: marks 11:45pm and 12:05am make the second day a miss, stored with the last counted mark" do
    @user = build_user(created_on: Date.new(2026, 11, 1))
    add_hours(@user, Date.new(2026, 11, 1), QUICK)
    add_hours(@user, Date.new(2026, 11, 2), QUICK)
    mark(Date.new(2026, 11, 1), at(1, 23, 45))
    mark(Date.new(2026, 11, 2), at(2, 0, 5))

    live = Dashboard::Streaks.call(user: @user, today: Date.new(2026, 11, 3))
    settle_through(3)
    rows = DailyResult.where(user_id: @user.id).chronological.to_a

    assert_equal [ true, false ], rows.map(&:quick_met)
    assert_equal [ at(1, 23, 45), at(1, 23, 45) ], rows.map(&:last_mark_at)
    assert_equal rows.last.streak_15, live.carried_quick, "the snapshot, folded from the same inputs before anything settled, matches the stored rows"
    assert_equal [ false, true ], rows.map(&:freeze_used)
    assert_equal at(2, 4, 45), live.cooldown_ends_at
  end

  test "10am then 5pm the next day keeps the streak in Settle and in the snapshot" do
    @user = build_user(created_on: Date.new(2026, 11, 1))
    [ 1, 2 ].each { |day| add_hours(@user, Date.new(2026, 11, day), QUICK) }
    mark(Date.new(2026, 11, 1), at(1, 10))
    mark(Date.new(2026, 11, 2), at(2, 17))
    live = Dashboard::Streaks.call(user: @user, today: Date.new(2026, 11, 3))
    settle_through(3)
    assert_equal [ 1, 2 ], DailyResult.where(user_id: @user.id).chronological.map(&:streak_15)
    assert_equal 2, live.carried_quick
  end

  test "history with no marks counts as before" do
    @user = build_user(created_on: Date.new(2026, 11, 1))
    [ 1, 2, 3 ].each { |day| add_hours(@user, Date.new(2026, 11, day), QUICK) }
    settle_through(4)
    assert_equal [ 1, 2, 3 ], DailyResult.where(user_id: @user.id).chronological.map(&:streak_15)
    assert_equal [ nil, nil, nil ], DailyResult.where(user_id: @user.id).chronological.map(&:last_mark_at)
  end

  test "today only counts once its mark is clear of the cooldown" do
    @user = build_user(created_on: Date.new(2026, 11, 1))
    add_hours(@user, Date.new(2026, 11, 1), QUICK)
    add_hours(@user, Date.new(2026, 11, 2), QUICK)
    mark(Date.new(2026, 11, 1), at(1, 23, 45))
    mark(Date.new(2026, 11, 2), at(2, 0, 5))
    settle_through(2)
    snapshot = Dashboard::Streaks.call(user: @user, today: Date.new(2026, 11, 2))
    assert_not snapshot.quick_today_met
    assert_equal 1, snapshot.quick_days
  end

  test "coding 11:00pm to 12:30am, then again at 5pm, counts the second day (a blocked day until the 5pm coding reaches the mark)" do
    @user = build_user(created_on: Date.new(2026, 11, 1))
    add_hours(@user, Date.new(2026, 11, 1), 900)
    add_hours(@user, Date.new(2026, 11, 2), 2400)
    mark(Date.new(2026, 11, 1), at(1, 23, 15))
    blocked = DayMark.create!(user: @user, local_date: Date.new(2026, 11, 2), reached_at: nil, source: "heartbeats")
    assert_not Dashboard::Streaks.call(user: @user, today: Date.new(2026, 11, 2)).quick_today_met, "12:15am, inside the cooldown, does not count"
    assert_equal at(2, 4, 15), Dashboard::Streaks.call(user: @user, today: Date.new(2026, 11, 2)).cooldown_ends_at

    blocked.update!(reached_at: at(2, 17, 15)) # the 5pm coding reached 15 minutes after 4:15am
    assert Dashboard::Streaks.call(user: @user, today: Date.new(2026, 11, 2)).quick_today_met
    settle_through(3)
    assert_equal [ 1, 2 ], DailyResult.where(user_id: @user.id).chronological.map(&:streak_15)
  end

  test "the same night owl who never codes after the cooldown loses the day" do
    @user = build_user(created_on: Date.new(2026, 11, 1))
    add_hours(@user, Date.new(2026, 11, 1), 900)
    add_hours(@user, Date.new(2026, 11, 2), 2400)
    mark(Date.new(2026, 11, 1), at(1, 23, 15))
    DayMark.create!(user: @user, local_date: Date.new(2026, 11, 2), reached_at: nil, source: "heartbeats")
    settle_through(3)
    assert_equal [ true, false ], DailyResult.where(user_id: @user.id).chronological.map(&:quick_met)
  end

  test "the dashboard says when the next streak day opens while the cooldown is running, and the bar tick is not done" do
    @user = build_user(created_on: Date.new(2026, 10, 20))
    add_hours(@user, Date.new(2026, 11, 1), 900)
    add_hours(@user, Date.new(2026, 11, 2), 1200)
    mark(Date.new(2026, 11, 1), at(1, 23, 45))
    DayMark.create!(user: @user, local_date: Date.new(2026, 11, 2), reached_at: nil, source: "heartbeats")
    presenter = Dashboard::Presenter.new(user: @user, now: at(2, 1))

    assert_not presenter.today.quick_met
    assert_equal "Next streak day opens at 4:45am", presenter.today.quick_text
    assert_includes presenter.quick_streak.message, "Next streak day opens at 4:45am"
  end

  test "the streak line is set only while today's streak day cannot count yet" do
    @user = build_user(created_on: Date.new(2026, 10, 20))
    add_hours(@user, Date.new(2026, 11, 1), 900)
    add_hours(@user, Date.new(2026, 11, 2), 1200)
    mark(Date.new(2026, 11, 1), at(1, 23, 45))
    blocked = DayMark.create!(user: @user, local_date: Date.new(2026, 11, 2), reached_at: nil, source: "heartbeats")
    assert_equal "Next streak day opens at 4:45am", Dashboard::Presenter.new(user: @user, now: at(2, 1)).today.streak_line
    assert_equal "15 more minutes for today's streak day", Dashboard::Presenter.new(user: @user, now: at(2, 6)).today.streak_line
    blocked.update!(reached_at: at(2, 6, 10))
    assert_nil Dashboard::Presenter.new(user: @user, now: at(2, 7)).today.streak_line
  end
end
