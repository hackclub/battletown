require "test_helper"

# The "Change goal" pop-up of the dashboard's streak corner (DailyGoalsController): signed-in and onboarded only, the person's own goal only,
# forward only (from tomorrow), server-side bounds, CSRF, a per-person throttle, and the goal never written to the log.
class DailyGoalsTest < ActionDispatch::IntegrationTest
  FRAME = { "Turbo-Frame" => "daily_goal" }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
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

  test "signed out: sent home, nothing saved" do
    get edit_daily_goal_path
    assert_redirected_to root_path
    patch daily_goal_path, params: { daily_goal_minutes: 30 }
    assert_redirected_to root_path
    assert_equal 0, DailyGoal.count
  end

  test "the page: today's goal from config, the quick choices from config, and a number field inside the configured bounds" do
    sign_in_as @user
    get edit_daily_goal_path
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "h1", text: "Your daily goal"
    assert_select ".goal-form__lead", text: "Today's goal: 60 min."
    assert_select ".goal-form__note", text: /starts tomorrow, so today's goal stays as it is/
    assert_equal %w[15 30 60 120], css_select(".goal-form__presets button[name=daily_goal_minutes]").map { |button| button["value"] }
    assert_select ".goal-form__presets button[value='60'][aria-pressed=true].btn--primary", 1
    assert_select "input#daily_goal_minutes[type=number][min='15'][max='480'][step='1'][value='60'][required]", 1
    assert_select "label[for=daily_goal_minutes]", text: /15 to 480/
    assert_select "[style]", 0
  end

  test "inside the pop-up the frame comes back on its own" do
    sign_in_as @user
    get edit_daily_goal_path, headers: FRAME
    assert_response :success
    assert_select "turbo-frame#daily_goal .goal-form", 1
    assert_select "h1", 0, "the pop-up has its own title"
  end

  test "a save from the pop-up starts tomorrow, says so, and marks the page behind as changed" do
    sign_in_as @user
    patch daily_goal_path, params: { daily_goal_minutes: "30" }, headers: FRAME
    assert_response :success
    assert_select "turbo-frame#daily_goal p.settings-saved[role=status][data-modal-target=changed]", text: "Saved. From tomorrow your goal is 30 min a day."
    assert_select ".goal-form__lead", text: "Today's goal: 60 min. From tomorrow: 30 min."
    assert_equal [ [ @today + 1, 30 ] ], DailyGoal.where(user_id: @user.id).pluck(:personal_goal_starts_on, :personal_goal_minutes)
  end

  test "a save as a plain page redirects back with the message" do
    sign_in_as @user
    patch daily_goal_path, params: { daily_goal_minutes: "120" }
    assert_redirected_to edit_daily_goal_path
    assert_equal "Saved. From tomorrow your goal is 120 min a day.", flash[:notice]
  end

  test "outside the bounds, or not a whole number: refused with the reason, nothing saved" do
    sign_in_as @user
    [ "14", "481", "abc", "30.5", "" ].each do |bad|
      patch daily_goal_path, params: { daily_goal_minutes: bad }, headers: FRAME
      assert_response :unprocessable_content
      assert_select "#goal-error[role=alert]", text: "Pick a whole number of minutes from 15 to 480."
      assert_select "input#daily_goal_minutes[aria-invalid=true][aria-describedby=goal-error]", 1
    end
    assert_equal 0, DailyGoal.count
  end

  test "only ever the signed-in person's own goal: an id in the request changes nothing else" do
    other = users(:new_user)
    sign_in_as @user
    patch daily_goal_path, params: { daily_goal_minutes: 45, user_id: other.id, id: other.id }
    assert_equal 0, DailyGoal.where(user_id: other.id).count
    assert_equal 1, DailyGoal.where(user_id: @user.id).count
  end

  test "a save without a CSRF token is refused" do
    sign_in_as @user
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    begin
      patch daily_goal_path, params: { daily_goal_minutes: 30 }
      assert_includes [ 422, 302, 303 ], response.status
      assert_equal 0, DailyGoal.count
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
  end

  test "saving is limited per person" do
    travel_to Time.utc(2030, 1, 1, 12)
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    sign_in_as @user
    20.times { patch daily_goal_path, params: { daily_goal_minutes: 30 }, headers: FRAME }
    assert_response :success
    patch daily_goal_path, params: { daily_goal_minutes: 30 }, headers: FRAME
    assert_response :too_many_requests
  ensure
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = false
    travel_back
  end

  test "the chosen number never reaches the request log (at production's info level)" do
    sign_in_as @user
    io = StringIO.new
    sink = ActiveSupport::Logger.new(io)
    sink.level = :info
    Rails.logger.broadcast_to(sink)
    patch daily_goal_path, params: { daily_goal_minutes: "437" }
    assert_equal 437, DailyGoal.find_by!(user_id: @user.id).personal_goal_minutes
    assert_not_includes io.string, "437"
    assert_includes io.string, "[FILTERED]"
  ensure
    Rails.logger.stop_broadcasting_to(sink)
  end
end
