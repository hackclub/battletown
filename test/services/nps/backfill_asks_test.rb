require "test_helper"
require "rake"
require_relative "../../support/nps_stages_helper"
require_relative "../../support/ships_test_support"

# nps:backfill_asks: opens the played and stuck asks for players already past a threshold, and counts an earlier answer as the played ask.
class Nps::BackfillAsksTest < ActiveSupport::TestCase
  include NpsStagesHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 12, 15, 12)

  setup do
    User.update_all(onboarded_at: nil) # the fixture players are not part of these counts
    @today = Date.current
  end

  # Hours written straight to the ledger (not through Hours::Credit), the way they were before asks existed.
  def old_hours(user, seconds, date) = HourEntry.create!(user: user, local_date: date, seconds: seconds, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8))

  def answered(user, at)
    NpsResponse.create!(user: user, score: 8, improve: "Good.", source: "orpheus", answered_at: at, answered_on: at.to_date, prompt_window_date: at.to_date)
  end

  def run_backfill(apply: true) = Nps::BackfillAsks.call(apply: apply, now: NOW)

  test "played opens for a player past the threshold, and stuck for one past 5 hours with no ship" do
    played = stage_player
    old_hours(played, HOUR, @today - 1)
    old_hours(played, HOUR, @today)
    stuck = stage_player
    old_hours(stuck, 3 * HOUR, @today - 1)
    old_hours(stuck, 3 * HOUR, @today)
    below = stage_player
    old_hours(below, HOUR, @today)

    result = run_backfill
    assert_equal [ 3, 2, 0, 1 ], [ result.participants, result.played_opened, result.played_closed_as_answered, result.stuck_opened ]
    assert_equal %w[played], asks_of(played).keys
    assert_equal %w[played stuck], asks_of(stuck).keys.sort
    assert_empty asks_of(below)
    assert_nil asks_of(played).fetch("played").closed_at
    assert_equal NOW, asks_of(played).fetch("played").opened_at
  end

  test "a player who has already answered has their last answer count as the played ask" do
    player = stage_player
    old_hours(player, HOUR, @today - 1)
    old_hours(player, HOUR, @today)
    answered(player, Time.utc(2026, 12, 1, 9))
    result = run_backfill
    assert_equal [ 0, 1 ], [ result.played_opened, result.played_closed_as_answered ]
    ask = asks_of(player).fetch("played")
    assert_equal [ "answered", Time.utc(2026, 12, 1, 9) ], [ ask.outcome, ask.closed_at ]
  end

  test "a played ask that is already open for someone who answered is closed as answered at their last answer" do
    player = stage_player
    old_hours(player, HOUR, @today - 1)
    old_hours(player, HOUR, @today)
    answered(player, Time.utc(2026, 12, 3, 9))
    open_ask = make_ask(player, "played", opened_at: Time.utc(2026, 12, 2, 9))
    result = run_backfill
    assert_equal [ 0, 1 ], [ result.played_opened, result.played_closed_as_answered ]
    assert_equal [ "answered", Time.utc(2026, 12, 3, 9) ], [ open_ask.reload.outcome, open_ask.closed_at ]
  end

  test "a played ask that opened after the player's last answer stays open" do
    player = stage_player
    old_hours(player, HOUR, @today - 1)
    old_hours(player, HOUR, @today)
    answered(player, Time.utc(2026, 12, 3, 9))
    open_ask = make_ask(player, "played", opened_at: NOW - 1.hour)
    result = run_backfill
    assert_equal [ 0, 0, 1 ], [ result.played_opened, result.played_closed_as_answered, result.unchanged ]
    assert_nil open_ask.reload.closed_at
    assert_nil open_ask.outcome
  end

  test "stuck is not opened for someone who has shipped" do
    player = stage_player
    project = make_project(player)
    code(player, @today - 1, 2 * HOUR)
    submit_ship(project)
    old_hours(player, 3 * HOUR, @today - 1)
    old_hours(player, 3 * HOUR, @today)
    run_backfill
    assert_equal %w[played], asks_of(player).keys
  end

  test "it is safe to run twice: the second run changes nothing" do
    a = stage_player
    old_hours(a, 3 * HOUR, @today - 1)
    old_hours(a, 3 * HOUR, @today)
    b = stage_player
    old_hours(b, HOUR, @today - 1)
    old_hours(b, HOUR, @today)
    answered(b, Time.utc(2026, 12, 2, 9))
    first = run_backfill
    rows = NpsAsk.order(:id).pluck(:user_id, :stage, :opened_at, :closed_at, :outcome)
    again = run_backfill
    assert_equal rows, NpsAsk.order(:id).pluck(:user_id, :stage, :opened_at, :closed_at, :outcome)
    assert_equal [ 0, 0, 0, 2 ], [ again.played_opened, again.played_closed_as_answered, again.stuck_opened, again.unchanged ]
    assert_equal [ 1, 1, 1 ], [ first.played_opened, first.played_closed_as_answered, first.stuck_opened ]
  end

  test "a dry run counts and writes nothing, and staff and unonboarded players are skipped" do
    player = stage_player
    old_hours(player, HOUR, @today - 1)
    old_hours(player, HOUR, @today)
    stage_player(onboarded: nil).tap { |user| old_hours(user, 3 * HOUR, @today - 1) }
    result = run_backfill(apply: false)
    assert_equal [ false, 1, 1 ], [ result.applied, result.participants, result.played_opened ]
    assert_equal 0, NpsAsk.count
  end

  test "the rake task prints counts only" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("nps:backfill_asks")
    player = stage_player
    old_hours(player, HOUR, @today - 1)
    old_hours(player, HOUR, @today)
    output = capture_io { Rake::Task["nps:backfill_asks"].tap(&:reenable).invoke }.first
    assert_match(/\Anps:backfill_asks dry run \(APPLY=1 to write\) participants=1 played_opened=1 played_closed_as_answered=0 stuck_opened=0 unchanged=0\n\z/, output)
    assert_not_includes output, player.hca_uid
  end
end
