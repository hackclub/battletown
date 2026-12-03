require "test_helper"

class AdminStatsTest < ActiveSupport::TestCase
  TODAY = Date.new(2026, 11, 11)

  def stats = AdminStats.call(today: TODAY)

  def counts(rows) = rows.to_h { |row| [ row.label, row.count ] }

  def query_count
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { stats }
    queries.size
  end

  test "counts users and onboarded users" do
    assert_equal 2, stats.total_users
    assert_equal 1, stats.onboarded
  end

  test "signups per day cover the last 14 Eastern days, oldest first, zero-filled" do
    User.update_all(created_at: Time.utc(2026, 1, 1))
    users(:new_user).update_columns(created_at: Time.utc(2026, 11, 12, 4, 59))   # 23:59 EST on 11 Nov (already 12 Nov in UTC)
    users(:onboarded).update_columns(created_at: Time.utc(2026, 10, 29, 4, 0))   # 00:00 EDT on 29 Oct

    rows = stats.signups_per_day
    assert_equal 14, rows.size
    assert_equal "2026-10-29", rows.first.label
    assert_equal "2026-11-11", rows.last.label
    assert_equal 1, rows.first.count
    assert_equal 1, rows.last.count
    assert_equal 2, rows.sum(&:count)
  end

  test "signups just outside the window are not counted" do
    User.update_all(created_at: Time.utc(2026, 10, 29, 3, 59)) # 23:59 EDT on 28 Oct, though 29 Oct in UTC
    assert_equal 0, stats.signups_per_day.sum(&:count)
    User.update_all(created_at: Time.utc(2026, 11, 12, 5, 0)) # 00:00 EST on 12 Nov: tomorrow
    assert_equal 0, stats.signups_per_day.sum(&:count)
  end

  test "a signup at 23:30 Eastern is that day and one at 00:30 is the next, whatever the UTC date" do
    User.update_all(created_at: Time.utc(2026, 1, 1))
    users(:new_user).update_columns(created_at: Time.utc(2026, 11, 10, 4, 30))  # 23:30 EST on 9 Nov
    users(:onboarded).update_columns(created_at: Time.utc(2026, 11, 10, 5, 30)) # 00:30 EST on 10 Nov
    by_day = stats.signups_per_day.to_h { |row| [ row.label, row.count ] }
    assert_equal [ 1, 1 ], by_day.values_at("2026-11-09", "2026-11-10")
  end

  test "the 25-hour day in November and the 23-hour day in March each count every signup once, with no gap and no overlap" do
    autumn = Date.new(2026, 11, 1) # EDT to EST at 2 a.m.: the day runs 04:00 UTC to 05:00 UTC the next day
    instants = [ Time.utc(2026, 11, 1, 3, 59), Time.utc(2026, 11, 1, 4), Time.utc(2026, 11, 1, 5, 30), Time.utc(2026, 11, 1, 6, 30),
                 Time.utc(2026, 11, 2, 4, 59), Time.utc(2026, 11, 2, 5) ]
    spring = Date.new(2026, 3, 8) # EST to EDT at 2 a.m.: the day runs 05:00 UTC to 04:00 UTC the next day
    instants += [ Time.utc(2026, 3, 8, 4, 59), Time.utc(2026, 3, 8, 5), Time.utc(2026, 3, 8, 7, 30), Time.utc(2026, 3, 9, 3, 59), Time.utc(2026, 3, 9, 4) ]
    User.update_all(created_at: Time.utc(2025, 1, 1))
    instants.each_with_index { |at, index| User.create!(hca_uid: "dst-#{index}", created_at: at) }

    autumn_days = AdminStats.call(today: autumn + 1).signups_per_day.to_h { |row| [ row.label, row.count ] }
    assert_equal [ 1, 4, 1 ], autumn_days.values_at("2026-10-31", "2026-11-01", "2026-11-02"), "00:00 EDT up to, not including, 00:00 EST the next day"
    spring_days = AdminStats.call(today: spring + 1).signups_per_day.to_h { |row| [ row.label, row.count ] }
    assert_equal [ 1, 3, 1 ], spring_days.values_at("2026-03-07", "2026-03-08", "2026-03-09"), "00:00 EST up to, not including, 00:00 EDT the next day"
  end

  test "the funnel names each milestone and is cumulative" do
    # new_user has signed up only (step 0); onboarded finished everything (step 6, onboarded_at set).
    assert_equal({ "Signed up" => 2, "Saved a prize" => 1, "Saved a project" => 1, "Saved a schedule" => 1, "Confirmed their plan" => 1, "Finished onboarding" => 1 },
                 counts(stats.onboarding_funnel))
    users(:new_user).update_columns(onboarding_step: 3) # prize and project saved
    assert_equal({ "Signed up" => 2, "Saved a prize" => 2, "Saved a project" => 2, "Saved a schedule" => 1, "Confirmed their plan" => 1, "Finished onboarding" => 1 },
                 counts(stats.onboarding_funnel))
    users(:new_user).update_columns(onboarding_step: 5) # a visitor's complete draft lands here at sign-up
    assert_equal 2, counts(stats.onboarding_funnel)["Saved a schedule"]
    assert_equal 1, counts(stats.onboarding_funnel)["Confirmed their plan"]
  end

  test "verification lists every status, zero included" do
    assert_equal({ "Needs submission" => 2, "Pending" => 0, "Verified" => 0, "Ineligible" => 0 }, counts(stats.verification))
  end

  test "referral sources use display names, fold unknown keys into other, and count no answer" do
    users(:new_user).update_columns(referral_source: "haven")
    users(:onboarded).update_columns(referral_source: "mystery_key")
    assert_equal({ "Haven" => 1, "Something else" => 1 }, counts(stats.referral_sources))

    users(:onboarded).update_columns(referral_source: nil)
    assert_equal({ "Haven" => 1, "No answer" => 1 }, counts(stats.referral_sources))
  end

  test "prize picks and project kinds, with the unset bucket" do
    prizes = counts(stats.prizes)
    assert_equal 1, prizes[Prize.find("tshirt").name]
    assert_equal 1, prizes["No pick yet"]
    assert_equal Prize.paid.size + 1, prizes.size

    kinds = counts(stats.project_kinds)
    assert_equal 1, kinds["Game"]
    assert_equal 1, kinds["Not chosen"]
    assert_equal 0, kinds["Hardware"]
  end

  test "the number of queries does not grow with the number of users" do
    Prize.all # the catalogue is read once per request and remembered: warm it so both counts measure the same work
    before = query_count
    5.times { |i| User.create!(hca_uid: "extra-#{i}") }
    assert_equal before, query_count
  end

  test "result holds only labels and counts" do
    stats.to_h.each_value do |value|
      assert(value.is_a?(Integer) || value.all?(AdminStats::Row))
    end
  end
end
