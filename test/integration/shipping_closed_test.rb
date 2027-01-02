require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# Shipping closes at midnight Eastern after the program's last day (Ships::Deadline). Only a project whose ship needs changes can be shipped after that.
class ShippingClosedTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  LAST_MOMENT = Time.utc(2027, 1, 1, 4, 59, 59) # 23:59:59 Eastern on December 31
  CLOSED = Time.utc(2027, 1, 1, 5)
  MESSAGE = "Shipping closed on December 31. Only projects that need changes can still be shipped.".freeze

  setup do
    OmniAuth.config.test_mode = true
    Ships::Deadline.enforced = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    @project.make_active!
    travel_to Time.utc(2026, 12, 20, 12)
    code(@user, Date.new(2026, 12, 18), 5 * HOUR)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def form = { ship: { description: "Built it." }, project: { repo_url: REPO, demo_url: "https://play.example.com/farm", based_on_tutorial: "false" }, ship_action: "submit",
               confirm: { readme: "1", playable: "1" } }

  def decide(ship, status, at: Time.current)
    ship.update_columns(status: status, reviewed_at: at, approved_seconds: (ship.coded_seconds if status == "approved"),
                        rejection_reason: ("Add a README." if status == "changes_needed"))
  end

  def assert_closed = assert_raises(Ships::Submit::ShippingClosed) { submit_ship(@project) }

  test "the last second of December 31 Eastern still ships, midnight does not" do
    travel_to CLOSED
    assert_closed
    assert_equal 0, Ship.count
    travel_to LAST_MOMENT
    assert submit_ship(@project).status_submitted?
  end

  test "a reship is refused after an approval and while a ship waits" do
    ship = submit_ship(@project)
    code(@user, Date.new(2026, 12, 21), HOUR)
    travel_to CLOSED
    assert_closed
    decide(ship, "approved")
    assert_closed
  end

  test "a draft from before the deadline cannot be sent" do
    draft = submit_ship(@project, submit: false)
    travel_to CLOSED
    assert_raises(Ships::Submit::ShippingClosed) { Ships::Submit.call(project: @project, ship: draft, attributes: ship_attrs, submit: true) }
    assert draft.reload.status_draft?
  end

  test "a project that needs changes ships again, once per send-back" do
    ship = submit_ship(@project)
    travel_to CLOSED + 1.day
    decide(ship, "changes_needed")
    travel 1.hour
    fixed = submit_ship(@project)
    assert fixed.status_submitted?
    code(@user, Date.new(2026, 12, 21), HOUR)
    assert_closed
    Ships::Withdraw.call(ship: fixed)
    assert submit_ship(@project).status_submitted?, "a fix taken back can be sent again"
  end

  test "a draft started on a project that needs changes can be sent" do
    decide(submit_ship(@project), "changes_needed")
    travel_to CLOSED
    draft = submit_ship(@project, submit: false)
    assert Ships::Submit.call(project: @project, ship: draft, attributes: ship_attrs, submit: true).status_submitted?
  end

  test "the ship page says shipping is closed and a post saves nothing" do
    travel_to CLOSED
    sign_in
    get new_project_ship_path(@project)
    assert_response :success
    assert_includes css_select("main, body").first.text.squish, MESSAGE
    assert_select "#ship-form", count: 0
    assert_no_difference("Ship.count") { post project_ships_path(@project), params: form }
    assert_response :unprocessable_content
    assert_includes response.body, MESSAGE
  end

  test "the ship form opens and sends for a project that needs changes" do
    ship = submit_ship(@project)
    decide(ship, "changes_needed")
    travel_to CLOSED
    sign_in
    get new_project_ship_path(@project, from: ship.id)
    assert_select "#ship-form"
    assert_difference("Ship.count", 1) { post project_ships_path(@project), params: form.merge(from: ship.id, notes_done: [ "0" ]) }
    assert_redirected_to dashboard_path
  end

  test "both dashboards and the projects page stop offering a ship" do
    travel_to CLOSED
    sign_in
    [ false, true ].each do |v2|
      v2 ? Flipper.enable(:dashboard_v2) : Flipper.disable(:dashboard_v2)
      get dashboard_path
      assert_response :success
      assert_select ".stage__next[data-step=closed]", text: /#{Regexp.escape(MESSAGE)}/
      assert_select "a[href='#{new_project_ship_path(@project)}']", count: 0
      assert_select "#ship-dialog, #dash-ship-warning", count: 0
    end
    assert_nil Projects::Overview.for(@user).rows.first.next_step&.then { |step| step if step.kind == :ship }
  ensure
    Flipper.disable(:dashboard_v2)
  end

  test "the dashboard still offers the fix for a project that needs changes" do
    ship = submit_ship(@project)
    decide(ship, "changes_needed")
    travel_to CLOSED
    sign_in
    get dashboard_path
    assert_select ".stage__next[data-step=fix] a[href='#{new_project_ship_path(@project, from: ship.id)}']"
  end

  test "nothing reminds a player to ship once shipping is closed" do
    @user.update_columns(slack_id: "U0SHIPCLOSED")
    travel_to CLOSED
    assert_not Notifications::ShipReminders.check(@project, Time.current)
    assert_not Dms::Pacing::State.new(@user, now: Time.current).can_ship?
  end

  test "withdrawing a waiting ship warns that it cannot be sent again" do
    ship = submit_ship(@project)
    travel_to CLOSED
    sign_in
    get ship_path(ship)
    assert_select "form[data-turbo-confirm*='Shipping is closed']"
    assert_not_includes response.body, "ship again any time"
  end
end
