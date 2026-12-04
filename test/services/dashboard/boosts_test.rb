require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

# Dashboard::Boosts: the earning line and the pop-up's streak, crew and merch groups, in words. Every number is the config's.
class Dashboard::BoostsTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  # A Saturday, midday UTC: the 14th is "today" for a UTC user (the event's first week started Friday the 13th).
  NOW = Time.utc(2026, 11, 14, 12)
  TODAY = Date.new(2026, 11, 14)

  setup do
    @user = build_user(created_on: TODAY - 30)
  end

  def code(dates, seconds: 900) = Array(dates).each { |date| add_hours(@user, date, seconds) }

  def boosts(now: NOW)
    Game::Settle.call(@user, through: now)
    Dashboard::Presenter.new(user: @user, now: now).boosts
  end

  # --- the earning line ---

  test "a new player earns the base and is told what the first streak step is worth" do
    result = boosts
    assert_equal "10 coins/hr", result.coins_text
    assert_equal [ "10 base", "+5% streak" ], result.pieces.map(&:text)
    assert_equal [ true, false ], result.pieces.map(&:active)
    assert_equal "Code 15 minutes more to add +5%.", result.raise_hint
  end

  test "day 14 and beyond with today counted: the top of the ramp, in the line" do
    code((TODAY - 20)..TODAY)
    result = boosts
    assert_equal "12 coins/hr", result.coins_text
    assert_equal [ "10 base", "+20% streak" ], result.pieces.map(&:text)
    assert_nil result.raise_hint
  end

  test "today not coded yet on a long streak: the streak part waits, so the line says the base" do
    code((TODAY - 20)..(TODAY - 1))
    result = boosts
    assert_equal "10 coins/hr", result.coins_text
    assert_equal false, result.pieces.last.active
    assert_equal "+20% streak", result.pieces.last.text
  end

  test "crew adds to the streak: only once a crewmate has coded, and not at all with the flag off" do
    mate = build_user(created_on: TODAY - 30)
    team = Team.create!(invite_token: Team.new_token, invite_expires_at: 1.day.from_now)
    TeamMembership.create!(team: team, user: @user, joined_at: TODAY - 10)
    TeamMembership.create!(team: team, user: mate, joined_at: TODAY - 10)
    code((TODAY - 20)..TODAY)
    assert_nil boosts.crew, "flag off"
    assert_equal [ "10 base", "+20% streak" ], boosts.pieces.map(&:text)

    with_feature(:team) do
      assert_equal [ "10 base", "+20% streak", "+5% crew" ], boosts.pieces.map(&:text)
      assert_equal 12, boosts.rate.coins_per_hour, "nobody else has coded: the crew part is locked"
      assert boosts.crew.waiting_on_crewmates?
      assert_equal "+5% more once a crewmate codes today.", boosts.raise_hint

      add_hours(mate, TODAY, 900)
      assert_equal 13, boosts.rate.coins_per_hour # 25% of 10 is 2.5, a half rounds up
      assert boosts.crew.unlocked?
    end
  end

  # --- the streak card ---

  test "streak day 0: no streak, with what the first day is worth" do
    streak = boosts.streak
    assert_equal :empty, streak.state
    assert_equal "No streak yet", streak.headline
    assert_nil streak.today_text
    assert_equal "Code 15 minutes more to start a streak and earn +5% today.", streak.counted_text
    assert_equal "20% max at day 14", streak.next_text
  end

  test "streak day 1 once today counts, with tomorrow's step up and the cap" do
    code(TODAY)
    streak = boosts.streak
    assert_equal :active, streak.state
    assert_equal "1 day in a row", streak.headline
    assert_equal "Today's bonus: +5%", streak.today_text
    assert_equal "Today has counted.", streak.counted_text
    assert_equal "+7% tomorrow, 20% max at day 14", streak.next_text
  end

  test "mid-ramp, not counted yet today: the minutes left to keep the streak" do
    code((TODAY - 3)..(TODAY - 1))
    code(TODAY, seconds: 360)
    streak = boosts.streak
    assert_equal :active, streak.state
    assert_equal "Code 9 minutes more to keep your streak and earn +9.2% today.", streak.counted_text
    assert_equal false, streak.counted
    assert_nil streak.today_text
  end

  test "day 14 or more says it is at the max" do
    code((TODAY - 20)..TODAY)
    streak = boosts.streak
    assert_equal "21 days in a row", streak.headline
    assert_equal "At the 20% max. Keep it going.", streak.next_text
  end

  test "a freeze ready, then used with a count of coding days until it is back" do
    code((TODAY - 3)..(TODAY - 1))
    assert_equal "1 freeze ready", boosts.streak.freeze_text
    assert boosts.streak.freeze_ready
    assert_match(/saves your streak the first day you miss/, boosts.streak.freeze_help)

    spent = build_user(created_on: TODAY - 30)
    [ TODAY - 5, TODAY - 4, TODAY - 2, TODAY - 1 ].each { |date| add_hours(spent, date, 900) } # the 11th is missed and the freeze covers it, then two days count
    Game::Settle.call(spent, through: NOW)
    result = Dashboard::Presenter.new(user: spent, now: NOW).boosts
    assert_equal false, result.streak.freeze_ready
    assert_equal "Freeze back after 5 days of coding in a row", result.streak.freeze_text
  end

  test "a broken streak says what was lost and how fast it ramps back" do
    code((TODAY - 8)..(TODAY - 5)) # four days, then the freeze covers one miss and the next miss breaks it
    streak = boosts.streak
    assert_equal :broken, streak.state
    assert_equal "Streak broken", streak.headline
    assert_match(/You lost a 4-day streak\. A new one starts at \+5% on day 1 and is back to the 20% max by day 14\./, streak.broken_text)
  end

  test "every number is read from the config" do
    original = Game::Config.current
    Game::Config.instance_variable_set(:@current, original.with(ramp_bps: [ 1000, 2500 ].freeze))
    code(TODAY)
    streak = boosts.streak
    assert_equal "Today's bonus: +10%", streak.today_text
    assert_equal "+25% tomorrow, 25% max at day 2", streak.next_text
  ensure
    Game::Config.instance_variable_set(:@current, original)
  end

  # --- the merch card ---

  test "free merch is a separate line, only with the flag on, and never part of the coins an hour" do
    assert_nil boosts.merch_line
    with_feature(:merch_track) do
      result = boosts
      assert_equal "+ free merch this week", result.merch_line
      assert_equal "10 coins/hr", result.coins_text
      assert_equal "Week 1 sticker", result.merch.status.item.name
    end
  end

  test "next week's teaser names the next item and hides itself past the last week" do
    with_feature(:merch_track) do
      teaser = boosts.merch_teaser
      assert_equal "Week 2 keychain", teaser.item.name
      assert_equal Date.new(2026, 11, 20), teaser.starts_on
    end
    with_feature(:merch_track) do
      last = Dashboard::Presenter.new(user: @user, now: Time.utc(2026, 12, 4, 12)).boosts # week 4 is the last item
      assert_nil last.merch_teaser
    end
  end
end
