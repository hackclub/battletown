require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/shop_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/dau_support"

class AdminMetricsTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include ShopTestHelper
  include HackatimeHelper
  include DauSupport

  TODAY = Date.new(2026, 11, 12) # a Thursday: the last day of the week that started Friday 6 November, before the event (Game::Weeks still buckets it)

  setup do
    @teen = users(:new_user)
    @vet = users(:onboarded)
  end

  def metrics = AdminMetrics.call(today: TODAY)

  def add(user, date, seconds, source: "manual")
    HourEntry.create!(user: user, local_date: date, seconds: seconds, source: source, note: (source == "hackatime" ? nil : "test"),
                      idempotency_key: SecureRandom.hex(8))
  end

  # Signed up long before any date here, like the fixtures, so the sign-up cutoff leaves their hours alone.
  def extra_user(n) = User.create!(hca_uid: "metrics-#{n}", created_at: Time.utc(2026, 1, 1))

  def daily_on(date) = metrics.daily.find { |day| day.date == date }

  def funnel = metrics.funnel.to_h { |step| [ step.label, step.count ] }

  def dropout = metrics.dropout.to_h { |bucket| [ bucket.label, bucket.count ] }

  test "the funnel and last-active table keep the streak threshold; the headline and either-way figures use their own configured minimums" do
    assert_equal Game::Config.current.quick_seconds, metrics.minimum_seconds
    assert_equal 15 * MINUTE, metrics.minimum_seconds
    assert_equal AdminMetrics::Config.current.dau_min_coded_seconds, metrics.min_coded_seconds
    assert_equal 15 * MINUTE, metrics.min_coded_seconds
    assert_equal AdminMetrics::Config.current.dau_either_min_coded_seconds, metrics.either_min_coded_seconds
    assert_equal MINUTE, metrics.either_min_coded_seconds
  end

  test "daily covers the last 28 local dates, oldest first, zero-filled" do
    days = metrics.daily
    assert_equal 28, days.size
    assert_equal TODAY - 27, days.first.date
    assert_equal TODAY, days.last.date
    assert days.all? { |day| day.active_users.zero? && day.visited.zero? && day.active_either.zero? && day.seconds.zero? }
  end

  test "the hours column, the funnel's first coded day and the last-active table leave out Hackatime time on projects not linked to Battletown" do
    person = dau_person("unlinked")
    link_hackatime(person, "linked-one")
    hackatime_time(person, TODAY - 1, 20 * MINUTE, project: "linked-one")
    hackatime_time(person, TODAY - 1, 3 * HOUR, project: "not-linked")
    only_unlinked = dau_person("only-unlinked")
    hackatime_time(only_unlinked, TODAY - 1, 2 * HOUR, project: "not-linked")

    assert_equal 20 * MINUTE, daily_on(TODAY - 1).seconds
    assert_equal 1, funnel["First coded day"]
    assert_equal 1, dropout["1 day ago"]
  end

  test "the hours column sums every user's net seconds for the day, whatever the source" do
    add(@teen, TODAY - 1, 15 * MINUTE)
    add(@vet, TODAY - 1, 14 * MINUTE)
    add(@vet, TODAY - 2, 10 * MINUTE)
    add(@vet, TODAY - 2, 5 * MINUTE)

    assert_equal 29 * MINUTE, daily_on(TODAY - 1).seconds
    assert_equal 15 * MINUTE, daily_on(TODAY - 2).seconds
    assert_equal 0, metrics.daily.sum(&:active_users), "manual credits are not coding on a linked Hackatime project"
  end

  test "a correction that takes a day below the threshold makes it inactive, and a negative day adds nothing" do
    add(@teen, TODAY - 3, 20 * MINUTE)
    add(@teen, TODAY - 3, -10 * MINUTE, source: "adjustment")
    add(@vet, TODAY - 3, 30 * MINUTE)
    add(@vet, TODAY - 3, -30 * MINUTE, source: "adjustment")
    add(@vet, TODAY - 3, -5 * MINUTE, source: "adjustment")

    assert_equal 0, daily_on(TODAY - 3).active_users
    assert_equal 10 * MINUTE, daily_on(TODAY - 3).seconds
  end

  test "days outside the window are not counted" do
    add(@teen, TODAY - 28, HOUR)
    add(@teen, TODAY + 1, HOUR)
    assert_equal 0, metrics.daily.sum(&:seconds)
  end

  test "weekly runs Friday to Thursday, like Game::Weeks, with the current week last" do
    weeks = metrics.weekly
    assert_equal 8, weeks.size
    assert weeks.all? { |week| week.starts_on.friday? && week.ends_on == week.starts_on + 6 }
    assert_equal Date.new(2026, 11, 6), weeks.last.starts_on
    assert_equal TODAY, weeks.last.ends_on
    assert_not weeks.last.partial, "the week ends today, so it is not marked as past today"

    partial = AdminMetrics.call(today: Date.new(2026, 11, 13)).weekly.last
    assert_equal Date.new(2026, 11, 13), partial.starts_on
    assert partial.partial
  end

  test "weekly counts each person once however many days they were active" do
    first, second, third, fourth = Array.new(4) { |n| dau_person("weekly-#{n}") }
    [ first, second, third ].each { |user| link_hackatime(user, "proj") }
    hackatime_time(first, Date.new(2026, 11, 6), HOUR, project: "proj")   # Friday, this week
    hackatime_time(first, Date.new(2026, 11, 10), HOUR, project: "proj")  # Tuesday, this week
    hackatime_time(second, Date.new(2026, 11, 12), 16 * MINUTE, project: "proj")
    hackatime_time(second, Date.new(2026, 11, 5), HOUR, project: "proj") # Thursday, last week
    hackatime_time(third, Date.new(2026, 11, 11), 20, project: "proj")   # under the minimum
    used_platform(fourth, Date.new(2026, 11, 11))

    weeks = metrics.weekly.to_h { |week| [ week.starts_on, week ] }
    assert_equal [ 2, 1, 3 ], weeks[Date.new(2026, 11, 6)].then { |week| [ week.active_users, week.visited, week.active_either ] }, "first and second coded 15 minutes; fourth visited; third's 20 seconds is nothing"
    assert_equal [ 1, 0, 1 ], weeks[Date.new(2026, 10, 30)].then { |week| [ week.active_users, week.visited, week.active_either ] }
    assert_equal 3, weeks.values.sum(&:active_users)
  end

  test "the funnel counts each step all-time as a share of everyone who signed up" do
    # Fixtures: the vet is onboarded, the teen is not.
    connect_hackatime(@teen)
    third = extra_user(1)
    add(third, TODAY - 40, 5 * MINUTE, source: "hackatime") # Hackatime time, never an active day
    add(@vet, TODAY - 40, HOUR)
    project = make_project(@vet)
    code(@vet, Date.new(2026, 11, 8), 2 * HOUR)
    ship = submit_ship(project)
    Ships::Approve.call(ship: ship, reviewer: @teen, approved_seconds: HOUR, reduction_reason: "Fewer hours", now: Time.current)
    second_project = make_project(@teen, name: "Other", hackatime: "other")
    code(@teen, Date.new(2026, 11, 9), 2 * HOUR, hackatime: "other")
    submit_ship(second_project)
    verified!(@vet)
    give_coins(@vet, 1000)
    buy(@vet, "keychain")
    Shop::ClaimSticker.call(user: unlock_sticker!(@teen))
    verified!(third)
    give_coins(third, 1000)
    Orders::Cancel.call(order: buy(third, "keychain"), by: third)

    assert_equal(
      { "Signed up" => 3, "Onboarded" => 1, "Connected Hackatime" => 2, "First coded day" => 2, "First ship submitted" => 2,
        "First ship approved" => 1, "First purchase" => 1 }, funnel
    )
    assert_equal [ 100.0, 33.3, 66.7, 66.7, 66.7, 33.3, 33.3 ], metrics.funnel.map(&:percent)
  end

  test "a first coded day needs the threshold within one local date, however many rows make it up" do
    split = extra_user(2)
    add(split, TODAY - 3, 10 * MINUTE)
    add(split, TODAY - 3, 5 * MINUTE)
    spread = extra_user(3)
    add(spread, TODAY - 3, 10 * MINUTE)
    add(spread, TODAY - 2, 10 * MINUTE)

    assert_equal 1, funnel["First coded day"]
  end

  test "the funnel is all zero percent with no users" do
    User.delete_all
    assert metrics.funnel.all? { |step| step.count.zero? && step.percent.zero? }
  end

  test "dropout buckets everyone who was ever active by their last active day" do
    add(@teen, TODAY, HOUR)
    add(@teen, TODAY - 5, HOUR)
    add(@vet, TODAY - 1, HOUR)
    add(@vet, TODAY, 5 * MINUTE) # today is below the threshold, so the last active day is yesterday
    add(extra_user(1), TODAY - 14, HOUR)
    add(extra_user(2), TODAY - 15, HOUR)
    add(extra_user(3), TODAY - 200, HOUR)
    add(extra_user(4), TODAY - 3, 10 * MINUTE) # never active
    add(extra_user(5), TODAY + 1, HOUR) # a local date ahead of UTC today is ignored

    buckets = metrics.dropout
    assert_equal 16, buckets.size
    assert_equal [ "Today", "1 day ago", "2 days ago" ], buckets.first(3).map(&:label)
    assert_equal "More than 14 days ago", buckets.last.label
    assert_equal 1, dropout["Today"]
    assert_equal 1, dropout["1 day ago"]
    assert_equal 1, dropout["14 days ago"]
    assert_equal 2, dropout["More than 14 days ago"]
    assert_equal 5, buckets.sum(&:count)
  end

  test "hours dated before a person signed up count for nothing, as in the game" do
    @teen.update_columns(signed_up_on: TODAY - 5, onboarded_at: Time.utc(2026, 1, 2))
    link_hackatime(@teen, "proj")
    hackatime_time(@teen, TODAY - 6, HOUR, project: "proj") # Hackatime back-fill from the day before sign-up

    assert_equal 0, daily_on(TODAY - 6).active_users
    assert_equal 0, daily_on(TODAY - 6).seconds
    assert_equal 0, metrics.weekly.sum(&:active_users)
    assert_equal 0, funnel["First coded day"]
    assert_equal 0, metrics.dropout.sum(&:count)

    hackatime_time(@teen, TODAY - 5, HOUR, project: "proj") # the sign-up date itself counts fully
    assert_equal [ 1, HOUR ], [ daily_on(TODAY - 5).active_users, daily_on(TODAY - 5).seconds ]
    assert_equal 1, metrics.weekly.sum(&:active_users)
    assert_equal 1, funnel["First coded day"]
    assert_equal 1, dropout["5 days ago"]
  end

  test "days_before_signup_counted lets earlier days count here too" do
    @teen.update_columns(signed_up_on: TODAY - 5, onboarded_at: Time.utc(2026, 1, 2))
    link_hackatime(@teen, "proj")
    hackatime_time(@teen, TODAY - 6, HOUR, project: "proj")
    hackatime_time(@teen, TODAY - 7, HOUR, project: "proj")

    original = Hours::Config.current
    Hours::Config.instance_variable_set(:@current, original.with(days_before_signup_counted: 1))
    assert_equal [ 1, HOUR ], [ daily_on(TODAY - 6).active_users, daily_on(TODAY - 6).seconds ]
    assert_equal 0, daily_on(TODAY - 7).seconds
    assert_equal 1, funnel["First coded day"]
    assert_equal 1, dropout["6 days ago"]
  ensure
    Hours::Config.instance_variable_set(:@current, original)
  end

  test "the whole page is three queries, whatever the number of users" do
    count = lambda do
      queries = 0
      callback = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { metrics }
      queries
    end
    add(@teen, TODAY, HOUR)
    assert_equal 3, count.call # the daily and weekly people (one PERSON_DAYS pass), the hours and last active days (one ledger pass), the funnel
    10.times { |n| add(extra_user(n), TODAY - (n % 3), HOUR) }
    assert_equal 3, count.call
  end

  test "call, which reads each source once for several breakdowns, gives the same numbers as each breakdown on its own" do
    people = Array.new(4) { |n| dau_person("once-#{n}") }
    people.each_with_index do |person, n|
      link_hackatime(person, "once-#{n}")
      [ 0, 3, 9, 20, 40 ].each { |back| hackatime_time(person, TODAY - back - n, HEADLINE + n, project: "once-#{n}") }
      hackatime_time(person, TODAY - 1, 2 * MINUTE, project: "once-#{n}") if n.even? # only "active either way"
      used_platform(person, TODAY - n)
      add(person, TODAY - 5 - n, 30 * MINUTE)
    end
    HourEntry.create!(user: people.first, local_date: TODAY - 5, seconds: -HOUR, source: "adjustment", note: "over-correct", idempotency_key: "neg")

    parts = AdminMetrics.new(today: TODAY, minimum_seconds: 15 * MINUTE)
    whole = metrics
    assert_equal [ parts.daily, parts.weekly, parts.funnel, parts.dropout ], [ whole.daily, whole.weekly, whole.funnel, whole.dropout ]
    assert_equal parts.daily.last(14).map { |day| day.with(seconds: nil) }, AdminMetrics.daily_active(days: 14, today: TODAY)
    assert whole.weekly.count { |week| week.active_users.positive? } > 1, "people in several weeks"
    assert whole.dropout.sum(&:count).positive?
    assert whole.daily.any? { |day| day.active_either > day.active_users }
  end

  test "the result holds only dates, labels, counts and sums" do
    add(@teen, TODAY, HOUR)
    flat = metrics.to_h.values.flatten.flat_map { |value| value.respond_to?(:to_h) ? value.to_h.values : [ value ] }
    assert flat.all? { |value| value.is_a?(Numeric) || value.is_a?(Date) || value.is_a?(String) || value == true || value == false }
    assert_not flat.include?(@teen.id)
  end

  # ---- active_by_now: the headline at the same time of day on each date, as the ledger stood then ----

  NOW = Time.utc(2026, 11, 12, 15) # 10:00 EST on TODAY

  def recorded(user, date, seconds, at:, project:)
    HourEntry.create!(user: user, local_date: date, seconds: seconds, source: "hackatime", hackatime_project: project, recorded_at: at,
                      idempotency_key: SecureRandom.hex(8))
  end

  # A linked project whose link was made well before any cutoff here (a link made now would be after them).
  def early_link(user, name)
    link_hackatime(user, name).tap { |project| project.hackatime_links.update_all(created_at: Time.utc(2026, 10, 1)) }
  end

  def by_now(dates, now: NOW) = AdminMetrics.new(today: TODAY, minimum_seconds: 900).active_by_now(dates, now: now)

  test "active_by_now counts, on each date, rows recorded by that date's cutoff and not later ones, and answers for several dates in one call" do
    person = dau_person("early")
    early_link(person, "p")
    recorded(person, TODAY - 1, 20 * MINUTE, at: Time.utc(2026, 11, 11, 14, 59), project: "p") # 09:59 EST yesterday, before 10:00
    recorded(person, TODAY - 2, 20 * MINUTE, at: Time.utc(2026, 11, 10, 15, 1), project: "p")  # 10:01 EST two days ago, after 10:00
    recorded(person, TODAY, 20 * MINUTE, at: NOW - 1.minute, project: "p")

    assert_equal({ TODAY - 2 => 0, TODAY - 1 => 1, TODAY => 1 }, by_now([ TODAY - 2, TODAY - 1, TODAY ]))
    assert_equal 1, by_now([ TODAY - 2 ], now: NOW + 2.hours)[TODAY - 2], "a later cutoff picks the row up"
  end

  test "active_by_now leaves out a person who reaches 15 minutes only with rows recorded after that date's cutoff" do
    person = dau_person("crosses")
    early_link(person, "p")
    recorded(person, TODAY - 1, 10 * MINUTE, at: Time.utc(2026, 11, 11, 10), project: "p")
    recorded(person, TODAY - 1, 10 * MINUTE, at: Time.utc(2026, 11, 11, 20), project: "p")

    assert_equal 0, by_now([ TODAY - 1 ])[TODAY - 1]
    assert_equal 1, by_now([ TODAY - 1 ], now: NOW + 10.hours)[TODAY - 1]
  end

  test "active_by_now leaves out a link or onboarding after the cutoff, and unlinked project time" do
    linked_late = dau_person("linked-late")
    link_hackatime(linked_late, "p").hackatime_links.update_all(created_at: Time.utc(2026, 11, 11, 16))
    recorded(linked_late, TODAY - 1, 20 * MINUTE, at: Time.utc(2026, 11, 11, 10), project: "p")
    unlinked = dau_person("unlinked")
    recorded(unlinked, TODAY - 1, 20 * MINUTE, at: Time.utc(2026, 11, 11, 10), project: "nothing")
    onboarded_late = dau_person("onboarded-late")
    early_link(onboarded_late, "r")
    onboarded_late.update_columns(onboarded_at: Time.utc(2026, 11, 11, 16))
    recorded(onboarded_late, TODAY - 1, 20 * MINUTE, at: Time.utc(2026, 11, 11, 10), project: "r")

    assert_equal 0, by_now([ TODAY - 1 ])[TODAY - 1]
  end

  test "active_by_now keeps the wall-clock time across the daylight saving change (EDT before 1 November, EST after)" do
    person = dau_person("dst")
    early_link(person, "p")
    recorded(person, Date.new(2026, 10, 31), 20 * MINUTE, at: Time.utc(2026, 10, 31, 14, 30), project: "p") # 10:30 EDT: after 10:00 EDT (14:00 UTC)
    other = dau_person("dst-two")
    early_link(other, "q")
    recorded(other, Date.new(2026, 10, 31), 20 * MINUTE, at: Time.utc(2026, 10, 31, 13, 59), project: "q") # 09:59 EDT

    assert_equal 1, by_now([ Date.new(2026, 10, 31) ])[Date.new(2026, 10, 31)]
  end
end
