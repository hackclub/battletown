module LandingHelper
  # The hero painting at four widths (all 1.554:1); image_tag turns the paths into digested URLs.
  HERO_ART_WIDTHS = [ 1280, 1920, 2880, 3840 ].freeze

  def hero_art_srcset
    HERO_ART_WIDTHS.to_h { |w| [ "landing/hero-art-#{w}.webp", "#{w}w" ] }
  end

  # The voyage hero's painting, his more saturated version, at the same four widths (landing/hero-art-v4-*.webp).
  def hero_art_v4_srcset
    HERO_ART_WIDTHS.to_h { |w| [ "landing/hero-art-v4-#{w}.webp", "#{w}w" ] }
  end

  # Armand's product photos for the podiums (app/assets/images/landing/prizes/). They were made for another program's
  # lineup (8BitDo, Keychron ... from Savepoint), so only a photo that honestly shows a catalogue prize is wired up, by
  # its key in config/prizes.yml. The rest of the photos wait in that folder for the final lineup: give a prize an
  # `image:` in the catalogue (or add it here) and its podium shows the photo instead of its emoji.
  PRIZE_ART = { "mechanical_keyboard" => "landing/prizes/keychron-k2.webp" }.freeze

  # The picture for a prize's podium: its own catalogue image with the backdrop removed, else that image as it is, else a matching
  # photo above, else nil (the emoji is shown).
  def prize_art(prize)
    prize.cutout_image.presence || prize.image.presence || PRIZE_ART[prize.key]
  end

  # The sale strip under the hero shows this many discounted prizes, the biggest cuts first.
  SALE_STRIP_COUNT = 4

  # Percent off, rounded down so "up to N% off" never claims more than a real price cut (was_coins to coins).
  def sale_percent_off(prize) = ((1 - prize.coins.fdiv(prize.was_coins)) * 100).floor

  # The prizes on sale now (ShopItems::Sale, config/shop_sale.yml) that have a picture, one per product, biggest cut first. Empty when no sale is live.
  def landing_sale_prizes(prizes)
    landing_prizes(prizes).select { |prize| prize.on_sale? && prize_art(prize) }.sort_by { |prize| -sale_percent_off(prize) }
  end

  # The "up to N% off" number: the biggest real cut among all prizes on sale, nil when none is.
  def landing_sale_percent(prizes) = landing_prizes(prizes).select(&:on_sale?).map { |prize| sale_percent_off(prize) }.max

  # The hero's loot, which the boss guards: printer, laptop, keyboard, mouse. Prizes missing from the catalogue (or with no picture) are skipped.
  HERO_LOOT_KEYS = %w[bambu_a1_mini framework_grant aula_f75 logitech_mx_master_4].freeze
  # "More loot" below the steps: eight other real prizes with a picture, four columns by two rows.
  MORE_LOOT_KEYS = %w[ugee_drawing_tablet pinetime pinecil steam_gift_card_50 logitech_g_pro_x_superlight_2_black 8bitdo_ultimate_2 credits_3d_printing free_domain].freeze

  # DEV PLACEHOLDER for the ?loot=11..13 options: a real approved ship goes here only after Armand picks one and handles consent. The numbers are plain math
  # (10 coins per shipped hour); the screenshot is a labeled stand-in image, never a real person's work.
  LOOT_EXAMPLE = { name: "Example project", hours: 13, coins: 130 }.freeze

  # One real prize by key, for the ?loot=11..13 options.
  def loot_prize(prizes, key) = landing_prizes(prizes).find { |prize| prize.key == key && prize_art(prize) }&.then { |prize| landing_named(prize) }

  def landing_loot(prizes, keys) = landing_prizes(prizes).then { |all| keys.filter_map { |key| all.find { |prize| prize.key == key && prize_art(prize) } } }.map { |prize| landing_named(prize) }

  # Plain names on the landing page: the brand and what the thing is, not the model number (Armand, 2026-12-11: "Logitech gaming mouse
  # instead of logitech g pro"). Only the landing uses these; the shop and the Armoury keep the catalogue's full names.
  LANDING_PRIZE_NAMES = {
    "bambu_a1_mini" => "Bambu Lab 3D printer",
    "aula_f75" => "AULA mechanical keyboard",
    "logitech_mx_master_4" => "Logitech mouse",
    "logitech_g_pro_x_superlight_2_black" => "Logitech gaming mouse",
    "8bitdo_ultimate_2" => "8BitDo controller"
  }.freeze

  def landing_named(prize) = LANDING_PRIZE_NAMES[prize.key] ? prize.with(name: LANDING_PRIZE_NAMES[prize.key]) : prize

  # Real photos from Hack Club events (the same six Save Point uses), in app/assets/images/landing/hackclub/: [file, alt].
  HACKCLUB_PHOTOS = {
    midnight: [ "midnight.jpg", "About a hundred teenagers in a group photo under a big screen at Hack Club's Midnight event" ],
    gadget: [ "gadget.jpg", "Three teenagers smiling at a gadget one of them built" ],
    tables: [ "tables.jpg", "Teenagers coding side by side at long tables during a Hack Club event" ],
    hilltop: [ "hilltop.jpg", "A big group of Hack Clubbers waving on a hilltop at sunset" ],
    campfire: [ "campfire.jpg", "Teenagers around a campfire by the water at night" ],
    breadboard: [ "breadboard.jpg", "Two teenagers laughing over a breadboard and a laptop" ]
  }.freeze

  def hackclub_photo(key) = HACKCLUB_PHOTOS.fetch(key)

  # One event photo as a white-bordered sticker (landing_containers.css, .lc-snap); extra is its tilt and size classes.
  def hackclub_snap(key, extra = nil)
    file, alt = hackclub_photo(key)
    tag.figure(image_tag("landing/hackclub/#{file}", alt: alt, loading: "lazy", decoding: "async"), class: [ "lc-snap", extra ])
  end

  # "110.2 hours" to "110" (the old price on a sale tag) and "46.3 hours" to "46 hrs".
  # The landing page shows whole hours only (Armand, 2026-12-11: "don't have decimals here"): rounded to the nearest, halves up (2.5 is 3). The Armoury keeps its decimals.
  def hours_number(text)
    raw = text.to_s.sub(/\s+hours?\z/, "")
    number = raw.delete(",")
    number.match?(/\A\d+(\.\d+)?\z/) ? (BigDecimal(number).round(0, :half_up).to_i).to_s : raw
  end

  def hours_short(text) = "#{hours_number(text)} hrs"

  # A trailing "(black)" / "(white)": parentheses holding only letters. "($25)" or "(8 GB)" hold a digit, so they are different
  # prizes, not versions of one.
  VERSION_SUFFIX = /\s*\([[:alpha:]\s-]+\)\s*\z/

  # The landing shows each product once. Shop items have no variant link, so prizes whose names differ only by a trailing
  # letters-only parenthesis are versions of one product: they collapse into one entry, named without the suffix and
  # taking the version that has a real photo (else the first). Only the landing does this; the shop, picker and armoury keep all.
  def landing_prizes(prizes)
    prizes.group_by { |prize| prize.name.sub(VERSION_SUFFIX, "") }.map do |name, versions|
      next versions.first if versions.size == 1

      pick = versions.find { |prize| prize.cutout_image.present? || prize.image.present? } || versions.first
      pick.with(name: name)
    end
  end

  # A count of fighters is only shown once it is over 50 (Armand, 2026-11-26), so this is 51. On the landing page the count
  # lives in the call to action (LandingController::FIGHTERS_LINE_MIN); onboarding's "have already joined" line uses this.
  FIGHTER_COUNT_THRESHOLD = 51
  FIGHTER_COUNT_CACHE_KEY = "landing/fighter_count".freeze
  BOSS_CACHE_KEY = "landing/boss".freeze

  # Real count of signed-up users, cached briefly so the landing page doesn't count the table on every hit.
  def fighter_count
    Rails.cache.fetch(FIGHTER_COUNT_CACHE_KEY, expires_in: 5.minutes) { User.count }
  end

  # The call to action's label. Once more than LandingController::FIGHTERS_LINE_MIN people have finished onboarding (the controller then
  # sets @onboarded_fighters) it says "Join [1,234] other fighters", the number in a blue pill; otherwise "Join the fight".
  def join_cta_label(count = @onboarded_fighters)
    return "Join the fight" unless count

    safe_join([ "Join ", content_tag(:span, number_with_delimiter(count), class: "cta__count"), " other fighters" ])
  end

  # The boss health bar on the "Fight together" map for a signed-out visitor. Aggregate only: the boss's health left
  # and nothing about any person or about the visitor. Returns plain values (cached for a minute):
  # { live:, percent:, text:, label:, name:, art: }. name is the boss's own (copied) name and art is { path:, width:, height:, alt: } of its own
  # picture, nil for a boss with none (the page then keeps the painting's static boss) and for an empty database. text is the progress bar's content and label is the one
  # written on the plate under the bar; both say the HP left over the total, in plain digits ("312/500"), the same as the dashboard's bar. A boss is always standing once the chain has
  # started, so the one other case is an empty database (a fresh environment before the first boss is seeded): a full bar, live false.
  def landing_boss
    @landing_boss ||= Rails.cache.fetch(BOSS_CACHE_KEY, expires_in: 1.minute) { build_landing_boss }
  end

  private

  # Reads the live boss and its damage directly rather than through Bosses::Presenter, which is built for the stage (a viewer, circles, a
  # week of facts); the landing needs two numbers.
  def build_landing_boss
    boss = Bosses::Current.live
    return { live: false, percent: 100, text: "Full health", label: "Full health", name: nil, art: nil } unless boss

    damage = Bosses::Damage.for(boss)
    left = [ boss.hp - Bosses::BossMath.to_hp(damage), 0 ].max # whole HP in the boss's favour, as on the dashboard: 0 only when it is down
    text = "#{left}/#{boss.hp}"
    { live: true, percent: 100 - Bosses::BossMath.percent(damage, boss.hp_seconds), text: text, label: text, name: boss.name, art: landing_art(boss) }
  end

  # The boss's own library picture with its staff-written alt text, as plain values (the hash is cached). A boss with no picture of its own has
  # only the 480 px built-in placeholder, too small for the big arena, so it gets nil and the page keeps the painting's high resolution boss.
  def landing_art(boss)
    return unless boss.art?

    width, height = boss.art_dimensions
    { path: boss.art_path, width: width, height: height, alt: boss.art_alt_text }
  end
end
