# The geometry of the onboarding funnel's "river" on /admin: one SVG a column, each drawn in its own 100 x 160 box (the column fills the width, the
# box stretches with it), so a column never has to line up with anything outside itself. A step's count sets the river's height, centred, flat across
# the middle of its column; between two columns the edge is a cubic S-curve that meets at the column boundary, so the two halves join exactly.
# Heights are of the widest step (the same rule as the rows' shares), so a step that outnumbers the first never overflows the box, and a funnel of all
# zeros has no height at all (the view draws a baseline). Pure numbers in, path strings out: no names, no database.
class FunnelRiver
  WIDTH = 100
  HEIGHT = 160
  CENTER = HEIGHT / 2.0
  MAX_HALF = CENTER - 4 # a little air above and below the widest step
  FLAT_FROM = 20
  FLAT_TO = WIDTH - FLAT_FROM

  attr_reader :counts

  def initialize(counts)
    @counts = counts.map { |count| [ Integer(count), 0 ].max }
  end

  def size = counts.size
  def widest = counts.max.to_i
  def empty? = widest.zero?

  # Half the river's height at column i, in box units: nothing for 0, never less than a visible sliver for anyone.
  def half(index)
    count = counts.fetch(index)
    return 0.0 if count.zero? || empty?

    [ count * MAX_HALF / widest, 0.75 ].max
  end

  # Percent of the widest step (so never above 100, and nil when there is nothing to compare with).
  def share(index) = empty? ? nil : (counts.fetch(index) * 100.0 / widest)

  # Percent of the step before that kept going, capped at 100 (a step can be reached without the one before it); nil for the first step or when the
  # step before it is empty.
  def kept(index)
    return if index.zero?

    previous = counts.fetch(index - 1)
    previous.zero? ? nil : [ counts.fetch(index) * 100.0 / previous, 100.0 ].min.round(1)
  end

  # People who were at the step before and not at this one (never below zero).
  def lost(index) = index.zero? ? 0 : [ counts.fetch(index - 1) - counts.fetch(index), 0 ].max

  # The closed shape of column i. The curve is one cubic between (-20, a) and (20, b) split at its middle, so these are its halves.
  def path(index)
    h = half(index)
    before = index.zero? ? h : half(index - 1)
    after = index == size - 1 ? h : half(index + 1)
    left_mid = (before + h) / 2.0
    right_mid = (h + after) / 2.0
    top = ->(offset) { n(CENTER - offset) }
    bottom = ->(offset) { n(CENTER + offset) }
    [
      "M0 #{top.(left_mid)}",
      "C5 #{top.((before + 3 * h) / 4.0)} 10 #{top.(h)} #{FLAT_FROM} #{top.(h)}",
      "L#{FLAT_TO} #{top.(h)}",
      "C90 #{top.(h)} 95 #{top.((3 * h + after) / 4.0)} #{WIDTH} #{top.(right_mid)}",
      "L#{WIDTH} #{bottom.(right_mid)}",
      "C95 #{bottom.((3 * h + after) / 4.0)} 90 #{bottom.(h)} #{FLAT_TO} #{bottom.(h)}",
      "L#{FLAT_FROM} #{bottom.(h)}",
      "C10 #{bottom.(h)} 5 #{bottom.((before + 3 * h) / 4.0)} 0 #{bottom.(left_mid)}",
      "Z"
    ].join(" ")
  end

  private

  def n(value) = value.round(2).to_s.sub(/\.0\z/, "")
end
