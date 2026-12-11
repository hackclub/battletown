require "test_helper"

class AdminChartHelperTest < ActionView::TestCase
  include AdminHelper
  include AdminChartHelper

  def dates(count) = Array.new(count) { |i| Date.new(2026, 11, 1) + i }

  def texts(html) = Nokogiri::HTML.fragment(html).css("text.admin-chart__value")

  test "compact numbers: plain under a thousand, k and M above, one decimal only where it helps" do
    assert_equal %w[0 5 12.5 950 1.2k 12k 123k 1.2M], [ 0, 5, 12.5, 950, 1234, 12_345, 123_456, 1_234_567 ].map { |n| admin_compact_number(n) }
  end

  test "every bar has a number, zero days too, and the label is an SVG text with no inline style" do
    html = admin_columns(dates(4), [ { name: "People", values: [ 3, 0, 1200, 7 ] } ], label: "People per day", unit: "people")
    assert_equal %w[3 0 1.2k 7], texts(html).map(&:text)
    assert_no_match(/style=/, html)
    assert_no_match(/NaN|Infinity/, html)
  end

  test "the tallest bar leaves room for its number above it" do
    html = admin_columns(dates(3), [ { name: "People", values: [ 1, 100, 50 ] } ], label: "x")
    tallest = Nokogiri::HTML.fragment(html).css("rect.admin-chart__bar").map { |rect| rect["height"].to_f }.max
    assert_operator tallest, :<=, AdminChartHelper::COLUMN_HEIGHT * AdminChartHelper::BAR_SCALE + 0.01
    assert_operator tallest, :<, AdminChartHelper::COLUMN_HEIGHT
  end

  test "all zeros: every day says 0, nothing infinite" do
    html = admin_columns(dates(14), [ { name: "People", values: Array.new(14, 0) } ], label: "x")
    assert_equal Array.new(14, "0"), texts(html).map(&:text)
    assert_no_match(/NaN|Infinity/, html)
  end

  test "no number is ever hidden by width: no width tiers, one label per day, centered on its slot" do
    html = admin_columns(dates(14), [ { name: "People", values: Array.new(14) { |i| i + 1 } } ], label: "x")
    shown = texts(html)
    assert_equal 14, shown.size
    assert(shown.all? { |node| node["class"] == "admin-chart__value" })
    assert_equal (0...14).map { |i| "#{((i + 0.5) * 10 / 140.0 * 100).round(2)}%" }, shown.map { |node| node["x"] }
  end

  test "the plot is at least as wide as its numbers need, and wider slots for longer numbers" do
    narrow = Nokogiri::HTML.fragment(admin_columns(dates(28), [ { name: "x", values: Array.new(28, 5) } ], label: "x")).at_css("svg.admin-chart__sizer")["width"].to_i
    wide = Nokogiri::HTML.fragment(admin_columns(dates(28), [ { name: "x", values: Array.new(28, 12_345) } ], label: "x")).at_css("svg.admin-chart__sizer")["width"].to_i
    assert_equal 28 * AdminChartHelper::MIN_SLOT_PX, narrow
    assert_operator wide, :>, narrow
  end

  test "paired series read as one number a day, in legend order; the hours format reads 12.5 h" do
    html = admin_columns(dates(3), [ { name: "Sent", values: [ 2, 0, 6 ] }, { name: "Approved", values: [ 1, 0, 3 ] } ], label: "x")
    assert_equal %w[2 1 0 6 3], texts(html).map(&:text)
    hours = admin_columns(dates(2), [ { name: "Hours", values: [ 12.5, 0.4 ] } ], label: "x", on_bar: ->(amount) { "#{admin_compact_number(amount)} h" }) # a caller may still add a unit
    assert_equal [ "12.5 h", "0.4 h" ], texts(hours).map(&:text)
  end

  test "a pair's labels sit over their own bars, and an empty day has one 0 centered on its slot" do
    html = admin_columns(dates(2), [ { name: "Sent", values: [ 0, 8 ] }, { name: "Approved", values: [ 0, 4 ] } ], label: "x")
    nodes = texts(html)
    assert_equal %w[0 8 4], nodes.map(&:text)
    assert_equal "25.0%", nodes[0]["x"].sub(/\.0+%/, ".0%")
    assert_operator nodes[1]["x"].to_f, :<, nodes[2]["x"].to_f
    assert_operator nodes[1]["x"].to_f, :>, 50
  end

  test "ten thousand sign-ups on 28 slots still produce finite figures" do
    html = admin_columns(dates(28), [ { name: "x", values: Array.new(28) { |i| (i + 1) * 12_345 } } ], label: "x")
    assert_equal 28, texts(html).size
    assert_no_match(/NaN|Infinity/, html)
  end
end
