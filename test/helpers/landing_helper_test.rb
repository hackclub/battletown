require "test_helper"
require_relative "../support/bosses_helper"

class LandingHelperTest < ActionView::TestCase
  include BossesHelper

  test "the call to action says join the fight with no count" do
    assert_equal "Join the fight", join_cta_label(nil)
    assert_equal "Join the fight", join_cta_label
  end

  test "it quotes the count in a pill when given one" do
    assert_equal 'Join <span class="cta__count">51</span> other fighters', join_cta_label(51)
    assert_equal 'Join <span class="cta__count">1,234</span> other fighters', join_cta_label(1234)
  end

  test "a fighter count only shows once it is over fifty" do
    assert_equal 51, LandingHelper::FIGHTER_COUNT_THRESHOLD
  end

  test "landing boss is a full bar that just says full health when the database has no boss yet" do
    assert_equal 0, Boss.count
    assert_equal({ live: false, percent: 100, text: "Full health", label: "Full health", name: nil, art: nil }, landing_boss)
  end

  test "landing boss says the HP left over the total in plain digits, and the bar is the percent still standing" do
    make_boss(hp: 500, name: "Gary the Garbage Collector")
    assert_equal({ live: true, percent: 100, text: "500/500", label: "500/500", name: "Gary the Garbage Collector", art: nil }, landing_boss)
  end

  test "landing boss with 5000 HP reads 5000/5000, with no thousands separator" do
    make_boss(hp: 5_000)
    assert_equal [ "5000/5000", "5000/5000" ], landing_boss.values_at(:text, :label)
  end

  test "landing boss counts each ship at its own multiplier, in whole HP" do
    boss = make_boss(hp: 500)
    user = User.create!(hca_uid: "ident!lh", display_name: "Lh")
    ship_damage(user, 10 * 3600, boss: boss, multiplier_milli: 10_000) # 100 HP
    ship_damage(user, 1800, boss: boss, multiplier_milli: 11_000)      # 5.5 HP of damage
    # 105.5 HP of damage counts as 105 whole HP, as on the dashboard (the boss's favour): 395 left, and the bar floors the damage percent (21%)
    assert_equal({ live: true, percent: 79, text: "395/500", label: "395/500", name: "Boss 1", art: nil }, landing_boss)
  end

  test "landing boss is the live boss: once one falls the bar is the successor at full health, with no 'on its way' wording" do
    first = make_boss(hp: 100)
    user = User.create!(hca_uid: "ident!lh2", display_name: "Lh2")
    ship_damage(user, 10 * 3600, boss: first, multiplier_milli: 10_000)
    first.update!(defeated_at: Time.utc(2026, 11, 14, 13), ended_at: Time.utc(2026, 11, 14, 13))
    make_boss(hp: 800, spawned_at: Time.utc(2026, 11, 14, 13))
    result = landing_boss
    assert_equal({ live: true, percent: 100, text: "800/800", label: "800/800", name: "Boss 2", art: nil }, result)
    assert_no_match(/on its way|defeated/i, result.values.join(" "))
  end

  test "a live boss whose damage already reaches its health (a defeat not recorded yet) reads as 0 HP left, never negative" do
    boss = make_boss(hp: 100)
    user = User.create!(hca_uid: "ident!lh3", display_name: "Lh3")
    ship_damage(user, 20 * 3600, boss: boss, multiplier_milli: 10_000)
    assert_equal({ live: true, percent: 0, text: "0/100", label: "0/100", name: "Boss 1", art: nil }, landing_boss)
  end

  test "a boss with under one HP left but not yet down still reads 1 HP left, while the bar still shows the sliver of health" do
    boss = make_boss(hp: 100)
    user = User.create!(hca_uid: "ident!lh4", display_name: "Lh4")
    ship_damage(user, (100 * 3600) - 1800, boss: boss, multiplier_milli: 1_000) # half an HP left: a 99 percent floor, not zero
    assert_equal({ live: true, percent: 1, text: "1/100", label: "1/100", name: "Boss 1", art: nil }, landing_boss)
  end

  test "landing boss carries its own picture, size and alt text as plain values, and nothing for a boss with no picture of its own" do
    image = make_boss_image(alt: "A pumpkin with a keyboard", width: 60, height: 30)
    boss = make_boss(hp: 100, boss_image: image)
    assert_equal({ path: boss.art_path, width: 60, height: 30, alt: "A pumpkin with a keyboard" }, landing_boss[:art])
    assert_match(%r{\A/bosses/#{boss.id}/art}, landing_boss[:art][:path])
    assert_equal [ Symbol ] * 4, landing_boss[:art].keys.map(&:class), "plain values: it is cached"
  end

  test "landing boss counts rejected and withdrawn ships as nothing, like the stage does" do
    boss = make_boss(hp: 500)
    user = User.create!(hca_uid: "ident!lh5", display_name: "Lh5")
    ship_damage(user, 3600, boss: boss, multiplier_milli: 10_000, status: "rejected")
    assert_equal "500/500", landing_boss[:text]
  end

  test "the hero painting comes in four widths" do
    assert_equal %w[1280w 1920w 2880w 3840w], hero_art_srcset.values
    assert(hero_art_srcset.keys.all? { |path| Rails.root.join("app/assets/images", path).exist? })
  end

  test "the landing shows one entry per product, with the photo version and no color suffix" do
    base = Prize.paid.first
    black = base.with(key: "mouse_black", name: "Logitech G PRO X SUPERLIGHT 2 (black)", image: "black.webp")
    white = base.with(key: "mouse_white", name: "Logitech G PRO X SUPERLIGHT 2 (white)", image: nil, cutout_image: nil)
    steam = [ 25, 50, 100 ].map { |n| base.with(key: "steam_#{n}", name: "Steam gift card ($#{n})") }

    names = landing_prizes([ white, black, *steam ]).map(&:name)
    assert_equal [ "Logitech G PRO X SUPERLIGHT 2", "Steam gift card ($25)", "Steam gift card ($50)", "Steam gift card ($100)" ], names
    assert_equal "black.webp", landing_prizes([ white, black ]).first.image
    assert_equal "Logitech G PRO X SUPERLIGHT 2", landing_prizes([ white ]).first.name.sub(LandingHelper::VERSION_SUFFIX, "")
  end

  test "the landing's loot uses plain names: brand and what it is, not the model" do
    base = Prize.paid.first.with(image: "x.webp")
    mouse = base.with(key: "logitech_g_pro_x_superlight_2_black", name: "Logitech G PRO X SUPERLIGHT 2 (black)")
    printer = base.with(key: "bambu_a1_mini", name: "Bambu Lab A1 mini 3D printer")
    other = base.with(key: "pinecil", name: "Pinecil soldering iron")

    loot = landing_loot([ mouse, printer, other ], %w[logitech_g_pro_x_superlight_2_black bambu_a1_mini pinecil])
    assert_equal [ "Logitech gaming mouse", "Bambu Lab 3D printer", "Pinecil soldering iron" ], loot.map(&:name)
    assert_equal "Logitech gaming mouse", loot_prize([ mouse ], "logitech_g_pro_x_superlight_2_black").name
    assert_equal "Logitech G PRO X SUPERLIGHT 2 (black)", mouse.name, "the catalogue name the shop uses is untouched"
  end

  test "a prize's podium art is its own image, then a matching photo, else nothing" do
    prize = Prize.find("mechanical_keyboard")
    assert_equal "landing/prizes/keychron-k2.webp", prize_art(prize)
    assert_equal "x.webp", prize_art(prize.with(image: "x.webp"))
    assert_nil prize_art(Prize.find("sticker_pack"))
  end

  test "the landing page shows whole hours: .5 and more rounds up, less than .5 rounds down, never banker's rounding" do
    {
      "110.2 hours" => "110", "46.3 hours" => "46", "2.5 hours" => "3", "2.8 hours" => "3", "4.4 hours" => "4",
      "12.5 hours" => "13", "3.5 hours" => "4", "0.5 hours" => "1", "2.49 hours" => "2", "12.49 hours" => "12", "2.51 hours" => "3",
      "7 hours" => "7", "1 hour" => "1", "1,234.5 hours" => "1235"
    }.each do |text, whole|
      assert_equal whole, hours_number(text), text
      assert_equal "#{whole} hrs", hours_short(text), text
    end
    assert_equal "13", hours_number(BigDecimal("12.5")), "a decimal value rounds half up too"
    assert_equal "", hours_number(nil)
  end
end
