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
    assert_equal [ 44.4, 44.4, 11.1 ], rest.map { |rect| rect["height"].to_f }
    assert_equal [ 11.1, 44.4, 11.1 ], solid.map { |rect| rect["height"].to_f }
    assert(solid.all? { |rect| rect["class"].include?("admin-tone-1") })
    assert_no_match(/admin-chart__bar--today/, html)
  end

  test "by_now is clamped to the day's value and every bar's title says both numbers" do
    html = by_now_chart([ 5, 20 ], [ 9, 3 ])
    solid = rects(html).reject { |rect| rect["class"].include?("admin-chart__bar--rest") }
    assert_equal [ 11.1, 6.66 ], solid.map { |rect| rect["height"].to_f }, "9 on a day of 5 is drawn as 5"
    titles = Nokogiri::HTML.fragment(html).css("rect title").map(&:text).uniq
    assert_includes titles, "Sun 1 Nov: 5 active, 5 by 14:05 EST"
    assert_includes titles, "Mon 2 Nov (so far): 20 active, 3 by 14:05 EST"
  end

  # A 100-person scale: the plot gives 0.74 * 96 = 71 px, so 1 person is 0.71 px; the solid part holds a line of text from about 28 people (20 px), and the
  # faded part has room (18 px) for one from a gap of about 25 people.
  def numbers(day, now, others: [ 100, 50 ]) = Nokogiri::HTML.fragment(by_now_chart([ day, *others ], [ now, *others ])).css("text.admin-chart__value")

  def by_now_text(day, now) = numbers(day, now).find { |node| node["class"].include?("--by-now") }

  test "a tall solid part holds its number inside, in white on the bar" do
    text = by_now_text(100, 60)
    assert_equal "60", text.text
    assert_includes text["class"], "admin-chart__value--inside"
    assert_includes text["class"], "admin-tone-1"
    assert_equal "1.2em", text["dy"]
    assert_equal "#{(100 - 60 * 0.74).round(2)}%", text["y"], "just under the solid's top edge"
  end

  test "a short solid part with room above it keeps its number just above the solid, in the dark halo style" do
    text = by_now_text(100, 20) # solid 14 px, faded 57 px
    assert_equal "20", text.text
    assert_not_includes text["class"], "inside"
    assert_equal "-0.4em", text["dy"]
    assert_equal "#{(100 - 20 * 0.74).round(2)}%", text["y"]
  end

  test "a short bar with no room either way stacks the two numbers: the day's number is lifted a line above the by-now number" do
    html = by_now_chart([ 100, 10, 8 ], [ 100, 4, 3 ]) # day 2: 10 -> 4, faded gap 4 px, solid 3 px
    all = Nokogiri::HTML.fragment(html).css("text.admin-chart__value")
    day = all.find { |node| node.text == "10" }
    by_now = all.find { |node| node.text == "4" }
    assert_equal "-0.4em", by_now["dy"]
    assert_operator day["dy"].delete("-em").to_f, :>, 0.4, "the day's number is higher than a plain one"
    # Both baselines in px above the plot floor: the day's number clears the by-now number's top by a few px.
    plot = ->(node) { (100 - node["y"].delete("%").to_f) / 100 * 96 - (0 - node["dy"].delete("em").to_f * 12) * -1 }
    assert_operator plot.call(day) - plot.call(by_now), :>=, AdminChartHelper::LABEL_LINE_PX - 0.1 # y is rounded to 0.01%
  end

  test "the by-this-time number is written on every unequal day (zero included) and not on equal days or today" do
    values = [ 100, 100, 40, 12, 9 ]
    by = [ 80, 100, 0, 11, 9 ]
    html = admin_columns(dates(5), [ { name: "People", values: values, by_now: by } ], label: "x", by_label: "14:05 EST")
    extra = Nokogiri::HTML.fragment(html).css("text.admin-chart__value--by-now").map(&:text)
    assert_equal %w[80 0 11], extra, "day 2 is equal and day 5 is today: no second number"
    assert_equal 5, texts(html).size - extra.size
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
