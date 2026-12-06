require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

class Hours::MarksTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  NOW = Time.utc(2026, 11, 10, 12)
  TODAY = Date.new(2026, 11, 10)

  class SpanSource
    attr_reader :calls, :not_before

    def initialize(instant)
      @instant = instant
      @calls = 0
    end

    def mark_instant(user:, date:, needed:, not_before: nil)
      @calls += 1
      @not_before = not_before
      @instant
    end
  end

  setup { @user = build_user(created_on: TODAY - 30) }

  def record(dates, source) = Hours::Marks.record(@user, dates, source: source, now: NOW)

  test "a day that just crossed the mark is stamped from the source's spans, once" do
    add_hours(@user, TODAY, 900)
    source = SpanSource.new(Time.utc(2026, 11, 10, 3, 15))
    assert_equal 1, record([ TODAY ], source)
    assert_equal 0, record([ TODAY ], source)
    mark = DayMark.find_by!(user_id: @user.id, local_date: TODAY)
    assert_equal [ Time.utc(2026, 11, 10, 3, 15), "heartbeats" ], [ mark.reached_at, mark.source ]
    assert_equal 1, source.calls, "Hackatime is asked once, for the day that crossed"
  end

  test "a day below the mark is not stamped and the source is not asked" do
    add_hours(@user, TODAY, 899)
    source = SpanSource.new(NOW)
    assert_equal 0, record([ TODAY ], source)
    assert_equal 0, source.calls
  end

  test "with no span answer, today and yesterday use the ledger's credit times and older days stay unmarked" do
    credit = lambda do |date, at|
      HourEntry.create!(user: @user, local_date: date, seconds: 900, source: "manual", note: "t", idempotency_key: "k#{date}", recorded_at: at)
    end
    credit.call(TODAY, NOW)
    credit.call(TODAY - 1, NOW - 20.hours)
    credit.call(TODAY - 3, NOW - 70.hours)
    assert_equal 2, record([ TODAY, TODAY - 1, TODAY - 3 ], SpanSource.new(nil))
    assert_equal [ NOW - 20.hours, NOW ], DayMark.where(user_id: @user.id).order(:local_date).pluck(:reached_at)
    assert_equal [ "sync" ], DayMark.where(user_id: @user.id).distinct.pluck(:source)
  end

  test "a Hackatime error leaves the day unmarked for the next sync" do
    add_hours(@user, TODAY, 900)
    source = Object.new
    def source.mark_instant(**) = raise(Hackatime::Client::RetryableError, "429")
    assert_equal 0, record([ TODAY ], source)
    assert_equal 0, DayMark.count
  end

  test "the mark counts only coding after the cooldown ends: spans through the cooldown, then 5pm" do
    DayMark.create!(user: @user, local_date: TODAY - 1, reached_at: Time.utc(2026, 11, 9, 23, 15), source: "heartbeats")
    add_hours(@user, TODAY, 40 * 60)
    spans = [ { start_time: Time.utc(2026, 11, 10, 0, 0).to_f, end_time: Time.utc(2026, 11, 10, 0, 30).to_f },
              { start_time: Time.utc(2026, 11, 10, 11, 0).to_f, end_time: Time.utc(2026, 11, 10, 11, 10).to_f } ]
    source = Object.new
    source.define_singleton_method(:mark_instant) { |not_before:, needed:, **| Hackatime::SpanMark.instant(spans, needed: needed, not_before: not_before) || :short }

    record([ TODAY ], source)
    assert_nil DayMark.find_by!(user_id: @user.id, local_date: TODAY).reached_at, "10 minutes after 4:15am is not enough yet: blocked"

    spans << { start_time: Time.utc(2026, 11, 10, 11, 10).to_f, end_time: Time.utc(2026, 11, 10, 11, 20).to_f }
    record([ TODAY ], source)
    assert_equal Time.utc(2026, 11, 10, 11, 15), DayMark.find_by!(user_id: @user.id, local_date: TODAY).reached_at
  end

  test "the ledger fallback counts only time credited after the cooldown end" do
    DayMark.create!(user: @user, local_date: TODAY - 1, reached_at: Time.utc(2026, 11, 9, 23, 15), source: "heartbeats")
    entry = ->(seconds, at) { HourEntry.create!(user: @user, local_date: TODAY, seconds: seconds, source: "hackatime", hackatime_project: "p", idempotency_key: "k#{at.to_i}", recorded_at: at) }
    HackatimeLink.create!(user: @user, project: @user.projects.create!(name: "P", kind: "game"), hackatime_project: "p", link_method: "manual")
    entry.call(1500, Time.utc(2026, 11, 10, 1)) # coded inside the cooldown, credited then
    record([ TODAY ], SpanSource.new(nil))
    assert_nil DayMark.find_by!(user_id: @user.id, local_date: TODAY).reached_at

    entry.call(400, Time.utc(2026, 11, 10, 6))
    entry.call(600, Time.utc(2026, 11, 10, 7)) # 1000 s after 4:15am: the mark is this credit
    record([ TODAY ], SpanSource.new(nil))
    assert_equal Time.utc(2026, 11, 10, 7), DayMark.find_by!(user_id: @user.id, local_date: TODAY).reached_at
    assert_equal "sync", DayMark.find_by!(user_id: @user.id, local_date: TODAY).source
  end
end
