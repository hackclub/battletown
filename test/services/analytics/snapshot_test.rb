require "test_helper"
require "rake"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

# Analytics::Snapshot: stored daily aggregates, with no person in them, that outlive the people and the rows they were counted from.
class AnalyticsSnapshotTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  DAY = Date.new(2026, 11, 16) # a Monday inside week 1 of the event (starts Friday 2026-11-13)
  NOON = Time.utc(2026, 11, 16, 12)

  setup { travel_to(NOON) }

  def snapshot(day = DAY) = Analytics::Snapshot.call(day: day)

  def value(key, day = DAY) = AnalyticsDailySnapshot.find_by(day: day, key: key)&.value

  def order_for(user, status: "requested")
    Order.create!(user: user, prize_key: "tshirt", prize_name: "T-shirt", coins: 100, kind: "purchase", status: status,
                  idempotency_key: SecureRandom.hex(8), cancelled_at: (Time.current if status == "cancelled"))
  end

  test "it stores one row per key for the day, with a number and no person" do
    result = snapshot

    assert_equal DAY, result.day
    assert_equal result.keys, AnalyticsDailySnapshot.where(day: DAY).count
    assert_equal %w[id day key value], AnalyticsDailySnapshot.column_names
    AnalyticsDailySnapshot.where(day: DAY).each do |row|
      assert_match AnalyticsDailySnapshot::KEY_FORMAT, row.key
      assert_kind_of Integer, row.value
    end
    %w[funnel.signed_up.ever funnel.purchased.ever people.total people.active people.visited people.active_either people.site_day signups hours.coded_seconds ships.submitted
       ships.pending_review ships.oldest_wait_hours orders.requested visits.total visits.signed_up events.total].each do |key|
      assert_not_nil value(key), key
    end
  end

  test "people.active is the headline daily active people of /admin: 15 minutes of Hackatime time on a linked project; visits and either-way are their own keys" do
    visitor = User.create!(hca_uid: "snap-visit", created_at: Time.utc(2026, 1, 1), onboarded_at: Time.utc(2026, 1, 2))
    AnalyticsSiteDay.create!(user: visitor, day: DAY)
    brief = User.create!(hca_uid: "snap-brief", created_at: Time.utc(2026, 1, 1), onboarded_at: Time.utc(2026, 1, 2))
    Project.create!(user: brief, name: "Brief", kind: "game").hackatime_links.create!(user_id: brief.id, hackatime_project: "brief-proj", link_method: "manual")
    HourEntry.create!(user: brief, local_date: DAY, seconds: 120, source: "hackatime", hackatime_project: "brief-proj", idempotency_key: "snap-0")
    coder = User.create!(hca_uid: "snap-code", created_at: Time.utc(2026, 1, 1), onboarded_at: Time.utc(2026, 1, 2))
    Project.create!(user: coder, name: "Snap", kind: "game").hackatime_links.create!(user_id: coder.id, hackatime_project: "snap-proj", link_method: "manual")
    HourEntry.create!(user: coder, local_date: DAY, seconds: 900, source: "hackatime", hackatime_project: "snap-proj", idempotency_key: "snap-1")
    unlinked = User.create!(hca_uid: "snap-unlinked", created_at: Time.utc(2026, 1, 1), onboarded_at: Time.utc(2026, 1, 2))
    HourEntry.create!(user: unlinked, local_date: DAY, seconds: 7200, source: "hackatime", hackatime_project: "not-linked", idempotency_key: "snap-2")

    snapshot
    assert_equal 1, value("people.active"), "only the 15 minute coder"
    assert_equal 1, value("people.visited")
    assert_equal 3, value("people.active_either"), "the visitor, the 2 minute coder and the 15 minute coder"
    assert_equal 1, value("people.site_day")
    assert_equal 1020, value("hours.coded_seconds"), "the hours figure counts linked projects only, not the unlinked 2 hours"
    today = AdminMetrics.new(today: DAY, minimum_seconds: 900).daily.last
    assert_equal [ today.active_users, today.visited, today.active_either ], %w[people.active people.visited people.active_either].map { |key| value(key) }
  end

  test "running it again overwrites today's numbers and writes no second row" do
    snapshot
    rows = AnalyticsDailySnapshot.count
    total = value("people.total")
    build_user

    snapshot
    assert_equal rows, AnalyticsDailySnapshot.count
    assert_equal total + 1, value("people.total")
  end

  test "another day's rows are never touched" do
    snapshot(DAY - 1)
    before = AnalyticsDailySnapshot.where(day: DAY - 1).order(:key).pluck(:key, :value)
    build_user

    snapshot
    assert_equal before, AnalyticsDailySnapshot.where(day: DAY - 1).order(:key).pluck(:key, :value)
  end

  test "small cells are stored exactly: a stored history can never be turned back from a suppressed value" do
    3.times { order_for(build_user) }
    snapshot
    assert_equal 3, value("orders.requested")
    assert_equal 0, value("orders.shipped")

    buyer = build_user
    2.times { order_for(buyer) }
    snapshot
    assert_equal 5, value("orders.requested")
    assert_empty AnalyticsDailySnapshot.where("value < 0"), "no key holds a placeholder"
  end

  test "staff, simulated and listed players are left out of every number" do
    before = snapshot.then { { people: value("people.total"), pending: value("ships.pending_review") } }
    sim = User.create!(hca_uid: "sim!#{SecureRandom.hex(4)}", display_name: "Sim", created_at: NOON, signed_up_on: DAY)
    ship_damage(sim, 3600, on: DAY)
    5.times { order_for(sim) }

    snapshot
    assert_equal before[:people], value("people.total")
    assert_equal before[:pending], value("ships.pending_review")
    assert_equal 0, value("orders.requested")
  end

  test "ships by status, the review queue and the boss come from real people" do
    make_boss
    people = Array.new(5) { build_user }
    people.each { |person| ship_damage(person, 3600, on: DAY - 1) }
    ship_damage(people.first, 7200, on: DAY - 1, status: "approved", approved_seconds: 3600)
    ship_damage(people.second, 1800, on: DAY - 1, status: "rejected")

    snapshot
    assert_equal 5, value("ships.submitted")
    assert_equal 1, value("ships.approved")
    assert_equal 5, value("ships.pending_review")
    assert_operator value("ships.oldest_wait_hours"), :>=, 24
    assert_equal 5 * 3600 + 3600, value("boss.damage_seconds")
    assert_equal 6, value("boss.damage_hp"), "at x1 an hour is an HP"
  end

  test "the boss damage keeps raw seconds and adds HP: a multiplier raises the HP, never the seconds" do
    make_boss
    person = build_user
    ship_damage(person, 2 * 3600, on: DAY - 1, multiplier_milli: 14_000) # 2 hours at x14 is 28 HP
    ship_damage(build_user, 3600, on: DAY - 1) # 1 hour at x1 is 1 HP

    snapshot
    assert_equal 3 * 3600, value("boss.damage_seconds")
    assert_equal 29, value("boss.damage_hp")
  end

  test "ships that do not count (drafts, withdrawn, rejected), staff and simulated players add no damage" do
    make_boss
    staff = User.create!(hca_uid: "ident!staff-snap", display_name: "Staff")
    original = ENV["ADMIN_HCA_UIDS"]
    ENV["ADMIN_HCA_UIDS"] = staff.hca_uid
    simulated = User.create!(hca_uid: "sim!snap-damage", display_name: "Sim")
    ship_damage(build_user, 3600, on: DAY - 1)
    ship_damage(build_user, 3600, on: DAY - 1, status: "withdrawn")
    ship_damage(build_user, 3600, on: DAY - 1, status: "rejected")
    ship_damage(build_user, 3600, status: "draft")
    ship_damage(staff, 3600, on: DAY - 1)
    ship_damage(simulated, 3600, on: DAY - 1)

    snapshot
    assert_equal [ 3600, 1 ], [ value("boss.damage_seconds"), value("boss.damage_hp") ]
  ensure
    original.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = original
  end

  test "on the day a boss fell and its successor spawned the gauge sums both, so the fallen boss's damage is not erased" do
    first = make_boss(hp: 3, hp_per_hour_milli: 1000, spawned_at: Time.utc(2026, 11, 13))
    people = Array.new(5) { build_user }
    people.first(3).each { |person| ship_damage(person, 3600, on: Time.utc(2026, 11, 16, 9)) } # kills the first boss
    travel_to(Time.utc(2026, 11, 16, 9, 0, 1)) { Bosses::CheckDefeat.call(first) }
    second = Boss.live.sole
    assert_equal 2, second.number
    ship_damage(people.fourth, 7200, on: Time.utc(2026, 11, 16, 11), multiplier_milli: 10_000) # hits the new boss: 2 hours at x10

    snapshot
    assert_equal 3 * 3600 + 7200, value("boss.damage_seconds")
    assert_equal 3 + 20, value("boss.damage_hp")
    assert_equal 3 * 3600, Bosses::Damage.for(first.reload)
    # The next day only the new boss is live.
    travel_to(NOON + 1.day) { snapshot(DAY + 1) }
    assert_equal [ 7200, 20 ], [ value("boss.damage_seconds", DAY + 1), value("boss.damage_hp", DAY + 1) ]
  end

  test "a boss that ended before the day began is not counted on it" do
    old = make_boss(hp: 2, hp_per_hour_milli: 1000, spawned_at: Time.utc(2026, 11, 13), defeated_at: Time.utc(2026, 11, 15, 8))
    make_boss(spawned_at: Time.utc(2026, 11, 15, 8))
    ship_damage(build_user, 3 * 3600, on: Time.utc(2026, 11, 14, 9), boss: old)
    ship_damage(build_user, 3600, on: Time.utc(2026, 11, 16, 9))

    snapshot
    assert_equal 3600, value("boss.damage_seconds"), "only the boss live on the 16th"
  end

  test "on a fall day the HP is floored per boss and then added, so it matches the two bars (not one more HP from the fractions)" do
    old = make_boss(hp: 1, hp_per_hour_milli: 1000, spawned_at: Time.utc(2026, 11, 13), defeated_at: Time.utc(2026, 11, 16, 8))
    make_boss(spawned_at: Time.utc(2026, 11, 16, 8))
    ship_damage(build_user, 3600, on: Time.utc(2026, 11, 16, 7), boss: old, multiplier_milli: 1500) # 1.5 HP, the bar says 1
    ship_damage(build_user, 3600, on: Time.utc(2026, 11, 16, 9), multiplier_milli: 1500)            # 1.5 HP on the new boss, the bar says 1

    snapshot
    assert_equal 1, Bosses::BossMath.to_hp(Bosses::Damage.for(old))
    assert_equal 7200, value("boss.damage_seconds")
    assert_equal 2, value("boss.damage_hp")
  end

  test "a reviewer lowering approved hours lowers both numbers, and a ship from before the chain (no boss) is in neither" do
    make_boss
    ship_damage(build_user, 4 * 3600, on: DAY - 1, status: "approved", approved_seconds: 3600, multiplier_milli: 10_000)
    legacy = ship_damage(build_user, 5 * 3600, on: DAY - 1)
    legacy.update_columns(boss_id: nil)

    snapshot
    assert_equal [ 3600, 10 ], [ value("boss.damage_seconds"), value("boss.damage_hp") ]
  end

  test "no boss key without a boss for the day" do
    snapshot

    assert_nil value("boss.damage_seconds")
    assert_nil value("boss.damage_hp")
  end

  test "coins, notifications and hackatime breakdowns are keyed by kind, channel and state" do
    people = Array.new(5) { build_user }
    people.each do |person|
      CoinTransaction.create!(user: person, amount: 40, kind: "ship_approval", idempotency_key: SecureRandom.hex(8), created_at: NOON)
      CoinTransaction.create!(user: person, amount: -15, kind: "purchase", idempotency_key: SecureRandom.hex(8), created_at: NOON)
      Notification.create!(user: person, kind: "daily_reminder", channel: "email", status: "sent", scheduled_for: NOON, due_at: NOON,
                           idempotency_key: SecureRandom.hex(8))
      HackatimeConnection.create!(user: person, hackatime_uid: SecureRandom.random_number(10**9).to_s, access_token: "t", connected_at: NOON, last_synced_at: NOON)
    end

    snapshot
    assert_equal 200, value("coins.issued.ship_approval")
    assert_equal 75, value("coins.spent.purchase")
    assert_equal 5, value("notifications.email.daily_reminder.sent")
    assert_equal 5, value("hackatime.healthy")
    assert_equal 0, value("hackatime.needs_reconnect")
  end

  test "events and visits are counted for the day" do
    visitors = Array.new(5) { |index| AnalyticsVisit.create!(visit_key: SecureRandom.hex(16), started_at: NOON - index.minutes) }
    visitors.each { |visit| AnalyticsEvent.create!(name: "landing_viewed", props: {}, occurred_at: NOON, visit: visit) }
    AnalyticsVisit.create!(visit_key: SecureRandom.hex(16), started_at: NOON - 2.days)

    snapshot
    assert_equal 5, value("visits.total")
    assert_equal 5, value("events.landing_viewed")
    assert_operator value("events.total"), :>=, 5
    assert_equal 0, value("visits.signed_up")
  end

  test "a visit whose person was created after it began counts as signed up" do
    visit = AnalyticsVisit.create!(visit_key: SecureRandom.hex(16), started_at: NOON - 10.minutes)
    visit.update!(user: build_user.tap { |person| person.update_columns(created_at: NOON - 5.minutes) })

    snapshot
    assert_equal 1, value("visits.signed_up")
  end

  test "deleting a person afterwards leaves what was stored" do
    people = Array.new(5) { build_user }
    people.each { |person| order_for(person) }
    snapshot
    assert_equal 5, value("orders.requested")

    people.each(&:destroy!)
    assert_equal 5, value("orders.requested")
    assert_equal 5, AnalyticsDailySnapshot.find_by!(day: DAY, key: "orders.requested").value
  end

  test "nothing stored names or points at a person" do
    person = build_user
    person.update_columns(display_name: "Quentin Q. Uniqueperson", email: "quentin.unique@example.com", slack_id: "UQUENTIN99")
    order_for(person)
    snapshot

    stored = AnalyticsDailySnapshot.pluck(:key, :value).flatten.join(" ")
    [ "Quentin", "quentin", "UQUENTIN99", person.hca_uid, person.id.to_s ].each { |text| assert_not_includes stored, text unless text == person.id.to_s }
    assert_not_includes AnalyticsDailySnapshot.column_names, "user_id"
  end

  test "finishing yesterday rewrites its flows for the whole day, keeps its gauges and does it once" do
    people = Array.new(2) { build_user }
    travel_to(Time.utc(2026, 11, 17, 4, 45)) # 23:45 EST on the 16th: the last hourly run of the Eastern day
    snapshot
    people.each { |person| person.update_columns(created_at: Time.utc(2026, 11, 17, 4, 50)) } # 23:50 EST
    order_for(people.first)
    gauge = value("people.total")
    assert_equal 0, value("signups")

    travel_to(Time.utc(2026, 11, 17, 0, 45))
    assert_nil Analytics::Snapshot.finalize_previous_day, "00:45 UTC is still the 16th in New York: nothing to finish yet"
    travel_to(Time.utc(2026, 11, 17, 5, 45)) # 00:45 EST on the 17th
    finished = Analytics::Snapshot.finalize_previous_day

    assert_equal DAY, finished.day
    assert_equal 2, value("signups"), "the people who joined in the last 15 minutes are in"
    assert_equal gauge, value("people.total"), "a gauge keeps the value of the last run of the day"
    assert_equal 0, value("orders.requested"), "so does an order gauge"
    assert_equal 1, value(Analytics::Snapshot::FINAL_KEY)
    assert_nil Analytics::Snapshot.finalize_previous_day, "once"
  end

  # --- Eastern days, daylight saving, and the cutover from UTC days ---

  def signup(at) = User.create!(hca_uid: "snap-signup-#{SecureRandom.hex(4)}", created_at: at)

  # Rows as the job stored them before the change: a UTC day, no zone marker.
  def stored_utc_day(day, final:)
    AnalyticsDailySnapshot.create!(day: day, key: "signups", value: 7)
    AnalyticsDailySnapshot.create!(day: day, key: Analytics::Snapshot::FINAL_KEY, value: 1) if final
  end

  test "a day's flows run from Eastern midnight to Eastern midnight: 23:30 Eastern is that day, 00:30 Eastern the next" do
    signup(Time.utc(2026, 11, 16, 4, 30)) # 23:30 EST on the 15th, though the 16th in UTC
    signup(Time.utc(2026, 11, 16, 5, 30)) # 00:30 EST on the 16th
    signup(Time.utc(2026, 11, 17, 4, 30)) # 23:30 EST on the 16th, the 17th in UTC
    signup(Time.utc(2026, 11, 17, 5, 30)) # 00:30 EST on the 17th
    travel_to(Time.utc(2026, 11, 17, 6)) do
      snapshot(DAY - 1)
      snapshot(DAY)
      snapshot(DAY + 1)
    end
    assert_equal [ 1, 2, 1 ], [ value("signups", DAY - 1), value("signups", DAY), value("signups", DAY + 1) ]
    assert_equal [ 1, 1440 ], [ value(Analytics::Snapshot::ZONE_KEY), value(Analytics::Snapshot::WINDOW_KEY) ]
  end

  test "the daylight saving days are 25 and 23 hours long, and every signup around them is on exactly one day" do
    autumn = [ Time.utc(2026, 11, 1, 3, 59), Time.utc(2026, 11, 1, 4), Time.utc(2026, 11, 1, 5, 30), Time.utc(2026, 11, 1, 6, 30), Time.utc(2026, 11, 2, 4, 59), Time.utc(2026, 11, 2, 5) ]
    spring = [ Time.utc(2026, 3, 8, 4, 59), Time.utc(2026, 3, 8, 5), Time.utc(2026, 3, 8, 7, 30), Time.utc(2026, 3, 9, 3, 59), Time.utc(2026, 3, 9, 4) ]
    (autumn + spring).each { |at| signup(at) }
    days = [ Date.new(2026, 10, 31), Date.new(2026, 11, 1), Date.new(2026, 11, 2), Date.new(2026, 3, 7), Date.new(2026, 3, 8), Date.new(2026, 3, 9) ]
    days.each { |day| snapshot(day) }

    assert_equal [ 1440, 1500, 1440, 1440, 1380, 1440 ], days.map { |day| value(Analytics::Snapshot::WINDOW_KEY, day) }
    assert_equal [ 1, 4, 1, 1, 3, 1 ], days.map { |day| value("signups", day) }
    assert_equal autumn.size + spring.size, days.sum { |day| value("signups", day) }, "no signup is lost or counted twice"
  end

  test "the cutover: the first Eastern day after a stored UTC day starts where that day ended, so no hour is lost or counted twice" do
    stored_utc_day(DAY - 1, final: true) # covered 00:00 UTC on the 15th up to 00:00 UTC on the 16th
    signup(Time.utc(2026, 11, 15, 23, 30)) # in the stored UTC day: not again
    signup(Time.utc(2026, 11, 16, 2))      # 21:00 EST on the 15th: after the UTC day ended, so on the cutover day
    signup(Time.utc(2026, 11, 17, 4, 30))  # 23:30 EST on the 16th: still the cutover day
    signup(Time.utc(2026, 11, 17, 5, 30))  # 00:30 EST on the 17th: the next day, an ordinary Eastern day

    snapshot
    assert_equal 2, value("signups")
    assert_equal 1440 + 300, value(Analytics::Snapshot::WINDOW_KEY), "from 00:00 UTC on the 16th to 00:00 EST on the 17th: 29 hours, once"
    assert_equal 1, value(Analytics::Snapshot::ZONE_KEY)
    assert_equal 7, value("signups", DAY - 1), "the UTC day is never touched"
    assert_nil value(Analytics::Snapshot::ZONE_KEY, DAY - 1)

    travel_to(Time.utc(2026, 11, 17, 12)) { snapshot(DAY + 1) }
    assert_equal [ 1, 1440 ], [ value("signups", DAY + 1), value(Analytics::Snapshot::WINDOW_KEY, DAY + 1) ], "after the cutover day, days are plain Eastern days"
  end

  test "a UTC day that was already finished is never rewritten as an Eastern day; the next day takes the hours after it (deployed in the Eastern evening)" do
    stored_utc_day(DAY - 1, final: true)
    stored_utc_day(DAY, final: false) # the old job had already started the 16th in UTC
    signup(Time.utc(2026, 11, 16, 1))  # 20:00 EST on the 15th: in neither stored UTC day's finished hours, so on the 16th

    travel_to(Time.utc(2026, 11, 16, 2, 45)) do # 21:45 EST on the 15th, just after the deploy: the Eastern today is the finished UTC 15th
      result = Analytics::Snapshot.call
      assert_equal [ DAY - 1, 0 ], [ result.day, result.keys ]
      assert_nil Analytics::Snapshot.finalize_previous_day
    end
    assert_equal [ 7, nil ], [ value("signups", DAY - 1), value(Analytics::Snapshot::ZONE_KEY, DAY - 1) ]

    travel_to(Time.utc(2026, 11, 16, 5, 45)) { Analytics::Snapshot.call } # 00:45 EST on the 16th
    assert_equal [ 1, 1, 1440 + 300 ], [ value("signups"), value(Analytics::Snapshot::ZONE_KEY), value(Analytics::Snapshot::WINDOW_KEY) ]
  end

  test "there is nothing to finish for a day the job never ran" do
    assert_nil Analytics::Snapshot.finalize_previous_day(today: DAY)
    assert_equal 0, AnalyticsDailySnapshot.count
  end

  test "rake analytics:snapshot writes the day, prints counts only and records its run" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("analytics:snapshot")
    task = Rake::Task["analytics:snapshot"]
    task.reenable
    output = capture_io { task.invoke }.first

    assert_match(/\Aanalytics:snapshot day=2026-11-16 keys=\d+\n\z/, output)
    run = JobRun.find_by!(name: "analytics:snapshot")
    assert_equal "ok", run.status
    assert_equal AnalyticsDailySnapshot.where(day: DAY).count, run.counts["keys"]
  end
end
