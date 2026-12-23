require "test_helper"
require_relative "../../support/airtable_stub_helper"

# The counts on /admin/nps: who is due, the week's numbers, and the Airtable outbox. Counts only, never a person.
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

  test "people are counted as due or not due, and staff, simulated players and the unonboarded are left out" do
    player # never closed: the first ask is long due
    state(player, last_answered_at: NOW - 1.day) # answered yesterday: not due
    player(onboarded: NOW - 2.hours) # too new: not due
    player(uid: "sim!one")
    player(onboarded: nil)

    result = cadence
    assert_equal [ 3, 1, 2 ], [ result.participants, result.due_now, result.participants - result.due_now ]
  end

  test "the long wait is counted" do
    state(player, dismissals_in_a_row: Nps::Config.current.dismiss_backoff_after, last_dismissed_at: NOW - 1.day)
    state(player, dismissals_in_a_row: 1, last_dismissed_at: NOW - 1.day)

    assert_equal 1, cadence.on_backoff
  end

  test "an empty app gives zeros and no rate, not an error" do
    result = cadence
    assert_equal [ 0, 0, 0, 0, 0 ], [ result.participants, result.due_now, result.answered, result.orpheus_shown, result.dismissed ]
    assert_nil result.answer_percent
  end

  # --- the last week ---

  test "the week counts Orpheus shown, answers by channel and dismissals, and ignores older and excluded ones" do
    user = player
    other = player
    staff = player(uid: "sim!staff")
    event = ->(name, props, at, who = user) { AnalyticsEvent.create!(name: name, props: props, occurred_at: at, user: who) }
    event.call("nps_prompt_shown", { "channel" => "orpheus", "nth" => "1" }, NOW - 1.day)
    event.call("nps_prompt_shown", { "channel" => "orpheus", "nth" => "1" }, NOW - 8.days, other)
    event.call("nps_prompt_dismissed", { "via" => "shoo", "streak" => "1" }, NOW - 2.days)
    { [ user, "orpheus", 1.day ] => 9, [ other, "slack_dm", 2.days ] => 7, [ user, "strip", 9.days ] => 3, [ staff, "orpheus", 1.day ] => 10 }.each_with_index do |((who, source, ago), score), index|
      NpsResponse.create!(user: who, score: score, source: source, answered_at: NOW - ago, prompt_window_date: Date.new(2026, 11, 1) + index)
    end

    result = cadence
    assert_equal({ "slack_dm" => 1, "orpheus" => 1, "strip" => 0, "link" => 0 }, result.answered_by_source)
    assert_equal [ 1, 2, 1 ], [ result.orpheus_shown, result.answered, result.dismissed ]
    assert_equal 100, result.answer_percent, "only answers to Orpheus count against prompts shown"
  end

  test "the week counts only entries with a score: feedback alone is not an answer, and a score on the page counts as the link channel" do
    user = player
    other = player
    AnalyticsEvent.create!(name: "nps_prompt_shown", props: { "channel" => "orpheus", "nth" => "1" }, occurred_at: NOW - 1.day, user: user)
    NpsResponse.create!(user: user, score: nil, improve: "More bosses.", source: "link", answered_at: NOW - 1.day, prompt_window_date: Date.new(2026, 11, 1))
    NpsResponse.create!(user: other, score: 8, source: "link", answered_at: NOW - 1.day, prompt_window_date: Date.new(2026, 11, 2))

    result = cadence
    assert_equal({ "slack_dm" => 0, "orpheus" => 0, "strip" => 0, "link" => 1 }, result.answered_by_source)
    assert_equal [ 1, 0 ], [ result.answered, result.answer_percent ]
  end

  test "the flags and the settings in force are reported" do
    result = cadence
    assert_equal({ nps: false, nps_prompt: false, nps_airtable: false }, result.flags)
    assert_equal [ 3, 7 ], [ result.interval_days, result.backoff_interval_days ]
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
    ENV.delete("AIRTABLE_TOKEN")
    result = with_push_flags { Nps::AdminSummary.airtable(now: NOW, config: @config) }
    assert_equal [ false, :no_token ], [ result.token, result.halt_reason ]
    assert_predicate result, :attention?
  end

  test "the dashboard dot: failed or doubtful rows, or a halt, and nothing else" do
    assert_not Nps::AdminSummary.airtable_attention?
    queued_answer
    assert_not Nps::AdminSummary.airtable_attention?, "waiting rows are normal"
    with_push_flags { ENV.delete("AIRTABLE_TOKEN"); assert Nps::AdminSummary.airtable_attention?, "no token while the push is on" }
    queued_answer(status: "failed", last_error_code: "invalid_value")
    assert Nps::AdminSummary.airtable_attention?
  end

  test "the summary holds no personal data" do
    queued_answer(status: "failed", last_error_code: "invalid_value")
    dump = [ cadence, with_push_flags { Nps::AdminSummary.airtable(now: NOW, config: @config) } ].map(&:to_h).to_json
    assert_no_match(/@example\.com|Player Example|boss fights|shop items|#{FakeAirtable::TOKEN}/, dump)
  end
end
