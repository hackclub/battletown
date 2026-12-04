require "test_helper"
require "rake"
require_relative "../../support/ships_test_support"
require_relative "../../support/merch_helper"
require_relative "../../support/sticker_helper"

# Simulated staff time and the real world (StaffSimulation): it never harms someone who is no longer staff (their leftover rows are taken out by
# the system), the made-up staff-simulation link is never a real link, and the claims that make something real (the free sticker, merch) wait
# for the reset, like a ship sent for review.
class StaffSimulation::RealWorldTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include MerchHelper
  include StickerTestHelper

  NOW = Time.utc(2026, 12, 3, 18)
  TODAY = Date.new(2026, 12, 3)

  setup do
    @original_admins = ENV["ADMIN_HCA_UIDS"]
    travel_to NOW
    @staff = build_user(created_on: Date.new(2026, 11, 1))
    staff!(@staff)
  end

  teardown do
    @original_admins.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_admins
  end

  def staff!(user) = ENV["ADMIN_HCA_UIDS"] = user.hca_uid

  def no_longer_staff! = ENV["ADMIN_HCA_UIDS"] = "someone-else"

  def token = AdminUsers::Adjustment.new_token

  def simulate!(user = @staff, minutes: "60", date: TODAY, target: "project")
    StaffSimulation::Change.new(staff: user.reload, minutes: minutes, date: date.iso8601, target: target, token: token).add!
  end

  def system_rows = AdminAuditEvent.where(actor_id: nil, action: "simulated_time_removed")

  # --- 1. someone dropped from ADMIN_HCA_UIDS is never locked out ---

  test "a former staff member's ship goes through: the system takes the leftover simulated rows out first and writes a system audit row" do
    make_boss(hp: 10_000)
    project = make_project(@staff, name: "Real One", hackatime: "real-one")
    project.update_columns(active: true)
    code(@staff, TODAY - 2, 2 * HOUR, hackatime: "real-one")
    simulate!(minutes: "120", date: TODAY - 1)
    assert_raises(Ships::Submit::SimulatedTime) { submit_ship(project) }

    no_longer_staff!
    ship = submit_ship(project)

    assert ship.status_submitted?
    assert_equal 2 * HOUR, ship.coded_seconds, "only the real time"
    assert_equal 0, StaffSimulation.net_seconds(@staff)
    row = system_rows.sole
    assert_equal [ "User", @staff.id ], [ row.subject_type, row.subject_id ]
    assert_equal({ "by" => "system", "trigger" => "ship_submit" }, row.metadata.slice("by", "trigger"))
    assert_equal 7200, row.metadata["seconds"]
    assert_empty AdminAudit::Metadata.problems(row.metadata)
  end

  test "the rake task takes one account's simulated time out by hand, staff or not" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("staff_simulation:reset")
    simulate!(minutes: "30")
    no_longer_staff!
    task = Rake::Task["staff_simulation:reset"]
    task.reenable
    out, = capture_io { task.invoke(@staff.id.to_s) }

    assert_match(/staff_simulation:reset user_id=#{@staff.id} seconds=1800 days=1/, out)
    assert_equal 0, StaffSimulation.net_seconds(@staff)
    assert_equal "rake", system_rows.sole.metadata["trigger"]
  end

  # --- 2. the made-up link is not a real link ---

  test "the made-up link never names a nameless project" do
    project = Project.create!(user: @staff, kind: "game", active: true)
    simulate!
    assert_equal [ HackatimeLink::STAFF_SIMULATION_NAME ], project.hackatime_links.pluck(:hackatime_project)
    assert_predicate project.reload.name, :blank?
    StaffSimulation::Change.new(staff: @staff.reload, token: token).reset!
    assert_predicate project.reload.name, :blank?
    assert_empty project.hackatime_links
  end

  test "the made-up link completes no link_hackatime quest" do
    travel_to Time.utc(2026, 11, 16, 12)
    quest = Quest.create!(starts_on: Date.new(2026, 11, 13), goal_key: "link_hackatime", reward_coins: 15)
    project = Project.create!(user: @staff, name: "Mine", kind: "game")
    project.hackatime_links.create!(user_id: @staff.id, hackatime_project: HackatimeLink::STAFF_SIMULATION_NAME, link_method: "manual")
    assert_not Quests::Goals.check(@staff, quest).complete?
    project.hackatime_links.create!(user_id: @staff.id, hackatime_project: "real-one", link_method: "manual")
    assert Quests::Goals.check(@staff, quest).complete?
  end

  test "the made-up link is no project_linked event" do
    player = build_user(created_on: Date.new(2026, 11, 1))
    project = Project.create!(user: player, name: "Mine", kind: "game")
    project.hackatime_links.create!(user_id: player.id, hackatime_project: HackatimeLink::STAFF_SIMULATION_NAME, link_method: "manual")
    assert_not_tracked(:project_linked)
    project.hackatime_links.create!(user_id: player.id, hackatime_project: "real-one", link_method: "manual")
    assert_tracked(:project_linked, method: "manual")
  end

  test "a project with only the made-up link gets no ship reminders and is not 'linked' in the staff project queue" do
    @staff.update_columns(slack_id: "U0STAFF01", onboarded_at: Time.utc(2026, 11, 1, 13))
    made_up = Project.create!(user: @staff, name: "Made up", kind: "game")
    made_up.hackatime_links.create!(user_id: @staff.id, hackatime_project: HackatimeLink::STAFF_SIMULATION_NAME, link_method: "manual")
    real = make_project(@staff, name: "Real One", hackatime: "real-one")

    assert_equal [ real.id ], Notifications::ShipReminders.candidates.where(user_id: @staff.id).map(&:id)
    assert_equal [ real.id ], Project.where(user_id: @staff.id).where(Admin::ProjectsController::LINKED_SQL["yes"]).pluck(:id)
    assert_equal [ made_up.id ], Project.where(user_id: @staff.id).where(Admin::ProjectsController::LINKED_SQL["no"]).pluck(:id)
  end

  test "simulated rows left on a former staff member never reach the community preview" do
    make_boss
    no_longer_staff!
    project = make_project(@staff, name: "Real One", hackatime: "real-one")
    code(@staff, TODAY - 1, 2 * HOUR, hackatime: "real-one")
    before = Bosses::Preview.query
    HourEntry.create!(user: @staff, local_date: TODAY, seconds: 4 * HOUR, source: "adjustment", note: AdminUsers::SimulatedHours::REASON,
                      created_by: StaffSimulation.created_by_for(@staff), hackatime_project: "real-one", idempotency_key: "staff_sim:#{'c' * 32}")
    assert_equal before, Bosses::Preview.query
    code(@staff, TODAY, HOUR, hackatime: "real-one") # the control: real time on the same project moves it
    assert_not_equal before, Bosses::Preview.query
    assert project.persisted?
    assert_not_nil Bosses::Preview.call(Boss.live.first), "the bar still has its preview (the query never fails on the pattern)"
  end

  # --- 3. the free sticker and merch wait for the reset ---

  test "the free sticker can't be claimed while simulated time is on a staff account, and can after the reset" do
    simulate!(minutes: "30", target: "none")
    error = assert_raises(Shop::SimulatedTime) { Shop::ClaimSticker.call(user: @staff) }
    assert_match(/\ARemove simulated time first/, error.message)
    assert_equal 0, Order.where(user: @staff).count

    StaffSimulation::Change.new(staff: @staff.reload, token: token).reset!
    assert_raises(Shop::StickerLocked) { Shop::ClaimSticker.call(user: @staff) } # simulated minutes never unlocked it for real
    unlock_sticker!(@staff)
    assert_equal "signup_sticker", Shop::ClaimSticker.call(user: @staff).kind
  end

  test "a former staff member claiming the sticker has the leftover rows taken out and needs real time like anyone" do
    simulate!(minutes: "30", target: "none")
    no_longer_staff!
    assert_raises(Shop::StickerLocked) { Shop::ClaimSticker.call(user: @staff) }
    assert_equal 0, StaffSimulation.net_seconds(@staff)
    assert_equal "sticker_claim", system_rows.sole.metadata["trigger"]
  end

  test "a merch week can't be claimed while simulated time is on a staff account, and can after the reset" do
    travel_to MerchHelper::AFTER_WEEK
    user = claimant
    staff!(user)
    week = Game::Weeks.for(MerchHelper::WEEK_START)
    simulate!(user, minutes: "60", date: Date.new(2026, 11, 20), target: "none")
    claim = -> { with_feature(:merch_track) { MerchTrack::Claim.call(user: user.reload, week: week, now: MerchHelper::AFTER_WEEK, config: config) } }

    error = assert_raises(MerchTrack::SimulatedTime) { claim.call }
    assert_match(/\ARemove simulated time first/, error.message)
    assert_equal 0, MerchClaim.where(user: user).count

    StaffSimulation::Change.new(staff: user.reload, token: token).reset!
    assert claim.call.created
  end

  test "a merch week whose own days still carry simulated time is refused even when the account nets to nothing" do
    travel_to MerchHelper::AFTER_WEEK
    user = claimant
    staff!(user)
    tag = StaffSimulation.created_by_for(user)
    HourEntry.create!(user: user, local_date: MerchHelper::WEEK_START + 5, seconds: 900, source: "adjustment", note: "Staff simulation: not real coding time",
                      created_by: tag, idempotency_key: "staff_sim:#{'d' * 32}")
    HourEntry.create!(user: user, local_date: Date.new(2026, 11, 20), seconds: -900, source: "adjustment", note: "Staff simulation: not real coding time",
                      created_by: tag, idempotency_key: "staff_sim:#{'e' * 32}")
    assert_not StaffSimulation.active?(user)
    assert_raises(MerchTrack::SimulatedTime) do
      with_feature(:merch_track) { MerchTrack::Claim.call(user: user, week: Game::Weeks.for(MerchHelper::WEEK_START), now: MerchHelper::AFTER_WEEK, config: config) }
    end
  end

  # --- 4. the waiting-ship check runs under the row lock ---

  test "a ship sent between the form and the write is seen: the waiting-ship check is made again under the row lock" do
    make_boss
    project = make_project(@staff, name: "Real One", hackatime: "real-one")
    staff = @staff.reload
    slipped_in = false
    # Stands in for a Ships::Submit that wins the race: the ship appears just as the add takes the lock.
    staff.define_singleton_method(:with_lock) do |*args, &block|
      unless slipped_in
        slipped_in = true
        Ship.create!(user: self, project: project, status: "submitted", description: "d", repo_url: REPO, coded_seconds: 3600, window_start_date: TODAY - 1,
                     window_end_date: TODAY - 1, daily_seconds: { (TODAY - 1).iso8601 => 3600 }, hackatime_projects: [ "real-one" ], submitted_at: NOW,
                     boss: Boss.live.first, damage_multiplier_milli: 1000, tutorial_based: false)
      end
      super(*args, &block)
    end

    change = StaffSimulation::Change.new(staff: staff, minutes: "15", date: TODAY.iso8601, target: "none", token: token)
    error = assert_raises(StaffSimulation::Change::Invalid) { change.add! }
    assert_match(/ship waiting for review/, error.message)
    assert_equal 0, StaffSimulation.entries(@staff).count
  end

  # --- round 3: races on the claims, and the ship reminders ---

  # Makes simulated time arrive on `user` just as `user.with_lock` is taken (a Change#add! that commits between a claim's first check and its lock).
  def simulated_time_arrives_at_the_lock!(user, date)
    arrived = false
    tag = StaffSimulation.created_by_for(user)
    user.define_singleton_method(:with_lock) do |*args, &block|
      unless arrived
        arrived = true
        HourEntry.create!(user: self, local_date: date, seconds: 1800, source: "adjustment", note: AdminUsers::SimulatedHours::REASON, created_by: tag,
                          idempotency_key: "staff_sim:#{SecureRandom.hex(16)}")
      end
      super(*args, &block)
    end
    user
  end

  test "simulated time that arrives as the sticker claim takes its lock is seen: the claim is refused and no order is made" do
    unlock_sticker!(@staff)
    staff = simulated_time_arrives_at_the_lock!(@staff.reload, TODAY)
    assert_raises(Shop::SimulatedTime) { Shop::ClaimSticker.call(user: staff) }
    assert_equal 0, Order.where(user_id: @staff.id).count
  end

  test "simulated time that arrives as the merch claim takes its lock is seen: the claim is refused and nothing is created" do
    travel_to MerchHelper::AFTER_WEEK
    user = claimant
    staff!(user)
    user = simulated_time_arrives_at_the_lock!(user.reload, MerchHelper::WEEK_START + 2)
    assert_raises(MerchTrack::SimulatedTime) do
      with_feature(:merch_track) { MerchTrack::Claim.call(user: user, week: Game::Weeks.for(MerchHelper::WEEK_START), now: MerchHelper::AFTER_WEEK, config: config) }
    end
    assert_equal 0, MerchClaim.where(user_id: user.id).count
  end

  test "simulated hours on a project with a real link send no ship reminder and spend no key; after the reset real hours still get it" do
    @staff.update_columns(slack_id: "U0STAFF02", onboarded_at: Time.utc(2026, 11, 1, 13))
    project = make_project(@staff, name: "Real One", hackatime: "real-one")
    project.update_columns(active: true)
    simulate!(minutes: "360", date: TODAY - 1)
    assert_equal 6 * HOUR, Ships::Window.call(project).seconds, "the ship page shows it"
    assert_equal 0, Ships::Window.call(project, simulated: false).seconds

    Notifications::ShipReminders.scan(now: NOW)
    no_longer_staff! # a former staff member with the rows still on: the window is read without them anyway
    Notifications::ShipReminders.scan(now: NOW)
    assert_equal 0, Notification.where(user_id: @staff.id).count, "no reminder queued, no key spent"

    staff!(@staff)
    StaffSimulation::Change.new(staff: @staff.reload, token: token).reset!
    code(@staff, TODAY - 1, 5 * HOUR, hackatime: "real-one")
    Notifications::ShipReminders.scan(now: NOW)
    row = Notification.where(user_id: @staff.id).sole
    assert_equal [ "ship_reminder", project.id ], [ row.kind, row.subject_id ]
    assert_equal Notifications::ShipReminders.key(project, "ship_reminder", 5 * HOUR), row.idempotency_key
  end

  test "a staff member with simulated time on gets no ship reminder at all, even for real hours over the mark" do
    @staff.update_columns(slack_id: "U0STAFF03", onboarded_at: Time.utc(2026, 11, 1, 13))
    project = make_project(@staff, name: "Real One", hackatime: "real-one")
    code(@staff, TODAY - 2, 5 * HOUR, hackatime: "real-one")
    simulate!(minutes: "30", date: TODAY - 1, target: "none")
    Notifications::ShipReminders.scan(now: NOW)
    assert_equal 0, Notification.where(user_id: @staff.id).count
    assert project.persisted?
  end
end
