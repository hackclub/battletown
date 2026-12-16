require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/bosses_helper"
require_relative "../support/stub_method"

# What the ship form tells the player when the boss chain lock is not free in time: Ships::Submit rolled EVERYTHING back (the project details
# too), so the page must say so, say to try again, and keep what the player typed.
class ShipsBusyTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include BossesHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    make_boss
    travel_to Time.utc(2026, 11, 10, 12)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def no_coded_time = Ships::Window::Result.new(seconds: 0, start_date: nil, end_date: nil, hours_since_previous_ship_before_window: 0, seconds_by_date: {}.freeze, hackatime_projects: [ "space-farm" ].freeze, first_ship: false)

  def busy_chain(&block) = stub_method(Bosses::Assign, :attach, ->(*) { raise Bosses::Chain::Busy, "the boss chain is busy" }, &block)

  test "when the chain is busy the form says so and does not claim the project details were saved: the transaction rolled them back" do
    new_repo = "https://github.com/octo/renamed-by-busy-test"

    busy_chain do
      post project_ships_path(@project), params: { ship: { description: "Built the cow physics." },
                                                    project: { repo_url: new_repo, based_on_tutorial: "false" }, ship_action: "submit" }
    end

    assert_response :unprocessable_content
    assert_not_equal new_repo, @project.reload.repo_url, "precondition: the details were rolled back with the ship"
    assert_no_match(/project details were saved/i, response.body)
    assert_select ".toast[data-category='error']", text: /Busy, please try again in a moment/
    assert_select ".toast[data-category='error']", text: /Nothing was saved/
    assert_select "textarea[name='ship[description]']", text: /Built the cow physics\./ # what the player typed is still in the form
    assert_select "input[name='project[repo_url]'][value=?]", new_repo
    assert_equal 0, @project.ships.count
  end

  test "the same on a draft being sent: its edit form says busy, and the draft is unchanged" do
    draft = post_draft
    busy_chain do
      patch ship_path(draft), params: { ship: { description: "Now sent." }, project: { repo_url: @project.repo_url }, ship_action: "submit" }
    end

    assert_response :unprocessable_content
    assert_select ".toast[data-category='error']", text: /Busy, please try again in a moment/
    assert_no_match(/project details were saved/i, response.body)
    assert_equal [ "draft", "Draft text." ], [ draft.reload.status, draft.description ]
    assert_select "textarea[name='ship[description]']", text: /Now sent\./ # the message says what was typed is still there: the unsaved edit, not the stored draft
  end

  test "a refusal that is not Busy still says the details were saved" do
    other_repo = "https://github.com/octo/kept-by-refusal"
    empty = no_coded_time # a real refusal: no coded time, raised after the details were saved
    stub_method(Ships::Window, :call, ->(*, **) { empty }) do
      post project_ships_path(@project), params: { ship: { description: "x" }, project: { repo_url: other_repo, based_on_tutorial: "false" }, ship_action: "submit" }
    end

    assert_equal other_repo, @project.reload.repo_url
    assert_match(/project details were saved/i, response.body)
    assert_select ".toast[data-category='error']", count: 0
  end

  test "a refusal on a draft being sent keeps the text typed in the edit form, not the stored draft" do
    draft = post_draft
    empty = no_coded_time
    stub_method(Ships::Window, :call, ->(*, **) { empty }) do
      patch ship_path(draft), params: { ship: { description: "Typed after the draft." }, project: { repo_url: @project.repo_url }, ship_action: "submit" }
    end

    assert_response :unprocessable_content
    assert_select "textarea[name='ship[description]']", text: /Typed after the draft\./
    assert_equal "Draft text.", draft.reload.description
  end

  def post_draft
    post project_ships_path(@project), params: { ship: { description: "Draft text." }, project: { repo_url: "https://github.com/octo/draft-repo", based_on_tutorial: "false" }, ship_action: "draft" }
    @project.ships.sole
  end
end
