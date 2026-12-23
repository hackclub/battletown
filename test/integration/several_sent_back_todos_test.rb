require "test_helper"
require_relative "../support/ships_test_support"

# Two ships on one project sent back for changes: the dashboard, the fix-and-ship-again form and the reviewer's checklist carry the to-dos of both,
# and the checklist's "Last time you asked for" lists only what the ship's own form carried.
class SeveralSentBackTodosTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  FIRST_TODOS = [ "Make the demo link open the game", "Add a README to the repository" ].freeze
  SECOND_TODOS = [ "Add a title screen screenshot" ].freeze

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @reviewer = users(:new_user)
    @reviewer.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    ENV["ADMIN_HCA_UIDS"] = @reviewer.hca_uid
    @project = make_project(@user)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def send_back(ship, todos) = Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: todos)

  # Two ships sent while both wait (the first is not answered by the second), then both sent back.
  def two_sent_back
    code(@user, D[7], HOUR)
    first = submit_ship(@project)
    code(@user, D[8], HOUR)
    second = submit_ship(@project)
    send_back(first, FIRST_TODOS)
    send_back(second, SECOND_TODOS)
    [ first.reload, second.reload ]
  end

  def form_params = { ship: { description: "Fixed them all." }, project: { repo_url: REPO, demo_url: "https://play.example.com/farm", based_on_tutorial: "false" }, ship_action: "submit" }

  test "the dashboard lists the to-dos of every sent-back ship, each with its own saved ticks" do
    first, second = two_sent_back
    first.update_columns(todos_done: [ 1 ])
    sign_in @user
    get dashboard_path
    assert_select "form.changes-todos", 2
    (FIRST_TODOS + SECOND_TODOS).each { |todo| assert_select "form.changes-todos label", text: todo }
    assert_select "form.changes-todos input[type=checkbox][name='done[]']", 3
    assert_select "form.changes-todos input[checked]", 1
    assert_select "form[action=?]", ship_todos_path(first.id)
    assert_select "form[action=?]", ship_todos_path(second.id)
  end

  test "the fix-and-ship-again form asks for every to-do of both ships and refuses the ship until all are ticked" do
    first, second = two_sent_back
    sign_in @user
    get new_project_ship_path(@project, from: second.id)
    assert_select "fieldset.reviewer-notes", 2
    assert_select "fieldset.reviewer-notes input[type=checkbox][name='notes_done[]']", 3
    values = css_select("fieldset.reviewer-notes input[name='notes_done[]']").map { |box| box["value"] }
    assert_equal [ "#{first.id}-0", "#{first.id}-1", "#{second.id}-0" ], values
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: form_params.merge(notes_done: values.first(2))
      assert_response :unprocessable_content
      post project_ships_path(@project), params: form_params.merge(notes_done: [ "0", "1", "2" ])
      assert_response :unprocessable_content
    end
    assert_difference -> { Ship.count }, 1 do
      post project_ships_path(@project), params: form_params.merge(notes_done: values)
    end
    assert_response :redirect
  end

  test "with one sent-back ship nothing changes: plain numbers, no label" do
    code(@user, D[7], HOUR)
    only = submit_ship(@project)
    send_back(only, FIRST_TODOS)
    sign_in @user
    get new_project_ship_path(@project, from: only.id)
    assert_select "fieldset.reviewer-notes", 1
    assert_equal %w[0 1], css_select("fieldset.reviewer-notes input[name='notes_done[]']").map { |box| box["value"] }
    assert_select "fieldset.reviewer-notes legend", text: "Did you do these?"
    get dashboard_path
    assert_select "form.changes-todos h2", "Changes from your reviewer"
    assert_select "form.changes-todos input#changes-todo-1"
  end

  test "a fix ship after two sent-back ships is checked against the asks of both, and a waiting ship reviewed after one was sent back is checked against none" do
    code(@user, D[7], HOUR)
    first = submit_ship(@project)
    code(@user, D[8], HOUR)
    waiting = submit_ship(@project) # sent before the first was sent back: it holds none of the first's hours
    send_back(first, FIRST_TODOS)
    code(@user, D[9], HOUR)
    sign_in @reviewer
    get admin_ship_path(waiting)
    assert_response :success
    assert_select ".review-check[data-key^=asked]", 0, "a ship sent before the decision does not answer it"

    second = submit_ship(@project) # sent after: it carries the first ship's asks
    get admin_ship_path(second)
    assert_equal %w[asked_0 asked_1], css_select(".review-check[data-key^=asked]").map { |item| item["data-key"] }

    send_back(waiting, SECOND_TODOS)
    send_back(second, [ "Fix the crash" ])
    code(@user, D[10], HOUR)
    fix = submit_ship(@project)
    get admin_ship_path(fix)
    asked = css_select(".review-check[data-key^=asked] h3").map { |heading| heading.text.strip }
    assert_equal SECOND_TODOS + [ "Fix the crash" ], asked, "the ships sent back and not answered by a later one: the first was answered by the second"
  end
end
