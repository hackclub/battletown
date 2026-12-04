require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

class Hours::MarksTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  NOW = Time.utc(2026, 11, 10, 12)
  TODAY = Date.new(2026, 11, 10)

  class SpanSource
    attr_reader :calls

    def initialize(instant)
      @instant = instant
      @calls = 0
    end

    def mark_instant(user:, date:, needed:)
      @calls += 1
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

  test "with no span answer, today and yesterday fall back to the sync time and older days stay unmarked" do
    [ TODAY, TODAY - 1, TODAY - 3 ].each { |date| add_hours(@user, date, 900) }
    assert_equal 2, record([ TODAY, TODAY - 1, TODAY - 3 ], SpanSource.new(nil))
    assert_equal [ NOW, NOW ], DayMark.where(user_id: @user.id).order(:local_date).pluck(:reached_at)
    assert_equal [ "sync" ], DayMark.where(user_id: @user.id).distinct.pluck(:source)
  end

  test "a Hackatime error leaves the day unmarked for the next sync" do
    add_hours(@user, TODAY, 900)
    source = Object.new
    def source.mark_instant(**) = raise(Hackatime::Client::RetryableError, "429")
    assert_equal 0, record([ TODAY ], source)
    assert_equal 0, DayMark.count
  end
end
