require "test_helper"

class AdminChartHelperTest < ActionView::TestCase
  include AdminHelper
  include AdminChartHelper

  def dates(count) = Array.new(count) { |i| Date.new(2026, 11, 1) + i }

  def texts(html) = Nokogiri::HTML.fragment(html).css("text.admin-chart__value")

  test "compact numbers: plain under a thousand, k and M above, one decimal only where it helps" do
    assert_equal %w[0 5 12.5 950 1.2k 12k 123k 1.2M], [ 0, 5, 12.5, 950, 1234, 12_345, 123_456, 1_234_567 ].map { |n| admin_compact_number(n) }
  end

  test "every non-zero bar has a number, zero has none, and the label is an SVG text with no inline style" do
    html = admin_columns(dates(4), [ { name: "People", values: [ 3, 0, 1200, 7 ] } ], label: "People per day", unit: "people")
    assert_equal %w[3 1.2k 7], texts(html).map(&:text)
    assert_no_match(/style=/, html)
    assert_no_match(/NaN|Infinity/, html)
  end

  test "the tallest bar leaves room for its number above it" do
    html = admin_columns(dates(3), [ { name: "People", values: [ 1, 100, 50 ] } ], label: "x")
    tallest = Nokogiri::HTML.fragment(html).css("rect.admin-chart__bar").map { |rect| rect["height"].to_f }.max
    assert_operator tallest, :<=, AdminChartHelper::COLUMN_HEIGHT * AdminChartHelper::BAR_SCALE + 0.01
    assert_operator tallest, :<, AdminChartHelper::COLUMN_HEIGHT
  end

  test "all zeros: no numbers, nothing infinite" do
    html = admin_columns(dates(14), [ { name: "People", values: Array.new(14, 0) } ], label: "x")
    assert_empty texts(html)
    assert_no_match(/NaN|Infinity/, html)
  end

  test "the last day's number always shows; the others wait for room, in tiers" do
    html = admin_columns(dates(14), [ { name: "People", values: Array.new(14) { |i| i + 1 } } ], label: "x")
    shown = texts(html)
    assert_equal 14, shown.size
    assert_includes shown.last["class"], "w0"
    assert_equal 1, shown.count { |node| node["class"].include?("w0") } # the tallest is the last day here, so one always-on number
    steps = shown.map { |node| node["class"][/w(\d+)/, 1].to_i }
    assert_equal steps.max, steps[-2] # the day before the last needs the most room (every one of them)
    assert_operator steps[-3], :<=, steps[-2]
  end

  test "a tallest bar far from the last day is always shown too" do
    html = admin_columns(dates(14), [ { name: "People", values: [ 1, 1, 1, 90, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 ] } ], label: "x")
    always = texts(html).select { |node| node["class"].include?("w0") }.map(&:text)
    assert_equal %w[90 1], always
  end

  test "the tallest day is always shown when the last day is empty, even right next to it" do
    html = admin_columns(dates(14), [ { name: "People", values: [ 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 53, 0 ] } ], label: "x")
    assert_equal %w[53], texts(html).select { |node| node["class"].include?("w0") }.map(&:text)
  end

  test "paired series read as one number a day, in legend order; the hours format reads 12.5 h" do
    html = admin_columns(dates(3), [ { name: "Sent", values: [ 2, 0, 6 ] }, { name: "Approved", values: [ 1, 0, 3 ] } ], label: "x")
    assert_equal %w[2/1 6/3], texts(html).map(&:text)
    hours = admin_columns(dates(2), [ { name: "Hours", values: [ 12.5, 0.4 ] } ], label: "x", on_bar: ->(amount) { "#{admin_compact_number(amount)} h" })
    assert_equal [ "12.5 h", "0.4 h" ], texts(hours).map(&:text)
  end

  test "ten thousand sign-ups on 28 slots still produce finite figures" do
    html = admin_columns(dates(28), [ { name: "x", values: Array.new(28) { |i| (i + 1) * 12_345 } } ], label: "x")
    assert_equal 28, texts(html).size
    assert_no_match(/NaN|Infinity/, html)
  end
end
