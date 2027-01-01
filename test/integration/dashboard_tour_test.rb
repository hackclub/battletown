require "test_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/ships_test_support"

# The dashboard tour (coach marks, flag `dashboard_tour`): the markup the page carries, who gets it to start by itself, the seen-endpoint and the gear menu's "Tour"
# item. The walk through the stops in a real browser is in test/system/dashboard_tour_test.rb.
class DashboardTourTest < ActionDispatch::IntegrationTest
  include HackatimeHelper
  include ShipsTestSupport

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(guide_choice: "own") # no guide pop-up over the page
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

  def dashboard
    sign_in_as @user
    get dashboard_path
    assert_response :success
  end

  def stop_texts = css_select(".tour [data-tour-target='step']").map { |step| step.text.squish }

  test "with the flag off the page has no tour and no Tour item in the gear menu" do
    assert_not Features.enabled?(:dashboard_tour)
    dashboard
    assert_select ".tour", 0
    assert_select "[data-tour-replay]", 0
    assert_select ".account-menu__item", text: "Tour", count: 0
  end

  test "once the goal bar shows, the first stop points at it and explains commits and ships" do
    Flipper.enable(:dashboard_tour)
    make_project(@user)
    connect_hackatime(@user)
    dashboard
    assert_select "#dash-goal", 1
    assert_equal "Code to fill today's bar. At each commit mark, commit; repeat until your daily goal, then commit and ship.", stop_texts.first
    assert_select ".tour__steps li", text: /\AYour next step is always here/, count: 0
  end

  test "a player who has not seen it gets the tour set to start by itself, with its stops in order" do
    Flipper.enable(:dashboard_tour)
    assert_nil @user.dashboard_tour_seen_at
    dashboard
    assert_select ".tour[data-controller='tour'][data-tour-auto-value='true'][data-tour-seen-url-value='#{dashboard_tour_path}']", 1
    texts = stop_texts
    # A new player has no goal bar yet: the first stop points at the next step and says the bar comes later.
    assert_equal "Your next step is always here. Once you code on your project, a bar fills here: commit at each mark, then ship when you reach your daily goal.", texts.first
    assert_includes texts, "Hours you ship hit the boss."
    assert_includes texts, "The coins you earn move you toward your prize."
    # The bubble, its buttons and the ring are in the markup, hidden until the tour starts.
    assert_select ".tour__bubble[hidden][role='dialog'] .tour__skip", text: "Skip"
    assert_select ".tour__bubble .tour__next", text: "Next"
    assert_select ".tour__ring[hidden]", 1
  end

  test "after it was seen the page does not start it by itself, but it can still be replayed" do
    Flipper.enable(:dashboard_tour)
    @user.update_columns(dashboard_tour_seen_at: 1.day.ago)
    dashboard
    assert_select ".tour[data-tour-auto-value='false']", 1
    assert_select ".tour[data-tour-auto-value='true']", 0
    assert_select "[data-tour-replay]", 1
  end

  test "the gear menu has a Tour item that replays it" do
    Flipper.enable(:dashboard_tour)
    dashboard
    assert_select ".account-menu__panel button.account-menu__item[role='menuitem'][data-tour-replay][type='button']", text: "Tour", count: 1
    assert_select ".account-menu__panel .account-menu__item", minimum: 3 # Settings, Tour and Sign out at least
  end

  test "the gear menu has a How it works item that opens the docs, whatever the tour flag says" do
    dashboard
    assert_select ".account-menu__panel a.account-menu__item[role='menuitem'][href=?]", docs_path, text: "How it works", count: 1
    Flipper.enable(:dashboard_tour)
    get dashboard_path
    assert_select ".account-menu__panel a.account-menu__item[href=?]", docs_path, text: "How it works", count: 1
    get shop_path
    assert_select ".account-menu__panel a.account-menu__item[href=?]", docs_path, text: "How it works", count: 1
  end

  test "the Armoury's gear menu has no Tour item" do
    Flipper.enable(:dashboard_tour)
    sign_in_as @user
    get shop_path
    assert_response :success
    assert_select "[data-tour-replay]", 0
  end

  test "the last stop points at the gear menu and says the rules are in How it works" do
    Flipper.enable(:dashboard_tour)
    dashboard
    assert_equal "The rules are in How it works, in this menu, any time.", stop_texts.last
    assert_select ".tour li[data-tour-selector='.account-menu__button--gear']", 1
    assert_select ".account-menu__button--gear", 1
  end

  test "the team and earning stops follow their flags, and no stop says crew or Battle Town" do
    Flipper.enable(:dashboard_tour)
    dashboard
    assert_not_includes stop_texts.join(" "), "streak", "no streak plate, no streak stop, while the earning boosts are off"
    Flipper.enable(:earning_boosts)
    get dashboard_path
    assert_includes stop_texts, "Code every day to keep your streak."
    Flipper.enable(:team)
    get dashboard_path
    assert_match(/\ACode every day to keep your streak\. A team earns \+\d+(\.\d+)?% on days you both code\.\z/, stop_texts.fetch(-2))
    assert_no_match(/crew|Battle Town/i, stop_texts.join(" "))
  end

  test "there is no quests stop until there are quests to show" do
    Flipper.enable(:dashboard_tour)
    dashboard
    assert_no_match(/quest/i, stop_texts.join(" "))
  end

  test "the seen-endpoint sets the time once, answers with no body, and a second call moves nothing" do
    Flipper.enable(:dashboard_tour)
    sign_in_as @user
    assert_nil @user.reload.dashboard_tour_seen_at
    post dashboard_tour_path
    assert_response :no_content
    first = @user.reload.dashboard_tour_seen_at
    assert_not_nil first
    assert_in_delta Time.current, first, 5.seconds
    travel 1.hour do
      post dashboard_tour_path
      assert_response :no_content
    end
    assert_equal first, @user.reload.dashboard_tour_seen_at
  end

  test "the seen-endpoint is for signed-in players only and changes nobody else" do
    other = users(:new_user)
    post dashboard_tour_path
    assert_not_equal 204, response.status
    assert_nil other.reload.dashboard_tour_seen_at
    sign_in_as @user
    post dashboard_tour_path
    assert_nil other.reload.dashboard_tour_seen_at
  end
end
