require "test_helper"
require_relative "../../support/ships_test_support"

class Projects::AutoSwitchTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
    @today = Hours::Days.today(@user.time_zone)
    @farm = make_project(@user, name: "Space Farm", hackatime: "space-farm")
    @dungeon = make_project(@user, name: "Pixel Dungeon", hackatime: "pixel-dungeon")
    @started = 1.minute.ago
  end

  # Time a sync just credited: a "hackatime" ledger row recorded after the sync started.
  def credit(name, seconds, date: @today, at: Time.current)
    HourEntry.create!(user: @user, local_date: date, seconds: seconds, source: "hackatime", hackatime_project: name, idempotency_key: SecureRandom.hex(8), recorded_at: at)
  end

  def switch(**args) = Projects::AutoSwitch.call(@user.reload, since: @started, **args)

  test "starting to code on another project makes it the active one, and remembers it for the notice" do
    assert @farm.reload.active?
    credit("pixel-dungeon", 600)
    assert_equal @dungeon, switch
    assert @dungeon.reload.active?
    assert_not @farm.reload.active?
    @user.reload
    assert_equal [ @farm.id, @dungeon.id ], [ @user.auto_switched_from_project_id, @user.auto_switched_to_project_id ]
    assert @user.auto_switched_at
  end

  test "nothing changes when the active project got new time too, whatever the other got" do
    credit("space-farm", 120)
    credit("pixel-dungeon", 3000)
    assert_nil switch
    assert @farm.reload.active?
    assert_nil @user.reload.auto_switched_to_project_id
  end

  test "the project with the most new time wins, and under a minute is not enough" do
    third = make_project(@user, name: "Weather Bot", hackatime: "weather-bot")
    credit("pixel-dungeon", 300)
    credit("weather-bot", 900)
    assert_equal third, switch
    @user.projects.update_all(active: false)
    @user.projects.find(@farm.id).update_columns(active: true)
    @user.update_columns(auto_switched_to_project_id: nil)
    HourEntry.where(user_id: @user.id).delete_all
    credit("pixel-dungeon", 59)
    assert_nil switch
  end

  test "only time recorded since the sync started counts, and only today's" do
    credit("pixel-dungeon", 1800, at: 1.hour.ago) # an earlier sync
    credit("pixel-dungeon", 1800, date: @today - 1) # yesterday's
    assert_nil switch
    assert @farm.reload.active?
  end

  test "an archived project, a rejected one and a project that is not linked are never switched to" do
    credit("pixel-dungeon", 600)
    @dungeon.update!(status: "archived", active: false)
    assert_nil switch
    @dungeon.update!(status: "active")
    reject_ship(@dungeon)
    assert_nil switch
    assert @farm.reload.active?
    credit("not-linked-anywhere", 5000)
    assert_nil switch
  end

  test "a player with no active project gets the project they are coding on" do
    @user.projects.update_all(active: false)
    credit("space-farm", 600)
    assert_equal @farm, switch
    assert @farm.reload.active?
    assert_nil @user.reload.auto_switched_from_project_id
    assert_equal @farm.id, @user.auto_switched_to_project_id
  end

  test "a manual choice holds: a sync that started before the tap, the first one after it, and any that ends within 10 minutes" do
    tap = Time.current
    credit("pixel-dungeon", 600, at: tap + 3.minutes)
    @user.record_active_choice!(at: tap)
    assert_nil Projects::AutoSwitch.call(@user.reload, since: tap - 1.minute), "started before the tap"
    assert @user.reload.active_choice_unsynced, "a stale sync does not use up the first-sync hold"
    assert_nil Projects::AutoSwitch.call(@user, since: tap + 1.minute, now: tap + 20.minutes), "the first sync after the tap only catches up"
    assert_not @user.reload.active_choice_unsynced
    assert_nil Projects::AutoSwitch.call(@user, since: tap + 2.minutes, now: tap + 9.minutes), "ends within 10 minutes"
    assert_equal @dungeon, Projects::AutoSwitch.call(@user, since: tap + 2.minutes, now: tap + 11.minutes)
  end

  test "unarchive, archive and delete promotions are not manual choices" do
    @farm.archive!
    assert @dungeon.reload.active?
    assert_nil @user.reload.active_project_chosen_at
    assert_not @user.active_choice_unsynced
  end

  test "the active choice is recorded by a tap, which also drops an unseen automatic switch" do
    @user.update_columns(auto_switched_from_project_id: @farm.id, auto_switched_to_project_id: @dungeon.id, auto_switched_at: Time.current)
    @user.record_active_choice!
    @user.reload
    assert_nil @user.auto_switched_to_project_id
    assert @user.active_project_chosen_at
    assert @user.active_choice_unsynced
  end

  test "time from a file import is never run through the switch, and a failure never escapes" do
    credit("pixel-dungeon", 600)
    Hours::Sync.call([], user: @user) # rows given directly (an import) do not call AutoSwitch
    assert @farm.reload.active?
    stub_method(Projects::AutoSwitch, :held?, ->(*) { raise "boom" }) do
      assert_nil Projects::AutoSwitch.safely(@user, since: @started)
    end
  end

  def reject_ship(project)
    ship = submit_ship(project)
    ship.update_columns(status: "rejected", reviewed_at: Time.current, rejection_reason: "no")
  end
end
