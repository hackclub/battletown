require "test_helper"
require_relative "../../support/airtable_stub_helper"

# The counts on /admin/nps: who is due and where they are, the week's numbers, and the Airtable outbox. Counts only, never a person.
class Nps::AdminSummaryTest < ActiveSupport::TestCase
  include AirtableStubHelper

  NOW = Time.utc(2026, 12, 2, 15)

  setup do
    # The fixture players would be counted as people who can be asked: only the ones made here count.
    User.update_all(onboarded_at: nil)
  end

  def player(onboarded: NOW - 10.days, uid: "ident!p4#{SecureRandom.hex(4)}", **attrs)
    User.create!(hca_uid: uid, onboarded_at: onboarded, time_zone: "UTC", **attrs)
  end

  def state(user, **attrs) = NpsState.create!(user: user, **attrs)

  def cadence(**) = Nps::AdminSummary.cadence(now: NOW, **)

  # --- right now ---

  test "people are counted as due on the platform, due away, or not due, and staff, simulated players and the unonboarded are left out" do
    player # away: never seen, the first ask is long due
    state(player, last_seen_at: NOW - 1.hour) # on the platform, due
    state(player, last_answered_at: NOW - 1.day) # answered yesterday: not due
    player(onboarded: NOW - 2.hours) # too new: not due
    player(uid: "sim!one")
    player(onboarded: nil)

    result = cadence
    assert_equal [ 4, 1, 1, 2 ], [ result.participants, result.due_on_platform, result.due_off_platform, result.participants - result.due_now ]
  end

  test "the DM stop, the long wait and DMs not answered yet" do
    state(player, dms_unanswered_in_a_row: Nps::Config.current.max_dms_without_answer, last_dm_sent_at: NOW - 1.day, last_answered_at: NOW - 6.days)
    state(player, dms_unanswered_in_a_row: 1, last_dm_sent_at: NOW - 1.day, last_answered_at: NOW - 1.day)
    state(player, dismissals_in_a_row: Nps::Config.current.dismiss_backoff_after, last_dismissed_at: NOW - 1.day)

    result = cadence
    assert_equal [ 1, 1, 2 ], [ result.at_dm_cap, result.on_backoff, result.dm_unanswered ]
  end

  test "an empty app gives zeros and no rate, not an error" do
    result = cadence
    assert_equal [ 0, 0, 0, 0, 0 ], [ result.participants, result.due_now, result.answered, result.prompted, result.dismissed ]
    assert_nil result.answer_percent
  end

  # --- the last week ---

  test "the week counts Orpheus shown, DMs, answers by channel and dismissals, and ignores older and excluded ones" do
    user = player
    other = player
    staff = player(uid: "sim!staff")
    event = ->(name, props, at, who = user) { AnalyticsEvent.create!(name: name, props: props, occurred_at: at, user: who) }
    event.call("nps_prompt_shown", { "channel" => "orpheus", "nth" => "1" }, NOW - 1.day)
    event.call("nps_prompt_shown", { "channel" => "orpheus", "nth" => "1" }, NOW - 8.days, other)
    event.call("nps_prompt_shown", { "channel" => "slack_dm", "nth" => "1" }, NOW - 1.day, other)
    event.call("nps_prompt_dismissed", { "via" => "shoo", "streak" => "1" }, NOW - 2.days)
    event.call("nps_dm_skipped", { "reason" => "dm_cap" }, NOW - 2.days)
    event.call("nps_dm_skipped", { "reason" => "on_platform" }, NOW - 2.days, other)
    { "sent" => NOW - 1.day, "cancelled" => nil }.each_with_index do |(status, sent_at), index|
      Notification.create!(user: [ user, other ][index], kind: "nps_prompt", status: status, scheduled_for: NOW - 2.days, due_at: NOW - 2.days, sent_at: sent_at,
                           subject_id: 20261201, idempotency_key: "nps_prompt:#{index}:p4", last_error_code: (status == "cancelled" ? "on_platform" : nil), created_at: NOW - 2.days, updated_at: NOW - 1.day)
    end
    { [ user, "orpheus", 1.day ] => 9, [ other, "slack_dm", 2.days ] => 7, [ user, "strip", 9.days ] => 3, [ staff, "orpheus", 1.day ] => 10 }.each_with_index do |((who, source, ago), score), index|
      NpsResponse.create!(user: who, score: score, source: source, answered_at: NOW - ago, prompt_window_date: Date.new(2026, 11, 1) + index)
    end

    result = cadence
    assert_equal({ "slack_dm" => 1, "orpheus" => 1, "strip" => 0 }, result.answered_by_source)
    assert_equal [ 1, 1, 2, 1, 1, 1 ], [ result.orpheus_shown, result.dms_sent, result.answered, result.dismissed, result.dms_cancelled_on_platform, result.dms_skipped_cap ]
    assert_equal 2, result.dms_queued
    assert_equal 2, result.prompted
    assert_equal 100, result.answer_percent
  end

  test "the flags and the settings in force are reported" do
    result = cadence
    assert_equal({ nps: false, nps_prompt: false, nps_airtable: false }, result.flags)
    assert_equal [ 3, 7, 24 ], [ result.interval_days, result.backoff_interval_days, result.presence_hours ]
    with_feature(:nps) { assert cadence.flags.fetch(:nps) }
  end

  # --- the Airtable outbox ---

  test "the sync panel counts the outbox, the oldest waiting answer, the last success and rows to look at, with no network" do
    waiting = queued_answer
    waiting.update_columns(created_at: NOW - 3.hours)
    queued_answer.update_columns(status: "sent", sent_at: NOW - 30.minutes)
    queued_answer.update_columns(status: "sent", sent_at: NOW - 2.hours)
    refused = queued_answer(status: "failed", attempts: 1, last_error_code: "invalid_value")
    unsure = queued_answer(status: "needs_review", attempts: 2, last_error_code: "ambiguous_no_lookup")

    result = with_push_flags { Nps::AdminSummary.airtable(now: NOW, config: @config) }
    assert_equal({ pending: 1, sent: 2, failed: 1, needs_review: 1 }, result.counts)
    assert_equal [ true, true, true, [] ], [ result.flag_on, result.token, result.configured, result.gaps ]
    assert_in_delta 3.hours.to_f, result.oldest_pending_age, 1
    assert_equal NOW - 30.minutes, result.last_sent_at
    assert_equal [ refused.id ], result.failed_rows.map(&:id)
    assert_equal [ unsure.id ], result.review_rows.map(&:id)
    assert_equal "ambiguous_no_lookup", result.last_error_code, "the newest row's code"
    assert_empty @fake.requests, "building the panel never talks to Airtable"
  end

  test "a missing token is reported, with the push switched on" do
    ENV.delete("AIRTABLE_NPS_TOKEN")
    result = with_push_flags { Nps::AdminSummary.airtable(now: NOW, config: @config) }
    assert_equal [ false, :no_token ], [ result.token, result.halt_reason ]
    assert_predicate result, :attention?
  end

  test "the dashboard dot: failed or doubtful rows, or a halt, and nothing else" do
    assert_not Nps::AdminSummary.airtable_attention?
    queued_answer
    assert_not Nps::AdminSummary.airtable_attention?, "waiting rows are normal"
    with_push_flags { ENV.delete("AIRTABLE_NPS_TOKEN"); assert Nps::AdminSummary.airtable_attention?, "no token while the push is on" }
    queued_answer(status: "failed", last_error_code: "invalid_value")
    assert Nps::AdminSummary.airtable_attention?
  end

  test "the summary holds no personal data" do
    queued_answer(status: "failed", last_error_code: "invalid_value")
    dump = [ cadence, with_push_flags { Nps::AdminSummary.airtable(now: NOW, config: @config) } ].map(&:to_h).to_json
    assert_no_match(/@example\.com|Player Example|boss fights|shop items|#{FakeAirtable::TOKEN}/, dump)
  end
end
