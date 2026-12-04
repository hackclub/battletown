require "test_helper"

class Hackatime::SpanMarkTest < ActiveSupport::TestCase
  T0 = Time.utc(2026, 11, 1, 23, 40).to_f

  test "the instant the running total of spans reaches the mark, inside a span" do
    spans = [ { "start_time" => T0, "end_time" => T0 + 600, "duration" => 600 }, { "start_time" => T0 + 3600, "end_time" => T0 + 4200 } ]
    assert_equal Time.at(T0 + 3600 + 300).utc, Hackatime::SpanMark.instant(spans, needed: 900)
  end

  test "spans out of order are sorted, and a total short of the mark gives nil" do
    spans = [ { start_time: T0 + 1000, end_time: T0 + 1400 }, { start_time: T0, end_time: T0 + 500 } ]
    assert_equal Time.at(T0 + 1000 + 400).utc, Hackatime::SpanMark.instant(spans, needed: 900)
    assert_nil Hackatime::SpanMark.instant(spans, needed: 901)
    assert_nil Hackatime::SpanMark.instant(nil, needed: 900)
    assert_nil Hackatime::SpanMark.instant([ "junk", { "start_time" => "x" } ], needed: 900)
  end
end
