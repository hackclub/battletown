# Wording and small pieces for the look of the onboarding pages (see app/assets/stylesheets/onboarding_world.css).
module OnboardingDesignHelper
  # Streaks, team and quest bonuses change how many hours a prize really takes, so an hour count is only ever a guide.
  HOURS_NOTE = "Hours are a guide. Daily streaks and team bonuses can get you there faster.".freeze

  # The second line of a prize card: the time a day needed to earn it by the end of the program when that date is set and reachable
  # ("about 30 minutes a day"), else the total hours.
  # On sale it starts with the Sale badge and the old hours struck through (ShopHelper#sale_was: "Sale, was 4 hours, now about 2.5 hours of
  # coding" to a screen reader), as on the landing page and in the Armoury.
  def onboarding_prize_meta(prize)
    # The total hours, not a time a day: the pace slider is the first place a daily time appears (Armand, 2026-11-30).
    return prize.price_text unless prize.hours_text

    safe_join([ (sale_was(prize.was_hours_text) if prize.on_sale?), "about #{prize.hours_text} of coding" ])
  end

  # "about 4 hours" (nil-safe: a free item has no hours, so its price is shown instead).
  def onboarding_hours_text(prize)
    prize.hours_text ? "about #{prize.hours_text}" : prize.price_text
  end
end
