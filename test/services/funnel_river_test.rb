require "test_helper"

class FunnelRiverTest < ActiveSupport::TestCase
  test "thickness is the square root of the count against the widest step, centred, and never leaves the box" do
    river = FunnelRiver.new([ 100, 25, 0 ])
    assert_in_delta FunnelRiver::MAX_HALF, river.half(0)
    assert_in_delta FunnelRiver::MAX_HALF / 2, river.half(1) # sqrt(25/100) = 0.5
    assert_equal 0.0, river.half(2)
    assert_equal [ 100.0, 25.0, 0.0 ], 3.times.map { |i| river.share(i) }
  end

  test "later steps stay visibly different where a straight scale would make them hairlines" do
    river = FunnelRiver.new([ 1250, 111, 54, 15 ])
    assert_operator river.half(3), :>, 0.1 * FunnelRiver::MAX_HALF
    assert_operator river.half(2), :>, river.half(3)
  end

  test "someone who reached a step is always visible, however small" do
    river = FunnelRiver.new([ 1_000_000_000, 1 ])
    assert_operator river.fraction(1), :>=, FunnelRiver::MIN_FRACTION
    assert_operator river.half(1), :>, 0.0
  end

  test "all zeros: no height, no shares, a path with finite numbers only" do
    river = FunnelRiver.new([ 0, 0, 0 ])
    assert_predicate river, :empty?
    assert_nil river.share(0)
    assert_nil river.kept(1)
    assert_no_match(/NaN|Infinity/, river.path)
  end

  test "a first step of zero with later steps: shares are of the widest, kept is nil, nothing is infinite" do
    river = FunnelRiver.new([ 0, 40, 10 ])
    assert_equal 100.0, river.share(1)
    assert_nil river.kept(1)
    assert_equal 25.0, river.kept(2)
    assert_no_match(/NaN|Infinity/, river.path)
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

  test "one step only is one flat shape from edge to edge" do
    river = FunnelRiver.new([ 7 ])
    assert_equal 100, river.width
    assert_equal "M0 4 L100 4 L100 156 L0 156 Z", river.path
  end

  test "the whole river is one path: one curve a gap on each edge, and it spans the full width" do
    river = FunnelRiver.new([ 100, 40, 80, 10 ])
    path = river.path
    assert_equal 1, path.scan("M").size
    assert_equal 1, path.scan("Z").size
    assert_equal 2 * (river.size - 1), path.scan("C").size
    assert_match(/\AM0 /, path)
    assert_includes path, "L400 "
  end

  test "ten, thirteen and a hundred steps all produce a finite path inside the box" do
    [ 10, 13, 100 ].each do |size|
      river = FunnelRiver.new(Array.new(size) { |i| (size - i) * 7 })
      assert_no_match(/NaN|Infinity/, river.path)
      assert_equal size * FunnelRiver::WIDTH, river.width
      assert_operator river.half(0), :<=, FunnelRiver::CENTER
    end
  end

  test "huge counts keep exact figures and a finite shape" do
    river = FunnelRiver.new([ 12_345_678_901, 5 ])
    assert_no_match(/NaN|Infinity/, river.path)
    assert_equal 12_345_678_896, river.lost(1)
  end

  test "negative input is treated as zero" do
    assert_equal [ 0, 3 ], FunnelRiver.new([ -2, 3 ]).counts
  end
end
