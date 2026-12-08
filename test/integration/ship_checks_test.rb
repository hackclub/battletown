require "test_helper"
require_relative "../support/ships_test_support"

class ShipChecksTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @project = make_project(@user)
    @theirs = make_project(users(:new_user), name: "Secret Plans", hackatime: "secret-hackatime")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  test "the owner gets the checks as JSON and a stranger's project is a 404" do
    sign_in_as @user
    item = Ships::LinkChecks::Item.new(key: "repo", state: "ok", label: "Your repository is public", fail_label: "x", blocker: true)
    stub_method(Ships::LinkChecks, :call, ->(**) { [ item ] }) do
      get project_ship_checks_path(@project), params: { repo_url: REPO, demo_url: "https://play.example.com/farm" }
    end
    assert_response :success
    assert_equal "repo", response.parsed_body["items"].first["key"]
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_raises(ActiveRecord::RecordNotFound) { get project_ship_checks_path(@theirs) }
  end

  test "signed out is sent home" do
    get project_ship_checks_path(@project)
    assert_redirected_to root_path
  end
end
