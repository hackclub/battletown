require "test_helper"
require_relative "../../support/ships_test_support"

# Staff simulated time on their own account (StaffSimulation::Change): add, fill, reset, with a pinned clock and a player time zone west of UTC.
class StaffSimulation::ChangeTest < ActiveSupport::TestCase
  include ShipsTestSupport

  # 18:00 UTC on Thursday 3 December 2026 is 10:00 in Los Angeles: the staff member's today is the 3rd.
  NOW = Time.utc(2026, 12, 3, 18)
  TODAY = Date.new(2026, 12, 3)

  setup do
    travel_to NOW
    @original_admins = ENV["ADMIN_HCA_UIDS"]
    @staff = users(:onboarded)
    @staff.update_columns(time_zone: "America/Los_Angeles", created_at: Time.utc(2026, 11, 1, 20), signed_up_on: Date.new(2026, 11, 1))
    ENV["ADMIN_HCA_UIDS"] = @staff.hca_uid
  end

  teardown do
    @original_admins.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_admins
  end

  def change(**attributes) = StaffSimulation::Change.new(staff: @staff.reload, token: AdminUsers::Adjustment.new_token, **attributes)

  def add(minutes: "15", date: TODAY.iso8601, target: "project", **rest) = change(minutes: minutes, date: date, target: target, **rest).add!

  def streak = Dashboard::Streaks.call(user: @staff.reload, today: TODAY).quick_days

  def simulated = StaffSimulation.entries(@staff)

  # --- add ---

  test "an add writes one tagged adjustment row on the staff member's own date, one audit row, and the dashboard counts it" do
    outcome = add(minutes: "30")

    assert outcome.applied?
    row = simulated.sole
    assert_equal [ "adjustment", 1800, TODAY, "staff:simulation:#{@staff.id}", "Staff simulation: not real coding time" ],
                 [ row.source, row.seconds, row.local_date, row.created_by, row.note ]
    assert_match(/\Astaff_sim:[0-9a-f]{32}\z/, row.idempotency_key)
    assert_equal 1800, StaffSimulation.net_seconds(@staff)
    assert_equal 1, streak, "today reached the 15-minute mark"
    event = AdminAuditEvent.sole
    assert_equal [ "time_simulated", @staff.id, "User", @staff.id ], [ event.action, event.actor_id, event.subject_type, event.subject_id ]
    assert_equal({ "mode" => "add", "local_date" => "2026-12-03", "seconds" => 1800, "requested_seconds" => 1800, "entry_id" => row.id, "resettled" => false }, event.metadata)
    assert_empty AdminAudit::Metadata.problems(event.metadata)
  end

  test "the same form submitted twice writes once" do
    form = change(minutes: "15", date: TODAY.iso8601, target: "project")
    assert form.add!.applied?
    again = StaffSimulation::Change.new(staff: @staff, minutes: "15", date: TODAY.iso8601, target: "project", token: form.token)
    assert_equal :duplicate, again.add!.status
    assert_equal 1, simulated.count
    assert_equal 1, AdminAuditEvent.count
  end

  test "the time counts toward the active project's first linked Hackatime project" do
    project = make_project(@staff, name: "Real One", hackatime: "real-one")
    project.update_columns(active: true)
    add(minutes: "60")

    assert_equal "real-one", simulated.sole.hackatime_project
    assert_equal 3600, Ships::Window.call(project).seconds, "the ship page shows it"
  end

  test "an active project with no Hackatime link gets the made-up staff-simulation link, and none means streak only" do
    project = Project.create!(user: @staff, name: "Linkless", kind: "game", active: true)
    add
    assert_equal StaffSimulation::PROJECT_NAME, simulated.sole.hackatime_project
    assert_equal [ StaffSimulation::PROJECT_NAME ], project.hackatime_links.pluck(:hackatime_project)
    assert_equal 900, Ships::Window.call(project).seconds

    add(minutes: "15", target: "none")
    assert_nil simulated.order(:id).last.hackatime_project
    assert_equal 900, Ships::Window.call(project).seconds, "time with no project never reaches a ship"
  end

  test "a day never passes the daily cap: the add is cut down, and a full day is refused" do
    add_real = HourEntry.create!(user: @staff, local_date: TODAY, seconds: 43_200 - 300, source: "manual", note: "real", idempotency_key: "real-1")
    assert add_real.persisted?

    outcome = add(minutes: "15")
    assert outcome.capped
    assert_equal 300, simulated.sole.seconds

    error = assert_raises(StaffSimulation::Change::Invalid) { add(minutes: "15") }
    assert_match(/already at the daily cap/, error.message)
    assert_equal 1, simulated.count
  end

  test "minutes, dates and the target are checked" do
    { { minutes: "0" } => /Minutes must be a whole number from 1 to 720/, { minutes: "721" } => /from 1 to 720/, { minutes: "ten" } => /whole number/,
      { date: (TODAY + 1).iso8601 } => /from 2026-11-19 to 2026-12-03/, { date: (TODAY - 15).iso8601 } => /from 2026-11-19/,
      { date: "yesterday" } => /must be a date/, { target: "someone-else" } => /active project or nothing/ }.each do |given, message|
      error = assert_raises(StaffSimulation::Change::Invalid) { add(**given) }
      assert_match message, error.message, given.inspect
    end
    assert_raises(StaffSimulation::Change::Invalid) { change(minutes: "15", date: TODAY.iso8601, token: "not-a-token").add! }
    assert_equal 0, simulated.count
    assert_equal 0, AdminAuditEvent.count
  end

  test "a date before the first counted day is refused (it would count for nothing)" do
    @staff.update_columns(signed_up_on: TODAY - 2)
    error = assert_raises(StaffSimulation::Change::Invalid) { add(date: (TODAY - 3).iso8601) }
    assert_match(/from 2026-12-01/, error.message)
  end

  test "someone who is not staff can write nothing, even calling the service directly" do
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    [ -> { add }, -> { change(days: "7").fill! }, -> { change.reset! } ].each do |call|
      error = assert_raises(StaffSimulation::Change::Invalid) { call.call }
      assert_match(/staff only/, error.message)
    end
    assert_equal [ 0, 0 ], [ HourEntry.count, AdminAuditEvent.count ]
  end

  test "an add or a fill waits while one of your ships is waiting for review (its streak bonus reads the settled days); the reset never does" do
    project = make_project(@staff, name: "Real One", hackatime: "real-one")
    project.update_columns(active: true)
    add(minutes: "15")
    code(@staff, TODAY - 1, 2 * HOUR, hackatime: "real-one")
    Bosses::Seed.call
    Ship.create!(user: @staff, project: project, status: "submitted", description: "d", repo_url: REPO, coded_seconds: 7200, window_start_date: TODAY - 1,
                 window_end_date: TODAY - 1, daily_seconds: { (TODAY - 1).iso8601 => 7200 }, hackatime_projects: [ "real-one" ], submitted_at: NOW,
                 boss: Boss.live.first, damage_multiplier_milli: 1000, tutorial_based: false)

    [ -> { add }, -> { change(days: "3").fill! } ].each do |call|
      error = assert_raises(StaffSimulation::Change::Invalid) { call.call }
      assert_match(/ship waiting for review/, error.message)
    end
    assert change.reset!.applied?
  end

  # --- fill: a streak, even over days that already settled ---

  test "fill tops the last N days up to the 15-minute mark, re-settles settled days, and shows the streak" do
    Game::Settle.call(@staff) # every closed day so far settled with no time: a streak of 0
    settled_through = DailyResult.where(user_id: @staff.id).maximum(:local_date)
    assert_equal TODAY - 1, settled_through, "yesterday settled at local midnight plus the grace hours"
    assert_equal 0, streak

    outcome = change(days: "7", target: "project").fill!

    assert outcome.applied?
    assert_equal 7, outcome.days
    assert_equal ((TODAY - 6)..TODAY).to_a, simulated.order(:local_date).pluck(:local_date)
    assert(simulated.all? { |row| row.seconds == 900 })
    assert_equal 7, streak
    results = DailyResult.where(user_id: @staff.id, local_date: (TODAY - 6)..(TODAY - 1)).order(:local_date)
    assert_equal [ true ] * 6, results.map(&:quick_met), "the settled days were worked out again with the time in"
    assert_equal 6, results.last.streak_15
    event = AdminAuditEvent.sole
    assert_equal({ "mode" => "fill", "days" => 7, "entry_count" => 7, "seconds" => 6300, "first_date" => "2026-11-27", "last_date" => "2026-12-03", "resettled" => true }, event.metadata)

    assert_equal :nothing, change(days: "7").fill!.status, "pressing it again adds nothing"
    assert_equal 7, simulated.count
    assert_equal 1, AdminAuditEvent.count
  end

  test "fill leaves a day that already has 15 minutes alone and tops up one that has less" do
    HourEntry.create!(user: @staff, local_date: TODAY - 1, seconds: 1200, source: "manual", note: "real", idempotency_key: "real-a")
    HourEntry.create!(user: @staff, local_date: TODAY - 2, seconds: 600, source: "manual", note: "real", idempotency_key: "real-b")
    change(days: "3").fill!

    assert_equal({ TODAY - 2 => 300, TODAY => 900 }, simulated.pluck(:local_date, :seconds).to_h)
    assert_equal 3, streak
  end

  test "fill counts days from 1 to 14 and never before the first counted day" do
    @staff.update_columns(signed_up_on: TODAY - 2)
    assert_equal 3, change(days: "14").fill!.days
    [ "0", "15", "x" ].each { |days| assert_raises(StaffSimulation::Change::Invalid) { change(days: days).fill! } }
  end

  # --- the pace on settled days (daily_results.personal_goal_minutes / personal_goal_streak) ---

  SETTLED_FIELDS = %w[local_date raw_seconds quick_met goal_met freeze_used streak_15 goal_streak freeze_available days_since_freeze bonus_bps
                      personal_goal_minutes personal_goal_streak].freeze

  def settled_days = DailyResult.where(user_id: @staff.id).chronological.map { |row| row.attributes.slice(*SETTLED_FIELDS) }

  test "with a pace set, fill re-settles the days against that pace and the reset gives back exactly the rows there were" do
    @staff.update_columns(pace_minutes: 30)
    ((TODAY - 4)..(TODAY - 1)).each { |day| HourEntry.create!(user: @staff, local_date: day, seconds: 40 * 60, source: "manual", note: "real", idempotency_key: "pace-#{day}") }
    Game::Settle.call(@staff)
    before = settled_days
    assert_equal [ 30 ], before.map { |row| row["personal_goal_minutes"] }.uniq
    assert_equal [ 1, 2, 3, 4 ], before.last(4).map { |row| row["personal_goal_streak"] }

    change(days: "7").fill!
    add(minutes: "60", date: (TODAY - 6).iso8601, target: "none")
    during = settled_days
    assert_equal [ 30 ], during.map { |row| row["personal_goal_minutes"] }.uniq, "re-settled days keep the pace"
    assert_equal [ 1, 0, 1, 2, 3, 4 ], during.last(6).map { |row| row["personal_goal_streak"] }, "the 60-minute day meets the pace, a 15-minute one does not"

    change.reset!
    assert_equal before, settled_days
  end

  test "a pace changed since a day settled never rewrites it, through a fill and the reset; a day settled for the first time takes today's pace" do
    @staff.update_columns(pace_minutes: 30)
    Game::Settle.call(@staff, through: NOW - 1.day)
    before = settled_days
    assert_equal TODAY - 2, before.last["local_date"]
    @staff.update_columns(pace_minutes: 90)

    change(days: "5").fill!
    rows = settled_days.index_by { |row| row["local_date"] }
    assert_equal 30, rows.fetch(TODAY - 2)["personal_goal_minutes"]
    assert_equal 90, rows.fetch(TODAY - 1)["personal_goal_minutes"], "yesterday settled for the first time now, at the pace now"

    change.reset!
    assert_equal before, settled_days.reject { |row| row["local_date"] == TODAY - 1 }
    assert_equal 90, settled_days.last["personal_goal_minutes"]
  end

  test "days settled before paces were stored stay NULL through a fill and the reset, and still count against the game's goal" do
    Game::Settle.call(@staff)
    DailyResult.where(user_id: @staff.id).update_all(personal_goal_minutes: nil, personal_goal_streak: nil) # rows from before the column was written
    @staff.update_columns(pace_minutes: 30)
    before = settled_days

    change(days: "3").fill!
    assert_equal [ nil ], settled_days.map { |row| row["personal_goal_minutes"] }.uniq
    assert_equal [ nil ], settled_days.map { |row| row["personal_goal_streak"] }.uniq
    change.reset!
    assert_equal before, settled_days
  end

  # --- reset ---

  test "reset takes every simulated minute back out per date and project, removes the made-up link and brings the real streak back" do
    project = Project.create!(user: @staff, name: "Linkless", kind: "game", active: true)
    HourEntry.create!(user: @staff, local_date: TODAY - 1, seconds: 1200, source: "manual", note: "real", idempotency_key: "real-a")
    Game::Settle.call(@staff)
    change(days: "5").fill!
    add(minutes: "120", date: (TODAY - 3).iso8601, target: "none")
    assert_equal 5, streak
    assert_operator Ships::Window.call(project).seconds, :>, 0

    outcome = change.reset!

    assert outcome.applied?
    assert_equal 0, StaffSimulation.net_seconds(@staff)
    assert_equal 0, simulated.sum(:seconds)
    assert(simulated.where("seconds < 0").all? { |row| row.source == "adjustment" && row.created_by == "staff:simulation:#{@staff.id}" })
    assert_equal 0, Ships::Window.call(project.reload).seconds, "the same project's window is back to its real time"
    assert_empty project.hackatime_links, "the made-up link is gone"
    assert_equal 1, streak, "only the real day before today counts again"
    assert_equal [ false, false, true ], DailyResult.where(user_id: @staff.id, local_date: (TODAY - 3)..(TODAY - 1)).order(:local_date).map(&:quick_met)
    event = AdminAuditEvent.where(action: "simulated_time_removed").sole
    assert_equal 5, event.metadata["entry_count"], "one per date and project: four filled days (the real one was left alone) and the 120 minutes with no project"
    assert_equal true, event.metadata["link_removed"]
    assert_empty AdminAudit::Metadata.problems(event.metadata)

    assert_equal :nothing, change.reset!.status, "twice is harmless"
    assert_equal 1, AdminAuditEvent.where(action: "simulated_time_removed").count
  end

  test "reset keeps a real Hackatime link and only takes out what was simulated on it" do
    project = make_project(@staff, name: "Real One", hackatime: "real-one")
    project.update_columns(active: true)
    code(@staff, TODAY - 1, 1800, hackatime: "real-one")
    add(minutes: "60")
    assert_equal 5400, Ships::Window.call(project).seconds

    change.reset!
    assert_equal 1800, Ships::Window.call(project).seconds
    assert_equal [ "real-one" ], project.hackatime_links.pluck(:hackatime_project)
  end

  test "real time is never touched: only the staff member's own simulation rows are read" do
    other = User.create!(hca_uid: "ident!other", created_at: Time.utc(2026, 11, 1), signed_up_on: Date.new(2026, 11, 1), time_zone: "UTC")
    HourEntry.create!(user: other, local_date: TODAY, seconds: 900, source: "adjustment", note: "Staff simulation: not real coding time",
                      created_by: "staff:simulation:#{other.id}", idempotency_key: "theirs")
    add
    change.reset!
    assert_equal 900, HourEntry.where(user_id: other.id).sum(:seconds)
    assert_equal 1, HourEntry.where(user_id: other.id).count
  end
end
