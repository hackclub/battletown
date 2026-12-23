require "test_helper"
require_relative "../support/ships_test_support"

# The review checklist asks the reviewer to confirm each to-do from the project's earlier ship that was sent back for changes. Each is a required yes/no
# check at the top (a No is a failed check like the others, so the bar picks Changes needed and puts the to-do back on the list).
class AdminPreviousTodosTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  NAME_TODO = "Update your first and last name on Hack Club Auth. Don't use a handle, but a preferred name is fine.".freeze

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @project = make_project(@teen, name: "Cow Game")
    (7..9).each { |day| code(@teen, D[day], HOUR) }
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @admin.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  test "a ship after one sent back for changes has a required check for each earlier to-do, first, with the to-do's words and its link as real markup" do
    first = submit_ship(@project)
    Ships::RequestChanges.call(ship: first, reviewer: @admin, todos: [ NAME_TODO, "Add a README" ])
    second = submit_ship(@project)
    get admin_ship_path(second)
    assert_response :success
    keys = css_select(".review-check").map { |item| item["data-key"] }
    assert_equal %w[asked_0 asked_1 name], keys.first(3)
    assert_select ".review-checklist__heading", "Last time you asked for"
    assert_select ".review-check[data-key=asked_0][data-required=true][data-fail*='Hack Club Auth.']"
    assert_select ".review-check[data-key=asked_0] h3", "Update your first and last name on Hack Club Auth. Don't use a handle, but a preferred name is fine."
    assert_select ".review-check[data-key=asked_0] .review-check__evidence a[href='https://auth.hackclub.com/identity/edit'][target=_blank]", "Hack Club Auth"
    assert_select ".review-check[data-key=asked_1] h3", "Add a README"
    assert_select ".review-check[data-key=asked_0] .review-check__severe, .review-check[data-key^=asked][data-severe=true]", 0
  end

  test "a ship after one approved with changes for next time has a check for each, the same as after changes needed" do
    first = submit_ship(@project)
    Ships::Approve.call(ship: first, reviewer: @admin, approved_seconds: first.coded_seconds, next_time_todos: "Move your playable link to a GitHub release\nAdd a README", now: Time.current)
    (10..12).each { |day| code(@teen, D[day], HOUR) }
    second = submit_ship(@project)
    get admin_ship_path(second)
    assert_response :success
    assert_equal %w[asked_0 asked_1 name], css_select(".review-check").map { |item| item["data-key"] }.first(3)
    assert_select ".review-checklist__heading", "Last time you asked for"
    assert_select ".review-check[data-key=asked_0] h3", "Move your playable link to a GitHub release"
    assert_select ".review-check[data-key=asked_0][data-required=true]"
    assert_select ".review-check[data-key=asked_0] .review-check__evidence", text: /You asked for this on ship 1/
  end

  test "a ship after one approved with only a message to the player, or nothing, has no such checks" do
    first = submit_ship(@project)
    Ships::Approve.call(ship: first, reviewer: @admin, approved_seconds: first.coded_seconds, approval_message: "this is really cool, thank you for shipping", now: Time.current)
    (10..12).each { |day| code(@teen, D[day], HOUR) }
    second = submit_ship(@project)
    get admin_ship_path(second)
    assert_select ".review-check[data-key^=asked]", 0
    assert_select ".review-checklist__heading", 0
  end

  test "the to-dos asked for next time are asked once: the ship after next has no such checks" do
    first = submit_ship(@project)
    Ships::Approve.call(ship: first, reviewer: @admin, approved_seconds: first.coded_seconds, next_time_todos: "Add a README", now: Time.current)
    (10..12).each { |day| code(@teen, D[day], HOUR) }
    second = submit_ship(@project)
    Ships::Approve.call(ship: second, reviewer: @admin, approved_seconds: second.coded_seconds, now: Time.current)
    (13..15).each { |day| code(@teen, D[day], HOUR) }
    third = submit_ship(@project)
    get admin_ship_path(third)
    assert_select ".review-check[data-key^=asked]", 0
  end

  test "a first ship, or one after an approved or rejected one, has no such checks" do
    first = submit_ship(@project)
    get admin_ship_path(first)
    assert_select ".review-check[data-key^=asked]", 0
    assert_select ".review-checklist__heading", 0
  end
end
