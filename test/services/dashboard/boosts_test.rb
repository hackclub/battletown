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

  # --- the headings and the tracks ---

  test "a new player: the streak heading is the first step's bonus and the track is empty" do
    result = boosts
    assert_equal "Streak +4%", result.streak_heading
    track = result.streak_track
    assert_equal 0, track.days
    assert_equal 0.0, track.fill_percent
    assert_equal [ 1, 3, 7, 14 ], track.milestones.map(&:day), "no streak: the next day is day 1, ahead of the fixed 3, 7 and 14"
    assert_equal [ 25.0, 50.0, 75.0, 100.0 ], track.milestones.map(&:position), "evenly spaced, not in proportion to the days"
    assert_equal [ false ] * 4, track.milestones.map(&:reached)
    assert_equal [ true, false, false, false ], track.milestones.map(&:next)
    assert_equal [ "+4%", "+5.8%", "+9.2%", "+15%" ], track.milestones.map(&:bonus_text), "one decimal at most: more days, a bigger bonus"
    assert_equal "0 days \u00b7 +0%", result.streak_summary
  end

  test "the header's percent never contradicts the markers: at least the last reached marker's, always below the next unreached one's" do
    rows = (1..16).map do |days|
      HourEntry.where(user_id: @user.id).delete_all
      DailyResult.where(user_id: @user.id).delete_all
      code((TODAY - (days - 1))..TODAY)
      result = boosts
      header = result.streak_summary[/\+([\d.]+)%/, 1].to_f
      marks = result.streak_track.milestones
      reached = marks.select(&:reached).map { |mark| mark.bonus_text[/[\d.]+/].to_f }.max || 0
      upcoming = marks.reject(&:reached).map { |mark| mark.bonus_text[/[\d.]+/].to_f }.min
      assert_operator header, :>=, reached, "#{days} days: header #{header}% under a reached marker (#{reached}%)"
      assert_operator header, :<, upcoming, "#{days} days: header #{header}% reaches the next marker (#{upcoming}%)" if upcoming
      [ days, result.streak_summary, reached, upcoming ]
    end
    puts rows.map(&:inspect) if ENV["PRINT_TABLE"]
  end

  test "the fill reaches the last marked day passed plus the share of the way to the next one" do
    code((TODAY - 4)..TODAY) # day 5: two of the four days from 3 to 7
    track = boosts.streak_track
    assert_equal 5, track.days
    assert_equal [ 3, 6, 7, 14 ], track.milestones.map(&:day), "the next day (6) sits between the fixed 3 and 7"
    assert_equal 41.67, track.fill_percent # 25% for day 3, then two of the three days to the next marked day (6) across the next 25%
    assert_equal [ true, false, false, false ], track.milestones.map(&:reached)
  end

  test "day 14 and beyond: the top of the ramp, a full bar, every marker reached" do
    code((TODAY - 20)..TODAY)
    result = boosts
    assert_equal "Streak +15%", result.streak_heading
    assert_equal 100.0, result.streak_track.fill_percent
    assert_equal [ 3, 7, 14 ], result.streak_track.milestones.map(&:day), "past the last day there is no next-day marker"
    assert_equal [ true ] * 3, result.streak_track.milestones.map(&:reached)
    assert_equal [ false ] * 3, result.streak_track.milestones.map(&:next)
  end

  test "the next-day marker is the streak's next day with its exact ramp bonus, between the fixed days; on a fixed day there is one marker, not two" do
    ramp = Game::Config.current.ramp_bps
    expected = { 0 => [ 1, 3, 7, 14 ], 1 => [ 2, 3, 7, 14 ], 2 => [ 3, 7, 14 ], 5 => [ 3, 6, 7, 14 ], 6 => [ 3, 7, 14 ], 7 => [ 3, 7, 8, 14 ], 9 => [ 3, 7, 10, 14 ],
                 11 => [ 3, 7, 12, 14 ], 12 => [ 3, 7, 13, 14 ], 13 => [ 3, 7, 14 ], 14 => [ 3, 7, 14 ] }
    expected.each do |days, shown|
      HourEntry.where(user_id: @user.id).delete_all
      DailyResult.where(user_id: @user.id).delete_all
      code((TODAY - (days - 1))..TODAY) if days.positive?
      track = boosts.streak_track
      assert_equal shown, track.milestones.map(&:day), "streak #{days}"
      assert_equal shown.size, track.milestones.map(&:day).uniq.size
      target = track.milestones.find(&:next)
      if days >= 14
        assert_nil target
      else
        assert_equal days + 1, target.day, "streak #{days}: the next day"
        assert_equal "+#{format('%g', ramp.fetch(days) / 100.0)}%", target.bonus_text
        assert_not target.reached
      end
      assert_equal (1..shown.size).map { |i| (i * 100.0 / shown.size).round(2) }, track.milestones.map(&:position)
    end
  end

  test "the team heading names its bonus, and crew is nil with the flag off, even in a team" do
    mate = build_user(created_on: TODAY - 30)
    team = Team.create!(invite_token: Team.new_token, invite_expires_at: 1.day.from_now)
    TeamMembership.create!(team: team, user: @user, joined_at: TODAY - 10)
    TeamMembership.create!(team: team, user: mate, joined_at: TODAY - 10)
    code((TODAY - 20)..TODAY)
    assert_nil boosts.crew, "flag off"

    with_feature(:team) do
      assert_equal "Team +5%", boosts.crew_heading
      assert boosts.crew.waiting_on_teammates?

      add_hours(mate, TODAY, 900)
      assert boosts.crew.unlocked?
    end
  end

  # --- the streak card ---

  test "streak day 0: no streak, with what the first day is worth" do
    streak = boosts.streak
    assert_equal :empty, streak.state
    assert_equal "No streak yet", streak.headline
    assert_nil streak.today_text
    assert_equal "Code 15 minutes more to start a streak and earn +4% today.", streak.counted_text
    assert_equal "15% max at day 14", streak.next_text
  end

  test "streak day 1 once today counts, with tomorrow's step up and the cap" do
    code(TODAY)
    streak = boosts.streak
    assert_equal :active, streak.state
    assert_equal "1 day in a row", streak.headline
    assert_equal "Today's bonus: +4%", streak.today_text
    assert_equal "Today has counted.", streak.counted_text
    assert_equal "+5% tomorrow, 15% max at day 14", streak.next_text
  end

  test "mid-ramp, not counted yet today: the minutes left to keep the streak" do
    code((TODAY - 3)..(TODAY - 1))
    code(TODAY, seconds: 360)
    streak = boosts.streak
    assert_equal :active, streak.state
    assert_equal "Code 9 minutes more to keep your streak and earn +6.7% today.", streak.counted_text
    assert_equal false, streak.counted
    assert_nil streak.today_text
  end

  test "day 14 or more says it is at the max" do
    code((TODAY - 20)..TODAY)
    streak = boosts.streak
    assert_equal "21 days in a row", streak.headline
    assert_equal "At the 15% max. Keep it going.", streak.next_text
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
    assert_match(/You lost a 4-day streak\. A new one starts at \+4% on day 1 and is back to the 15% max by day 14\./, streak.broken_text)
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

  test "free merch is only with the flag on, and its track has one step a goal day" do
    assert_nil boosts.merch
    with_feature(:merch_track) do
      result = boosts
      assert_equal "Week 1 sticker", result.merch.status.item.name
      assert_equal 5, result.merch_week.steps.size
      assert_equal [ 20.0, 40.0, 60.0, 80.0, 100.0 ], result.merch_week.steps.map(&:position)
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
