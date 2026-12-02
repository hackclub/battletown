require "test_helper"

# "On the platform": a signed-in page view stamps nps_states.last_seen_at (flag nps), at most every 5 minutes, for plain HTML page
# navigations only, with one cheap write and no extra work when the flag is off.
class NpsPresenceTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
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

  def seen(user = @user) = NpsState.find_by(user_id: user.id)&.last_seen_at

  def sql_of
    statements = []
    recorder = ->(*, payload) { statements << payload[:sql] if payload[:name] != "SCHEMA" }
    ActiveSupport::Notifications.subscribed(recorder, "sql.active_record") { yield }
    statements
  end

  def nps_sql(statements) = statements.grep(/"nps_states"/)

  test "with the flag off nothing is read or written for the person" do
    sign_in_as @user
    statements = sql_of { get dashboard_path }
    assert_response :success
    assert_empty nps_sql(statements)
    assert_equal 0, NpsState.count
  end

  test "a signed-in page view stamps the time, creating the person's row with zeroed counters" do
    Flipper.enable(:nps)
    sign_in_as @user
    freeze_time do
      get dashboard_path
      assert_response :success
      assert_equal Time.current, seen
      state = NpsState.find_by!(user_id: @user.id)
      assert_equal [ 0, 0, nil, nil, nil ], [ state.dismissals_in_a_row, state.dms_unanswered_in_a_row, state.last_answered_at, state.last_dismissed_at, state.last_dm_sent_at ]
    end
  end

  test "it is written at most every 5 minutes: a second view a minute later writes nothing, one after 5 minutes does" do
    Flipper.enable(:nps)
    sign_in_as @user
    start = Time.current.change(usec: 0)
    travel_to(start) { get dashboard_path }
    first = seen
    writes = lambda { |statements| nps_sql(statements).grep(/\A\s*(INSERT|UPDATE)/i) }
    travel_to(start + 1.minute) { assert_empty writes.call(sql_of { get dashboard_path }) }
    assert_equal first, seen
    travel_to(start + 4.minutes + 59.seconds) { assert_empty writes.call(sql_of { get shop_path }) }
    travel_to(start + 5.minutes) { assert_equal 1, writes.call(sql_of { get shop_path }).size }
    assert_equal start + 5.minutes, seen
  end

  test "a view costs one read of the person's row on the unique index, however many times a request asks for it" do
    Flipper.enable(:nps)
    sign_in_as @user
    get dashboard_path
    reads = nps_sql(sql_of { get dashboard_path }).grep(/\A\s*SELECT/i)
    assert_operator reads.size, :<=, 1
  end

  test "pages where someone is checking out, ordering or entering an address still count as being on the platform" do
    Flipper.enable(:nps)
    sign_in_as @user
    get orders_path
    assert_response :success
    assert_not_nil seen
  end

  test "background and non-page requests never stamp: JSON polls, Turbo Frame loads, writes and non-HTML responses" do
    Flipper.enable(:nps)
    sign_in_as @user
    get boss_fighters_path
    assert_nil seen, "the live boss poll is JSON"
    get dashboard_path, headers: { "Turbo-Frame" => "add_project" }
    assert_nil seen, "a Turbo Frame load is not a page view"
    get dashboard_path, headers: { "X-Requested-With" => "XMLHttpRequest" }
    assert_nil seen
    get dashboard_path, headers: { "Sec-Purpose" => "prefetch" }
    assert_nil seen, "a prefetch is not a person looking"
    patch dashboard_todos_path, params: { todos: {} }, as: :json
    assert_nil seen
    get "/dashboard.json"
    assert_nil seen
    get dashboard_path
    assert_not_nil seen
  end

  test "a redirect or an error page does not count" do
    Flipper.enable(:nps)
    get shop_path
    assert_redirected_to root_path
    assert_equal 0, NpsState.count
  end

  test "the survey page itself, which people reach from Slack, is not presence" do
    Flipper.enable(:nps)
    sign_in_as @user
    get feedback_path(Nps::Token.generate(@user, Date.new(2026, 11, 12)))
    assert_response :success
    assert_nil seen
  end

  test "staff, simulated players and people who have not finished onboarding are never recorded" do
    Flipper.enable(:nps)
    ghost = User.create!(hca_uid: "sim!presence", onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 6, prize_key: "tshirt", project_kind: "game", coding_days: 5, coding_time: "18:30", time_zone: "UTC")
    sign_in_as ghost
    get dashboard_path
    assert_nil seen(ghost)
    delete logout_path
    sign_in_as users(:new_user)
    get onboarding_path
    assert_equal 0, NpsState.count
  end

  test "the stamp never breaks the page when the write fails, and logs only the class" do
    Flipper.enable(:nps)
    sign_in_as @user
    logs = StringIO.new
    old = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(logs)
    begin
      stub_method(NpsState, :upsert, ->(*, **) { raise ActiveRecord::StatementInvalid, "secret detail" }) { get dashboard_path }
    ensure
      Rails.logger = old
    end
    assert_response :success
    assert_includes logs.string, "StatementInvalid"
    assert_not_includes logs.string, "secret detail"
  end
end
