require "test_helper"
require_relative "../support/notifications_helper"

# The daily reminder's time in Settings (settings/_reminder_time, saved by Settings::NotificationsController with the notification switches):
# the same column and checks as the onboarding schedule step, the queued reminder replaced at once, never sent early or twice in a day.
class ReminderTimeSettingsTest < ActionDispatch::IntegrationTest
  include NotificationsHelper

  FRAME = { "Turbo-Frame" => "settings_notifications" }.freeze
  NEW_YORK = "Eastern Time (US & Canada)".freeze

  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  # Signing in copies the Slack id from Hack Club Auth, so the claims carry it like the real thing.
  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: { "slack_id" => user.slack_id } })
    post "/auth/hack_club"
    follow_redirect!
  end

  def save_time(time, headers: {}, **params) = patch(settings_notifications_path, params: { coding_time: time, **params }, headers: headers)

  def pending_for(user) = Notification.pending.where(user_id: user.id, kind: "daily_reminder")

  def run_dispatcher(adapter, now:)
    with_env("NOTIFICATIONS_ENABLED" => "true") { Notifications::Dispatcher.run(now: now, adapter: adapter) }
  end

  # --- the form ---

  test "the page and the pop-up show the time field with the saved time, the days and the time zone" do
    user = create_user(time_zone: NEW_YORK, coding_time: "19:00")
    sign_in_as user
    get settings_path
    assert_response :success
    assert_select "form[action='#{settings_notifications_path}'] input[type=time][name=coding_time][value='19:00'][required][aria-describedby=coding-time-hint]", 1
    assert_select "label[for=coding_time]", text: "Daily reminder time"
    assert_select "#coding-time-hint", /Every day at this time in your time zone, Eastern Time \(US & Canada\)\./
    assert_select "#coding-time-hint", /between 10:00 pm and 7:00 am, so a time in between gets its reminder at 7:00 am/
    assert_select "input[type=submit][value='Save notification settings']", 1

    get settings_path, headers: { "Turbo-Frame" => "settings" }
    assert_select "turbo-frame#settings_notifications input[type=time][name=coding_time][value='19:00']", 1
    assert_select "turbo-frame#settings_notifications [style], turbo-frame#settings_notifications script", 0
  end

  test "someone who picked days and different times per day before sees them, and a new time is used for every day" do
    user = create_user(coding_days: 5, coding_time: "18:30", coding_times: { "wednesday" => "17:00" }) # Monday and Wednesday
    sign_in_as user
    get settings_path
    assert_select "#coding-time-hint", /Monday and Wednesday at this time/
    assert_select "#coding-time-hint", /Right now: Mon at 6:30 pm, Wed at 5:00 pm/

    save_time("18:30", preferences: { ship_mvp: "0" })
    assert_equal({ "wednesday" => "17:00" }, user.reload.coding_times, "the same time leaves the different times alone")

    save_time("20:00")
    assert_equal "20:00", user.reload.coding_time
    assert_empty user.coding_times
    assert_equal 5, user.coding_days, "the days are not changed here"
  end

  # --- saving ---

  test "a new time on the page is saved, replaces the queued reminder and says when the next one comes" do
    travel_to Time.utc(2026, 11, 11, 12, 0) do # Wednesday
      user = create_user
      sign_in_as user
      old = Notifications::Scheduler.schedule_next(user)
      assert_equal Time.utc(2026, 11, 11, 18, 30), old.scheduled_for

      save_time("21:15")
      assert_redirected_to settings_path(anchor: "notifications")
      assert_equal "Saved. Your next daily reminder is on Wednesday, November 11 at 9:15 pm.", flash[:notice]
      assert_equal "21:15", user.reload.coding_time
      assert old.reload.cancelled?
      fresh = pending_for(user).sole
      assert_equal Time.utc(2026, 11, 11, 21, 15), fresh.scheduled_for
      assert_equal fresh.scheduled_for, fresh.due_at

      follow_redirect!
      assert_select "input[name=coding_time][value='21:15']", 1, "a reload shows the new time"
    end
  end

  test "from inside the pop-up the section is drawn again with Saved and the new time" do
    travel_to Time.utc(2026, 11, 11, 12, 0) do
      user = create_user
      sign_in_as user
      save_time("07:45", headers: FRAME)
      assert_response :success
      assert_select "turbo-frame#settings_notifications #notifications .settings-saved[role=status]", text: /Your next daily reminder is on Thursday, November 12 at 7:45 am/
      assert_select "turbo-frame#settings_notifications input[name=coding_time][value='07:45']", 1
      assert_nil flash[:notice]
      assert_equal Time.utc(2026, 11, 12, 7, 45), pending_for(user).sole.scheduled_for
    end
  end

  test "saving the same time again is idempotent: one queued reminder, the same row" do
    travel_to Time.utc(2026, 11, 11, 12, 0) do
      user = create_user
      sign_in_as user
      save_time("20:00")
      row = pending_for(user).sole
      assert_no_difference -> { Notification.count } do
        save_time("20:00")
        assert_equal "Saved. Your message settings are up to date.", flash[:notice], "nothing changed, so no new date to give"
        save_time("20:00", headers: FRAME)
        assert_response :success
      end
      assert_equal row.id, pending_for(user).sole.id
    end
  end

  test "a time already past today is queued for tomorrow and nothing is sent now" do
    travel_to Time.utc(2026, 11, 11, 20, 0) do
      user = create_user
      sign_in_as user
      save_time("19:00")
      assert_equal Time.utc(2026, 11, 12, 19, 0), pending_for(user).sole.scheduled_for

      adapter = NotificationsHelper::FakeAdapter.new
      run_dispatcher(adapter, now: Time.current)
      assert_empty adapter.calls
    end
  end

  test "a later time on a day whose reminder was already sent waits for tomorrow: never two in a day" do
    user = create_user
    travel_to Time.utc(2026, 11, 11, 18, 31) do
      Notifications::Scheduler.schedule_next(user, now: Time.utc(2026, 11, 11, 12, 0))
      adapter = NotificationsHelper::FakeAdapter.new
      run_dispatcher(adapter, now: Time.current)
      assert_equal 1, adapter.calls.size, "today's reminder went out"
    end

    travel_to Time.utc(2026, 11, 11, 19, 0) do
      sign_in_as user
      save_time("21:00")
      assert_equal Time.utc(2026, 11, 12, 21, 0), pending_for(user).sole.scheduled_for
    end

    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter, now: Time.utc(2026, 11, 11, 21, 1))
    assert_empty adapter.calls
    run_dispatcher(adapter, now: Time.utc(2026, 11, 12, 21, 1))
    assert_equal 1, adapter.calls.size
  end

  test "across the spring-forward change the next reminder is at the new local time" do
    # Saturday 2027-03-13 20:00 EST; New York moves to EDT at 02:00 on Sunday the 14th.
    travel_to Time.utc(2027, 3, 14, 1, 0) do
      user = create_user(time_zone: NEW_YORK)
      sign_in_as user
      save_time("19:30")
      row = pending_for(user).sole
      assert_equal Time.utc(2027, 3, 14, 23, 30), row.scheduled_for, "Sunday 19:30 EDT"
      assert_equal row.scheduled_for, row.due_at
      assert_equal "Saved. Your next daily reminder is on Sunday, March 14 at 7:30 pm.", flash[:notice]
    end
  end

  test "a time in the skipped hour of spring forward fires once, right after the gap" do
    travel_to Time.utc(2027, 3, 13, 17, 0) do # Saturday noon EST
      user = create_user(time_zone: NEW_YORK)
      sign_in_as user
      save_time("02:30")
      assert_equal Time.utc(2027, 3, 14, 7, 0), pending_for(user).sole.scheduled_for, "03:00 EDT, the first instant after the gap"
    end
  end

  test "a time inside quiet hours is queued at that time and sent once, when quiet hours end" do
    user = create_user
    travel_to Time.utc(2026, 11, 11, 12, 0) do
      sign_in_as user
      save_time("23:15")
      assert_equal Time.utc(2026, 11, 11, 23, 15), pending_for(user).sole.scheduled_for
      assert_equal "Saved. Your next daily reminder is on Thursday, November 12 at 7:00 am.", flash[:notice], "the time it really arrives"
    end

    adapter = NotificationsHelper::FakeAdapter.new
    summary = run_dispatcher(adapter, now: Time.utc(2026, 11, 11, 23, 16))
    assert_empty adapter.calls, "nothing inside quiet hours"
    assert_equal 1, summary.deferred
    assert_equal Time.utc(2026, 11, 12, 7, 0), pending_for(user).sole.due_at

    run_dispatcher(adapter, now: Time.utc(2026, 11, 12, 7, 1))
    assert_equal 1, adapter.calls.size
    assert_equal Time.utc(2026, 11, 12, 23, 15), pending_for(user).sole.scheduled_for, "the next day's reminder is still queued"
  end

  test "the Saved line names when the reminder really arrives: the end of quiet hours for a time inside them, in the player's zone" do
    travel_to Time.utc(2026, 11, 11, 17, 0) do # Wednesday noon in New York
      user = create_user(time_zone: NEW_YORK)
      sign_in_as user

      save_time("23:15") # Wednesday 23:15 EST is inside quiet hours: it goes out at 07:00 on Thursday
      assert_equal Time.utc(2026, 11, 12, 4, 15), pending_for(user).sole.scheduled_for, "queued at the chosen time"
      assert_equal "Saved. Your next daily reminder is on Thursday, November 12 at 7:00 am.", flash[:notice]

      save_time("06:30", headers: FRAME) # Thursday 06:30 EST, held until 07:00 the same morning
      assert_select "#notifications .settings-saved", text: /Your next daily reminder is on Thursday, November 12 at 7:00 am\./

      save_time("20:00") # outside quiet hours: the chosen time itself
      assert_equal "Saved. Your next daily reminder is on Wednesday, November 11 at 8:00 pm.", flash[:notice]
    end
  end

  test "with the daily reminder switched off a new time is saved but the Saved line promises no reminder" do
    travel_to Time.utc(2026, 11, 11, 12, 0) do
      user = create_user
      Notifications::Scheduler.schedule_next(user)
      sign_in_as user
      save_time("23:15", preferences: { daily_reminder: "0" })
      assert_equal "Saved. Your message settings are up to date.", flash[:notice]
      assert_equal "23:15", user.reload.coding_time
      assert_empty pending_for(user)

      save_time("06:30", headers: FRAME)
      assert_select "#notifications .settings-saved", text: "Saved. Your message settings are up to date."
      assert_empty pending_for(user)
    end
  end

  test "near midnight in a far zone the next reminder is the next local day's" do
    travel_to Time.utc(2026, 11, 11, 14, 50) do # 23:50 on Wednesday in Tokyo
      user = create_user(time_zone: "Tokyo", coding_time: "09:00")
      sign_in_as user
      save_time("23:55")
      assert_equal Time.utc(2026, 11, 11, 14, 55), pending_for(user).sole.scheduled_for, "23:55 Tokyo, later today"
      save_time("00:05")
      assert_equal Time.utc(2026, 11, 11, 15, 5), pending_for(user).sole.scheduled_for, "00:05 Tokyo on Thursday"
      assert_equal 1, pending_for(user).count
    end
  end

  # --- refused ---

  test "a time that is not HH:MM is refused with the onboarding's words, keeps what was typed and saves nothing" do
    travel_to Time.utc(2026, 11, 11, 12, 0) do
      user = create_user
      sign_in_as user
      queued = Notifications::Scheduler.schedule_next(user)
      [ "25:00", "7pm", "9:00", "18:30:00" ].each do |bad|
        save_time(bad, preferences: { ship_approved: "0" })
        assert_response :unprocessable_content, bad
        assert_select "#notifications-errors [role=alert]", /Use a time like 5:30 pm/
        assert_select ".notification-settings__time.field--invalid input[name=coding_time][aria-invalid=true][value=?]", bad
        assert_select "p#coding-time-error.field__error", "Use a time like 5:30 pm"
        assert_select "input[name='preferences[ship_approved]'][checked]", 0, "the posted switch is shown as posted"
        assert_select "#profile-errors", 0, "the profile form shows no error"
      end
      assert_equal "18:30", user.reload.coding_time
      assert Notifications::Preferences.enabled?(user, "ship_approved"), "nothing is saved"
      assert_equal [ queued.id ], pending_for(user).pluck(:id)
    end
  end

  test "an empty time asks for one, in the pop-up too, and odd shapes never break" do
    user = create_user
    sign_in_as user
    save_time("", headers: FRAME)
    assert_response :unprocessable_content
    assert_select "turbo-frame#settings_notifications #notifications-errors [role=alert]", /Choose a time to code/
    assert_select "turbo-frame#settings_notifications .settings-saved", 0
    patch settings_notifications_path, params: { coding_time: [ "20:00" ] }
    assert_response :unprocessable_content
    patch settings_notifications_path, params: { coding_time: { hour: "20" } }
    assert_response :unprocessable_content
    assert_equal "18:30", user.reload.coding_time
  end

  test "a form without the field leaves the time alone" do
    user = create_user
    sign_in_as user
    patch settings_notifications_path, params: { preferences: { ship_mvp: "0" } }
    assert_redirected_to settings_path(anchor: "notifications")
    assert_equal "18:30", user.reload.coding_time
  end

  # --- whose and who ---

  test "only the signed-in person's time and reminder change, whatever the request says" do
    travel_to Time.utc(2026, 11, 11, 12, 0) do
      user = create_user
      other = create_user
      Notifications::Scheduler.schedule_next(other)
      theirs = pending_for(other).sole
      sign_in_as user
      save_time("20:00", user_id: other.id, user: { id: other.id, coding_time: "06:00" })
      assert_equal "20:00", user.reload.coding_time
      assert_equal "18:30", other.reload.coding_time
      assert_equal [ theirs.id ], pending_for(other).pluck(:id)
      assert theirs.reload.pending?
    end
  end

  test "signed-out visitors and unfinished accounts are sent away and nothing changes" do
    user = create_user
    patch settings_notifications_path, params: { coding_time: "20:00" }
    assert_redirected_to root_path
    patch settings_notifications_path, params: { coding_time: "20:00" }, headers: FRAME
    assert_redirected_to root_path
    assert_equal "18:30", user.reload.coding_time

    unfinished = create_user(onboarded_at: nil, onboarding_step: 0)
    sign_in_as unfinished
    patch settings_notifications_path, params: { coding_time: "20:00" }
    assert_redirected_to onboarding_path
    assert_equal "18:30", unfinished.reload.coding_time
  end

  test "the time never reaches the log" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    assert_equal "[FILTERED]", filter.filter("coding_time" => "21:45")["coding_time"]
  end

  # --- the onboarding schedule edit keeps the time chosen in Settings ---

  test "changing the plan through the schedule step later sends the saved time, not the first-run answer" do
    # A "When do you usually code?" answer (morning: 07:00) still in the session from the first run outlives the sign-in.
    patch onboarding_step_path("age"), params: { user: { age_group: "teen" } }
    patch onboarding_step_path("prize"), params: { user: { prize_key: "tshirt" } }
    walk_quiz_to("coding_when")
    patch onboarding_step_path("coding_when"), params: { answer: { value: "morning" } }
    assert_equal "morning", session[Onboarding::Answers::SESSION_KEY]["coding_when"]
    user = create_user
    sign_in_as user
    assert_equal "morning", session[Onboarding::Answers::SESSION_KEY]["coding_when"], "kept across the sign-in"
    save_time("06:15")
    get onboarding_step_path("schedule", edit: 1)
    assert_response :success
    assert_select "input[type=hidden][name='user[coding_time]'][value='06:15']", 1
  end
end
