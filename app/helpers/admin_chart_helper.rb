# Small charts for the admin dashboard, drawn as SVG. The page's content security policy refuses inline `style` attributes, so a bar's height cannot
# be a style: it is a geometry attribute of an SVG shape, which the policy does not touch. The bars stretch to the width they are given
# (preserveAspectRatio none, so text cannot live in that SVG); a second SVG with no viewBox lies over it and holds each bar's number as a <text>
# positioned in percent. Every number a chart shows is also in its title, in the heading above it, or in a list beside it.
module AdminChartHelper
  COLUMN_HEIGHT = 60
  COLUMN_SLOT = 10
  # A split's parts after this many are folded into one grey "Other".
  SPLIT_PARTS = 5
  # The tallest bar stops here (of COLUMN_HEIGHT), leaving room above it for its number.
  BAR_SCALE = 0.74
  # Roughly the width of one character of a bar's number at the label size, and its padding, in px. A slot is never narrower than its longest number
  # plus the padding (and never under MIN_SLOT_PX), so every number fits side by side; a chart that needs more than the room it has scrolls sideways.
  VALUE_CHAR_PX = 7.2
  VALUE_PAD_PX = 6
  MIN_SLOT_PX = 22
  # The plot is 6rem tall (admin_dashboard.css) and a bar's number is 0.75rem text (a text box is about 17px tall: 13px above its baseline and 4px below), in px
  # at the 16px root. In a chart with a by-this-time series every bar reads the same way: the day's number above the bar (dark), and the by-this-time number
  # INSIDE the solid part (white). The only way to hold a number inside a part is to draw the part tall enough, so in such a chart there is a FLOOR on drawn
  # heights, and below it heights stop being to scale (the numbers and titles always say the true figures):
  #   SOLID_FLOOR_PX   a solid part holding a number is at least this tall (a text box plus air);
  #   SLIVER_PX        a day's bar is at least this much taller than its solid part, so the faded rest of the day still shows;
  #   ZERO_FLOOR_PX    a day with people but none yet by then has no solid to hold its "0", so the faded bar is at least this tall to contain it.
  # An equal day and today (one number, all solid) get the solid floor plus the sliver, so a small one never looks shorter than a smaller unequal day beside it.
  # The bars are drawn in the 6rem SVG minus its 2px bottom border (PLOT_PX); the numbers' SVG is the whole 6rem (VALUES_PX), and its y is a percent of that.
  PLOT_PX = 94.0
  VALUES_PX = 96.0
  SOLID_FLOOR_PX = 20.0
  SLIVER_PX = 3.0
  ZERO_FLOOR_PX = 20.0
  # The width a bar needs per character of a number written inside it (a bar is BAR_SHARE of its slot).
  BAR_SHARE = (COLUMN_SLOT - 2.0) / COLUMN_SLOT

  # Columns, one slot a day, one bar a series in the slot (one or two series). `dates` are the days, oldest first and the last is today (still
  # filling in, so it is drawn lighter); `series` is [{ name:, values: [numbers], tone: 1..N }], the values aligned with the dates; `unit` and `format` say
  # how a value reads in its tooltip ("people", ->(value) { admin_hours(value) }).
  # Two series: each bar has its own number, and a day where both are zero has one "0" centered on its slot.
  # `on_bar` is how a number reads on its bar (admin_compact_number by default; pass a lambda for another format). Every day has its
  # number, zero included.
  # A series may carry `by_now:` (values aligned with the dates, never above the full-day value): how much of each day's value was there by a point in the
  # day (the same time of day on every date), named `by_label` ("14:05 EST"). Each bar is then the whole day drawn faded with a solid part of the same tone
  # from the baseline up to that figure, and today's bar is solid (all of today so far IS "by now"), so the "today" fade is not also put on it. The by-now
  # number is written inside the solid part of every day where it differs from the day's number (not today); see by_now_geometry for the drawn heights.
  def admin_columns(dates, series, label:, unit: "", format: ->(value) { number_with_delimiter(value) }, on_bar: method(:admin_compact_number), by_label: nil)
    top = [ series.flat_map { |one| one[:values] }.max.to_f, 1 ].max
    width = COLUMN_SLOT * dates.size
    bar = (COLUMN_SLOT - 2.0) / series.size
    shapes = dates.each_with_index.flat_map do |date, index|
      series.each_with_index.flat_map do |one, which|
        value = one[:values][index].to_f
        height = (value / top * COLUMN_HEIGHT * BAR_SCALE).round(2)
        by_now = by_now_value(one, index)
        geometry = by_now_geometry(one, index, dates.size - 1, top)
        height = (geometry[:full] * COLUMN_HEIGHT / PLOT_PX).round(2) if geometry
        so_far = " (so far)" if index == dates.size - 1
        words = by_now ? "#{format.call(one[:values][index])} #{unit}, #{format.call(by_now)} by #{by_label}" : "#{format.call(one[:values][index])} #{unit}"
        title = "#{date.strftime('%a %-d %b')}#{so_far}: #{words}".squish
        x = (index * COLUMN_SLOT + 1 + which * bar).round(2)
        wide = (bar - (series.size > 1 ? 0.4 : 0)).round(2)
        tone = "admin-tone-#{one[:tone] || 1}"
        if by_now
          solid = geometry ? (geometry[:solid] * COLUMN_HEIGHT / PLOT_PX).round(2) : 0.0
          [ tag.rect(tag.title(title), x: x, y: (COLUMN_HEIGHT - height).round(2), width: wide, height: height, class: class_names("admin-chart__bar", "admin-chart__bar--rest", tone)),
            tag.rect(tag.title(title), x: x, y: (COLUMN_HEIGHT - solid).round(2), width: wide, height: solid, class: class_names("admin-chart__bar", tone)) ]
        else
          tag.rect(tag.title(title), x: x, y: (COLUMN_HEIGHT - height).round(2), width: wide, height: height,
                   class: class_names("admin-chart__bar", tone, "admin-chart__bar--today": index == dates.size - 1))
        end
      end
    end
    summary = "#{label}, #{dates.first.strftime('%-d %b')} to #{dates.last.strftime('%-d %b')}: peak #{format.call(series.flat_map { |one| one[:values] }.max.to_i)} #{unit}".squish
    slot_px = column_slot_px(dates.size, series, on_bar)
    # The sizer's width attribute is the least width the plot can have (the stylesheet stretches the plot to the card when the card is wider); the CSP allows it where it refuses `style`.
    sizer = tag.svg(nil, width: (slot_px * dates.size).round, height: 0, class: "admin-chart__sizer", "aria-hidden": "true", focusable: "false")
    bars = tag.svg(safe_join(shapes), viewBox: "0 0 #{width} #{COLUMN_HEIGHT}", preserveAspectRatio: "none", class: "admin-chart__svg", role: "img", "aria-label": summary, focusable: "false")
    tag.div(tag.div(safe_join([ sizer, bars, admin_column_snaps(dates.size), admin_column_values(dates.size, series, top, on_bar) ]), class: "admin-chart__plot"), class: "admin-chart__scroll")
  end

  # The by-this-time figure of a series on day `index`, never above the day's value; nil when the series has none.
  def by_now_value(one, index)
    return unless one[:by_now]

    [ one[:by_now][index].to_i, one[:values][index].to_i ].min
  end

  # The drawn heights, in px of the plot, of one day of a series that has by-this-time figures, and where its by-now number goes; nil for a series without them
  # and for a day nobody was active (nothing is drawn). `kind` is :inside (an unequal day: by-now of 1 or more, written inside its solid part), :zero (people
  # but none yet by then: a "0" in the dark halo at the baseline, inside the faded bar) or :single (today and equal days: one number above an all-solid bar).
  # To scale (BAR_SCALE of the plot for the tallest value) above the floors described at the top of the file; see them for why heights below it are not.
  def by_now_geometry(one, index, last, top)
    by_now = by_now_value(one, index)
    value = one[:values][index].to_i
    return if by_now.nil? || value.zero?

    scale = BAR_SCALE * PLOT_PX / top
    if index == last || by_now == value
      floor = [ value * scale, SOLID_FLOOR_PX + SLIVER_PX ].max
      { kind: :single, full: floor, solid: floor }
    elsif by_now.zero?
      { kind: :zero, full: [ value * scale, ZERO_FLOOR_PX ].max, solid: 0.0 }
    else
      solid = [ by_now * scale, SOLID_FLOOR_PX ].max
      { kind: :inside, full: [ value * scale, solid + SLIVER_PX ].max, solid: solid }
    end
  end

  # What a day's slot says, as [[label, which-bar-or-nil]]: one number over each bar, or a single "0" centered on the slot when every bar of the day is zero.
  def column_labels(index, series, on_bar)
    return [ [ on_bar.call(0), nil ] ] if series.all? { |one| one[:values][index].to_f.zero? }

    series.each_with_index.map { |one, which| [ on_bar.call(one[:values][index]), which ] }
  end

  # The width one slot needs so that the longest number in the chart fits over its own bar, in px. A bar of a pair is a bit under half the slot wide.
  def column_slot_px(count, series, on_bar)
    longest = Array.new(count) { |index| column_labels(index, series, on_bar).map { |label, _| label.length }.max }.max.to_i
    own = longest * VALUE_CHAR_PX + VALUE_PAD_PX
    width = own * series.size / (series.size > 1 ? 0.9 : 1.0)
    # A by-this-time number may be written inside its bar, so the bar (BAR_SHARE of the slot) must hold it with a little air.
    inner = series.filter_map { |one| Array.new(count) { |index| on_bar.call(by_now_value(one, index)).length if one[:by_now] }.compact.max }.max
    width = [ width, (inner * VALUE_CHAR_PX + 4) / BAR_SHARE ].max if inner
    [ width, MIN_SLOT_PX ].max.ceil
  end

  # The same chart's numbers, in an SVG that is not stretched: each day's slot has one <text> per bar (one over each bar of a pair), or one "0" centered on the slot
  # when the day is empty. x and y are percents of the chart, so they follow the bars at any width. Hidden from screen readers (aria-hidden): the same figures are
  # in the summary and in each bar's title.
  def admin_column_values(count, series, top, on_bar)
    width = (COLUMN_SLOT * count).to_f
    bar = (COLUMN_SLOT - 2.0) / series.size
    last = count - 1
    texts = (0...count).flat_map do |index|
      column_labels(index, series, on_bar).map do |label, which|
        centre = which ? index * COLUMN_SLOT + 1 + which * bar + (bar - (series.size > 1 ? 0.4 : 0)) / 2 : (index + 0.5) * COLUMN_SLOT
        tall = which ? series[which][:values][index].to_f : 0.0
        geometry = which && by_now_geometry(series[which], index, last, top)
        y = geometry ? (PLOT_PX - geometry[:full]) / VALUES_PX * 100.0 : 100.0 - tall / top * 100.0 * BAR_SCALE
        tag.text(label, x: "#{(centre / width * 100).round(2)}%", y: "#{y.round(2)}%", dy: "-0.4em", "text-anchor": "middle", class: "admin-chart__value")
      end
    end
    texts += (0...count).flat_map do |index|
      series.each_with_index.filter_map do |one, which|
        geometry = by_now_geometry(one, index, last, top)
        next unless geometry && %i[inside zero].include?(geometry[:kind])

        centre = index * COLUMN_SLOT + 1 + which * bar + (bar - (series.size > 1 ? 0.4 : 0)) / 2
        inside = geometry[:kind] == :inside
        tag.text(on_bar.call(by_now_value(one, index)), x: "#{(centre / width * 100).round(2)}%", y: "#{((PLOT_PX - geometry[:solid]) / VALUES_PX * 100.0).round(2)}%",
                 dy: inside ? "1.2em" : "-0.4em", "text-anchor": "middle",
                 class: class_names("admin-chart__value", "admin-chart__value--by-now", "admin-chart__value--inside": inside, "admin-tone-#{one[:tone] || 1}": inside))
      end
    end
    tag.svg(safe_join(texts), class: "admin-chart__values", "aria-hidden": "true", focusable: "false")
  end

  # One empty marker per slot, spread over the plot: the scroll container snaps to them, so a chart that scrolls always rests on a whole day at its left edge.
  def admin_column_snaps(count) = tag.div(safe_join(Array.new(count) { tag.span(class: "admin-chart__snap") }), class: "admin-chart__snaps", "aria-hidden": "true")

  # 950 as 950, 1,234 as 1.2k, 12,345 as 12k, 1,234,567 as 1.2M; one decimal under 100 when the number has one (12.5), none above.
  def admin_compact_number(number)
    amount = number.to_f
    return "0" if amount.zero?

    plain = ->(figure, digits) { figure.round(digits).to_s.sub(/\.0\z/, "") }
    if amount >= 1_000_000 then "#{plain.call(amount / 1_000_000, 1)}M"
    elsif amount >= 10_000 then "#{(amount / 1000).round}k"
    elsif amount >= 1000 then "#{plain.call(amount / 1000, 1)}k"
    elsif amount >= 100 then amount.round.to_s
    else plain.call(amount, 1)
    end
  end

  # A line of percentages (0 to 100) across `points` ([value or nil]); gaps (nil) break the line. Each point has a title with its `labels` entry.
  def admin_line(points, labels, label:)
    step = 100.0 / [ points.size - 1, 1 ].max
    runs = points.each_with_index.chunk_while { |(a, _), (b, _)| !a.nil? && !b.nil? }.reject { |run| run.first.first.nil? }
    lines = runs.map do |run|
      tag.polyline(points: run.map { |value, index| "#{(index * step).round(2)},#{(COLUMN_HEIGHT - value.clamp(0, 100) * COLUMN_HEIGHT / 100.0).round(2)}" }.join(" "), class: "admin-chart__line")
    end
    titles = points.each_with_index.map do |value, index|
      next if value.nil?

      tag.rect(tag.title("#{labels[index]}: #{value.round}%"), x: (index * step - step / 2).round(2), y: 0, width: step.round(2), height: COLUMN_HEIGHT, class: "admin-chart__hit")
    end
    tag.svg(safe_join(lines + titles.compact), viewBox: "0 0 100 #{COLUMN_HEIGHT}", preserveAspectRatio: "none", class: "admin-chart__svg", role: "img", "aria-label": label, focusable: "false")
  end

  # A stacked bar of `parts` ([{ label:, count: }], any order): the biggest few, then the rest as one grey part. Returns [svg, rows] where each row
  # is { label:, count:, percent:, tone: } for the legend beside it. A split of nobody is an empty bar and no rows.
  # A part may name its own `tone:` and `by_size: false` keeps the parts in the order given (stages, which have a fixed color and a fixed order);
  # by default the biggest part comes first and the tones run 1, 2, 3 in that order.
  def admin_split(parts, label:, by_size: true)
    total = parts.sum { |part| part[:count] }
    ordered = parts.select { |part| part[:count].positive? }
    ordered = ordered.sort_by { |part| -part[:count] } if by_size
    shown = ordered.first(SPLIT_PARTS)
    rest = ordered.drop(SPLIT_PARTS)
    rows = shown.each_with_index.map { |part, index| part.merge(tone: part[:tone] || index + 1) }
    rows << { label: "Other (#{rest.size})", count: rest.sum { |part| part[:count] }, tone: 0 } if rest.any?
    rows.each { |row| row[:percent] = total.zero? ? 0 : (row[:count] * 100.0 / total) }
    offset = 0.0
    shapes = rows.map do |row|
      rect = tag.rect(tag.title("#{row[:label]}: #{number_with_delimiter(row[:count])} (#{number_with_precision(row[:percent], precision: 1, strip_insignificant_zeros: true)}%)"),
                      x: offset.round(3), y: 0, width: row[:percent].round(3), height: 12, class: "admin-split__part admin-tone-#{row[:tone]}")
      offset += row[:percent]
      rect
    end
    svg = tag.svg(safe_join(shapes), class: "admin-split__svg", role: "img", "aria-label": label, focusable: "false", preserveAspectRatio: "none", viewBox: "0 0 100 12")
    [ svg, rows ]
  end
end
