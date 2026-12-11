require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/ships_test_support"

# What the ship pop-up says (Dashboard::ShipPrompt) and the boss HP a window would deal (Bosses::Presenter#hp_for).
class Dashboard::ShipPromptTest < ActiveSupport::TestCase
  include BossesHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 12, 10, 12)
  TODAY = Date.new(2026, 12, 10)

  setup do
    @user = users(:onboarded)
    @user.update_columns(signed_up_on: TODAY - 30, created_at: (TODAY - 30).in_time_zone("UTC"), pace_minutes: 60)
    @project = make_project(@user)
    Flipper.enable(:dashboard_v2)
  end

  def prompt = Dashboard::Presenter.new(user: @user.reload, now: NOW).ship_prompt

  test "nil with the flag off, and nil until the window reaches the ship mark" do
    code(@user, TODAY, 4 * 3600 + 29 * 60)
    assert_nil prompt
    code(@user, TODAY, 60)
    assert_not_nil prompt
    Flipper.disable(:dashboard_v2)
    assert_nil prompt
  end

  test "nil while the latest ship was rejected: the other steps come first" do
    code(@user, TODAY - 3, 3600)
    submit_ship(@project).update_columns(status: "rejected", rejection_reason: "No.", reviewed_at: Time.current, reviewer_id: users(:new_user).id)
    code(@user, TODAY, 5 * 3600)
    assert_nil prompt
  end

  test "the prompt holds the project, the time, the estimate, the warning and a key for this window" do
    make_boss(hp: 100, hp_per_hour_milli: 10_000)
    code(@user, TODAY, 16_500)
    result = prompt
    assert_equal [ @project.id, "Space Farm", "4 hours 35 minutes" ], [ result.project_id, result.project_name, result.window_text ]
    presenter = Dashboard::Presenter.new(user: @user.reload, now: NOW)
    assert_equal Dashboard::ShipEstimate.coins(presenter), result.coins
    assert_operator result.coins, :>, 30
    assert_equal presenter.ship_warning, result.warning
    assert_match(/Ship now|Ship within/, result.warning.to_s)
    assert result.first_ship
    assert_equal "ship-parked:#{@project.id}:0", result.park_key
    assert_equal presenter.boss.hp_for(16_500), result.hp
  end

  test "the park key changes with a ship that took a window, so a new window asks again" do
    code(@user, TODAY - 2, 3600)
    ship = submit_ship(@project)
    code(@user, TODAY, 5 * 3600)
    result = prompt
    assert_equal "ship-parked:#{@project.id}:#{ship.id}", result.park_key
    assert_not result.first_ship
  end

  test "a window with time that already hit a fallen boss leaves the HP card out (the boss would not be hit twice), and the coins stay" do
    make_boss(hp: 100, hp_per_hour_milli: 10_000)
    code(@user, TODAY, 5 * 3600)
    assert_equal 50, prompt.hp
    other = make_project(@user, name: "Old Name", hackatime: "other-name")
    code(@user, TODAY - 9, 3600, hackatime: "other-name")
    ship = submit_ship(other)
    other.update_columns(status: "archived")
    Ships::RequestChanges.call(ship: ship, reviewer: users(:new_user), todos: [ "The demo link does not open." ])
    ship.reload.update_columns(boss_counted: true, hackatime_projects: [ "space-farm" ])
    result = prompt
    assert_nil result.hp
    assert_operator result.coins, :>, 0
  end

  test "no boss: no HP" do
    code(@user, TODAY, 5 * 3600)
    assert_nil prompt.hp
  end

  # --- Bosses::Presenter#hp_for ---

  def boss_presenter = Bosses::Presenter.new(user: @user, now: NOW)

  test "hp_for is the whole HP a window deals at the boss's rate, floored, and never more than is left" do
    make_boss(hp: 100, hp_per_hour_milli: 10_000)
    presenter = boss_presenter
    assert_equal 10, presenter.hp_for(3600)
    assert_equal 45, presenter.hp_for(16_500) # 4.583 hours at 10 an hour, floored
    assert_equal 0, presenter.hp_for(0)
    assert_equal 0, presenter.hp_for(-5)
    assert_equal 100, presenter.hp_for(100 * 3600), "capped at the HP left"
  end

  test "hp_for follows the multiplier and is nil with no boss" do
    assert_nil boss_presenter.hp_for(3600)
    make_boss(hp: 500, hp_per_hour_milli: 13_500)
    assert_equal 13, boss_presenter.hp_for(3600)
  end
end
