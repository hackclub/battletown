# The geometry of the onboarding funnel's "river" on /admin: ONE shape across every step, drawn in a single box (WIDTH per step, HEIGHT tall) that the
# page stretches over the whole row, so there are no seams. A step's thickness is the square root of its count against the widest step (a straight
# scale makes everything after the first big step a hairline; the exact numbers are printed under each column), never thinner than a visible sliver
# for anyone, and centred. It is flat across the middle of each step's column; between two columns the edge is a cubic S-curve that crosses the
# column boundary. A funnel of all zeros has no thickness at all (the view draws a baseline). Pure numbers in, strings out: no names, no database.
class FunnelRiver
  WIDTH = 100 # box units a step
  HEIGHT = 160
  CENTER = HEIGHT / 2.0
  MAX_HALF = CENTER - 4 # a little air above and below the widest step
  MIN_FRACTION = 0.03 # of the widest step's thickness: someone who got there is always visible
  FLAT = 20 # box units either side of a column's middle that the edge stays flat

  attr_reader :counts

  def initialize(counts)
    @counts = counts.map { |count| [ Integer(count), 0 ].max }
  end

  def size = counts.size
  def width = size * WIDTH
  def widest = counts.max.to_i
  def empty? = widest.zero?

  # 0.0 for nobody, 1.0 for the widest step, the square root in between and never less than MIN_FRACTION for anyone.
  def fraction(index)
    count = counts.fetch(index)
    return 0.0 if count.zero? || empty?

    [ Math.sqrt(count.to_f / widest), MIN_FRACTION ].max
  end

  # Half the river's height at column i, in box units.
  def half(index) = fraction(index) * MAX_HALF

  # Percent of the widest step (so never above 100, and nil when there is nothing to compare with).
  def share(index) = empty? ? nil : counts.fetch(index) * 100.0 / widest

  # Percent of the step before that kept going, capped at 100 (a step can be reached without the one before it); nil for the first step or when the
  # step before it is empty.
  def kept(index)
    return if index.zero?

    previous = counts.fetch(index - 1)
    previous.zero? ? nil : [ counts.fetch(index) * 100.0 / previous, 100.0 ].min.round(1)
  end

  # People who were at the step before and not at this one (never below zero).
  def lost(index) = index.zero? ? 0 : [ counts.fetch(index - 1) - counts.fetch(index), 0 ].max

  # The x of a column's boundary with the next one.
  def boundary(index) = (index + 1) * WIDTH

  # The whole river as one closed shape: the top edge left to right, then the bottom edge right to left.
  def path
    top = [ "M0 #{n(y(0, -1))}" ] + run((0...size).to_a, -1, true)
    bottom = [ "L#{n(width)} #{n(y(size - 1, 1))}" ] + run((0...size).to_a.reverse, 1, false)
    (top + bottom + [ "Z" ]).join(" ")
  end

  private

  # Where column i's flat stretch starts and ends (the first reaches the left edge, the last the right one).
  def flat_from(index) = index.zero? ? 0 : index * WIDTH + FLAT
  def flat_to(index) = index == size - 1 ? width : (index + 1) * WIDTH - FLAT

  def y(index, sign) = CENTER + sign * half(index)

  # Along one edge through the given columns in order: flat across each, an S-curve (horizontal where it leaves and arrives) to the next.
  def run(order, sign, forward)
    order.each_with_index.flat_map do |index, position|
      from_x, to_x = forward ? [ flat_from(index), flat_to(index) ] : [ flat_to(index), flat_from(index) ]
      commands = [ "L#{n(to_x)} #{n(y(index, sign))}" ]
      following = order[position + 1]
      if following
        next_x = forward ? flat_from(following) : flat_to(following)
        mid = (to_x + next_x) / 2.0
        commands << "C#{n(mid)} #{n(y(index, sign))} #{n(mid)} #{n(y(following, sign))} #{n(next_x)} #{n(y(following, sign))}"
      end
      commands
    end
  end

  def n(value) = value.round(2).to_s.sub(/\.0\z/, "")
end
