require "test_helper"
require_relative "../../support/nps_stages_helper"

# The staged-timing numbers on /admin/nps (Nps::AdminSummary#stages and the staged cadence): counts only, "due now" in SQL.
class Nps::AdminStagesTest < ActiveSupport::TestCase
  include NpsStagesHelper

  NOW = Time.utc(2026, 12, 15, 12)

  setup { User.update_all(onboarded_at: nil) }

  def answer_for(user, score, stage, at: NOW - 1.day)
    NpsResponse.create!(user: user, score: score, improve: "Words.", source: "orpheus", answered_at: at, answered_on: at.to_date, prompt_window_date: at.to_date, stage: stage)
  end

  def row(rows, stage) = rows.find { |entry| entry.stage == stage }

  test "each stage counts what was opened, shown, answered, dismissed, closed without asking and is still open, with its score" do
    a, b, c, d = Array.new(4) { stage_player }
    make_ask(a, "played", closed_at: NOW, outcome: "answered")
    make_ask(b, "played", closed_at: NOW, outcome: "dismissed")
    make_ask(c, "played")
    make_ask(d, "played", closed_at: NOW, outcome: "answered")
    make_ask(a, "stuck", closed_at: NOW, outcome: "moot")
    make_ask(b, "stuck")
    make_ask(a, "closing", closed_at: NOW, outcome: "expired")
    answer_for(a, 10, "played")
    answer_for(d, 3, "played")
    answer_for(b, 8, nil) # an answer with no ask behind it is in no stage
    [ [ a, "played" ], [ b, "played" ], [ b, "stuck" ] ].each do |user, stage|
      Analytics::Product.nps_prompt_shown(user, channel: "orpheus", window_date: NOW.to_date, nth: 1, stage: stage)
    end

    rows = Nps::AdminSummary.stages
    assert_equal %w[played stuck closing], rows.map(&:stage)
    played = row(rows, "played")
    assert_equal [ 4, 2, 2, 1, 0, 1 ], [ played.opened, played.shown, played.answered, played.dismissed, played.unasked, played.still_open ]
    assert_equal [ 2, 0 ], [ played.tally.responses, played.tally.nps ] # one promoter, one detractor
    stuck = row(rows, "stuck")
    assert_equal [ 2, 1, 0, 0, 1, 1, 0 ], [ stuck.opened, stuck.shown, stuck.answered, stuck.dismissed, stuck.unasked, stuck.still_open, stuck.tally.responses ]
    closing = row(rows, "closing")
    assert_equal [ 1, 0, 1, 0 ], [ closing.opened, closing.shown, closing.unasked, closing.still_open ]
    assert_nil closing.tally.nps
  end

  test "with nothing asked yet every stage is zero, never an error" do
    rows = Nps::AdminSummary.stages
    assert_equal [ 0 ], rows.flat_map { |entry| [ entry.opened, entry.shown, entry.answered, entry.dismissed, entry.unasked, entry.still_open, entry.tally.responses ] }.uniq
    assert_nil Nps::AdminSummary.staged_since
  end

  test "staged timing began on the first answer that had a stage" do
    answer_for(stage_player, 9, nil, at: NOW - 5.days)
    assert_nil Nps::AdminSummary.staged_since
    player = stage_player
    answer_for(player, 9, "played", at: NOW - 2.days)
    answer_for(stage_player, 5, "stuck", at: NOW - 1.day)
    assert_equal NOW - 2.days, Nps::AdminSummary.staged_since
  end

  test "with the flag on, due now and waiting are counted in SQL from the open asks and the gap" do
    Flipper.enable(:nps_stages)
    due = stage_player
    make_ask(due, "played", opened_at: NOW - 1.day)
    waiting = stage_player
    make_ask(waiting, "stuck", opened_at: NOW - 1.day)
    NpsState.create!(user: waiting, last_answered_at: NOW - 3.days)
    after_gap = stage_player
    make_ask(after_gap, "played", opened_at: NOW - 1.day)
    NpsState.create!(user: after_gap, last_dismissed_at: NOW - 8.days)
    two_open = stage_player
    make_ask(two_open, "played", opened_at: NOW - 2.days)
    make_ask(two_open, "stuck", opened_at: NOW - 1.day)
    stage_player # no ask
    closed = stage_player
    make_ask(closed, "played", closed_at: NOW - 1.day, outcome: "dismissed")

    result = Nps::AdminSummary.cadence(now: NOW)
    assert result.staged
    assert_equal [ 6, 3, 1, 0 ], [ result.participants, result.due_now, result.waiting, result.on_backoff ]
    assert_equal 7, result.gap_days
  end

  test "a closing ask is not counted once the program is over, and the same people are due as the cadence says" do
    Flipper.enable(:nps_stages)
    ENV["ONBOARDING_PROGRAM_ENDS_ON"] = "2026-12-31"
    player = stage_player
    make_ask(player, "closing", opened_at: Time.utc(2026, 12, 29))
    assert_equal 1, Nps::AdminSummary.cadence(now: Time.utc(2026, 12, 31, 12)).due_now
    assert_equal 0, Nps::AdminSummary.cadence(now: Time.utc(2027, 1, 1, 12)).due_now
  ensure
    ENV.delete("ONBOARDING_PROGRAM_ENDS_ON")
  end

  test "the SQL count agrees with the cadence for every person" do
    Flipper.enable(:nps_stages)
    players = Array.new(5) { stage_player }
    make_ask(players[0], "played", opened_at: NOW - 1.day)
    make_ask(players[1], "played", opened_at: NOW - 1.day)
    NpsState.create!(user: players[1], last_answered_at: NOW - 6.days - 23.hours)
    make_ask(players[2], "played", opened_at: NOW - 1.day)
    NpsState.create!(user: players[2], last_answered_at: NOW - 7.days)
    make_ask(players[3], "stuck", opened_at: NOW + 1.hour)
    expected = players.count do |user|
      ask = Nps::Asks.oldest_open(user, now: NOW)
      Nps::Cadence.verdict(user, state: NpsState.find_by(user_id: user.id), now: NOW, staged: true, ask: ask).due?
    end
    assert_equal expected, Nps::AdminSummary.cadence(now: NOW).due_now
  end

  test "with the flag off the original counts are unchanged" do
    stage_player
    result = Nps::AdminSummary.cadence(now: NOW)
    assert_not result.staged
    assert_equal [ 1, 1, 0 ], [ result.participants, result.due_now, result.waiting ]
  end
end
