require "test_helper"
require_relative "../support/shop_helper"

# "Change goal" on the dashboard's goal bar: the daily goal is the pace, so the pop-up (dashboard/_pace_dialog, Turbo Frame "pace") loads onboarding's own
# question ("How long can you code each day?", the pace slider) from the schedule step an onboarded player edits, and saves through the same
# OnboardingsController#update (same validation, Notifications::Scheduler refresh, analytics). Without the frame nothing changes: the step page and its redirect.
class PaceGoalPopupTest < ActionDispatch::IntegrationTest
  include ShopTestHelper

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
    travel_to Time.utc(2026, 12, 1, 12) # the pace grid shrinks as the event ends; the real clock would change the choices daily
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
    travel_to Time.utc(2026, 12, 1, 12) # the pace grid shrinks as the event ends; the real clock would change the choices daily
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
    travel_to Time.utc(2026, 12, 1, 12) # the pace grid shrinks as the event ends; the real clock would change the choices daily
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

  # --- however many paces finish what is still to earn for the chosen prize (Dashboard::PrizePlan#paces, the whole User::PACES grid) ---

  def plan_on(date, user: @user)
    Dashboard::Presenter.new(user: user.reload, now: Time.utc(date.year, date.month, date.day, 12)).prize_plan
  end

  # The dearest prize, and a day late enough in the program that exactly `count` paces finish it (found, not hard-coded, so a new catalogue still works).
  def late_day_offering(count)
    prize = Prize.paid.max_by { |item| item.hours.to_f }
    @user.update_columns(prize_key: prize.key)
    ends_on = Onboarding::DailyTime.ends_on
    day = (0..120).map { |back| ends_on - back }.find { |date| plan_on(date).paces.size == count }
    assert day, "no day offers #{count} paces for #{prize.key}"
    [ prize, day ]
  end

  def with_offered(count)
    prize, day = late_day_offering(count)
    travel_to(Time.utc(day.year, day.month, day.day, 12)) { yield prize }
  end

  test "nine stops: the whole pace grid, as the onboarding step shows its slider" do
    travel_to Time.utc(2026, 12, 1, 12) # the whole grid is offered only while there are days enough left; the real clock would shrink it every day
    sign_in
    get onboarding_step_path("schedule", edit: 1), headers: FRAME
    assert_select "turbo-frame#pace .ob-slider__stop", User::PACES.size
    assert_select "turbo-frame#pace .ob-slider__stop[data-minutes='45']", 1
    assert_select "turbo-frame#pace .pace-choices", 0
  end

  test "the stops are judged on the coins still missing, not the full price" do
    prize = Prize.paid.max_by { |item| item.hours.to_f }
    @user.update_columns(prize_key: prize.key)
    day = Onboarding::DailyTime.ends_on - 6 # a week left, today included
    travel_to(Time.utc(day.year, day.month, day.day, 12)) do
      assert_not_includes Onboarding::DailyTime.offered_paces(prize.hours), 90, "at the full price a week is far too short for most paces"
      give_coins(@user, prize.coins - 100 - Dashboard::Presenter.new(user: @user.reload).coins.total) # about 10 hours still to earn
      assert_equal [ 90, 120, 180, 240, 300 ], plan_on(day).paces
      sign_in
      get onboarding_step_path("schedule", edit: 1), headers: FRAME
      assert_select "turbo-frame#pace .ob-slider__stop", 5
      assert_select "turbo-frame#pace .ob-slider__stop[data-minutes='60']", 0
      assert_select "turbo-frame#pace .ob-slider__stop[data-minutes='90']", 1
      css_select("turbo-frame#pace .ob-slider__stop").each { |stop| assert_match(/\AYou'll get your #{Regexp.escape(prize.name)} by /, stop["data-finish"]) }
    end
  end

  test "one stop: plain choices with a Save button, the player's own pace kept among them, and a save that works" do
    with_offered(1) do |prize|
      offered = plan_on(Time.zone.today).paces
      assert_equal 1, offered.size
      sign_in
      get onboarding_step_path("schedule", edit: 1), headers: FRAME
      assert_response :success
      assert_select "turbo-frame#pace input[type=range]", 0, "one stop is nothing to slide"
      assert_select "turbo-frame#pace form.pace-choices[action='#{onboarding_step_path('schedule')}'] input[type=radio][name='user[pace_minutes]']", 2
      assert_select "turbo-frame#pace input[type=radio][value='60'][checked]", 1, "their own pace stays chosen: Save alone never changes their goal"
      assert_select "turbo-frame#pace input[type=radio][value='#{offered.first}']", 1
      assert_select "turbo-frame#pace .pace-choices__row", text: /You'll get your #{Regexp.escape(prize.name)} by/
      assert_select "turbo-frame#pace .pace-choices [data-action*=onboarding-step]", 0, "nothing depends on the onboarding page's controller"
      assert_select "turbo-frame#pace .pace-choices button[type=submit]", "Save"
      assert Dashboard::Presenter.new(user: @user).pace_changeable?, "two paces to choose from: Change goal is shown"

      save_pace(offered.first)
      assert_response :success
      assert_equal offered.first, @user.reload.pace_minutes
      assert_select "turbo-frame#pace .settings-saved", /Saved\. Your daily goal is/
      assert_not Dashboard::Presenter.new(user: @user.reload).pace_changeable?, "now their pace is the one that finishes: nothing else to choose"
    end
  end

  test "no stop finishes the prize: with only the player's own pace there is nothing to change, so the dashboard has no Change goal and the frame just says the goal" do
    with_offered(0) do
      sign_in
      presenter = Dashboard::Presenter.new(user: @user.reload)
      assert_equal [ 60 ], presenter.pace_choices
      assert_not presenter.pace_changeable?
      get onboarding_step_path("schedule", edit: 1), headers: FRAME
      assert_response :success
      assert_select "turbo-frame#pace form", 0
      assert_select "turbo-frame#pace .goal-form__only", "Your daily goal is 1 hour a day."
    end
  end

  test "no stop and no pace chosen yet: still nothing to change" do
    @user.update_columns(pace_minutes: nil)
    with_offered(0) do
      assert_not Dashboard::Presenter.new(user: @user.reload).pace_changeable?
    end
  end

  # A hand-made PATCH with a pace that is no choice: refused with the form drawn again (422), never an error page, and built from the saved pace.
  FORGED = [ "0", "-5", "abc" ].freeze

  test "a forged pace in the one-stop pop-up is refused and drawn again from the saved pace" do
    with_offered(1) do
      sign_in
      FORGED.each do |forged|
        save_pace(forged)
        assert_response :unprocessable_content, forged.inspect
        assert_select "turbo-frame#pace form.pace-choices input[type=radio][value='60'][checked]", 1, "the saved pace stays chosen (#{forged.inspect})"
        assert_select "turbo-frame#pace input[type=radio][value='#{forged}']", 0
        assert_equal 60, @user.reload.pace_minutes
      end
    end
  end

  test "a forged pace when no other pace finishes the prize is refused, never a 500" do
    with_offered(0) do
      sign_in
      FORGED.each do |forged|
        save_pace(forged)
        assert_response :unprocessable_content, forged.inspect
        assert_select "turbo-frame#pace .goal-form__only", "Your daily goal is 1 hour a day."
        assert_equal 60, @user.reload.pace_minutes
      end
    end
  end

  test "a forged pace with the slider (four stops) is refused the same way" do
    travel_to Time.utc(2026, 12, 1, 12) # the pace grid shrinks as the event ends; the real clock would change the choices daily
    sign_in
    FORGED.each do |forged|
      save_pace(forged)
      assert_response :unprocessable_content, forged.inspect
      assert_select "turbo-frame#pace input[type=range]", 1
    end
    assert_equal 60, @user.reload.pace_minutes
  end

  test "no time a day finishes nothing: reachable? and the finish line say no to a pace of zero or less, they never divide by it" do
    prize = Prize.paid.max_by { |item| item.hours.to_f }
    [ 0, -5, nil, "60" ].each { |minutes| assert_not Onboarding::DailyTime.reachable?(prize.hours, minutes), minutes.inspect }
    helper = Object.new.extend(OnboardingsHelper)
    [ 0, -5, nil ].each { |minutes| assert_nil helper.onboarding_days_text(prize, minutes), minutes.inspect }
  end
end
