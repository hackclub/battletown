require "test_helper"
require_relative "../../support/fighters_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/coins_helper"
require_relative "../../support/quests_helper"

# Where a staff member's simulated time (StaffSimulation) must never reach: anything another person sees or is paid from, the live boss, and
# the staff numbers. The staff member's own screens do count it (StaffSimulation::ChangeTest).
class StaffSimulation::ExposureTest < ActiveSupport::TestCase
  include FightersHelper
  include ShipsTestSupport
  include CoinsHelper
  include QuestsHelper

  setup do
    @original_admins = ENV["ADMIN_HCA_UIDS"]
  end

  teardown do
    @original_admins.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_admins
  end

  def staff!(user)
    ENV["ADMIN_HCA_UIDS"] = user.hca_uid
    user
  end

  # A row exactly as StaffSimulation::Change writes it (through AdminUsers::SimulatedHours), at a chosen instant.
  def simulate(user, date, seconds, project: nil, recorded_at: Time.current)
    HourEntry.create!(user: user, local_date: date, seconds: seconds, source: "adjustment", note: AdminUsers::SimulatedHours::REASON,
                      created_by: StaffSimulation.created_by_for(user), hackatime_project: project, idempotency_key: "staff_sim:#{SecureRandom.hex(16)}",
                      recorded_at: recorded_at)
  end

  def token = AdminUsers::Adjustment.new_token

  # --- the boss stage everybody sees ---

  test "the boss stage never shows a staff member for simulated time, and still shows real coding" do
    boss = make_boss
    staff = staff!(fighter("staff", seconds: nil))
    now = FightersHelper::NOW # not QuestsHelper's NOW, which this class also sees
    simulate(staff, now.to_date, 2 * HOUR, recorded_at: now - 1.hour)
    real = fighter("real", seconds: 1800)

    stage = fighters_at(boss)
    assert_equal 1, stage.total, "only the real coder"
    assert_equal [ Bosses::Fighters.key_for(real.id, boss) ], stage.circles.map(&:key)

    code_ago(staff, 1200, project: nil) # real time from the same staff member counts as always
    assert_equal 2, fighters_at(boss).total
  end

  # --- coins someone else is paid ---

  test "a crewmate's simulated time earns the person who ships no crew bonus" do
    travel_to Time.utc(2026, 11, 10, 12)
    Flipper.enable(:team)
    shipper = build_user(created_on: Date.new(2026, 11, 1))
    mate = staff!(build_user(created_on: Date.new(2026, 11, 1)))
    team = Team.create!(invite_token: Team.new_token, invite_expires_at: 1.day.from_now)
    [ shipper, mate ].each { |member| TeamMembership.create!(team: team, user: member, joined_at: Time.utc(2026, 10, 31, 9)) }
    project = make_project(shipper)
    (1..3).each { |day| code(shipper, Date.new(2026, 11, day), 4 * HOUR) }
    (1..3).each { |day| simulate(mate, Date.new(2026, 11, day), HOUR) }
    ship = submit_ship(project)
    Ships::Approve.call(ship: ship, reviewer: users(:onboarded), approved_seconds: ship.coded_seconds, now: Time.current)

    assert_empty CoinTransaction.where(user_id: shipper.id, kind: "team_bonus"), "simulated time is not a crewmate coding"
    assert_empty CoinTransaction.where(user_id: mate.id)
  ensure
    Flipper.disable(:team)
  end

  # --- Plinko and quests (a public weekly board; completions are never undone and pay real coins) ---

  test "simulated time earns no Plinko balls" do
    staff = staff!(users(:onboarded))
    today = Hours::Days.today(staff)
    simulate(staff, today, HOUR)
    assert_equal 0, Plinko::Balls.for(staff).available
    HourEntry.create!(user: staff, local_date: today, seconds: 600, source: "manual", note: "real", idempotency_key: "real-plinko")
    assert_equal 2, Plinko::Balls.for(staff).available
  end

  test "simulated time completes no quest" do
    travel_to QuestsHelper::NOW
    quest = make_quest(target: 2)
    staff = staff!(quest_user)
    simulate(staff, WEEK_START, 900)
    simulate(staff, WEEK_START + 1, 900)
    assert_not Quests::Goals.check(staff, quest).complete?
    code_at(staff, WEEK_START, 900)
    code_at(staff, WEEK_START + 1, 900)
    assert Quests::Goals.check(staff, quest).complete?
  end

  # --- the profile other players open ---

  test "someone else looking at the profile sees the streak without simulated time; the owner sees their dashboard's" do
    travel_to Time.utc(2026, 12, 3, 18)
    staff = staff!(users(:onboarded))
    staff.update_columns(signed_up_on: Date.new(2026, 11, 1), time_zone: "UTC")
    today = Date.new(2026, 12, 3)
    HourEntry.create!(user: staff, local_date: today - 1, seconds: 900, source: "manual", note: "real", idempotency_key: "real-yesterday")
    StaffSimulation::Change.new(staff: staff, days: "5", target: "none", token: token).fill!
    viewer = users(:new_user)

    assert_equal 5, Profiles::Presenter.new(user: staff, viewer: staff).streak_days
    assert_equal 1, Profiles::Presenter.new(user: staff, viewer: viewer).streak_days, "the real day only"

    StaffSimulation::Change.new(staff: staff, token: token).reset!
    assert_equal 1, Profiles::Presenter.new(user: staff, viewer: viewer).streak_days
    assert_equal 1, Profiles::Presenter.new(user: staff, viewer: staff).streak_days
  end

  # --- the live boss: a ship can't be sent with simulated time on the account ---

  test "a ship can't be sent for review while simulated time is on the account; a draft can, and after the reset only real time hits the boss" do
    travel_to Time.utc(2026, 12, 3, 18)
    boss = make_boss(hp: 10_000)
    staff = staff!(users(:onboarded))
    staff.update_columns(signed_up_on: Date.new(2026, 11, 1), time_zone: "UTC")
    project = make_project(staff, name: "Real One", hackatime: "real-one")
    project.update_columns(active: true)
    code(staff, Date.new(2026, 12, 1), 2 * HOUR, hackatime: "real-one")
    StaffSimulation::Change.new(staff: staff, minutes: "120", date: "2026-12-02", target: "project", token: token).add!

    error = assert_raises(Ships::Submit::SimulatedTime) { submit_ship(project) }
    assert_match(/would hurt the live boss/, error.message)
    assert_equal 0, Ship.where(project_id: project.id).where.not(status: "draft").count
    assert_equal 0, Bosses::Damage.for(boss)

    draft = submit_ship(project, submit: false)
    assert draft.status_draft?
    assert_equal 4 * HOUR, draft.coded_seconds, "the ship page shows the simulated hours"

    StaffSimulation::Change.new(staff: staff, token: token).reset!
    ship = Ships::Submit.call(project: project, ship: draft, attributes: ship_attrs, submit: true)
    assert ship.status_submitted?
    assert_equal 2 * HOUR, ship.coded_seconds
    assert_equal 2 * HOUR * ship.reload.damage_multiplier_milli / 1000, Bosses::Damage.for(boss), "only the real two hours"
  end

  # --- the staff numbers ---

  test "the staff numbers and the community preview do not move when staff simulate time" do
    travel_to Time.utc(2026, 12, 3, 18)
    make_boss
    staff = staff!(users(:onboarded))
    staff.update_columns(signed_up_on: Date.new(2026, 11, 1), time_zone: "UTC")
    Project.create!(user: staff, name: "Linkless", kind: "game", active: true)
    today = Date.new(2026, 12, 3)
    readings = lambda do
      metrics = AdminMetrics.call(today: today)
      [ metrics.daily.map(&:to_h), metrics.weekly.map(&:to_h), metrics.funnel.map(&:to_h), metrics.dropout.map(&:to_h), AdminStats.call(today: today).to_h,
        Bosses::Preview.call(Boss.live.first) ]
    end
    before = readings.call

    StaffSimulation::Change.new(staff: staff, days: "14", target: "project", token: token).fill!
    StaffSimulation::Change.new(staff: staff, minutes: "120", date: today.iso8601, target: "project", token: token).add!
    assert_operator StaffSimulation.net_seconds(staff), :>, 0
    assert_equal before, readings.call

    ENV["ADMIN_HCA_UIDS"] = "someone-else" # the control: the same rows on a player's account would move the numbers
    assert_not_equal before, readings.call
  end
end
