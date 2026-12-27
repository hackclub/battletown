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

  # ---- by_now: the day's bar faded with a solid part up to the by-this-time figure ----

  def rects(html) = Nokogiri::HTML.fragment(html).css("rect.admin-chart__bar")

  def by_now_chart(values, by_now) = admin_columns(dates(values.size), [ { name: "People", values: values, by_now: by_now, tone: 1 } ], label: "x", unit: "active", by_label: "14:05 EST")

  test "by_now draws each day faded with a solid part of the same tone up to the figure, and today is solid, not also faded" do
    html = by_now_chart([ 40, 40, 10 ], [ 10, 40, 10 ])
    bars = rects(html)
    assert_equal 6, bars.size
    rest = bars.select { |rect| rect["class"].include?("admin-chart__bar--rest") }
    solid = bars.reject { |rect| rect["class"].include?("admin-chart__bar--rest") }
    assert_equal 3, rest.size
    assert_equal 3, solid.size
    assert_equal [ 44.4, 44.4, 14.68 ], rest.map { |rect| rect["height"].to_f }
    assert_equal [ 12.77, 44.4, 14.68 ], solid.map { |rect| rect["height"].to_f }
    assert(solid.all? { |rect| rect["class"].include?("admin-tone-1") })
    assert_no_match(/admin-chart__bar--today/, html)
  end

  test "by_now is clamped to the day's value and every bar's title says both numbers" do
    html = by_now_chart([ 5, 20 ], [ 9, 3 ])
    solid = rects(html).reject { |rect| rect["class"].include?("admin-chart__bar--rest") }
    assert_equal [ 14.68, 44.4 ], solid.map { |rect| rect["height"].to_f }, "9 on a day of 5 is drawn as 5"
    titles = Nokogiri::HTML.fragment(html).css("rect title").map(&:text).uniq
    assert_includes titles, "Sun 1 Nov: 5 active, 5 by 14:05 EST"
    assert_includes titles, "Mon 2 Nov (so far): 20 active, 3 by 14:05 EST"
  end

  # 100-person scale: 1 person is 0.74 * 96 / 100 = 0.71 px of plot. Floors: solid 20 px, sliver 3 px, zero-by 20 px.
  def chart_html(pairs, count: pairs.size) = admin_columns(dates(count), [ { name: "People", values: pairs.map(&:first), by_now: pairs.map(&:last), tone: 1 } ], label: "x", unit: "active", by_label: "14:05 EST")

  def drawn(html) = Nokogiri::HTML.fragment(html).css("svg.admin-chart__svg rect.admin-chart__bar").map { |rect| [ rect["class"].include?("--rest"), rect["height"].to_f * 94 / 60 ] }

  def value_texts(html) = Nokogiri::HTML.fragment(html).css("text.admin-chart__value")

  test "every unequal day with people by then has its by-now number inside its solid part, in white, and its total above the bar" do
    html = chart_html([ [ 100, 60 ], [ 100, 5 ], [ 50, 40 ], [ 30, 30 ] ])
    inside = value_texts(html).select { |node| node["class"].include?("--inside") }
    assert_equal %w[60 5 40], inside.map(&:text), "the equal day has no second number"
    assert(inside.all? { |node| node["dy"] == "1.2em" && node["class"].include?("admin-tone-1") })
    assert_equal 4 + 3, value_texts(html).size
  end

  test "a short solid part is drawn tall enough to hold its number, with a faded sliver above it" do
    html = chart_html([ [ 100, 60 ], [ 100, 3 ], [ 20, 1 ], [ 5, 5 ] ]) # the last is today
    rest, solid = drawn(html).partition(&:first).map { |list| list.map(&:last) }
    assert_in_delta 20.0, solid[1], 0.1, "3 of 100 is 2 px to scale: drawn at the 20 px floor"
    assert_in_delta 20.0, solid[2], 0.1
    assert_operator rest[2], :>=, solid[2] + AdminChartHelper::SLIVER_PX - 0.1, "a day that ended higher still shows a sliver of faded bar"
    assert_in_delta 69.56, rest[0], 0.2, "above the floors everything is to scale"
    assert_in_delta 0.6 * 69.56, solid[0], 0.2
  end

  test "an equal day and today are all solid, with the floor plus the sliver as the least height" do
    html = chart_html([ [ 100, 50 ], [ 2, 2 ], [ 3, 3 ] ])
    rest, solid = drawn(html).partition(&:first).map { |list| list.map(&:last) }
    assert_in_delta 23.0, rest[1], 0.1
    assert_in_delta 23.0, solid[1], 0.1
    assert_in_delta 23.0, rest[2], 0.1, "today too"
    assert_equal %w[100 2 3 50], value_texts(html).map(&:text), "one number each for the equal day and today"
  end

  test "people but none by then: the 0 sits at the baseline in the dark halo, inside a faded bar tall enough to hold it" do
    html = chart_html([ [ 100, 50 ], [ 4, 0 ], [ 60, 0 ], [ 9, 9 ] ])
    rest, solid = drawn(html).partition(&:first).map { |list| list.map(&:last) }
    assert_in_delta 20.0, rest[1], 0.1
    assert_in_delta 0.0, solid[1], 0.01
    zeros = value_texts(html).select { |node| node.text == "0" }
    assert_equal 2, zeros.size
    assert(zeros.all? { |node| node["y"] == "97.92%" && node["dy"] == "-0.4em" && !node["class"].include?("--inside") })
  end

  test "a day nobody was active on draws no bar and says one 0" do
    html = chart_html([ [ 100, 50 ], [ 0, 0 ], [ 9, 9 ] ])
    assert_equal [ 0.0, 0.0 ], drawn(html).each_slice(2).to_a[1].map(&:last), "no bar for the empty day"
    assert_equal 1, value_texts(html).count { |node| node.text == "0" }
  end

  test "drawn heights never go out of order by more than the sliver, and every number stays inside the plot" do
    totals = [ 100, 3, 2, 1, 30, 9, 40, 5, 7, 12 ]
    pairs = totals.each_with_index.map { |total, i| [ total, [ 0, 1, total, 2, total / 2 ][i % 5].clamp(0, total) ] }
    html = chart_html(pairs + [ [ 20, 20 ] ])
    heights = drawn(html).each_slice(2).map { |rest, solid| [ rest.last, solid.last ] }
    values = pairs + [ [ 20, 20 ] ]
    values.each_index do |i|
      values.each_index do |j|
        next unless values[i].first > values[j].first

        assert_operator heights[i].first, :>=, heights[j].first - AdminChartHelper::SLIVER_PX - 0.1, "total #{values[i].first} drawn shorter than #{values[j].first}"
        next unless values[i].last >= 1 && values[j].last >= 1 && values[i].last > values[j].last

        assert_operator heights[i].last, :>=, heights[j].last - AdminChartHelper::SLIVER_PX - 0.1, "solid of by-now #{values[i].last} drawn shorter than that of #{values[j].last}"
      end
    end
    tallest_top_px = 94 - heights.map(&:first).max
    assert_operator tallest_top_px, :>=, 94 * (1 - AdminChartHelper::BAR_SCALE) - 0.1
    assert_operator tallest_top_px, :>=, 17, "room for the tallest bar's number above it"
  end

  test "a three-digit by-now number fits inside its bar: the slot widens for it" do
    narrow = column_slot_px(3, [ { values: [ 50, 40, 30 ], by_now: [ 10, 10, 10 ] } ], method(:admin_compact_number))
    wide = column_slot_px(3, [ { values: [ 250, 240, 230 ], by_now: [ 210, 200, 190 ] } ], method(:admin_compact_number))
    assert_operator wide, :>=, ((3 * AdminChartHelper::VALUE_CHAR_PX + 4) / AdminChartHelper::BAR_SHARE).floor
    assert_operator wide, :>, narrow
  end

  test "other charts' output has no by-this-time parts at all" do
    html = admin_columns(dates(3), [ { name: "People", values: [ 1, 2, 3 ] } ], label: "x")
    assert_no_match(/--rest|--by-now/, html)
    assert_equal 3, rects(html).size
    assert_match(/admin-chart__bar--today/, html)
  end
end
