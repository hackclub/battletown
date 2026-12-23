require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/bosses_helper"

# What a player and a reviewer see when a ship's boss has already been defeated: the ship counts for good (no Withdraw), and rejecting it spends
# its hours (Ships::Reject). The rules themselves are in test/services/ships/boss_double_hit_test.rb.
class BossDoubleHitPagesTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include BossesHelper

  MESSAGE = "This ship helped defeat a boss, so it counts for good. Ship your next hours as a new ship.".freeze

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @reviewer = users(:new_user)
    @reviewer.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    # 2 HP at 1 HP an hour: the three coded hours kill it.
    @boss = make_boss(name: "Mossback", hp: 2, hp_per_hour_milli: 1_000, spawned_at: Time.utc(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
  end

  # The three hours kill the boss (it has 2 HP).
  def ship_that_kills
    submit_ship(@project).tap { assert_predicate @boss.reload, :defeated? }
  end

  # The same ship on a boss that survives it.
  def ship_on_live_boss
    @boss.update!(hp: 10)
    submit_ship(@project).tap { assert_not_predicate @boss.reload, :defeated? }
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def sign_in_admin
    ENV["ADMIN_HCA_UIDS"] = @reviewer.hca_uid
    sign_in_as @reviewer
  end

  test "the page of the ship that killed the boss has no Withdraw button and says why" do
    @ship = ship_that_kills
    sign_in_as @user

    get ship_path(@ship)

    assert_response :success
    assert_select "form[action=?]", withdraw_ship_path(@ship), count: 0
    assert_select "button", text: /Withdraw/, count: 0
    assert_select ".projects-lead", text: /counts for good and can't be withdrawn/
  end

  test "withdrawing it anyway is refused with the friendly message and changes nothing" do
    @ship = ship_that_kills
    sign_in_as @user

    patch withdraw_ship_path(@ship)

    assert_redirected_to ship_path(@ship)
    assert_equal MESSAGE, flash[:alert]
    assert_equal "submitted", @ship.reload.status
    assert_equal 0, Ships::Window.call(@project).seconds
  end

  test "a ship on a boss that is still live keeps its Withdraw button" do
    @ship = ship_on_live_boss
    sign_in_as @user

    get ship_path(@ship)

    assert_select "form[action=?]", withdraw_ship_path(@ship), count: 1
    assert_select ".projects-lead", text: /withdraw it below and send it again/
  end

  test "a reviewer is warned that rejecting spends the hours, and asking for changes says the hours go back" do
    @ship = ship_that_kills
    sign_in_admin

    get "/admin/ships/#{@ship.id}"
    assert_select ".admin-warning", text: /Mossback has already been defeated|boss has already been defeated/
    assert_select "form[action=?][data-turbo-confirm*=?]", request_changes_admin_ship_path(@ship), "no second hit"
    assert_select "form[action=?][data-turbo-confirm*=?]", reject_admin_ship_path(@ship), "spent for good"

    patch "/admin/ships/#{@ship.id}/request_changes", params: { reason_note: "The demo does not open" }

    assert_redirected_to admin_ships_path
    assert_match(/no second hit/, flash[:notice])
    assert @ship.reload.boss_counted
    assert_not @ship.hours_spent
  end

  test "a player whose ship needed changes after the fall can fix and ship again, and is told the boss already counted the hours" do
    @ship = ship_that_kills
    Ships::RequestChanges.call(ship: @ship, reviewer: @reviewer, todos: [ "The demo does not open" ])
    sign_in_as @user

    get ship_path(@ship)
    assert_select ".ship-result", text: /Your hours are still yours/
    assert_select ".ship-result", text: /won't hit the next boss again/
    assert_select ".ship-result", text: /can't be shipped again/, count: 0
    assert_select "a", text: /Fix and ship again/, count: 1

    get projects_path
    assert_select "a", text: /Fix and ship again/, count: 1
    get edit_project_path(@ship.project)
    assert_select ".project__ships-todos", text: /The demo does not open/
    assert_select "a", text: /Fix and ship again/, minimum: 1
  end

  test "a ship that needs changes while its boss is live still offers fix and ship again" do
    @ship = ship_on_live_boss
    Ships::RequestChanges.call(ship: @ship, reviewer: @reviewer, todos: [ "The demo does not open" ])
    sign_in_as @user

    get ship_path(@ship)

    assert_select "a", text: /Fix and ship again/, count: 1
    assert_not @ship.reload.hours_spent
  end
end
