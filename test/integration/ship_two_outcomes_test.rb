require "test_helper"
require_relative "../support/ships_test_support"

# The two ways a reviewer sends a ship back, seen from both sides: the review page offers each with its own words, "changes needed" frees the hours and
# leaves a to-do list on the next form, and "rejected" closes the project (ship page, projects page, new-ship form, dashboard).
class ShipTwoOutcomesTest < ActionDispatch::IntegrationTest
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

  test "the review page offers changes needed and reject as separate choices" do
    sign_in_admin
    get admin_ship_path(@ship)
    assert_response :success
    assert_select "[data-outcome=changes]"
    assert_select "[data-outcome=reject]"
    assert_select "form[action=?]", request_changes_admin_ship_path(@ship)
    assert_select "form[action=?]", reject_admin_ship_path(@ship)
  end

  test "each outcome needs its words, and neither changes the ship without them" do
    sign_in_admin
    patch request_changes_admin_ship_path(@ship), params: { reason_note: "" }
    assert_response :unprocessable_content
    patch reject_admin_ship_path(@ship), params: { reason_note: "" }
    assert_response :unprocessable_content
    assert_equal "submitted", @ship.reload.status
  end

  test "changes needed frees the hours, keeps the to-dos and shows them as a checklist on the next form" do
    sign_in_admin
    patch request_changes_admin_ship_path(@ship), params: { reason_note: "Make the demo link open the game\nAdd a README" }
    ship = @ship.reload
    assert_equal "changes_needed", ship.status
    assert_equal [ "Make the demo link open the game", "Add a README" ], ship.review_todos
    assert_not ship.hours_spent?

    sign_in_as @user
    get new_project_ship_path(@project, from: ship.id)
    assert_response :success
    assert_select ".reviewer-notes label", text: /Make the demo link open the game/
    assert_select ".reviewer-notes label", text: /Add a README/
    get ship_path(ship)
    assert_select ".ship-result--changes"
    assert_select "a", text: /Fix and ship again/
  end

  test "a to-do with a line break (U+2028 in the note) is kept whole and shown with the break on the ship page, the project page and the form, and as one line in the reason" do
    sign_in_admin
    patch request_changes_admin_ship_path(@ship), params: { reason_note: "Make the demo link open the game\u2028and say which browser\nAdd a README" }
    ship = @ship.reload
    assert_equal [ "Make the demo link open the game\nand say which browser", "Add a README" ], ship.review_todos
    assert_equal "Make the demo link open the game and say which browser; Add a README", ship.rejection_reason

    sign_in_as @user
    get ship_path(ship)
    assert_select ".ship-result--changes li br", 1
    assert_select ".ship-result--changes li", text: /Make the demo link open the game\s*and say which browser/
    get edit_project_path(@project)
    assert_select "li br", minimum: 1
    assert_select "li", text: /Make the demo link open the game\s*and say which browser/
    get new_project_ship_path(@project, from: ship.id)
    assert_select ".reviewer-notes label span br", 1
  end

  test "rejected keeps the hours spent, blocks the project everywhere and says it was rejected" do
    sign_in_admin
    patch reject_admin_ship_path(@ship), params: { reason_note: "This is a copy of someone else's game." }
    ship = @ship.reload
    assert_equal "rejected", ship.status
    assert ship.hours_spent?

    sign_in_as @user
    get ship_path(ship)
    assert_response :success
    assert_select ".ship-result--rejected", text: /copy of someone else's game/
    assert_select "a", text: /Fix and ship again/, count: 0

    get new_project_ship_path(@project)
    assert_response :success
    assert_select "#ship-rejected-heading", text: "This project was rejected"
    assert_select "form[action=?]", project_ships_path(@project), count: 0

    post project_ships_path(@project), params: { project: { repo_url: REPO }, ship: { description: "Again" }, ship_action: "submit" }
    assert_equal 1, @project.ships.where.not(status: "draft").count

    get projects_path
    assert_select ".ov-row", text: /Rejected/
    assert_select "a[href=?]", new_project_ship_path(@project), count: 0
    get edit_project_path(@project)
    assert_select ".project__ships-closed", text: /Rejected/
    assert_select "a[href=?]", new_project_ship_path(@project), count: 0

    get dashboard_path
    assert_response :success
    assert_match(/This project was rejected/, response.body)
  end
end
