require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/bosses_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# The redesigned dashboard behind the flag `dashboard_v2` (app/views/dashboard/v2): the dispatch in DashboardController#show and the foundation of its stage.
# Flag off, the page is the one dashboard_test.rb covers (and this file only checks nothing v2 leaks into it).
class DashboardV2Test < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include BossesHelper
  include ShipsTestSupport
  include HackatimeHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = nil
  end

  teardown do
    Rails.configuration.x.github.client_id = @github_client_id
    stop_fake_hackatime
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def dashboard(**params)
    sign_in_as @user
    get dashboard_path(**params)
    assert_response :success
  end

  # A player with a streak, a boss, coins, a project with a ship, Hackatime and a prize: everything the stage can draw.
  def fill_in_everything
    (1..3).each { |back| add_hours(@user, @today - back, 1500) }
    add_hours(@user, @today, 1000)
    make_boss(hp: 100, hp_per_hour_milli: 1_000)
    give_coins(@user, 30)
    project = make_project(@user)
    code(@user, @today - 1, 3600)
    submit_ship(project)
    connect_hackatime(@user)
    @user.update_columns(prize_key: "tshirt")
  end

  # --- the flag ---

  test "flag off: the dashboard is the one it always was, with nothing of v2 on it" do
    fill_in_everything
    dashboard
    assert_select "section.stage.on-map", 1
    assert_select ".stage--v2, .dashboard--v2", 0
    assert_select "section.stage > .stage__prize-area", 1
    assert_select "section.stage .stage__next", 1
  end

  test "flag on: the dashboard is the v2 one, under the same heading and the same wrapper" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    assert_select "h1", text: "Dashboard", count: 1
    assert_select "div.dashboard.dashboard--v2[data-controller='shop-item']", 1
    assert_select "section.stage.stage--v2.on-map[aria-labelledby='stage-title']", 1
    assert_select "section.stage.stage--in-progress.stage--v2", 1
    assert_select "section.stage:not(.stage--v2)", 0
  end

  test "flag on for the admins group only: an admin sees v2 and a player does not (the actor is passed)" do
    ENV["ADMIN_HCA_UIDS"] = @user.hca_uid
    Flipper.enable_group(:dashboard_v2, :admins)
    dashboard
    assert_select ".stage--v2", 1

    delete logout_path
    @user = users(:new_user)
    @user.update_columns(onboarded_at: Time.current, onboarding_step: 4, slack_id: "U0NOTADMIN")
    sign_in_as @user
    get dashboard_path
    assert_response :success
    assert_select ".stage--v2", 0
  end

  # --- the stage ---

  test "the stage's children are in reading order: the heading, the gear, the boss bar, then the arena" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    order = css_select("section.stage--v2 > *").map { |node| node["id"].presence || node["class"].to_s.split.first }
    assert_equal %w[stage-title stage__gear stage__top stage__arena], order
    assert_select "section.stage--v2 .stage__top progress#stage-boss-health", 1
    assert_select "section.stage--v2 .stage__arena .stage__fighter", minimum: 1
    assert_select "section.stage--v2 .stage__arena a.stage__prize", 1
    assert_select "section.stage--v2 .stage__gear [data-controller~='account-menu']", minimum: 1
  end

  test "the boss controllers sit on the v2 stage as they do on the old one" do
    make_boss(hp: 100, hp_per_hour_milli: 1_000)
    with_feature(:dashboard_v2) { dashboard }
    assert_select "section.stage--v2[data-controller~='boss-fighters'][data-boss-fighters-url-value='/boss/fighters'][data-boss-id]", 1
  end

  test "no boss: the message and the prize under it, and no arena" do
    with_feature(:dashboard_v2) { dashboard }
    assert_select "section.stage--v2.stage--none", 1
    assert_select ".stage__top .stage__none", text: "A boss is on its way."
    assert_select ".stage__arena", 0
  end

  # --- the pop-ups ---

  test "the streak pop-up is on the page with the earning boosts off" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    assert_not Features.enabled?(:earning_boosts)
    assert_select "dialog#streak-dialog", 1
  end

  test "the streak pop-up is on the page with the earning boosts on too, once" do
    fill_in_everything
    Flipper.enable(:earning_boosts)
    with_feature(:dashboard_v2) { dashboard }
    assert_select "dialog#streak-dialog", 1
    assert_select "dialog#merch-dialog", 0
  end

  test "the prize's pop-up is on the page for a paid prize" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    assert_select "dialog[id^='shop-item-'][id$='-dialog']", 1
  end

  test "the commit pop-up is there for /dashboard?commit=1 when GitHub is set up, and absent otherwise" do
    Rails.configuration.x.github.client_id = "test-client"
    make_project(@user)
    connect_hackatime(@user)
    result = Github::Result.new(status: :no_connection, commits: [], repo: nil)
    stub_method(Github::Commits, :since, ->(**) { result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) do
        with_feature(:dashboard_v2) { dashboard(commit: 1) }
        assert_select "dialog#commit-dialog[data-modal-auto-open-value=true]", 1
        get dashboard_path
        assert_select "dialog#commit-dialog", 0
      end
    end
  end

  # --- the page ---

  test "no inline styles and no inline scripts (the CSP has none)" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    assert_select "[style]", 0
    assert_select "script:not([src]):not([type='application/json']):not([type='importmap']):not([nonce])", 0
  end

  test "every id on the page is unique" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal [], ids.tally.select { |_id, count| count > 1 }.keys, "duplicate ids"
  end

  test "with every flag on the v2 page renders, with the tour in its place" do
    fill_in_everything
    Features::NAMES.each { |name| Flipper.enable(name) }
    assert_nothing_raised { dashboard }
    assert_select "section.stage.stage--v2", 1
    assert_select ".tour[data-controller='tour']", 1
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal [], ids.tally.select { |_id, count| count > 1 }.keys, "duplicate ids"
    assert_select "[style]", 0
  end
end
