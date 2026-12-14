require "test_helper"

# The Net Promoter Score maths.
class Nps::StatsTest < ActiveSupport::TestCase
  def tally(*scores) = Nps::Stats.tally(scores)

  test "no answers means no NPS, not zero" do
    assert_nil tally.nps
    assert_equal 0, tally.responses
    assert_nil Nps::Stats.overall.nps
  end

  test "all promoters is 100 and all detractors is -100" do
    assert_equal 100, tally(9, 10, 10).nps
    assert_equal(-100, tally(0, 3, 6).nps)
  end

  test "passives count in the total but in neither group" do
    result = tally(7, 8)
    assert_equal [ 0, 2, 0 ], [ result.promoters, result.passives, result.detractors ]
    assert_equal 0, result.nps
    assert_equal 50, tally(10, 8).nps
  end

  test "the band edges: 6 is a detractor, 7 and 8 passive, 9 a promoter" do
    result = tally(6, 7, 8, 9)
    assert_equal [ 1, 2, 1 ], [ result.detractors, result.passives, result.promoters ]
    assert_equal 1, tally(9).promoters
    assert_equal 1, tally(6).detractors
    assert_equal 1, tally(7).passives
    assert_equal 1, tally(8).passives
  end

  test "a mixed set" do
    # 4 promoters, 3 passives, 3 detractors of 10: (4 - 3) / 10 = 10
    assert_equal 10, tally(10, 10, 9, 9, 8, 7, 7, 5, 2, 0).nps
  end

  test "rounding is to a whole number, halves away from zero" do
    assert_equal 33, tally(10, 7, 7).nps   # 33.33
    assert_equal 67, tally(10, 10, 7).nps  # 66.67
    assert_equal(-33, tally(0, 7, 7).nps)
    assert_equal 13, tally(10, 7, 7, 7, 7, 7, 7, 7).nps # 12.5 rounds up
    assert_equal(-13, tally(0, 7, 7, 7, 7, 7, 7, 7).nps)
  end

  test "the trend lists the last 14 UTC days, newest last, with empty days" do
    now = Time.utc(2026, 11, 12, 1)
    user = users(:onboarded)
    NpsResponse.create!(user: user, score: 10, answered_at: Time.utc(2026, 11, 12, 0, 30), prompt_window_date: Date.new(2026, 11, 12))
    NpsResponse.create!(user: user, score: 2, answered_at: Time.utc(2026, 11, 11, 23, 59), prompt_window_date: Date.new(2026, 11, 11))
    NpsResponse.create!(user: user, score: 8, answered_at: Time.utc(2026, 10, 30, 12), prompt_window_date: Date.new(2026, 10, 30))
    NpsResponse.create!(user: user, score: 8, answered_at: Time.utc(2026, 10, 29, 23), prompt_window_date: Date.new(2026, 10, 29)) # 14 days back: outside

    trend = Nps::Stats.trend(now: now)
    assert_equal 14, trend.size
    assert_equal [ Date.new(2026, 10, 30), Date.new(2026, 11, 12) ], [ trend.first.date, trend.last.date ]
    assert_equal [ 1, 1, 1 ], [ trend.first.tally.responses, trend.last.tally.responses, trend[-2].tally.responses ]
    assert_equal 100, trend.last.tally.nps
    assert_equal(-100, trend[-2].tally.nps)
    assert_equal 0, trend[1].tally.responses
    assert_equal 3, trend.sum { |day| day.tally.responses }
  end

  test "the latest-per-person view counts each person's newest answer in the last 30 days once" do
    now = Time.utc(2026, 11, 12, 1)
    busy = User.create!(hca_uid: "ident!busy")
    quiet = User.create!(hca_uid: "ident!quiet")
    gone = User.create!(hca_uid: "ident!gone")
    staff = User.create!(hca_uid: "sim!staff")
    { [ busy, 1, 1 ] => 2, [ busy, 5, 2 ] => 10, [ busy, 20, 3 ] => 9, [ quiet, 4, 1 ] => 6, [ gone, 31, 1 ] => 10, [ staff, 1, 1 ] => 0 }.each do |(who, days_ago, window), score|
      NpsResponse.create!(user: who, score: score, answered_at: now - days_ago.days, prompt_window_date: Date.new(2026, 10, 1) + window + days_ago)
    end

    assert_equal [ 2, 6 ], Nps::Stats.latest_per_person(now: now).sort, "busy counts once, with yesterday's answer; the 31 day old one and staff are out"
    assert_equal 4, Nps::Stats.measured.where(user: [ busy, quiet ]).count, "all answers would count all of busy's"
  end

  test "entries with feedback but no score count nowhere: not in the total, the trend or a person's latest" do
    now = Time.utc(2026, 11, 12, 12)
    person = User.create!(hca_uid: "ident!wordsonly")
    NpsResponse.create!(user: person, score: 9, answered_at: now - 2.days, prompt_window_date: Date.new(2026, 11, 9))
    NpsResponse.create!(user: person, score: nil, improve: "Faster pages.", source: "link", answered_at: now - 1.hour, prompt_window_date: Date.new(2026, 11, 12))

    assert_equal [ 1, 100 ], Nps::Stats.overall.then { |tally| [ tally.responses, tally.nps ] }
    assert_equal [ 9 ], Nps::Stats.latest_per_person(now: now), "the newest answer WITH a score, not the newer feedback"
    assert_equal 1, Nps::Stats.trend(now: now).sum { |day| day.tally.responses }
  end

  test "recent counts every measured answer from the last 10 days, and nothing else" do
    now = Time.utc(2026, 11, 12, 12)
    busy = User.create!(hca_uid: "ident!recentbusy")
    old = User.create!(hca_uid: "ident!recentold")
    staff = User.create!(hca_uid: "sim!recentstaff")
    [ [ busy, 9, 1 ], [ busy, 7, 9 ], [ busy, 2, 11 ], [ old, 10, 30 ], [ staff, 1, 1 ] ].each_with_index do |(who, score, days_ago), index|
      NpsResponse.create!(user: who, score: score, answered_at: now - days_ago.days, prompt_window_date: Date.new(2026, 9, 1) + index)
    end

    tally = Nps::Stats.recent(now: now)
    assert_equal [ 1, 1, 0, 2, 50 ], [ tally.promoters, tally.passives, tally.detractors, tally.responses, tally.nps ]
    assert_equal 3, Nps::Stats.recent(now: now, days: 12).responses, "days is adjustable"
  end

  test "recent has no NPS when nobody answered in the last 10 days" do
    now = Time.utc(2026, 11, 12, 12)
    person = User.create!(hca_uid: "ident!recentnone")
    NpsResponse.create!(user: person, score: 9, answered_at: now - 20.days, prompt_window_date: Date.new(2026, 10, 20))

    tally = Nps::Stats.recent(now: now)
    assert_equal 0, tally.responses
    assert_nil tally.nps
  end
end
