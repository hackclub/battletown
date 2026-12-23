require "test_helper"
require_relative "../support/ships_test_support"

# A ship sent back by mistake goes back to the review queue (Ships::Reopen); an approved one never does.
class ShipReopenTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @admin = users(:new_user)
    @admin.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @project = make_project(@user, name: "Space Farm", hackatime: "space-farm")
    (7..9).each { |day| code(@user, D[day], HOUR, hackatime: "space-farm") }
    @ship = submit_ship(@project)
  end

  teardown do
    ENV.delete("ADMIN_HCA_UIDS")
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def sign_in_admin
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    sign_in_as @admin
  end

  test "a changes-needed ship shows the button, and pressing it puts the ship back in the queue with its decision wiped and an audit row" do
    sign_in_admin
    patch request_changes_admin_ship_path(@ship), params: { reason_note: "Commit more" }
    assert_equal "changes_needed", @ship.reload.status
    @ship.update_columns(ai_coding_seconds: 100, art_seconds: 50, lapse_seconds: 10)
    get admin_ship_path(@ship)
    assert_select "form[action=?]", reopen_admin_ship_path(@ship)

    patch reopen_admin_ship_path(@ship)
    assert_redirected_to admin_ship_path(@ship)
    ship = @ship.reload
    assert_equal "submitted", ship.status
    assert_nil ship.rejection_reason
    assert_empty ship.review_todos
    assert_nil ship.reviewer_id
    assert_nil ship.reviewed_at
    assert_not ship.hours_spent?
    assert_equal [ nil, nil, nil ], [ ship.ai_coding_seconds, ship.art_seconds, ship.lapse_seconds ]
    assert_includes Ship.waiting, ship
    event = AdminAuditEvent.where(action: "ship_reopened").last
    assert_equal @admin.id, event.actor_id
    assert_equal "changes_needed", event.metadata["previous_status"]

    get admin_ship_path(@ship)
    assert_select "form[action=?]", approve_admin_ship_path(@ship)
    assert_select "form[action=?]", reopen_admin_ship_path(@ship), count: 0
  end

  test "a changes-needed ship that kept its place in a defeated boss's damage can be reopened and stops being marked as counted" do
    sign_in_admin
    patch request_changes_admin_ship_path(@ship), params: { reason_note: "Commit more" }
    @ship.reload.update_columns(boss_counted: true)
    get admin_ship_path(@ship)
    assert_select "form[action=?]", reopen_admin_ship_path(@ship)
    patch reopen_admin_ship_path(@ship)
    assert_equal "submitted", @ship.reload.status
    assert_not @ship.boss_counted?
  end

  test "a rejected ship can be reopened and gives the project back" do
    sign_in_admin
    patch reject_admin_ship_path(@ship), params: { reason_note: "Looks copied" }
    assert @ship.reload.hours_spent?
    patch reopen_admin_ship_path(@ship)
    ship = @ship.reload
    assert_equal "submitted", ship.status
    assert_not ship.hours_spent?
    assert_nil ship.rejection_reason
  end

  test "an approved ship, a waiting ship and a ship the player has shipped on since are refused and nothing changes" do
    sign_in_admin
    patch reopen_admin_ship_path(@ship)
    assert_equal "submitted", @ship.reload.status
    assert_equal 0, AdminAuditEvent.where(action: "ship_reopened").count

    patch approve_admin_ship_path(@ship)
    assert_equal "approved", @ship.reload.status
    get admin_ship_path(@ship)
    assert_select "form[action=?]", reopen_admin_ship_path(@ship), count: 0
    patch reopen_admin_ship_path(@ship)
    assert_equal "approved", @ship.reload.status
    assert_equal 0, AdminAuditEvent.where(action: "ship_reopened").count

    other = make_project(@user, name: "Cow Game", hackatime: "cow-game")
    code(@user, D[9], HOUR, hackatime: "cow-game")
    sent_back = submit_ship(other)
    patch request_changes_admin_ship_path(sent_back), params: { reason_note: "Fix it" }
    later = Ship.create!(user: @user, project: other, status: "approved", description: "Later", repo_url: "https://github.com/example/later-ship", coded_seconds: HOUR, approved_seconds: HOUR,
                         window_start_date: D[10], window_end_date: D[10], daily_seconds: { "2026-11-10" => HOUR }, submitted_at: 1.hour.ago, reviewed_at: 1.hour.ago, reviewer: @admin)
    assert later.persisted?
    patch reopen_admin_ship_path(sent_back)
    assert_equal "changes_needed", sent_back.reload.status
  end

  test "only staff can reopen: a signed-out visitor and a non-staff player get a 404 and nothing changes" do
    sign_in_admin
    patch request_changes_admin_ship_path(@ship), params: { reason_note: "Commit more" }
    delete "/sign_out" rescue nil
    ENV.delete("ADMIN_HCA_UIDS")
    sign_in_as @user
    patch reopen_admin_ship_path(@ship)
    assert_response :not_found
    assert_equal "changes_needed", @ship.reload.status
  end
end
