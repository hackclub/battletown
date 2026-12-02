require "test_helper"
require "rake"
require_relative "../../support/notifications_helper"
require_relative "../../support/ships_test_support"

# The survey DM: the scan that queues it for people who are due and NOT on the platform (flag nps), then the real dispatcher with a fake
# adapter (never a real Slack call).
class Notifications::NpsPromptsTest < ActiveSupport::TestCase
  include NotificationsHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 11, 12, 15) # mid-afternoon in UTC, outside quiet hours
  TODAY = Date.new(2026, 11, 12)
  FIRST_WINDOW = Date.new(2026, 11, 2) # onboarded on the 1st at 00:00 UTC (create_user): the first ask became due on the 2nd
  APP = "https://battletown.example"

  setup do
    @user = create_user # coding every day at 18:30 UTC, onboarded 2026-11-01
    code(@user, TODAY - 1, 20.minutes.to_i)
  end

  def scan(now: NOW) = Notifications::NpsPrompts.scan(now: now)

  def rows = Notification.where(kind: "nps_prompt")

  def state(user = @user) = NpsState.find_by(user_id: user.id)

  def dispatch(adapter, now: nil)
    now ||= rows.order(:id).last.due_at + 1.minute
    with_env("NOTIFICATIONS_ENABLED" => "true", "APP_URL" => APP) { Notifications::Dispatcher.run(now: now, adapter: adapter) }
  end

  # --- the flag ---

  test "with the flag off the scan reads nothing, queues nothing and reports zero" do
    assert_equal Notifications::NpsPrompts::Result.zero, scan
    assert_equal 0, rows.count
  end

  test "with the flag on an active person who has not been on the site gets exactly one pending row for their first window" do
    with_feature(:nps) do
      result = scan
      assert_equal [ 1, 1 ], [ result.scanned, result.queued ]
      row = rows.sole
      assert_equal [ @user.id, "pending", "slack_dm", 20261102 ], [ row.user_id, row.status, row.channel, row.subject_id ]
      assert_equal "nps_prompt:#{@user.id}:2026-11-02", row.idempotency_key
    end
  end

  test "it is queued for the person's next reminder slot, not for now" do
    with_feature(:nps) do
      scan
      assert_equal [ NOW, Time.utc(2026, 11, 12, 18, 30) ], [ rows.sole.scheduled_for, rows.sole.due_at ]
    end
  end

  test "scanning again, or from two places, never queues a second one" do
    with_feature(:nps) do
      scan
      assert_equal 0, scan.queued
      assert_equal 0, scan(now: NOW + 3.hours).queued
      assert_equal 1, rows.count
    end
  end

  # --- on the platform (the owner's rule) ---

  test "someone on the platform in the last 24 hours gets no DM: Orpheus asks in the app instead" do
    NpsState.create!(user: @user, last_seen_at: NOW - 23.hours - 59.minutes)
    with_feature(:nps) do
      result = scan
      assert_equal [ 0, 1 ], [ result.queued, result.skipped_on_platform ]
      assert_equal 0, rows.count
    end
    assert_tracked(:nps_dm_skipped, reason: "on_platform")
  end

  test "someone who was last on the platform more than 24 hours ago gets the DM" do
    NpsState.create!(user: @user, last_seen_at: NOW - 24.hours - 1.minute)
    with_feature(:nps) { assert_equal 1, scan.queued }
  end

  test "with Orpheus (nps_prompt) off the DM rule is unchanged: people who just visited are still skipped" do
    NpsState.create!(user: @user, last_seen_at: NOW - 1.hour)
    with_feature(:nps) do
      without_feature(:nps_prompt) { assert_equal 0, scan.queued }
    end
  end

  # --- who is due ---

  test "someone who answered recently is not queued, and is when three days are up" do
    NpsState.create!(user: @user, last_answered_at: NOW - 3.days + 1.hour)
    with_feature(:nps) do
      assert_equal 0, scan.queued
      assert_equal 1, scan(now: NOW + 2.hours).queued
    end
  end

  test "someone who dismissed Orpheus is left alone until the interval is over" do
    NpsState.create!(user: @user, last_dismissed_at: NOW - 2.days, dismissals_in_a_row: 1)
    with_feature(:nps) { assert_equal 0, scan.queued }
  end

  test "someone who has not finished onboarding, or whose Slack id is gone, is never queued" do
    fresh = create_user(onboarded_at: nil)
    code(fresh, TODAY - 1, 3600)
    no_slack = create_user(slack_id: nil)
    code(no_slack, TODAY - 1, 3600)
    with_feature(:nps) do
      scan
      assert_equal [ @user.id ], rows.pluck(:user_id)
    end
  end

  test "someone who is not active, even with a Slack id, is counted as skipped for it" do
    idle = create_user
    code(idle, TODAY - 1, 5.minutes.to_i) # some coding, but under the 15 minutes that make someone active
    with_feature(:nps) do
      result = scan
      assert_equal 1, result.skipped_not_active
      assert_equal [ @user.id ], rows.pluck(:user_id)
    end
  end

  test "staff, simulated players and testers are never queued" do
    ghost = create_user(hca_uid: "sim!scan")
    code(ghost, TODAY - 1, 3600)
    with_feature(:nps) do
      scan
      assert_equal [ @user.id ], rows.pluck(:user_id)
    end
  end

  test "someone who switched the survey off is not queued and is counted for it" do
    NotificationPreference.create!(user: @user, kind: "nps_prompt", enabled: false)
    with_feature(:nps) do
      result = scan
      assert_equal [ 0, 1 ], [ result.queued, result.skipped_opted_out ]
      assert_equal 0, rows.count
    end
  end

  # --- ignored DMs ---

  test "a DM that is ignored lapses after three days: the next one goes out in a new window, and three ignored DMs stop them" do
    adapter = FakeAdapter.new
    sent_at = []
    with_feature(:nps) do
      3.times do |round|
        at = round.zero? ? NOW : sent_at.last + 3.days + 1.minute # an ignored DM lapses a whole interval after it went out
        code(@user, at.to_date - 1, 20.minutes.to_i) # still an active player, just not around when it is sent
        assert_equal 1, scan(now: at).queued, "round #{round}"
        dispatch(adapter, now: rows.order(:id).last.due_at + 1.minute)
        sent_at << state.last_dm_sent_at
        assert_equal round + 1, state.dms_unanswered_in_a_row
      end
      assert_equal 3, adapter.calls.size
      assert_equal 3, rows.pluck(:subject_id).uniq.size, "each ignored DM opened its own window"
      later = sent_at.last + 3.days + 2.hours
      code(@user, later.to_date - 1, 20.minutes.to_i)
      assert_equal 0, scan(now: later).queued, "three ignored DMs in a row: no more DMs"
      assert_equal 1, scan(now: later).skipped_cap
    end
  end

  test "an ignored DM is not repeated before three days are up" do
    with_feature(:nps) do
      scan
      dispatch(FakeAdapter.new)
      assert_equal 0, scan(now: state.last_dm_sent_at + 2.days + 23.hours).queued
    end
  end

  test "answering or dismissing resets the DM count, so DMs can go out again" do
    NpsState.create!(user: @user, dms_unanswered_in_a_row: 3)
    with_feature(:nps) do
      assert_equal 1, scan.skipped_cap
      NpsState.where(user_id: @user.id).update_all(dms_unanswered_in_a_row: 0)
      assert_equal 1, scan.queued
    end
  end

  # --- robustness ---

  test "an error on one person does not stop the others" do
    other = create_user
    code(other, TODAY - 1, 1200)
    with_feature(:nps) do
      calls = 0
      original = Nps::Cadence.method(:verdict)
      Nps::Cadence.define_singleton_method(:verdict) do |user, **options|
        calls += 1
        raise "boom" if calls == 1

        original.call(user, **options)
      end
      begin
        result = scan
        assert_equal [ 2, 1 ], [ result.scanned, result.queued ]
      ensure
        Nps::Cadence.define_singleton_method(:verdict, original)
      end
    end
  end

  test "the scan reads each batch's states in one query, not one per person" do
    4.times { code(create_user, TODAY - 1, 1200) }
    with_feature(:nps) do
      state_reads = []
      subscriber = ->(*, payload) { state_reads << payload[:sql] if payload[:sql].match?(/FROM "nps_states"/) }
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { scan }
      assert_equal 1, state_reads.size
    end
  end

  test "the rake task queues, reports and does nothing while the flag is off" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("notifications:nps_prompts")
    run = lambda do
      Rake::Task["notifications:nps_prompts"].reenable
      capture_io { Rake::Task["notifications:nps_prompts"].invoke }.first
    end
    assert_match(/queued=0/, run.call)
    assert_equal 0, rows.count
    with_feature(:nps) do
      travel_to(NOW) { assert_match(/queued=1/, run.call) }
      assert_equal 1, rows.count
    end
  end

  # --- when it goes out (Nps::Dm.due_at) ---

  test "a person without a schedule gets it at 17:00 in their own time zone, the next one after now" do
    la = create_user(time_zone: "Pacific Time (US & Canada)").tap { |user| user.update_columns(coding_days: 0) }
    assert_equal Time.utc(2026, 11, 13, 1), Nps::Dm.due_at(la, now: NOW) # 17:00 PST on the 12th
    assert_equal Time.utc(2026, 11, 14, 1), Nps::Dm.due_at(la, now: Time.utc(2026, 11, 13, 2)) # 18:00 on the 12th has passed: the 13th
    assert_equal Time.utc(2026, 11, 12, 17), Nps::Dm.due_at(create_user.tap { |user| user.update_columns(coding_days: 0, time_zone: "") }, now: Time.utc(2026, 11, 12, 9)), "blank zone is UTC"
  end

  test "the wait is never more than 30 hours" do
    weekly = create_user(coding_days: 1 << ((NOW + 2.days).wday + 6) % 7) # one day a week, two days from now: farther than 30 hours
    assert_equal NOW + 30.hours, Nps::Dm.due_at(weekly, now: NOW)
  end

  # --- delivery ---

  def queued_row
    with_feature(:nps) { scan }
    rows.sole
  end

  test "the dispatcher sends one DM with a working survey link and nothing personal, and records the DM" do
    row = queued_row
    adapter = FakeAdapter.new
    with_feature(:nps) { dispatch(adapter) }
    assert_equal "sent", row.reload.status
    call = adapter.calls.sole
    assert_equal @user.slack_id, call[:slack_id]
    assert_includes call[:text], "recommend Battletown"
    assert_includes call[:text], "what we're doing well"
    link = call[:text][%r{#{Regexp.escape(APP)}/feedback/(\S+)}, 1]
    claims = Nps::Token.parse(link)
    assert_equal [ @user.id, FIRST_WINDOW ], [ claims.user_id, claims.window_date ]
    assert_no_match(/hackclub|HackClub|hack club/, call[:text])
    assert_no_match(/#{Regexp.escape(@user.display_name.to_s)}|#{Regexp.escape(@user.email.to_s)}/, call[:text]) if @user.display_name.present? && @user.email.present?
    assert_equal [ row.sent_at, 1 ], [ state.last_dm_sent_at, state.dms_unanswered_in_a_row ]
    assert_tracked(:nps_prompt_shown, channel: "slack_dm", nth: "1")
  end

  test "a person who arrived after it was queued has it cancelled as on_platform, and no second DM follows for that prompt" do
    row = queued_row
    NpsState.create!(user: @user, last_seen_at: row.due_at - 1.hour)
    adapter = FakeAdapter.new
    with_feature(:nps) { dispatch(adapter) }
    assert_empty adapter.calls
    assert_equal [ "cancelled", "on_platform" ], [ row.reload.status, row.last_error_code ]
    assert_equal 0, state.dms_unanswered_in_a_row
    later = row.due_at + 2.days
    with_feature(:nps) { assert_equal 0, scan(now: later).queued, "the key stays used for that prompt" }
    assert_equal 1, rows.count
  end

  test "the kill switch keeps it unsent" do
    row = queued_row
    adapter = FakeAdapter.new
    with_feature(:nps) { with_env("NOTIFICATIONS_ENABLED" => nil) { Notifications::Dispatcher.run(now: row.due_at + 1.minute, adapter: adapter) } }
    assert_empty adapter.calls
    assert_equal "pending", row.reload.status
  end

  test "quiet hours move it to the end of the person's night, in their own time zone" do
    la = create_user(time_zone: "Pacific Time (US & Canada)")
    code(la, TODAY - 2, 1200)
    now = Time.utc(2026, 11, 12, 9) # 01:00 in Los Angeles: quiet
    with_feature(:nps) { scan(now: now) }
    row = rows.find_by!(user_id: la.id)
    row.update_columns(due_at: now) # as if its slot had come
    adapter = FakeAdapter.new
    with_feature(:nps) { dispatch(adapter, now: now + 1.minute) }
    assert_empty adapter.calls.select { |call| call[:slack_id] == la.slack_id }
    row.reload
    assert_equal "pending", row.status
    assert_operator row.due_at, :>, now + 1.minute
    assert_equal 7, row.due_at.in_time_zone("Pacific Time (US & Canada)").hour
  end

  test "an opt-out after queueing cancels it" do
    row = queued_row
    NotificationPreference.create!(user: @user, kind: "nps_prompt", enabled: false)
    adapter = FakeAdapter.new
    with_feature(:nps) { dispatch(adapter) }
    assert_empty adapter.calls
    assert_equal [ "cancelled", "opted_out" ], [ row.reload.status, row.last_error_code ]
  end

  test "losing the Slack id after queueing sends nothing" do
    row = queued_row
    @user.update_columns(slack_id: nil)
    adapter = FakeAdapter.new
    with_feature(:nps) { dispatch(adapter) }
    assert_empty adapter.calls
    assert_equal "cancelled", row.reload.status
  end

  test "switching the flag off after queueing sends nothing and cancels the row" do
    row = queued_row
    adapter = FakeAdapter.new
    without_feature(:nps) { dispatch(adapter) }
    assert_empty adapter.calls
    assert_equal [ "cancelled", "subject_gone" ], [ row.reload.status, row.last_error_code ]
  end

  test "answering or dismissing before it is sent cancels it" do
    row = queued_row
    NpsResponse.create!(user: @user, score: 6, answered_at: NOW + 1.hour, prompt_window_date: FIRST_WINDOW)
    adapter = FakeAdapter.new
    with_feature(:nps) { dispatch(adapter) }
    assert_empty adapter.calls
    assert_equal "cancelled", row.reload.status

    other = create_user
    code(other, TODAY - 1, 1200)
    with_feature(:nps) { scan(now: NOW + 5.minutes) }
    second = rows.find_by!(user_id: other.id)
    NpsState.create!(user: other, last_dismissed_at: NOW + 1.hour)
    with_feature(:nps) { dispatch(adapter, now: second.due_at + 1.minute) }
    assert_equal "cancelled", second.reload.status
    assert_empty adapter.calls
  end

  test "a DM the adapter did not really deliver is not counted as sent" do
    queued_row
    adapter = FakeAdapter.new(delivers: false)
    with_feature(:nps) { dispatch(adapter) }
    assert_equal "skipped", rows.sole.status
    assert_nil state
  end

  test "a retry sends a fresh link, and the log never carries the token, the link or the address" do
    queued_row
    adapter = FakeAdapter.new
    logs = capture_logs { with_feature(:nps) { dispatch(adapter) } }
    token = adapter.calls.sole[:text][%r{/feedback/(\S+)}, 1]
    assert_not_includes logs, token
    assert_not_includes logs, "/feedback/"
    assert_not_includes logs, @user.slack_id
  end

  test "the template is short, friendly and has a link" do
    template = Notifications::Config.current.template("nps_prompt")
    assert_operator template.length, :<=, 400
    assert_includes template, "{link}"
    assert_equal "Quick survey", Notifications::Config.current.label("nps_prompt")["title"]
    assert_match(/haven't been on the site/, Notifications::Config.current.label("nps_prompt")["hint"])
  end
end
