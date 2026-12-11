module Dashboard
  # The calendar's pace chart ("Coins to your prize"), worked out as plain numbers for an inline SVG, so the view has nothing to calculate and the picture needs no script
  # and no inline style: every coordinate is an attribute. It draws Dashboard::PrizePlan#chart, one line for each pace the calendar offers (PrizePlan#cards):
  #
  #   * the left edge is today at the coins they started the day with, the top is the price (a dashed line), the right edge is the program's last day (a dotted line);
  #   * a pace that gets the prize runs from today to the day it lands, where it meets the price (a dot, with the pace and the date); the pace the plan needs
  #     (Pace::Needed's result) is the :goal line, any other that gets there is :fast;
  #   * a pace that does not get there runs to the last day short of the price and is :slow.
  #
  # `description` is the same picture in words, for the text equivalent that sits next to the drawing: every line, with its pace and its date.
  class PaceChart
    WIDTH = 330
    HEIGHT = 215
    LEFT = 28       # x of today
    RIGHT = 310     # x of the program's last day
    PRICE_Y = 44    # y of the price line (the room above it is for the labels)
    BASE_Y = 186    # y of the floor
    FLOOR_SHARE = 0.25 # how far under where they are the floor sits, as a share of what is still to earn

    Line = Data.define(:minutes, :kind, :path, :end_x, :end_y, :label, :label_x, :label_y, :anchor, :words)
    Label = Data.define(:x, :y, :anchor, :text)

    attr_reader :start_x, :start_y, :price_y, :base_y, :end_x

    # `plan` is a Dashboard::PrizePlan, `prize_name` the prize's name.
    def self.for(plan, prize_name)
      chart = plan.chart
      new(plan, chart, prize_name) if chart
    end

    def initialize(plan, chart, prize_name)
      @plan = plan
      @chart = chart
      @prize_name = prize_name
      @days = [ chart.days_to_end, 1 ].max
      span = [ chart.price_coins - chart.start_coins, 1 ].max
      @floor = chart.start_coins - span * FLOOR_SHARE
      @start_x = LEFT
      @end_x = RIGHT
      @start_y = y_for(chart.start_coins)
      @price_y = PRICE_Y
      @base_y = BASE_Y
    end

    def view_box = "0 0 #{WIDTH} #{HEIGHT}"

    def start_coins = @chart.start_coins

    def price_coins = @chart.price_coins

    def ends_on = @plan.needed.ends_on

    # The labels around the frame: the prize and its price over the price line, today and the program's end under the floor, and where today starts.
    def labels
      @labels ||= [
        Label.new(x: fmt(LEFT), y: fmt(PRICE_Y - 7), anchor: "start", text: "#{truncate(@prize_name)} · #{price_coins} coins"),
        Label.new(x: fmt(LEFT), y: fmt(BASE_Y + 16), anchor: "start", text: "today"),
        (Label.new(x: fmt(RIGHT), y: fmt(BASE_Y + 16), anchor: "end", text: "program ends #{ends_on.strftime('%-d %b')}") if ends_on),
        Label.new(x: fmt(LEFT + 12), y: fmt(@start_y + 17), anchor: "start", text: "#{start_coins} coins at today's start")
      ].compact
    end

    # One Line for each pace the calendar offers, slowest first.
    def lines
      @lines ||= begin
        shown = @plan.cards.map(&:minutes)
        reaching = 0 # the labels of the lines that land stand on two rows, so neighbours do not overprint
        @chart.lines.select { |line| shown.include?(line.minutes) }.map do |line|
          kind = line.reaches ? (line.minutes == @plan.needed.minutes ? :goal : :fast) : :slow
          row = line.reaches ? (reaching += 1) % 2 : 0
          build(line, kind, row)
        end
      end
    end

    # The picture in words: where they are, the price, and for each line its pace and its day.
    def description
      sentences = [ "You started today at about #{start_coins} coins. The #{@prize_name} costs #{price_coins} coins." ]
      lines.each { |line| sentences << "#{line.words}." }
      sentences
    end

    private

    # Where a coin count falls, top to bottom.
    def y_for(coins) = BASE_Y - (coins - @floor).to_f / (price_coins - @floor) * (BASE_Y - PRICE_Y)

    def x_for(day) = LEFT + [ day, @days ].min.to_f / @days * (RIGHT - LEFT)

    def build(line, kind, stagger)
      pace = Dashboard::Duration.human(line.minutes * 60)
      if line.reaches
        x = x_for(line.stop_day)
        y = PRICE_Y
        label_x = x.clamp(LEFT + 24, RIGHT - 24)
        label_y = PRICE_Y - 22 - stagger * 13
        words = "At #{pace} a day you get it around #{line.eta_date.strftime('%-d %b')}"
        text = "#{short(line.minutes)} · #{line.eta_date.strftime('%-d %b')}"
        anchor = "middle"
      else
        x = RIGHT
        y = y_for([ start_coins + line.slope_per_day * @days, price_coins - 1 ].min)
        label_x = RIGHT - 6
        label_y = y - 14
        words = "At #{pace} a day you would not get it by #{ends_on ? ends_on.strftime('%-d %b') : 'the end of the program'}"
        text = "#{short(line.minutes)} · too slow"
        anchor = "end"
      end
      Line.new(minutes: line.minutes, kind: kind, path: "M#{fmt(@start_x)} #{fmt(@start_y)} L#{fmt(x)} #{fmt(y)}", end_x: fmt(x), end_y: fmt(y), label: text,
               label_x: fmt(label_x), label_y: fmt(label_y), anchor: anchor, words: words)
    end

    # "1h", "1h 30m", "45m".
    def short(minutes)
      hours, rest = minutes.divmod(60)
      [ ("#{hours}h" if hours.positive?), ("#{rest}m" if rest.positive?) ].compact.join(" ")
    end

    def truncate(text) = text.length > 22 ? "#{text[0, 21].strip}…" : text

    def fmt(number) = format("%.1f", number)
  end
end
