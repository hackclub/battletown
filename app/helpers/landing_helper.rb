module LandingHelper
  # The hero painting at four widths (all 1.554:1); image_tag turns the paths into digested URLs.
  HERO_ART_WIDTHS = [ 1280, 1920, 2880, 3840 ].freeze

  def hero_art_srcset
    HERO_ART_WIDTHS.to_h { |w| [ "landing/hero-art-#{w}.webp", "#{w}w" ] }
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
  # picture, nil for a boss with none (the page then keeps the painting's static boss) and for an empty database. text is the full sentence (the progress bar's content) and label is the short form
  # written on the plate under the bar; both say the HP left ("312 of 500 HP left"). A boss is always standing once the chain has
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
    left = Bosses::BossMath.to_hp(Bosses::BossMath.remaining(damage, boss.hp_seconds))
    text = left.zero? ? "Less than 1 HP left" : "#{number_with_delimiter(left)} of #{number_with_delimiter(boss.hp)} HP left"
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
