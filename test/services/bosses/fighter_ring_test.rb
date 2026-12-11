require "test_helper"

# Where the circles on the boss stage stand (dashboard.css, `.stage__fan--pN`): you (place 0) in front of the boss's feet, everybody else in two groups on
# the grass, the odd places on the left and the even ones on the right. A place is a point on the picture box (`.stage__ring`: --x, --y) moved by whole
# steps of --u (--nx, --ny), and every size is a share of --u, so what matters is checked here without a browser: the steps between places are larger than
# the biggest circle, so no two can overlap. The overlap in a real browser, with the idle bob, is checked by test/system/boss_stage_layout_test.rb.
class FighterRingTest < ActiveSupport::TestCase
  CSS = Rails.root.join("app/assets/stylesheets/dashboard.css").read
  JS = Rails.root.join("app/javascript/controllers/boss_fighters_controller.js").read
  # Places in the stylesheet's top level are the phone layout (two columns of three rows); the ones in the 48rem block are the wider layout (three columns of two rows).
  WIDE_BLOCK = CSS[/@media \(min-width: 48rem\) \{\n(\s*\.stage__fan--p1 .*?)\n\}/m, 1]

  def parse(body) = body.scan(/--(\w+):\s*(-?[\d.]+)%?;/).to_h { |name, value| [ name.to_sym, value.to_f ] }

  def places(source)
    source.scan(/\.stage__fan--p(\d+)\s*\{([^}]*)\}/).to_h { |number, body| [ number.to_i, { nx: 0, ny: 0, tx: 1, ty: 0 }.merge(parse(body)) ] }
  end

  def phone = places(CSS.sub(WIDE_BLOCK, "")).slice(*1..Bosses::Fighters::LIMIT)

  def wide = places(WIDE_BLOCK)

  # The most a circle can measure across, in steps of --u: its biggest band.
  BIGGEST = 1.0

  test "there is one place for every circle the stage draws, and one for you" do
    assert_equal (0..Bosses::Fighters::LIMIT).to_a, places(CSS).keys.sort
    assert_equal (1..Bosses::Fighters::LIMIT).to_a, phone.keys.sort
    assert_equal (1..Bosses::Fighters::LIMIT).to_a, wide.keys.sort
  end

  test "the sizes follow the arena's height, so a short window gets smaller circles and the places never crowd" do
    assert_match(/--u-old: clamp\([^;]*cqh[^;]*\);/, CSS)
    assert_includes CSS, "container-type: size;"
    assert_match(/\.stage__fan--s5 \{ --size: var\(--u\); \}/, CSS)
    (1..4).each { |band| assert_match(/\.stage__fan--s#{band} \{ --size: calc\(var\(--u\) \* 0\.\d+\); \}/, CSS) }
  end

  test "the odd places are the left group and the even ones the right, and every place shoots toward the middle" do
    { phone: phone, wide: wide }.each do |layout, slots|
      slots.each do |number, slot|
        assert_operator slot[:nx] * (number.odd? ? 1 : -1), :<=, 0, "#{layout}: place #{number} is on the wrong side of its anchor"
        assert_operator slot[:tx] * (number.odd? ? 1 : -1), :>=, 0.95, "#{layout}: place #{number} shoots away from the middle"
      end
    end
    assert_operator places(CSS)[0][:ty], :<=, -0.95, "you shoot up into the boss"
  end

  test "no two places are closer than the biggest circle (with room for the idle bob between rows)" do
    { phone: phone, wide: wide }.each do |layout, slots|
      %i[odd even].each do |side|
        mine = slots.select { |number, _| side == :odd ? number.odd? : number.even? }.values
        mine.combination(2).each do |a, b|
          assert_operator Math.hypot(a[:nx] - b[:nx], a[:ny] - b[:ny]), :>=, BIGGEST * 1.1, "#{layout}/#{side}: two places sit too close"
        end
      end
    end
  end

  test "an arrow flies the whole way to the boss: the page's script measures the real distance and the stylesheet does not stop it short" do
    assert_match(/^\s*--reach: 1;/, CSS)
    assert_match(/var\(--gap\) \* var\(--reach\)/, CSS[/@keyframes stage-arrow \{.*?\n\}\n/m])
    assert_includes CSS, 'url("design/dashboard-arrow.png")'
    assert_includes CSS, "rotate: calc(atan2(var(--ty), var(--tx)) - 155deg)"
    assert_includes JS, 'fan.style.setProperty("--gap"'
    assert_includes JS, 'fan.style.setProperty("--tx"'
  end

  test "only the circle holds still on hover, never its arrow or its spark" do
    rule = CSS[/^\s*\.stage \.stage__fan:hover[^\n]*\n/]
    assert_not_nil rule
    assert_no_match(/::before|::after/, rule)
  end

  test "the ring is the box the places are measured from: the markup has it around the picture and the circles" do
    view = Rails.root.join("app/views/dashboard/_arena.html.erb").read # the arena is shared by the v1 and v2 stages
    assert_match(/<div class="stage__ring.*?<ul class="stage__crowd".*?<%= image_tag art_path.*?stage__art.*?<\/div>/m, view)
  end
end
