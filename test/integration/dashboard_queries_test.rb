require "test_helper"
# The database adapter, for this test's own Flipper below. Requiring it also makes it the default for every test loaded after this one, so
# the suite's in-memory default is put back straight away.
suite_flags = Flipper.configuration.adapter
require "flipper/adapters/active_record"
Flipper.configure { |config| config.adapter { suite_flags } }
require_relative "../support/shop_helper"
require_relative "../support/bosses_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"
require_relative "../support/quests_helper"
require_relative "../support/ship_events_helper"

# The dashboard of a player with a lot on it (projects, ships in several states, a boss with other fighters, a team, quests, the ship event) must not
# start asking the database the same things over and over: a ceiling on the queries of one view.
class DashboardQueriesTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include BossesHelper
  include ShipsTestSupport
  include HackatimeHelper
  include QuestsHelper
  include ShipEventsHelper

  NOW = Time.utc(2026, 12, 22, 12)
  CEILING = 60

  setup do
    travel_to NOW
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    # The database adapter, as in production (the suite's default is in memory), so reading the flags costs what it costs there.
    @flipper = Flipper.instance
    Flipper.instance = Flipper.new(Flipper::Adapters::ActiveRecord.new)
    %i[dashboard_v2 earning_boosts fraud_check quests ship_event team terra_path terra_bonus double_claim_floor nps nps_prompt nps_stages
       shop_options ship_screenshots preship_ai_warning].each { |flag| Flipper.enable(flag) }
    seed_busy_player
  end

  teardown do
    Flipper.instance = @flipper
    stop_fake_hackatime
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def seed_busy_player
    today = Hours::Days.today(@user)
    @user.update_columns(created_at: (today - 30).in_time_zone("UTC"), signed_up_on: today - 30, prize_key: "tshirt")
    connect_hackatime(@user)
    make_boss(hp: 500, hp_per_hour_milli: 10_000) unless Boss.live.exists?
    (1..20).each { |back| add_hours(@user, today - back, 1500) }
    add_hours(@user, today, 1000)
    give_coins(@user, 120)
    projects = 4.times.map { |i| make_project(@user, name: "Project #{i}", hackatime: "proj-#{i}") }
    projects.each_with_index { |_, i| (1..3).each { |back| code(@user, today - back, 3600, hackatime: "proj-#{i}") } }
    projects.first(3).each { |project| submit_ship(project) }
    Ship.where(user: @user).order(:id).first(2).zip(%w[approved changes_needed]).each do |ship, status|
      attrs = { status: status, reviewed_at: 1.hour.ago }
      attrs[:approved_seconds] = ship.coded_seconds if status == "approved"
      attrs[:rejection_reason] = "Add a readme" if status == "changes_needed"
      ship.update_columns(attrs)
    end
    Project.where(user_id: @user.id).update_all(repo_url: "https://github.com/octo/thing", active: false)
    projects.first.update_columns(active: true)
    (1..3).each { |back| code(@user, today - back, 5400, hackatime: "proj-0") }
    code(@user, today, 7200, hackatime: "proj-0")
    GithubConnection.create!(user: @user, github_uid: "1", login: "octo", access_token: "token", scopes: "read:user", connected_at: Time.current)
    CommitSkip.create!(user: @user, project: projects.first, created_at: 3.hours.ago)
    4.times { |i| make_quest(starts_on: today - i, title: "Quest #{i}") }
    other = 6.times.map do |i|
      User.create!(@user.attributes.except("id", "hca_uid", "public_slug", "slack_id", "email", "analytics_id").merge("hca_uid" => "ident!fighter#{i}", "slack_id" => "UFIGHT#{i}",
                   "email" => "fighter#{i}@example.com")).tap { |user| user.update_columns(profile_name: "Duck #{i}", public_slug: "duckfighter#{'abcdef'[i]}") }
    end
    other.each { |user| ship_damage(user, 7200, on: 1.day.ago) }
    team = Teams::Crew.create!(user: @user, name: "Ducks")
    other.first(2).each { |user| Teams::Crew.join!(user: user, token: team.invite_token) }
    make_event(starts_at: 2.days.ago, ends_at: 5.days.from_now)
  end

  def sign_in
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  # GitHub set up and answering, without a network.
  def with_github
    was = [ Rails.configuration.x.github.client_id, Rails.configuration.x.github.client_secret ]
    Rails.configuration.x.github.client_id = Rails.configuration.x.github.client_secret = "test"
    found = Github::Result.new(status: :ok, commits: [ { message: "Add ducks", at: 90.minutes.ago.to_f } ], repo: "octo/thing")
    stub_method(Github::Commits, :since, ->(**) { found }) { stub_method(Github::Commits, :today, ->(**) { found }) { yield } }
  ensure
    Rails.configuration.x.github.client_id, Rails.configuration.x.github.client_secret = was
  end

  def queries_of
    queries = []
    callback = ->(*, payload) { queries << payload[:sql].squish unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    queries
  end

  test "a warm dashboard view reads the flags once and asks the database no more than it did" do
    with_github do
      sign_in
      get dashboard_path
      queries = queries_of { get dashboard_path }
      assert_response :success

      # Counted as Rails' own log line counts them (cached ones and transaction statements included). 77 before the flags were preloaded.
      assert_operator queries.size, :<=, CEILING, queries.join("\n")
      assert_equal 1, queries.count { |sql| sql.include?("flipper_gates") }, "every flag is read in one query"
      assert_equal 1, queries.count { |sql| sql.include?('"slack_profiles"."user_id" IN') }, "the teammates' profiles are read together"
    end
  end
end
