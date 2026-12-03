require "test_helper"

# "Change goal" on the dashboard's goal bar: the daily goal is the pace, so the pop-up (dashboard/_pace_dialog, Turbo Frame "pace") loads onboarding's own
# question ("How long can you code each day?", the pace slider) from the schedule step an onboarded player edits, and saves through the same
# OnboardingsController#update (same validation, Notifications::Scheduler refresh, analytics). Without the frame nothing changes: the step page and its redirect.
class PaceGoalPopupTest < ActionDispatch::IntegrationTest
  FRAME = { "Turbo-Frame" => "pace" }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update!(pace_minutes: 60, coding_days: 127, coding_time: "18:00", time_zone: "UTC")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def save_pace(pace, headers: FRAME)
    patch onboarding_step_path("schedule"), params: { user: { pace_minutes: pace, coding_day_names: User::DAYS, coding_time: "18:00", time_zone: "UTC" } },
                                            headers: headers
  end

  test "inside the pop-up the step comes back as the frame alone: the same slider, no onboarding chrome" do
    sign_in
    get onboarding_step_path("schedule", edit: 1), headers: FRAME
    assert_response :success
    assert_select "turbo-frame#pace .goal-form", 1
    assert_select "turbo-frame#pace form[action='#{onboarding_step_path('schedule')}'] input[type=range]#user_pace_minutes", 1
    assert_select "turbo-frame#pace input[type=hidden][name='user[pace_minutes]'][value='60']", 1
    assert_select "turbo-frame#pace .onboarding__actions .btn", /Save/
    assert_select ".onboarding-top, .onboarding-page, h1", 0
  end

  test "a save from the pop-up keeps it open with a Saved line that refreshes the page behind, and refreshes the reminders like the step" do
    sign_in
    refreshed = []
    original = Notifications::Scheduler.method(:refresh)
    Notifications::Scheduler.define_singleton_method(:refresh) { |user, **| refreshed << user.id }
    begin
      save_pace(120)
    ensure
      Notifications::Scheduler.define_singleton_method(:refresh, original)
    end
    assert_response :success
    assert_equal 120, @user.reload.pace_minutes
    assert_equal [ @user.id ], refreshed
    assert_select "turbo-frame#pace p.settings-saved[role=status][data-modal-target=changed]", text: "Saved. Your daily goal is 2 hours a day."
    assert_select "turbo-frame#pace input[type=hidden][name='user[pace_minutes]'][value='120']", 1
  end

  test "a pace that is not a choice is refused in the pop-up, the same way as on the step" do
    sign_in
    save_pace("45x")
    assert_response :unprocessable_content
    assert_select "turbo-frame#pace", 1
    assert_select "turbo-frame#pace", text: /Pick a pace from the list/
    assert_equal 60, @user.reload.pace_minutes
  end

  test "outside the pop-up the step behaves as before: the page, and a save that goes back to the dashboard" do
    sign_in
    get onboarding_step_path("schedule", edit: 1)
    assert_select "h1", "How long can you code each day?"
    assert_select "turbo-frame#pace", 0
    save_pace(30, headers: {})
    assert_redirected_to dashboard_path
    assert_equal 30, @user.reload.pace_minutes
  end

  test "a visitor's frame request is never the pop-up (only an onboarded player's plan edit is)" do
    get onboarding_step_path("schedule"), headers: FRAME
    assert_select "turbo-frame#pace", 0
  end
end
