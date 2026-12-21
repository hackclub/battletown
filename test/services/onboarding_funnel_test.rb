require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

class OnboardingFunnelServiceTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include HackatimeHelper

  TODAY = Date.new(2026, 11, 12) # a Thursday: the last day of the week that started Friday 6 November
  WEEK_START = Date.new(2026, 11, 6)
  OTHER_WEEK_START = Date.new(2026, 10, 30)
  MINUTE = 60
  HOUR = 3600

  setup do
    # The analytics tables start empty.
    AnalyticsEvent.delete_all
    AnalyticsVisit.delete_all
    @original = ENV.values_at("ADMIN_HCA_UIDS", "ANALYTICS_EXCLUDE_HCA_UIDS")
    ENV.delete("ADMIN_HCA_UIDS")
    @fixture_uids = User.pluck(:hca_uid) # the fixture people are listed testers here, so they are in no number below
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = @fixture_uids.join(",")
  end

  teardown do
    ENV["ADMIN_HCA_UIDS"], ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = @original
    ENV.delete("ADMIN_HCA_UIDS") if @original.first.nil?
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS") if @original.last.nil?
  end

  def funnel(week: nil, **options) = OnboardingFunnel.call(week: (OnboardingFunnel.week_for(week.iso8601, today: TODAY) if week), today: TODAY, **options)

  def counts(result) = result.steps.to_h { |step| [ step.key, step.count ] }

  def step(result, key) = result.steps.find { |row| row.key == key }

  # A player who signed up in the week starting WEEK_START (on its Saturday), unless another time is given.
  # By default they came down the river (their visit reached the sign-up page); `through: false` is someone who joined another way.
  def player(name, at: Time.utc(2026, 11, 7, 12), through: true)
    User.create!(hca_uid: "funnel-#{name}", created_at: at, time_zone: "UTC").tap do |user|
      walk(:signup, started_at: at - 1.hour, user: user) if through
    end
  end

  # Finished onboarding and connected Hackatime: the two steps a later step needs before it counts.
  def ready(user, uid: "8000")
    user.update_columns(onboarded_at: user.created_at)
    connect_hackatime(user, uid: uid)
    user
  end

  def visit(started_at: Time.utc(2026, 11, 8, 10), user: nil)
    AnalyticsVisit.create!(visit_key: SecureRandom.urlsafe_base64(16), started_at: started_at, user_id: user&.id)
  end

  def event(visit, name, step = nil)
    AnalyticsEvent.create!(name: name, props: step ? { step: step } : {}, occurred_at: visit.started_at, visit_id: visit.id, user_id: visit.user_id)
  end

  # One visitor who got as far as `last` (a key of OnboardingFunnel::VISITOR_STEPS), with the events each step leaves behind.
  def walk(last, **options)
    visit(**options).tap do |v|
      event(v, "landing_viewed")
      stops = %i[visited age prize schedule signup]
      stops.take(stops.index(last) + 1).each do |key|
        case key
        when :age then event(v, "onboarding_step_viewed", "age")
        when :prize then event(v, "onboarding_step_completed", "prize")
        when :schedule then event(v, "onboarding_step_completed", "schedule")
        when :signup then event(v, "onboarding_step_viewed", "signup")
        end
      end
    end
  end

  test "the steps run in the funnel's order, before sign-up and then after it" do
    assert_equal %i[visited age prize schedule signup signed_up onboarded hackatime coded shipped approved purchased], OnboardingFunnel::KEYS
    assert_equal OnboardingFunnel::KEYS, funnel.steps.map(&:key)
    assert_equal %i[visitor] * 5 + %i[player] * 7, funnel.steps.map(&:kind)
  end

  test "an empty funnel is all zero" do
    result = funnel
    assert result.steps.all? { |row| row.count.zero? && row.percent.zero? && row.lost.zero? && row.lost_percent.zero? && !row.biggest_drop }
    assert result.medians.all? { |median| median.value.nil? && median.people.zero? }
  end

  test "visitors are counted once per step however many events they left, and each step on its own" do
    walk(:signup)
    walk(:schedule)
    walk(:prize)
    walk(:visited)
    refreshed = visit
    2.times { event(refreshed, "landing_viewed") } # a refresh: two landing events in one visit
    onboarding_only = visit
    event(onboarding_only, "onboarding_step_viewed", "age") # came straight to onboarding, never the landing page

    assert_equal({ visited: 6, age: 4, prize: 3, schedule: 2, signup: 1 }, counts(funnel).slice(:visited, :age, :prize, :schedule, :signup))
  end

  test "a visitor who signed up counts once across two sittings, as the account" do
    user = player("two-sittings")
    walk(:schedule, user: user, started_at: Time.utc(2026, 11, 7, 9))
    walk(:signup, user: user, started_at: Time.utc(2026, 11, 7, 18))

    result = funnel
    assert_equal 1, step(result, :visited).count
    assert_equal 1, step(result, :schedule).count
    assert_equal 1, step(result, :signup).count
  end

  test "percent is of the first step, and the drop-off is what the step before had that this one lost" do
    4.times { walk(:visited) }
    2.times { walk(:age) }
    result = funnel
    assert_equal [ 6, 2 ], [ step(result, :visited).count, step(result, :age).count ]
    assert_equal 33.3, step(result, :age).percent
    assert_equal [ 4, 66.7 ], [ step(result, :age).lost, step(result, :age).lost_percent ]
    assert_equal 0, step(result, :visited).lost
  end

  test "the biggest drop is the step that loses the most people, not the largest share of a handful, and only one is marked" do
    10.times { walk(:visited) }
    8.times { walk(:age) }
    3.times { walk(:signup) }
    result = funnel
    # visited 21, age 11 (lost 10 of 21, 47.6%), prize 3 (lost 8 of 11, 72.7%), then the three who reached sign-up never signed up (lost 3 of 3, 100%).
    assert_equal [ :age ], result.steps.select(&:biggest_drop).map(&:key)
    assert_equal [ 10, 47.6 ], [ step(result, :age).lost, step(result, :age).lost_percent ]
    assert_equal [ 8, 72.7 ], [ step(result, :prize).lost, step(result, :prize).lost_percent ]
    3.times { |n| player("signer-#{n}") }
    assert_equal [ :age ], funnel.steps.select(&:biggest_drop).map(&:key)
  end

  test "a tie in people lost marks the earlier step" do
    3.times { walk(:visited) }
    3.times { walk(:age) }
    result = funnel
    assert_equal [ 3, 3 ], [ step(result, :age).lost, step(result, :prize).lost ]
    assert_equal [ :age ], result.steps.select(&:biggest_drop).map(&:key)
  end

  test "a player who skipped the sign-up page is not in the river: counted apart, so no step is bigger than the one before" do
    player("through")
    player("early-1", through: false)
    player("early-2", through: false)
    walk(:signup)
    result = funnel
    assert_equal [ 2, 1 ], [ step(result, :signup).count, step(result, :signed_up).count ]
    assert_equal 2, result.other_route
    assert_equal 1, step(result, :signed_up).lost # the visitor who never signed up; the two who skipped are not a drop
  end

  test "no step is ever larger than the one before it, whoever skipped what" do
    walk(:schedule)
    player("full").then { |user| user.update_columns(onboarded_at: Time.utc(2026, 11, 8)); connect_hackatime(user) }
    skipper = player("skipper", through: false)
    skipper.update_columns(onboarded_at: Time.utc(2026, 11, 8))
    connect_hackatime(skipper, uid: "5151")
    other = visit(user: player("no-signup-page", through: false))
    event(other, "onboarding_step_completed", "schedule") # they have a later step but never the earlier ones
    result = funnel
    counts = result.steps.map(&:count)
    assert_equal counts.sort.reverse, counts
    assert_equal 2, result.other_route
    assert_equal [ 1, 1, 1 ], [ step(result, :signed_up).count, step(result, :onboarded).count, step(result, :hackatime).count ]
  end

  test "a visitor with a later step but not the one before it is not carried into it" do
    v = visit
    event(v, "landing_viewed")
    event(v, "onboarding_step_completed", "prize") # never viewed the age question
    result = funnel
    assert_equal [ 1, 0, 0 ], [ step(result, :visited).count, step(result, :age).count, step(result, :prize).count ]
  end

  test "players are counted from the tables, each step only for people who passed every step before it" do
    onboarded_at = Time.utc(2026, 11, 8)
    connected = player("connected")
    connected.update_columns(onboarded_at: onboarded_at)
    connect_hackatime(connected)
    coded = player("coded")
    coded.update_columns(onboarded_at: onboarded_at)
    connect_hackatime(coded, uid: "6001")
    code(coded, Date.new(2026, 11, 8), 20 * MINUTE)
    short = player("short")
    short.update_columns(onboarded_at: onboarded_at)
    connect_hackatime(short, uid: "6002")
    code(short, Date.new(2026, 11, 8), 14 * MINUTE)
    onboarded = player("onboarded")
    onboarded.update_columns(onboarded_at: onboarded_at)
    shipper = player("shipper")
    shipper.update_columns(onboarded_at: onboarded_at)
    connect_hackatime(shipper, uid: "6003")
    code(shipper, Date.new(2026, 11, 8), 2 * HOUR)
    submit_ship(make_project(shipper))
    approver = player("approver")
    approver.update_columns(onboarded_at: onboarded_at)
    connect_hackatime(approver, uid: "6004")
    code(approver, Date.new(2026, 11, 8), 2 * HOUR)
    ship = submit_ship(make_project(approver))
    Ships::Approve.call(ship: ship, reviewer: users(:onboarded), approved_seconds: HOUR, reduction_reason: "Fewer hours", now: Time.current)

    assert_equal({ signed_up: 6, onboarded: 6, hackatime: 5, coded: 3, shipped: 2, approved: 1, purchased: 0 }, counts(funnel).slice(*OnboardingFunnel::PLAYER_STEPS.keys))
  end

  test "a player who connected Hackatime or coded without finishing onboarding is not counted from the step they skipped on" do
    done = player("done")
    done.update_columns(onboarded_at: Time.utc(2026, 11, 8))
    connect_hackatime(done, uid: "7001")
    code(done, Date.new(2026, 11, 8), 20 * MINUTE)
    early = player("early") # connected Hackatime and coded, but never finished onboarding
    connect_hackatime(early, uid: "7002")
    code(early, Date.new(2026, 11, 8), 20 * MINUTE)
    submit_ship(make_project(early))
    result = funnel
    assert_equal({ signed_up: 2, onboarded: 1, hackatime: 1, coded: 1, shipped: 0, approved: 0, purchased: 0 }, counts(result).slice(*OnboardingFunnel::PLAYER_STEPS.keys))
    counts = result.steps.map(&:count)
    assert_equal counts.sort.reverse, counts
  end

  test "a day before the sign-up date counts only inside the game's grace window" do
    user = ready(player("backfill"))
    code(user, user.signed_up_on - (Hours::Config.current.days_before_signup_counted + 5), HOUR)
    assert_equal 0, counts(funnel)[:coded]
    code(user, user.signed_up_on, 15 * MINUTE)
    assert_equal 1, counts(funnel)[:coded]
  end

  test "linked-only switch: Hackatime hours from a project the player never linked do not make a coded day" do
    user = ready(player("linked"))
    HourEntry.create!(user: user, local_date: user.signed_up_on, seconds: HOUR, source: "hackatime", hackatime_project: "scratch", idempotency_key: SecureRandom.hex(8))

    assert_equal 1, counts(funnel(linked_only: false))[:coded], "the switch off counts every Hackatime project"
    assert_equal 0, counts(funnel)[:coded], "the default counts linked projects only"
    assert_equal 0, counts(funnel(linked_only: true))[:coded]
    assert funnel(linked_only: true).linked_only

    Project.create!(user: user, name: "Space Farm", kind: "game").hackatime_links.create!(user_id: user.id, hackatime_project: "scratch", link_method: "manual")
    assert_equal 1, counts(funnel(linked_only: true))[:coded]
  end

  test "the default follows CODED_DAY_LINKED_ONLY" do
    assert_equal OnboardingFunnel::CODED_DAY_LINKED_ONLY, funnel.linked_only
  end

  test "a sign-up week keeps only that week's players and visitors" do
    inside = ready(player("inside", at: Time.utc(2026, 11, 9, 12)))
    player("outside", at: Time.utc(2026, 10, 31, 12))
    code(inside, inside.signed_up_on, 20 * MINUTE)

    all = funnel
    week = funnel(week: WEEK_START)
    other = funnel(week: OTHER_WEEK_START)
    assert_equal [ 2, 2, 2 ], [ step(all, :visited).count, step(all, :signup).count, step(all, :signed_up).count ]
    assert_equal [ 1, 1, 1, 1 ], [ step(week, :visited).count, step(week, :signup).count, step(week, :signed_up).count, step(week, :coded).count ]
    assert_equal [ 1, 1, 0 ], [ step(other, :visited).count, step(other, :signed_up).count, step(other, :coded).count ]
    assert_equal WEEK_START, week.week.starts_on
    assert_nil all.week
  end

  test "only the pickable recent weeks make a cohort, newest first; anything else is all time" do
    weeks = OnboardingFunnel.weeks(today: TODAY)
    assert_equal OnboardingFunnel::WEEKS, weeks.size
    assert_equal WEEK_START, weeks.first.starts_on
    assert_equal weeks.map(&:starts_on).sort.reverse, weeks.map(&:starts_on)
    assert OnboardingFunnel.week_for(WEEK_START.iso8601, today: TODAY)
    assert_nil OnboardingFunnel.week_for("2026-11-07", today: TODAY) # a Saturday: not a week start
    assert_nil OnboardingFunnel.week_for("2020-01-03", today: TODAY) # too old
    assert_nil OnboardingFunnel.week_for("nonsense", today: TODAY)
    assert_nil OnboardingFunnel.week_for(nil, today: TODAY)
  end

  test "medians: time to Hackatime and to a first ship in seconds, first coded day in whole days, over those who got there" do
    signed = Time.utc(2026, 11, 7, 12)
    [ 1, 3, 8 ].each_with_index do |hours, index|
      user = player("median-#{index}", at: signed)
      connect_hackatime(user, uid: (1000 + index).to_s).update_columns(connected_at: signed + hours.hours)
    end
    [ 0, 2, 6 ].each_with_index do |days, index|
      user = User.find_by!(hca_uid: "funnel-median-#{index}")
      code(user, user.signed_up_on + days, 20 * MINUTE)
    end
    shipper = User.find_by!(hca_uid: "funnel-median-0")
    code(shipper, Date.new(2026, 11, 8), 2 * HOUR)
    submit_ship(make_project(shipper)).update_columns(submitted_at: signed + 30.hours)
    player("never-got-there", at: signed)

    medians = funnel.medians.index_by(&:key)
    assert_equal [ 3 * HOUR, 3 ], [ medians[:hackatime].value, medians[:hackatime].people ]
    assert_equal [ 2, 3 ], [ medians[:coded].value, medians[:coded].people ]
    assert_equal :days, medians[:coded].unit
    assert_equal [ 30 * HOUR, 1 ], [ medians[:ship].value, medians[:ship].people ]
  end

  test "medians follow the cohort week" do
    signed = Time.utc(2026, 11, 7, 12)
    connect_hackatime(player("in", at: signed), uid: "2001").update_columns(connected_at: signed + 2.hours)
    connect_hackatime(player("out", at: Time.utc(2026, 10, 31, 12)), uid: "2002").update_columns(connected_at: Time.utc(2026, 10, 31, 12) + 10.hours)

    assert_equal 6 * HOUR, funnel.medians.first.value
    assert_equal [ 2 * HOUR, 1 ], funnel(week: WEEK_START).medians.first.then { |m| [ m.value, m.people ] }
    assert_equal [ 10 * HOUR, 1 ], funnel(week: OTHER_WEEK_START).medians.first.then { |m| [ m.value, m.people ] }
  end

  test "staff, simulated players and listed testers are left out of players, visitors and medians" do
    normal = ready(player("normal"), uid: "3000")
    staff = player("staff")
    sim = User.create!(hca_uid: "sim!funnel", created_at: Time.utc(2026, 11, 7, 12), time_zone: "UTC")
    tester = player("tester")
    [ staff, sim, tester ].each_with_index { |user, index| connect_hackatime(user, uid: (3100 + index).to_s) }
    ENV["ADMIN_HCA_UIDS"] = staff.hca_uid
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = (@fixture_uids + [ tester.hca_uid ]).join(",")
    [ staff, sim, tester ].each { |user| walk(:signup, user: user) }
    walk(:signup, user: normal)

    result = funnel
    assert_equal [ 1, 1 ], [ step(result, :signed_up).count, step(result, :hackatime).count ]
    assert_equal [ 1, 1 ], [ step(result, :visited).count, step(result, :signup).count ]
    assert_equal 1, result.medians.first.people
  end

  test "nothing in a result is a name, email, uid or id" do
    walk(:signup, user: player("private"))
    dumped = funnel.inspect
    assert_no_match(/funnel-private|@|hca_uid/, dumped)
  end
end
