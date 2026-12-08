require "test_helper"

class FunnelRiverTest < ActiveSupport::TestCase
  test "heights are of the widest step, centred, and never leave the box" do
    river = FunnelRiver.new([ 100, 50, 25, 0 ])
    assert_in_delta FunnelRiver::MAX_HALF, river.half(0)
    assert_in_delta FunnelRiver::MAX_HALF / 2, river.half(1)
    assert_equal 0.0, river.half(3)
    assert_equal [ 100.0, 50.0, 25.0, 0.0 ], 4.times.map { |i| river.share(i) }
  end

  test "someone who reached a step is always visible, however small" do
    river = FunnelRiver.new([ 1_000_000, 1 ])
    assert_operator river.half(1), :>=, 0.75
  end

  test "all zeros: no height, no shares, a path with finite numbers only" do
    river = FunnelRiver.new([ 0, 0, 0 ])
    assert_predicate river, :empty?
    assert_nil river.share(0)
    assert_nil river.kept(1)
    3.times { |i| assert_no_match(/NaN|Infinity/, river.path(i)) }
  end

  test "a first step of zero with later steps: shares are of the widest, kept is nil, nothing is infinite" do
    river = FunnelRiver.new([ 0, 40, 10 ])
    assert_equal 100.0, river.share(1)
    assert_nil river.kept(1)
    assert_equal 25.0, river.kept(2)
    3.times { |i| assert_no_match(/NaN|Infinity/, river.path(i)) }
  end

  test "a step larger than the one before is capped at 100 percent kept and loses nobody" do
    river = FunnelRiver.new([ 10, 25 ])
    assert_equal 100.0, river.kept(1)
    assert_equal 0, river.lost(1)
    assert_equal 100.0, river.share(1)
    assert_equal 40.0, river.share(0)
  end

  test "lost and kept between steps" do
    river = FunnelRiver.new([ 200, 150, 30 ])
    assert_equal 0, river.lost(0)
    assert_equal 50, river.lost(1)
    assert_equal 75.0, river.kept(1)
    assert_equal 20.0, river.kept(2)
  end

  test "one step only is a flat shape from edge to edge" do
    river = FunnelRiver.new([ 7 ])
    path = river.path(0)
    assert_equal 1, river.size
    assert_match(/\AM0 4 /, path)
    assert_match(/ 100 4 L100 156 /, path)
    assert_no_match(/NaN|Infinity/, path)
  end

  test "neighbours meet on the shared boundary at the same height" do
    river = FunnelRiver.new([ 100, 40, 80 ])
    ends = ->(i) { river.path(i).scan(/(\d+) ([\d.]+)/).map { |x, y| [ x.to_i, y.to_f ] } }
    # the top edge's last point on the right of column 0 is the first point on the left of column 1
    assert_equal ends.(0).find { |x, _| x == 100 }.last, ends.(1).find { |x, _| x.zero? }.last
    assert_equal ends.(1).find { |x, _| x == 100 }.last, ends.(2).find { |x, _| x.zero? }.last
  end

  test "huge counts keep exact figures and a finite shape" do
    river = FunnelRiver.new([ 12_345_678_901, 5 ])
    assert_no_match(/NaN|Infinity/, river.path(0) + river.path(1))
    assert_equal 12_345_678_896, river.lost(1)
  end

  test "negative input is treated as zero" do
    assert_equal [ 0, 3 ], FunnelRiver.new([ -2, 3 ]).counts
  end
end
