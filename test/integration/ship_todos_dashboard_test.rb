require "test_helper"
require_relative "../support/ships_test_support"

# The reviewer's to-dos on the dashboard, above the next step: plain tick boxes that save as they are ticked. They are only a reminder: the ship form lists
# every one again, unticked, and refuses a ship until each is ticked there.
class ShipTodosDashboardTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  TODOS = [ "Make the demo link open the game", "Add a README to the repository", "Add a title screen screenshot" ].freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    @reviewer = users(:new_user)
    @reviewer.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    (7..9).each { |day| code(@user, D[day], 3600) }
    @ship = submit_ship(@project)
    Ships::RequestChanges.call(ship: @ship, reviewer: @reviewer, todos: TODOS)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in(user = @user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  test "the dashboard lists the reviewer's to-dos as tick boxes above the next step, with the ticks that were saved" do
    @ship.update_columns(todos_done: [ 1 ])
    sign_in
    get dashboard_path
    assert_select "form.changes-todos h2", "Changes from your reviewer"
    assert_select "form.changes-todos input[type=checkbox][name='done[]']", 3
    TODOS.each { |todo| assert_select "form.changes-todos label", text: todo }
    assert_select "form.changes-todos input#changes-todo-1[checked]", 1
    assert_select "form.changes-todos input[checked]", 1
    assert_operator response.body.index("changes-todos"), :<, response.body.index("next-step__row")
  end

  test "a long list shows the first five and folds the rest under Show all, inside the same form, and a ticked folded one opens the fold" do
    many = (1..8).map { |n| "Fix thing number #{n}" }
    @ship.update_columns(review_todos: many, todos_done: [])
    sign_in
    get dashboard_path
    assert_select "form.changes-todos input[type=checkbox][name='done[]']", 8
    assert_select "form.changes-todos > .changes-todos__box > .changes-todos__row", 5
    assert_select "form.changes-todos details.multi__more:not([open]) > summary", text: "Show all 8"
    assert_select "form.changes-todos details.multi__more label", 3
    assert_select "form.changes-todos details.multi__more input#changes-todo-7"

    patch ship_todos_path(@ship.id), params: { done: [ "7" ] } # a folded to-do ticks and saves like any other
    assert_equal [ 7 ], @ship.reload.todos_done
    get dashboard_path
    assert_select "form.changes-todos details.multi__more[open] input#changes-todo-7[checked]", 1

    @ship.update_columns(review_todos: many.first(5), todos_done: [])
    get dashboard_path
    assert_select "form.changes-todos details", 0
    assert_select "form.changes-todos input[type=checkbox]", 5
  end

  test "ticking saves on the ship, and only the owner's, only while it needs changes, only real positions" do
    sign_in
    patch ship_todos_path(@ship.id), params: { done: [ "2", "0", "0", "9", "x" ] }
    assert_response :no_content
    assert_equal [ 0, 2 ], @ship.reload.todos_done
    get dashboard_path
    assert_select "form.changes-todos input[checked]", 2
    patch ship_todos_path(@ship.id), params: {}
    assert_equal [], @ship.reload.todos_done
  end

  test "someone else's ship, and a ship no longer needing changes, answer 404 and keep their ticks" do
    other = users(:new_user)
    sign_in(other)
    patch ship_todos_path(@ship.id), params: { done: [ "0" ] }
    assert_response :not_found
    assert_equal [], @ship.reload.todos_done
    @ship.update_columns(status: "rejected", todos_done: [ 1 ])
    sign_in
    patch ship_todos_path(@ship.id), params: { done: [ "0" ] }
    assert_response :not_found
    assert_equal [ 1 ], @ship.reload.todos_done
  end

  test "the ship form lists them again unticked even when all were ticked on the dashboard, and refuses a ship until each is ticked there" do
    @ship.update_columns(todos_done: [ 0, 1, 2 ])
    sign_in
    get new_project_ship_path(@project, from: @ship.id)
    assert_select "fieldset.reviewer-notes input[type=checkbox][name='notes_done[]']", 3
    assert_select "fieldset.reviewer-notes input[checked]", 0
    params = { ship: { description: "Fixed all three." }, project: { repo_url: REPO, demo_url: "https://play.example.com/farm", based_on_tutorial: "false" }, ship_action: "submit" }
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: params
      assert_response :unprocessable_content
      post project_ships_path(@project), params: params.merge(notes_done: %w[0 1])
      assert_response :unprocessable_content
    end
  end

  test "a link in a to-do is a real link on the dashboard and on the ship form, outside the tick: its words, a new tab, and the rest escaped" do
    @ship.update_columns(review_todos: [ "Update your name on Hack Club Auth. <b>Please</b>", "Add a README" ])
    sign_in
    [ dashboard_path, new_project_ship_path(@project, from: @ship.id) ].each do |path|
      get path
      assert_select "a[href='https://auth.hackclub.com/identity/edit'][target=_blank][rel~=noopener]", text: "Hack Club Auth"
      assert_select "b", 0
      assert_includes response.body, "&lt;b&gt;Please&lt;/b&gt;"
    end
  end
end
