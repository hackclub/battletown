require "test_helper"

# Where the circles on the boss stage rest and how far they lunge (dashboard.css, `.stage__fan--pN`). The stage is laid out from Armand's sketch:
# you (place 0) stand in front of the boss's feet, bigger; everybody else is in two clusters at the boss's feet, the odd places on the left and the
# even ones on the right, overlapping a little but never hiding each other, never over the middle of the picture. The lunge stops before the
# middle. A place is a point on the picture box (`.stage__ring`: --x, --y in percent of its width and height) pushed away by --nx and --ny rings,
# so the numbers can be checked without a browser, with the box taken at the smallest sizes the stylesheet gives it.
class FighterRingTest < ActiveSupport::TestCase
  CSS = Rails.root.join("app/assets/stylesheets/dashboard.css").read
  REM = 16.0
  KEYS = %i[x y nx ny nd tx ty qx qy].freeze

  # The boxes ([width, height] in rem): the phone box is 14rem wide, from 48rem up it is 26rem wide at the narrowest and grows with the window.
  BOXES = { phone: [ 14, 14 ], desktop: [ 26, 20 ], wide: [ 44, 30 ] }.freeze
  # Two circles of the biggest band may overlap by this share of a diameter at most (a cluster overlaps a little; nobody is hidden).
  MOST_OVERLAP = 0.5

  def rem(text) = text.to_f * REM

  def parse(body) = body.scan(/--(\w+):\s*(-?[\d.]+)%?;/).to_h { |name, value| [ name.to_sym, value.to_f ] }

  # The places, as numbers: place 0 is you, 1 to 12 everybody else.
  def slots
    @slots ||= CSS.scan(/^\.stage__fan--p(\d+)\s*\{([^}]*)\}/).to_h do |number, body|
      [ number.to_i, { x: 0, y: 0, nx: 0, ny: 0, nd: 1, tx: 1, ty: 0, qx: 0, qy: 1 }.merge(parse(body)) ]
    end
  end

  def others = slots.reject { |number, _| number.zero? }

  def arena(layout)
    block = layout == :phone ? CSS[/^\.stage__arena \{[^}]*\}/] : CSS[/@media \(min-width: 48rem\) \{ \.stage__arena \{([^}]*)\}/, 1]
    %i[size_max ring].to_h { |name| [ name, rem(block[/--#{name.to_s.tr('_', '-')}:\s*([\d.]+)rem/, 1]) ] }
  end

  # The sizes of the five bands, in px.
  def sizes(layout)
    block = layout == :phone ? CSS : CSS[/@media \(min-width: 48rem\) \{\s*\.stage__fan--s1.*?\n\}/m]
    (1..5).map { |band| rem(block[/\.stage__fan--s#{band} \{ --size: ([\d.]+)rem/, 1]) }
  end

  # Your size in px, on a phone and from 48rem up.
  def you(layout)
    block = layout == :phone ? CSS[/^\.stage__fan--p0 \s*\{([^}]*)\}/, 1] : CSS[/@media \(min-width: 48rem\) \{ \.stage__fan--p0 \{([^}]*)\}/, 1]
    rem(block[/--size:\s*([\d.]+)rem/, 1])
  end

  def layout_of(box) = box == :phone ? :phone : :desktop

  def centre(slot, width, height, ring) = [ (slot[:x] / 100 * width) + (slot[:nx] * ring), (slot[:y] / 100 * height) + (slot[:ny] * ring) ]

  def each_box
    BOXES.each do |box, (width_rem, height_rem)|
      layout = layout_of(box)
      yield box, layout, arena(layout), width_rem * REM, height_rem * REM
    end
  end

  test "there is one place for every circle the stage draws, and one for you" do
    assert_equal (0..Bosses::Fighters::LIMIT).to_a, slots.keys.sort
    slots.each_value { |slot| assert_empty KEYS - slot.keys }
  end

  test "the stylesheet gives the picture box the sizes this test assumes, and the arena is made for the biggest circle" do
    assert_includes CSS, "inline-size: min(100%, 14rem); min-block-size: 14rem; }"
    assert_includes CSS, ".stage__ring { inline-size: min(100%, clamp(26rem, 30vw, 44rem)); min-block-size: 20rem; }"
    %i[phone desktop].each do |layout|
      assert_operator arena(layout)[:size_max], :>=, sizes(layout).max, "#{layout}: the arena is made for the biggest band"
      assert_operator you(layout), :>, sizes(layout).max, "#{layout}: you are bigger than anybody else"
    end
  end

  test "the odd places are the left cluster and the even ones the right, and neither covers the middle of the picture" do
    each_box do |box, _layout, one, width, height|
      others.each do |number, slot|
        x, = centre(slot, width, height, one[:ring])
        radius = one[:size_max] / 2
        if number.odd?
          assert_operator x + radius, :<=, 0.5 * width, "#{box}: place #{number} (left) reaches past the middle"
        else
          assert_operator x - radius, :>=, 0.5 * width, "#{box}: place #{number} (right) reaches past the middle"
        end
        assert_operator height, :>, 0
      end
    end
  end

  test "the clusters stand at the boss's feet: in the lower half of the picture" do
    each_box do |box, _layout, one, _width, height|
      others.each do |number, slot|
        _, y = centre(slot, 100, height, one[:ring])
        assert_operator y, :>=, 0.5 * height, "#{box}: place #{number} is not at the feet"
      end
    end
  end

  test "you stand in front of the boss's feet, in the middle" do
    each_box do |box, layout, one, width, height|
      x, y = centre(slots[0], width, height, one[:ring])
      assert_in_delta width / 2, x, 0.5, "#{box}: you are centered"
      assert_operator y, :>=, 0.9 * height, "#{box}: you are down at the feet"
      assert_operator y - (you(layout) / 2), :>=, 0.5 * height, "#{box}: you do not climb the boss"
    end
  end

  test "circles in a cluster overlap a little but never hide each other, even with a circle of the biggest band in every place" do
    each_box do |box, _layout, one, width, height|
      points = others.transform_values { |slot| centre(slot, width, height, one[:ring]) }
      points.to_a.combination(2).each do |(first, a), (second, b)|
        assert_operator Math.hypot(a[0] - b[0], a[1] - b[1]), :>=, one[:size_max] * (1 - MOST_OVERLAP), "#{box}: places #{first} and #{second} sit almost on top of each other"
      end
    end
  end

  test "the clusters are staggered, not a rigid grid: a side has places at more than one distance from the box" do
    %i[odd even].each do |side|
      distances = others.select { |number, _| side == :odd ? number.odd? : number.even? }.values.map { |slot| slot[:nd] }
      assert_operator distances.uniq.size, :>=, 2, "#{side}: the cluster has an inner and an outer column"
    end
  end

  test "every place fights toward the boss, with a drift that goes across its way" do
    slots.each do |number, slot|
      assert_operator Math.hypot(slot[:tx], slot[:ty]), :<=, 1.2
      assert_operator (slot[:tx] * slot[:qx]) + (slot[:ty] * slot[:qy]), :<=, 0.3, "place #{number}: the drift does not go along the lunge"
      next if number.zero?

      inward = number.odd? ? 1 : -1
      assert_operator slot[:tx] * inward, :>=, 0.95, "place #{number}: the lunge points toward the middle"
    end
    assert_operator slots[0][:ty], :<=, -0.95, "you lunge up into the boss"
  end

  test "the lunge stops short of the middle in every place and every size band: a shipper nearly gets there, a steady pace jabs lighter" do
    top = Bosses::FighterMotion::STEPS[:la] - 1
    ship = CSS.match(/^\s*--reach: calc\(([\d.]+) \+ var\(--la\) \* ([\d.]+)\);/).captures.map(&:to_f)
    code = CSS.match(/^\.stage__fan--hit-code \{ --reach: calc\(([\d.]+) \+ var\(--la\) \* ([\d.]+)\); \}/).captures.map(&:to_f)
    ship_range = [ ship[0], ship[0] + (ship[1] * top) ]
    code_range = [ code[0], code[0] + (code[1] * top) ]

    assert_operator ship_range.last, :<, 1, "even the longest lunge ends before the end of its distance"
    assert_operator ship_range.first, :>=, 0.5
    assert_operator code_range.last, :<, ship_range.first + 0.01, "a steady pace never goes further than the shortest shipper"
    assert_operator code_range.first, :>, 0

    each_box do |box, layout, one, width, height|
      sizes(layout).each do |size|
        others.each do |number, slot|
          rest = centre(slot, width, height, one[:ring])
          gap = (slot[:nd] * one[:ring]) - (size / 2)
          assert_operator gap, :>, 0, "#{box}: place #{number} has free distance to lunge"
          far = [ rest[0] + (slot[:tx] * gap * ship_range.last), rest[1] + (slot[:ty] * gap * ship_range.last) ]
          if number.odd?
            assert_operator far[0] + (size / 2), :<=, 0.5 * width, "#{box}: place #{number}'s heaviest hit goes past the middle"
          else
            assert_operator far[0] - (size / 2), :>=, 0.5 * width, "#{box}: place #{number}'s heaviest hit goes past the middle"
          end
        end
        gap = (slots[0][:nd] * one[:ring]) - (size / 2)
        far_y = centre(slots[0], width, height, one[:ring]).last + (slots[0][:ty] * gap * ship_range.last)
        assert_operator far_y, :>=, 0.5 * height, "#{box}: your heaviest hit stays down at the feet"
      end
    end

    keyframes = CSS[/@keyframes stage-lunge \{.*?\n\}\n@keyframes stage-jab \{.*?\n\}\n/m]
    assert_not_nil keyframes
    assert_no_match(/--dir|--dy|--axis/, keyframes, "the old across-the-boss lunge is gone")
    assert_match(/var\(--gap\) \* var\(--reach\)/, keyframes, "the reach is a share of the free distance")
    assert_includes CSS, "--gap: calc(var(--nd) * var(--ring) - var(--fsize) / 2);"
  end

  test "the ring is the box the places and the lunge are measured from: the markup has it around the picture and the circles" do
    view = Rails.root.join("app/views/dashboard/_stage.html.erb").read
    assert_match(/<div class="stage__ring.*?<ul class="stage__crowd".*?<%= image_tag art_path.*?stage__art.*?<\/div>/m, view)
  end
end
