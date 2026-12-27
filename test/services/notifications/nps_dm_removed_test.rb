require "test_helper"
require_relative "../../support/notifications_helper"

# The NPS survey is in-app only (Orpheus). The Slack survey DM that existed on main is gone: nothing queues it, a row of that kind that was
# already queued is cancelled and never sent, old rows stay in the table, and the old public survey link is a 404.
class Notifications::NpsDmRemovedTest < ActiveSupport::TestCase
  include NotificationsHelper

  NOW = Time.utc(2026, 11, 12, 12)

  setup do
    @user = create_user
    Flipper.enable(:nps)
    Flipper.enable(:nps_prompt)
  end

  def run_dispatcher(adapter, now: NOW)
    with_env("NOTIFICATIONS_ENABLED" => "true") { Notifications::Dispatcher.run(now: now, limit: 100, adapter: adapter, config: Notifications::Config.current) }
  end

  test "nothing can queue the survey DM: the outbox refuses the retired kind, the scan and the message text are gone" do
    assert_nil Notifications::Outbox.enqueue(user: @user, kind: "nps_prompt", subject_id: 20261112, key: "nps_prompt:#{@user.id}:2026-11-12", now: NOW)
    assert_equal 0, Notification.where(kind: "nps_prompt").count
    assert_not defined?(Notifications::NpsPrompts)
    assert_not defined?(Nps::Dm)
    assert_not defined?(Nps::Presence)
    assert_not Notifications::Config.current.templates.key?("nps_prompt")
    assert_not Notifications::Links.respond_to?(:feedback)
  end

  test "the scan is not in the job schedule or the rake tasks" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("notifications:prune")
    assert_not Rake::Task.task_defined?("notifications:nps_prompts")
    assert_not_includes YAML.load_file(Rails.root.join("config/job_schedule.yml"), aliases: true).dig("shared", "jobs").to_h.keys, "notifications:nps_prompts" if
      YAML.load_file(Rails.root.join("config/job_schedule.yml"), aliases: true).key?("shared")
    assert_no_match(/nps_prompts/, File.read(Rails.root.join("config/job_schedule.yml")))
  end

  test "a survey DM that was already queued before this shipped is cancelled as retired and never reaches Slack" do
    row = Notification.create!(user: @user, kind: "nps_prompt", channel: "slack_dm", status: "pending", subject_id: 20261112, scheduled_for: NOW - 1.hour,
                               due_at: NOW - 1.hour, idempotency_key: "nps_prompt:#{@user.id}:2026-11-12")
    adapter = NotificationsHelper::FakeAdapter.new
    summary = run_dispatcher(adapter)

    assert_empty adapter.calls, "nothing was sent"
    assert_equal [ 1, 0 ], [ summary.cancelled, summary.sent ]
    assert_equal [ "cancelled", "retired" ], row.reload.then { |r| [ r.status, r.last_error_code ] }
  end

  test "old survey DM rows are kept as history and stay valid" do
    row = Notification.create!(user: @user, kind: "nps_prompt", channel: "slack_dm", status: "sent", sent_at: NOW - 5.days, subject_id: 20261107,
                               scheduled_for: NOW - 5.days, due_at: NOW - 5.days, idempotency_key: "nps_prompt:#{@user.id}:2026-11-07")
    assert row.valid?
    assert_includes Notification::KINDS, "nps_prompt"
    assert_equal [ "nps_prompt" ], Notification::RETIRED_KINDS
    assert_not_includes Notification::ACTIVE_KINDS, "nps_prompt"
    assert_equal 1, Notification.where(kind: "nps_prompt").count
  end

  test "the Settings page has no survey switch and the preference cannot be stored" do
    assert_not_includes Notifications::Preferences.kinds, "nps_prompt"
    assert_not Notifications::Preferences.enabled?(@user, "nps_prompt")
    assert_not Notifications::Preferences.visible_kinds.include?("nps_prompt")
  end
end
