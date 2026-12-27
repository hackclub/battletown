require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/admin_sign_in"

# A project whose git link is not on GitHub (GitLab here): the ship form, the ship's own page, the review page and the review page's automatic check all
# work, and none of them asks GitHub anything.
class GitlabLinkTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include AdminSignIn

  D = ->(day) { Date.new(2026, 11, day) }
  GITLAB = "https://gitlab.com/octo/Space-Farm".freeze

  setup do
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    @project.update!(repo_url: GITLAB)
    (7..9).each { |day| code(@user, D[day], HOUR) }
  end

  test "the ship form, the ship's page and the review page render with a GitLab link, and say git link or code, not GitHub" do
    ship = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: GITLAB), submit: true)
    assert ship.persisted?, ship.errors.full_messages.to_sentence
    assert_equal GITLAB, ship.repo_url

    sign_in_as @user
    get edit_project_path(@project)
    assert_response :success
    assert_select "#field_repo_url", text: /#{Regexp.escape(GITLAB)}/
    get edit_project_field_path(@project, "repo_url")
    assert_select "label[for=project_repo_url]", /\AGit link/
    assert_select "input#project_repo_url[value=?]", GITLAB
    get ship_path(ship)
    assert_response :success
    assert_select "dt", text: "Code"
    assert_select "dt", text: "GitHub", count: 0

    as_admin(users(:new_user).tap { |admin| admin.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4) })
    get admin_ship_path(ship)
    assert_response :success
    assert_match "This code is not on GitHub", response.body
    assert_no_match(/Checking GitHub/, response.body)
  end

  test "the review page's automatic check says the code is on another host and never calls GitHub" do
    ship = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: GITLAB), submit: true)
    as_admin(users(:new_user).tap { |admin| admin.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4) })
    called = []
    stub_method(Github::Api, :get, ->(*args, **) { called << args; [ 200, "{}" ] }) do
      get activity_admin_ship_path(ship), headers: { "Accept" => "application/json" }
    end
    assert_response :success
    body = response.parsed_body
    assert_equal "other", body["repo"]
    assert_empty body["commits"]
    assert_empty called
  end

  test "the ship form lists the git link as done once saved" do
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_response :success
    assert_select "#ship-item-code", 1
    assert_no_match(/Code on GitHub|A public GitHub link/, response.body)
  end

  test "a GitHub link is still called GitHub and still gets the GitHub check" do
    @project.update!(repo_url: REPO)
    assert_equal "GitHub", Projects::RepoUrl.label(@project.repo_url)
    ship = Ships::Submit.call(project: @project, attributes: ship_attrs, submit: false)
    seen = []
    result = Ships::RepoActivity.call(ship, http: ->(path) { seen << path; [ 404, "" ] }, spans_source: -> { nil })
    assert_equal "private", result[:repo]
    assert_equal [ "/repos/octo/space-farm" ], seen
  end
end
