require "test_helper"

class AdminMetricsPageTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @admin = users(:onboarded)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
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

  # Users who each coded on a few recent days, so every table has rows to group.
  def add_users(count)
    today = AdminClock.today
    users = Array.new(count) { |n| User.create!(hca_uid: "metrics-page-#{SecureRandom.hex(4)}-#{n}", display_name: "Person #{n}") }
    rows = users.each_with_index.flat_map do |user, n|
      [ 0, 1, n % 20 ].uniq.map do |back|
        { user_id: user.id, local_date: today - back, seconds: 1200, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8) }
      end
    end
    HourEntry.insert_all!(rows)
  end

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  test "signed-out visitors and non-admins get the same 404 as an unknown path" do
    get "/definitely-not-a-page"
    missing = response.body

    get "/admin/metrics"
    assert_response :not_found
    assert_equal missing, response.body

    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    sign_in_as @admin
    get "/admin/metrics"
    assert_response :not_found
  end

  test "an admin sees the orange, no-store metrics page with accessible tables and written definitions" do
    add_users(3)
    sign_in_admin
    get "/admin/metrics"
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select ".admin-only h1", "Metrics"
    assert_select ".admin-only table.admin-table", 3
    assert_select "table caption", 3
    assert_select "a[href=?]", "/admin/funnel"
    assert_select "table tbody th[scope=row]", AdminMetrics::DAYS + AdminMetrics::WEEKS + AdminMetrics::DROPOUT_DAYS + 2
    assert_select "progress[aria-hidden=true]"
    assert_select "p", /active.*on a day when they have at least\s+15 minutes of\s+Hackatime time on a Battletown project.*linked to one of their live Battletown projects/m
    assert_select "p", /Visits, time on Hackatime projects that are not\s+linked, manual credits and staff\s+adjustments do not count/
    assert_select "p", /Used the platform.*visited while signed in.*Active either way.*visited, or coded at least 1 minute on a linked project.*Visit data starts Nov 26.*Do Not Track or\s+Global Privacy Control.*analytics is paused/m
    assert_no_match(/60 seconds|or coded.*at least\s+1 minute\s+on a Hackatime project linked/, css_select(".admin-metrics").to_s)
    assert_equal [ "Day", "Active people", "Used the platform", "Active either way", "Hours coded (all projects)" ], css_select("table")[0].css("thead th").map { |th| th.text.strip }.reject { |head| head.end_with?("as a bar") }
    assert_equal [ "Week", "Active people", "Used the platform", "Active either way" ], css_select("table")[1].css("thead th").map { |th| th.text.strip }.reject { |head| head.end_with?("as a bar") }
    assert_select "th", "Hours coded (all projects)"
    assert_select "p", /Friday to Thursday \(Eastern Time dates\)/
    assert_select "[style]", 0
    assert_select "script:not([nonce])", 0
  end

  test "the page says its days are Eastern Time: at 23:30 Eastern today is still that date, at 00:30 it is the next" do
    travel_to Time.utc(2026, 12, 4, 4, 30) do # 23:30 EST on 3 Dec
      sign_in_admin
      get "/admin/metrics"
      assert_select "p", /Days are Eastern Time dates: today is 2026-12-03 \(Eastern Time, midnight to midnight\) and is still filling in\./
      assert_select "p", /their own calendar date \(no time of day is kept\): midnight to\s+midnight Eastern Time for people in Eastern Time, their own midnight for everyone else/
      assert_select "p", /worked out at\s+23:30 EST/
      assert_select "p", /days before today \(Eastern Time\)/
      assert_equal "2026-12-03", css_select("table")[0].at_css("tbody tr th time")["datetime"], "the newest row of the daily table is the Eastern today"
    end
    travel_to Time.utc(2026, 12, 4, 5, 30) do # 00:30 EST on 4 Dec
      sign_in_admin
      get "/admin/metrics"
      assert_select "p", /today is 2026-12-04 \(Eastern Time/
      assert_select "script:not([nonce])", 0
    end
  end

  test "the admin dashboard links to it" do
    sign_in_admin
    get "/admin"
    assert_select "a[href='#{admin_metrics_path}']", "Metrics"
  end

  test "the page shows no names, emails or ids" do
    add_users(3)
    @admin.update!(slack_id: "U0SLACKPII")
    sign_in_admin
    get "/admin/metrics"
    content = css_select(".admin-metrics").to_s
    User.find_each do |user|
      [ user.email, user.display_name, user.slack_id, user.hca_uid ].compact.each { |pii| assert_not_includes content, pii }
    end
  end

  test "the page runs the same number of queries for 3 users as for 30" do
    sign_in_admin
    add_users(3)
    few = count_queries { get "/admin/metrics" }
    assert_response :success

    add_users(27)
    many = count_queries { get "/admin/metrics" }
    assert_response :success
    assert_equal few, many
    assert_operator few, :<=, 5, "expected a small fixed number of queries"
  end

  test "the numbers are kept for five minutes: a reload runs none of the metrics queries, and the page says when they were worked out" do
    travel_to Time.utc(2026, 11, 26, 12) # a fixed Thursday: the funnel's weekly rows must not depend on the day the suite runs
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    sign_in_admin
    add_users(3)
    metrics_queries = lambda do
      names = []
      ActiveSupport::Notifications.subscribed(->(*, payload) { names << payload[:name] }, "sql.active_record") { get "/admin/metrics" }
      assert_response :success
      names.count("AdminMetrics")
    end

    assert_equal 3, metrics_queries.call
    assert_select "p", /worked out at most every 5 minutes, so they can be a few minutes behind: these were\s+worked out at\s+\d\d:\d\d E[SD]T/
    funnel = css_select("table")[2].text

    add_users(2)
    assert_equal 0, metrics_queries.call, "two tabs or a reload within five minutes read the cache"
    assert_equal funnel, css_select("table")[2].text

    travel AdminCache::TTL + 1.second
    assert_equal 3, metrics_queries.call
    assert_not_equal funnel, css_select("table")[2].text, "worked out again after five minutes"
  ensure
    Rails.cache = original
  end
end
