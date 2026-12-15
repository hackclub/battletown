require "test_helper"
require_relative "../../support/nps_stages_helper"
require_relative "../../support/ships_test_support"

# Where the staged survey asks open and close (Nps::Asks): Hours::Credit opens "played" and "stuck", Ships::Submit closes "stuck" as moot, the daily
# job opens and expires "closing". Asks open whether or not the flag nps_stages is on.
class Nps::AsksTest < ActiveSupport::TestCase
  include NpsStagesHelper
  include ShipsTestSupport

  setup do
    @user = stage_player
    @today = Hours::Days.today(@user)
    @yesterday = @today - 1
    ENV["ONBOARDING_PROGRAM_ENDS_ON"] = "2026-12-31"
  end

  teardown { ENV.delete("ONBOARDING_PROGRAM_ENDS_ON") }

  def stages = asks_of(@user).keys.sort

  # --- played ---

  test "played opens at exactly 2 hours on 2 different dates, and not before" do
    credit_hours(@user, HOUR, date: @yesterday)
    assert_empty stages
    credit_hours(@user, HOUR - 1, date: @today)
    assert_empty stages, "1:59:59 on two dates is not enough"
    credit_hours(@user, 1, date: @today)
    assert_equal %w[played], stages
    ask = asks_of(@user).fetch("played")
    assert_nil ask.closed_at
    assert_nil ask.outcome
  end

  test "2 hours on one date does not open played" do
    credit_hours(@user, 2 * HOUR, date: @today)
    assert_empty stages
    credit_hours(@user, HOUR, date: @today)
    assert_empty stages, "more time on the same date still counts as one date"
    credit_hours(@user, 60, date: @yesterday)
    assert_equal %w[played], stages
  end

  test "an ask is opened once per stage: a later credit never opens it again, and an answered one stays closed" do
    credit_hours(@user, HOUR, date: @yesterday)
    credit_hours(@user, HOUR, date: @today)
    ask = asks_of(@user).fetch("played")
    Nps::Asks.close!(ask, "answered", now: Time.current)
    credit_hours(@user, HOUR, date: @today)
    assert_equal 1, NpsAsk.where(user_id: @user.id, stage: "played").count
    assert_equal "answered", ask.reload.outcome
  end

  test "asks open with the flag off, and only for participants" do
    assert_not Features.enabled?(:nps_stages, @user)
    staff = stage_player
    staff.update_columns(onboarded_at: nil)
    credit_hours(staff, 3 * HOUR, date: @yesterday)
    credit_hours(staff, 3 * HOUR, date: @today)
    assert_empty asks_of(staff)

    credit_hours(@user, HOUR, date: @yesterday)
    credit_hours(@user, HOUR, date: @today)
    assert_equal %w[played], stages
  end

  # --- stuck ---

  test "stuck opens at 5 hours with no ship submitted" do
    credit_hours(@user, 2 * HOUR, date: @yesterday)
    credit_hours(@user, 2 * HOUR + 3599, date: @today)
    assert_equal %w[played], stages
    credit_hours(@user, 1, date: @today)
    assert_equal %w[played stuck], stages
  end

  test "stuck does not open once a ship has been submitted" do
    project = make_project(@user)
    code(@user, @yesterday, 2 * HOUR)
    submit_ship(project)
    credit_hours(@user, 3 * HOUR, date: @yesterday)
    credit_hours(@user, 3 * HOUR, date: @today)
    assert_equal %w[played], stages, "6 hours counted, but the player has shipped"
  end

  test "submitting a ship closes an open stuck ask as moot, and leaves the others alone" do
    stuck = make_ask(@user, "stuck")
    played = make_ask(@user, "played")
    project = make_project(@user)
    code(@user, @yesterday, 2 * HOUR)
    submit_ship(project)
    assert_equal "moot", stuck.reload.outcome
    assert_not_nil stuck.closed_at
    assert_nil played.reload.closed_at
  end

  test "saving a ship as a draft does not close the stuck ask" do
    stuck = make_ask(@user, "stuck")
    project = make_project(@user)
    code(@user, @yesterday, 2 * HOUR)
    submit_ship(project, submit: false)
    assert_nil stuck.reload.closed_at
  end

  test "a stuck ask that is already closed stays as it was" do
    closed = make_ask(@user, "stuck", closed_at: 2.days.ago, outcome: "dismissed")
    project = make_project(@user)
    code(@user, @yesterday, 2 * HOUR)
    submit_ship(project)
    assert_equal "dismissed", closed.reload.outcome
  end

  # --- failing safe ---

  test "an error while opening an ask is reported and never stops the hours being credited" do
    reported = []
    subscriber = Class.new { define_method(:report) { |error, **opts| reported << [ error.message, opts[:context] ] } }.new
    Rails.error.subscribe(subscriber)
    result = nil
    replacing(Nps::Asks, :after_credit, ->(*, **) { raise "asks are broken" }) { result = credit_hours(@user, HOUR, date: @today) }
    assert_predicate result, :created?
    assert_equal HOUR, HourEntry.find(result.entry.id).seconds
    assert_equal [ [ "asks are broken", { step: "nps.asks.after_credit" } ] ], reported
  ensure
    Rails.error.unsubscribe(subscriber)
  end

  test "a database error while opening an ask does not poison the credit's transaction" do
    result = nil
    broken = ->(*, **) { NpsAsk.connection.execute("SELECT * FROM a_table_that_is_not_there") }
    replacing(Nps::Asks, :after_credit, broken) { result = credit_hours(@user, HOUR, date: @today) }
    assert_predicate result, :created?
    assert HourEntry.exists?(id: result.entry.id)
  end

  test "an error while closing a stuck ask is reported and never stops the ship being submitted" do
    make_ask(@user, "stuck")
    project = make_project(@user)
    code(@user, @yesterday, 2 * HOUR)
    ship = nil
    replacing(Nps::Asks, :close!, ->(*, **) { raise "close is broken" }) { ship = submit_ship(project) }
    assert_predicate ship, :persisted?
    assert_equal "submitted", ship.status
  end

  # --- closing ---

  test "closing opens only in the last 4 days of the program, and only for players with a played ask" do
    played = stage_player
    make_ask(played, "played", closed_at: 20.days.ago, outcome: "answered")
    other = stage_player
    make_ask(other, "stuck")
    ends = Date.new(2026, 12, 31)

    assert_equal({ opened: 0, expired: 0 }, Nps::Asks.run_closing(today: ends - 4))
    assert_empty asks_of(played).slice("closing")

    assert_equal({ opened: 1, expired: 0 }, Nps::Asks.run_closing(today: ends - 3, now: Time.utc(2026, 12, 28, 9)))
    closing = asks_of(played).fetch("closing")
    assert_equal Time.utc(2026, 12, 28, 9), closing.opened_at
    assert_nil closing.closed_at
    assert_empty asks_of(other).slice("closing"), "someone with no played ask is not asked at the close"

    assert_equal({ opened: 0, expired: 0 }, Nps::Asks.run_closing(today: ends - 2), "a second run changes nothing")
    assert_equal 1, NpsAsk.where(stage: "closing").count
  end

  test "closing asks still open after the program ended are expired, and never shown in the meantime" do
    played = stage_player
    make_ask(played, "played", closed_at: 20.days.ago, outcome: "answered")
    Nps::Asks.run_closing(today: Date.new(2026, 12, 30))
    closing = asks_of(played).fetch("closing")

    assert_equal closing, Nps::Asks.oldest_open(played, now: Time.utc(2026, 12, 31, 23))
    assert_nil Nps::Asks.oldest_open(played, now: Time.utc(2027, 1, 1, 1)), "past the end date a closing ask is invisible even before the job runs"

    assert_equal({ opened: 0, expired: 1 }, Nps::Asks.run_closing(today: Date.new(2027, 1, 1), now: Time.utc(2027, 1, 1, 2)))
    assert_equal [ "expired", Time.utc(2027, 1, 1, 2) ], [ closing.reload.outcome, closing.closed_at ]
    assert_equal({ opened: 0, expired: 0 }, Nps::Asks.run_closing(today: Date.new(2027, 1, 2)))
  end

  test "with no program end date nothing opens or expires" do
    ENV.delete("ONBOARDING_PROGRAM_ENDS_ON")
    make_ask(@user, "played")
    replacing(Onboarding::DailyTime, :program_config, -> { {} }) do
      assert_equal({ opened: 0, expired: 0 }, Nps::Asks.run_closing(today: Date.new(2026, 12, 30)))
    end
  end

  test "the oldest open ask comes first" do
    later = make_ask(@user, "stuck", opened_at: 1.day.ago)
    earlier = make_ask(@user, "played", opened_at: 3.days.ago)
    assert_equal earlier, Nps::Asks.oldest_open(@user)
    Nps::Asks.close!(earlier, "dismissed")
    assert_equal later, Nps::Asks.oldest_open(@user)
  end

  test "closing an ask twice changes nothing the second time" do
    ask = make_ask(@user, "played")
    first = Time.utc(2026, 12, 15, 10)
    assert Nps::Asks.close!(ask, "dismissed", now: first)
    assert_nil Nps::Asks.close!(NpsAsk.find(ask.id), "answered", now: first + 1.hour)
    assert_equal [ "dismissed", first ], [ ask.reload.outcome, ask.closed_at ]
  end

  test "a credit for a player who has shipped runs no hours totals query once played is open" do
    make_ask(@user, "played")
    project = make_project(@user)
    code(@user, @yesterday, 2 * HOUR)
    submit_ship(project)
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/hour_entries/i) }
    begin
      Nps::Asks.after_credit(@user)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end
    assert_empty statements, "played is open and the player has shipped, so nothing is left to open"
    assert_equal %w[played], stages
  end

  # --- the answer path ---

  def write_answer(score:, ask: nil, now: Time.current)
    NpsState.transaction do
      Nps::DayEntry.write(user: @user, state: NpsState.for_user(@user).lock!, score: score, texts: { doing_well: nil, improve: "Fine." }, source: "orpheus",
                          window_date: @today, now: now, ask: ask)
    end
  end

  test "an answer is saved even when the totals snapshot fails" do
    result = nil
    replacing(Nps::Asks, :snapshot, ->(*, **) { raise "totals are broken" }) { result = write_answer(score: 8) }
    assert result.created?
    row = NpsResponse.sole
    assert_equal 8, row.score
    assert_nil row.counted_seconds
  end

  test "a second score with no ask open keeps the stage a real ask gave the entry earlier that day" do
    ask = make_ask(@user, "played")
    write_answer(score: 9, ask: ask)
    write_answer(score: 7)
    row = NpsResponse.sole
    assert_equal [ 7, "played" ], [ row.score, row.stage ]
  end
end
