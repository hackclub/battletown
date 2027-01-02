require "test_helper"
require_relative "../support/hackatime_helper"

# The schedule step: one usual time, plus optional different times for some days (users.coding_times).
class OnboardingScheduleTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.utc(2026, 12, 1, 12) } # the pace grid shrinks as the event ends; the real clock would change the choices daily
  include HackatimeHelper
  WEEK = %w[monday tuesday wednesday thursday friday saturday sunday].freeze
  MIXED = { "monday" => "17:00", "tuesday" => "18:30", "thursday" => "18:30", "sunday" => "18:00" }.freeze

  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user, extra: {})
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: extra })
    post "/auth/hack_club"
    follow_redirect!
  end

  def step(name, params = {})
    walk_quiz_to(name) unless %w[age prize].include?(name)
    connect_hackatime_for_session_user if name == "account"
    patch(onboarding_step_path(name), params: { user: params })
  end

  # Hackatime is required to finish the account step, so a test that gets that far has the signed-in person connect first.
  def connect_hackatime_for_session_user
    user = User.find_by(id: session[:user_id])
    connect_hackatime(user, uid: (9000 + user.id).to_s) if user && !user.onboarded? && user.hackatime_connection.nil?
  end

  def visitor_through_prize
    step("age", age_group: "teen")
    step("prize", prize_key: "tshirt")
  end

  def schedule(days: WEEK, time: "18:30", times: {}) = step("schedule", coding_day_names: days, coding_time: time, time_zone: "UTC", coding_times: times)

  def schedule_with_pace(pace) = step("schedule", coding_day_names: WEEK, coding_time: "18:30", time_zone: "UTC", pace_minutes: pace)

  def draft_times = OnboardingDraft.new(session).coding_times

  def draft_pace = OnboardingDraft.new(session).pace_minutes

  test "the first run asks one question, the pace, as big buttons that carry the days and time" do
    travel_to Time.utc(2026, 12, 1, 12) # the stops offered shrink as days run out before the program ends; the real clock would change them
    visitor_through_prize
    walk_quiz_to("schedule")
    get onboarding_step_path("schedule")
    assert_select "h1", "How long can you code each day?"
    assert_select ".slider__stop[data-minutes='60'][data-pace='1 hour a day']", 1
    assert_match(/\AYou'll get your .+ by \w+ \d+\z/, css_select(".slider__stop[data-minutes='60']").first["data-finish"])
    assert_select "input[type=hidden][name='user[coding_day_names][]']", 7
    assert_select "input[type=hidden][name='user[coding_time]'][value='07:00']" # the quiz walk picked "In the morning, around 7am"
    assert_select "select#user_time_zone", 0 # the browser's zone is sent in a hidden field; nothing is asked
    assert_select "input[type=hidden][name='user[time_zone]']"
    assert_select "#pace-hint", 0
    assert_select "select, input[type=time], .day-times", 0 # no dropdown, no time pickers, no time zone select
    # this 5-hour prize skips the time frame question (every frame ends at 30 minutes), so no wish exists: the slider starts on the smallest stop
    assert_select "input[type=range][value='0']", 1
    assert_select "input[type=hidden][name='user[pace_minutes]'][value='30']", 1
    assert_select ".slider__stop", 6
    assert_select ".onboarding__actions .btn", /Continue/
  end

  test "someone editing their plan sees the same slider, with the saved pace chosen" do
    travel_to Time.utc(2026, 12, 8, 12) # the pace stops and finish dates depend on days left in the program; pin the clock
    users(:onboarded).update!(pace_minutes: 60)
    sign_in_as users(:onboarded)
    get onboarding_step_path("schedule", edit: 1)
    assert_select "h1", "How long can you code each day?"
    assert_select "input[type=range]", 1
    assert_select "input[type=hidden][name='user[pace_minutes]'][value='60']", 1
    assert_select "details.day-times, input[type=time], select#user_time_zone", 0 # every day, no per-day times, no zone picker
  end
  test "the pace slider's finish date matches the plan line the dashboard gives a new person" do
    travel_to Time.utc(2026, 12, 8, 12) # the pace stops and finish dates depend on days left in the program; pin the clock
    user = users(:new_user)
    user.update!(prize_key: "tshirt", pace_minutes: 60, coding_days: 127, coding_time: "18:00", time_zone: "UTC", onboarding_step: 3)
    sign_in_as user
    get onboarding_step_path("schedule")
    shown = css_select(".slider__stop[data-minutes='60']").first["data-finish"][/by (\w+ \d+)/, 1]
    plan = Dashboard::Presenter.new(user: user).prize_pace.plan
    date = Date.strptime(plan[/around (\d+ \w+)/, 1], "%d %b")
    today = Dashboard::Presenter.new(user: user).today_date
    # the slider counts day one as today ("by"), the dashboard's "around" line counts from tomorrow: at most a day apart
    assert_includes [ 0, 1 ], (Date.new(today.year, date.month, date.day) - Date.parse("#{shown} #{today.year}")).to_i
  end
  test "a visitor's pace is kept on the draft, shown again, and copied to the account at sign-up" do
    visitor_through_prize
    schedule_with_pace("120")
    assert_redirected_to onboarding_step_path("signup")
    assert_equal 120, draft_pace

    get onboarding_step_path("schedule")
    assert_select "input[name='user[pace_minutes]'][value='120'][checked]"
    assert_select ".choice-grid--rows input[checked]", 1
    assert_select "[class*=is-picked], .choice-grid--rows [aria-pressed]", 0

    sign_in_as User.new(hca_uid: "ident!pace1")
    assert_equal 120, User.find_by!(hca_uid: "ident!pace1").pace_minutes
  end

  test "a blank pace leaves it unset, and the default is assumed" do
    visitor_through_prize
    schedule_with_pace("")
    assert_redirected_to onboarding_step_path("signup")
    assert_nil draft_pace
    sign_in_as User.new(hca_uid: "ident!pace2")
    user = User.find_by!(hca_uid: "ident!pace2")
    assert_nil user.pace_minutes
    assert_equal User::PACE_DEFAULT, user.pace
  end

  test "a pace that is not on the list is a friendly error, and nothing is saved" do
    visitor_through_prize
    [ "7", "abc", "-30", "15.5", "15abc" ].each do |odd|
      schedule_with_pace(odd)
      assert_response :unprocessable_content, odd
      assert_select ".error-summary", /Pick a pace from the list/, odd
      assert_select ".error-summary a[href='#user_pace_minutes']"
      assert_select "#user_pace_minutes" # the link lands on the first pace button
      assert_select "fieldset[aria-describedby=pace-error] #pace-error", /Pick a pace from the list/
      assert_nil draft_pace, odd
    end
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_redirected_to onboarding_step_path("schedule")
  end

  test "a signed-in edit of the schedule saves the pace, and a bad one is refused" do
    travel_to Time.utc(2026, 12, 8, 12) # the pace stops and finish dates depend on days left in the program; pin the clock
    user = users(:onboarded)
    user.update!(pace_minutes: 60)
    sign_in_as(user)
    get onboarding_step_path("schedule", edit: 1)
    assert_select "input[type=hidden][name='user[pace_minutes]'][value='60']"

    step("schedule", coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC", pace_minutes: "120")
    assert_redirected_to dashboard_path
    assert_equal 120, user.reload.pace_minutes

    step("schedule", coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC", pace_minutes: "7")
    assert_response :unprocessable_content
    assert_select ".error-summary", /Pick a pace from the list/
    assert_equal 120, user.reload.pace_minutes

    step("schedule", coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC")
    assert_equal 120, user.reload.pace_minutes, "a form that sends no pace leaves it alone"
  end

  test "a draft with a pace and times still fits in the session cookie" do
    get "/haven"
    step("age", age_group: "teen")
    step("prize", prize_key: "tshirt")
    step("schedule", coding_day_names: WEEK, coding_time: "18:30", time_zone: "UTC", pace_minutes: "240", coding_times: WEEK.to_h { |day| [ day, "23:59" ] })
    assert_redirected_to onboarding_step_path("signup")
    assert_operator response.headers["set-cookie"].to_s[/_[a-z_]+session=[^;]*/].bytesize, :<, 3900
  end

  test "a visitor's times by day are kept in the session, shown again, and read well in the plan" do
    visitor_through_prize
    schedule(days: %w[monday tuesday thursday sunday], times: MIXED.merge("friday" => "09:00", "bogus" => "10:00"))
    assert_redirected_to onboarding_step_path("signup")
    assert_equal MIXED, draft_times, "a day that is not selected and an unknown day are dropped"

    get onboarding_step_path("schedule") # the pace question does not touch them
    assert_response :success
    schedule_with_pace("60")
    assert_equal MIXED, draft_times, "a pace answer that sends no times leaves the saved ones alone"
  end

  test "the times come with the visitor onto the account at sign-up" do
    visitor_through_prize
    schedule(days: %w[monday tuesday thursday sunday], times: MIXED)
    sign_in_as User.new(hca_uid: "ident!times1")
    user = User.find_by!(hca_uid: "ident!times1")
    assert_equal MIXED, user.coding_times
    assert_equal "18:30", user.coding_time
    assert_equal "17:00", user.coding_time_for("monday")
    assert_equal "18:30", user.coding_time_for(:thursday)
  end

  test "without different times the plan reads as before" do
    visitor_through_prize
    schedule
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_select "form[action='/auth/hack_club'] button"
    assert_equal({}, draft_times)

    schedule(days: %w[monday friday], times: { "monday" => "", "friday" => " " })
    assert_equal({}, draft_times, "blank means the usual time")
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_select "form[action='/auth/hack_club'] button"
  end

  test "a time that is not HH:MM is an error that points at the field, and nothing is saved" do
    sign_in_as users(:onboarded)
    schedule(days: %w[monday friday], times: { "monday" => "25:99" })
    assert_response :unprocessable_content
    assert_select ".error-summary", /Check Monday's time: use something like 5:30 pm/
    assert_select ".error-summary a[href='#day-times-hint']"
  end

  test "a bad time sent to a visitor is refused and the draft keeps nothing" do
    visitor_through_prize
    schedule(days: %w[monday friday], times: { "monday" => "25:99" })
    assert_response :unprocessable_content
    assert_select ".error-summary", /Check Monday's time/
    assert_equal({}, draft_times)
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_redirected_to onboarding_step_path("schedule")
  end

  test "odd shapes are ignored or rejected, never a 500" do
    visitor_through_prize
    [ "monday", [ "17:00" ], { "monday" => [ "17:00" ] }, { "monday" => { "a" => "b" } }, { "__proto__" => "17:00" } ].each do |odd|
      assert_nothing_raised { schedule(days: %w[monday friday], times: odd) }
      assert_includes [ 302, 422 ], response.status, odd.inspect
      assert_not_equal MIXED, draft_times
    end
    patch onboarding_step_path("schedule"), params: { user: { coding_day_names: [ "monday" ], coding_time: "18:30", time_zone: "UTC", coding_times: { monday: "07:00" } } }
    assert_equal({ "monday" => "07:00" }, draft_times)
  end

  test "a schedule step that sends no times leaves the saved ones alone" do
    visitor_through_prize
    schedule(days: %w[monday friday], times: { "monday" => "17:00" })
    step("schedule", coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC")
    assert_equal({ "monday" => "17:00" }, draft_times)
  end

  test "a draft's schedule replaces the overrides an unfinished account already had" do
    user = User.create!(hca_uid: "ident!times2", coding_days: 1, coding_time: "10:00", coding_times: { "monday" => "09:00" })
    draft = OnboardingDraft.new({})
    draft.assign_attributes(prize_key: "tshirt", coding_day_names: %w[tuesday], coding_time: "19:00", time_zone: "UTC", onboarding_step: 3)
    assert draft.apply_to(user)
    assert_equal({}, user.coding_times)

    other = User.new(hca_uid: "ident!times3", coding_times: { "monday" => "09:00" })
    assert OnboardingDraft.new({}).tap { |d| d.assign_attributes(prize_key: "tshirt", onboarding_step: 2) }.apply_to(other)
    assert_equal({ "monday" => "09:00" }, other.coding_times, "a draft with no schedule leaves the account's alone")
  end

  # Existing accounts: an onboarded user editing the schedule, with and without different times.
  test "an onboarded user with no different times sees an empty form and saves as before" do
    user = users(:onboarded)
    assert_equal({}, user.coding_times)
    sign_in_as(user)
    get onboarding_step_path("schedule")
    step("schedule", coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC")
    assert_redirected_to dashboard_path
    assert_equal({}, user.reload.coding_times)
  end

  test "an onboarded user can set and clear different times, and the queued reminder follows" do
    user = users(:onboarded)
    sign_in_as(user, extra: { "slack_id" => "UTESTTIMES1" })
    travel_to Time.utc(2026, 11, 22, 12) do # a Sunday
      step("schedule", coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC", coding_times: { "monday" => "17:00", "wednesday" => "08:00" })
      assert_redirected_to dashboard_path
      assert_equal({ "monday" => "17:00" }, user.reload.coding_times)
      assert_equal Time.utc(2026, 11, 23, 17, 0), Notification.pending.find_by!(user_id: user.id, kind: "daily_reminder").scheduled_for

      step("schedule", coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC", coding_times: { "monday" => "", "friday" => "" })
      assert_equal({}, user.reload.coding_times)
      assert_equal Time.utc(2026, 11, 23, 18, 30), Notification.pending.find_by!(user_id: user.id, kind: "daily_reminder").scheduled_for
    end
  end

  test "unselecting a day drops its time" do
    user = users(:onboarded)
    user.update!(coding_days: 5, coding_times: { "monday" => "17:00", "wednesday" => "16:00" })
    assert_equal({ "monday" => "17:00", "wednesday" => "16:00" }, user.reload.coding_times)
    user.update!(coding_day_names: %w[wednesday])
    assert_equal({ "wednesday" => "16:00" }, user.reload.coding_times)
  end

  test "the database refuses a coding_times that is not an object" do
    assert_raises(ActiveRecord::StatementInvalid) { users(:onboarded).update_column(:coding_times, [ "17:00" ]) }
  end

  # -- the browser's time zone is sent with the pace step and never asked ----------------------------------

  def pace_with_zone(zone)
    visitor_through_prize
    step("schedule", pace_minutes: "60", coding_day_names: User::DAYS, coding_time: "18:00", time_zone: zone)
    OnboardingDraft.new(session).time_zone
  end

  test "a known IANA zone from the browser is saved as the app's zone name" do
    assert_equal "Eastern Time (US & Canada)", pace_with_zone("America/New_York")
  end

  test "UTC from a CI browser maps cleanly" do
    assert_equal "UTC", pace_with_zone("UTC")
  end

  test "a missing or unknown IANA zone falls back to UTC and never to the raw value" do
    assert_equal "UTC", pace_with_zone("")
    assert_equal "UTC", pace_with_zone("Mars/Olympus")
  end

  test "the pace slider names the picked prize and the day each pace gets it" do
    travel_to Time.utc(2026, 12, 8, 12) # the pace stops and finish dates depend on days left in the program; pin the clock
    visitor_through_prize
    walk_quiz_to("schedule")
    get onboarding_step_path("schedule")
    prize = Prize.find(OnboardingDraft.new(session).prize_key)
    assert_select ".slider__stop[data-minutes='60'][data-finish=?]", "You'll get your #{prize.name} by #{Onboarding::Story.date_text(Onboarding::Story.date_at(prize.hours, 60))}"
  end

  def visit_pace_step_for(prize_key)
    step("age", age_group: "teen")
    step("prize", prize_key: prize_key)
    walk_quiz_to("schedule")
    get onboarding_step_path("schedule")
    assert_response :success
  end

  test "the prize picker leaves out a prize no pace up to 5 hours a day can earn by the end of the program, and the pace step sends such a saved prize back" do
    travel_to Time.utc(2026, 12, 8, 12) do # 24 days left: 5 hours a day earns 120 hours
      reachable = ShopItem.create!(key: "big_reachable", name: "Big reachable", description: "Big.", emoji: "x", coins: 1200, tier: "shop", kind: "regular", position: 90)
      huge = ShopItem.create!(key: "huge_thing", name: "Huge thing", description: "Very big.", emoji: "x", coins: 200_000, tier: "shop", kind: "regular", position: 91)
      step("age", age_group: "teen")
      get onboarding_step_path("prize")
      keys = css_select("input[name='user[prize_key]']").map { |input| input["value"] }
      assert_includes keys, reachable.key if Onboarding::DailyTime.pickable?(Prize.find(reachable.key).hours)
      assert_not_includes keys, huge.key
      assert_not Onboarding::DailyTime.pickable?(Prize.find(huge.key).hours)

      step("prize", prize_key: huge.key)
      assert_response :unprocessable_content, "a prize the picker does not offer is refused"
      assert_nil OnboardingDraft.new(session).prize_key

      # A prize saved before (or one the days ran out on) sends the person back to the picker instead of an empty slider.
      user = users(:new_user)
      user.update_columns(prize_key: huge.key, onboarding_step: 3)
      sign_in_as user
      get onboarding_step_path("schedule")
      assert_redirected_to onboarding_step_path("prize")
    end
  end

  test "a reachable prize offers only the paces that finish" do
    travel_to Time.utc(2026, 11, 22, 12) do # the paces that finish depend on the days left in the program
      visit_pace_step_for("mechanical_keyboard")
      assert_select ".slider__stop", 5
      assert_select "form[action='#{onboarding_step_path('prize')}']", 0
      assert_no_match(/too slow|won't finish/i, response.body)
    end
  end
end

class OnboardingsHelperScheduleTest < ActionView::TestCase
  include OnboardingsHelper

  test "paces read in plain words" do
    assert_equal [ "15 minutes", "30 minutes", "45 minutes", "1 hour", "1 hour 30 minutes", "2 hours", "3 hours", "4 hours", "5 hours" ], pace_options.map(&:first)
    assert_equal User::PACES, pace_options.map(&:last)
  end

  def plan(days, time, times = {}) = coding_schedule_text(User.new(coding_day_names: days, coding_time: time, coding_times: times))

  test "one time for every day keeps the usual wording" do
    assert_equal "Every day at 6:30 pm", plan(User::DAYS, "18:30")
    assert_equal "Monday and Friday at 6:30 pm", plan(%w[monday friday], "18:30")
    assert_equal "Monday, Wednesday, and Friday at 9:05 am", plan(%w[monday wednesday friday], "09:05")
    assert_equal "Monday and Friday at 6:30 pm", plan(%w[monday friday], "18:30", { "monday" => "18:30" }), "an override equal to the usual time changes nothing"
  end

  test "different times group the days by time, in week order" do
    assert_equal "Mon at 5:00 pm, Tue and Thu at 6:30 pm, Sun at 6:00 pm",
                 plan(%w[monday tuesday thursday sunday], "18:30", { "monday" => "17:00", "sunday" => "18:00" })
    assert_equal "Mon, Tue and Wed at 6:30 pm, Fri at 8:00 am", plan(%w[monday tuesday wednesday friday], "18:30", { "friday" => "08:00" })
    assert_equal "Mon at 5:00 pm, Tue at 6:00 pm", plan(%w[monday tuesday], nil, { "monday" => "17:00", "tuesday" => "18:00" })
    assert_equal "Mon at 5:00 pm, Tue", plan(%w[monday tuesday], nil, { "monday" => "17:00" })
  end
end
