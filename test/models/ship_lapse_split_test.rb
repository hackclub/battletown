require "test_helper"

# The maths of a recording's paint: segments in real seconds, AFK underneath, completeness (watched to the end and fully painted).
class ShipLapseSplitTest < ActiveSupport::TestCase
  def split(length: 600, segments: [], seen: [], afk: nil)
    ShipLapseSplit.new(timelapse_id: "t1", length_seconds: length, segments: segments, seen: seen, afk: afk)
  end

  test "segments are clamped to the recording, rounded to seconds and a later one paints over an earlier one" do
    result = ShipLapseSplit.normalize_segments([ [ -5, 100, "art" ], [ 50.4, 200.6, "code" ], [ 190, 900, "off" ], [ 10, 10, "art" ], [ 0, 5, "bogus" ] ], 600)
    assert_equal [ [ 0, 50, "art" ], [ 50, 190, "code" ], [ 190, 600, "off" ] ], result
  end

  test "the same kind side by side is joined, and junk is dropped" do
    assert_equal [ [ 0, 120, "art" ] ], ShipLapseSplit.normalize_segments([ [ 0, 60, "art" ], [ 60, 120, "art" ] ], 600)
    assert_empty ShipLapseSplit.normalize_segments([ "x", [ 1 ], [ "a", "b", "art" ], nil ], 600)
  end

  test "watched ranges are joined" do
    assert_equal [ [ 0, 300 ], [ 400, 600 ] ], ShipLapseSplit.normalize_ranges([ [ 0, 200 ], [ 100, 300 ], [ 400, 700 ] ], 600)
  end

  test "an unpainted recording counts as art; paint moves seconds, and AFK counts as ineligible until painted over" do
    assert_equal({ art: 600, code: 0, off: 0, unpainted: 600, afk: 0 }, split.parts)

    row = split(segments: [ [ 0, 100, "code" ], [ 100, 150, "off" ], [ 150, 200, "art" ] ], afk: [ [ 120, 300 ] ])
    # 100 code; 100..150 ineligible (painted), 150..200 art painted over AFK; 200..300 AFK; 300..600 unpainted (art by default).
    assert_equal({ art: 50 + 300, code: 100, off: 50 + 100, unpainted: 300, afk: 100 }, row.parts)
  end

  test "a recording is complete only when watched to the end and every stretch is painted (AFK counts as painted)" do
    everything = [ [ 0, 600 ] ]
    refute split(segments: [ [ 0, 600, "art" ] ]).complete?, "painted but never watched"
    refute split(seen: everything).complete?, "watched but not painted"
    assert split(segments: [ [ 0, 600, "art" ] ], seen: everything).complete?
    assert split(segments: [ [ 0, 300, "code" ] ], afk: [ [ 300, 600 ] ], seen: everything).complete?
    refute split(segments: [ [ 0, 300, "code" ] ], afk: [ [ 400, 600 ] ], seen: everything).complete?, "a hundred seconds unpainted"
    refute split(segments: [ [ 0, 600, "art" ] ], seen: [ [ 0, 500 ] ]).complete?, "not watched to the end"
  end

  test "a gap of a couple of seconds does not stop a recording being complete" do
    assert split(segments: [ [ 0, 299, "art" ], [ 301, 600, "code" ] ], seen: [ [ 0, 599 ] ]).complete?
    refute split(segments: [ [ 0, 290, "art" ], [ 310, 600, "code" ] ], seen: [ [ 0, 600 ] ]).complete?
  end

  test "the ship's totals are the sums over recordings, capped by the recorded Lapse time" do
    rows = [ split(segments: [ [ 0, 100, "off" ], [ 100, 250, "code" ] ]), split(segments: [ [ 0, 200, "code" ] ], afk: [ [ 300, 400 ] ]) ]
    assert_equal({ cut: 200, coding: 350 }, ShipLapseSplit.totals(rows, 10_000))
    assert_equal({ cut: 200, coding: 100 }, ShipLapseSplit.totals(rows, 300))
    assert_equal({ cut: 150, coding: 0 }, ShipLapseSplit.totals(rows, 150))
  end
end
