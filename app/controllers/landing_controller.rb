class LandingController < ApplicationController
  # The hero only says "Join N other fighters" once N is over this many.
  FIGHTERS_LINE_MIN = 50

  # The hero painting comes in four hill colors (all exported from his art.psd, no characters): a the original teal, b the first
  # lightened green, c a lighter fresh green, d lighter and more yellow. ?hill=b etc. picks one for comparing; a is the default.
  HILLS = %w[a b c d].freeze
  DEFAULT_HILL = "a".freeze

  # Page backgrounds under the hero (?bg=1..4, 1 the default), for comparing: 1 sky gradient, 2 sparkle pattern, 3 wave bands, 4 clouds.
  BG_STYLES = %w[1 2 3 4].freeze

  # "What's Hack Club?" social proof, three layouts for comparing (?proof=1..3, 1 the default): 1 a centered card flanked by photos, 2 a photo wall over a wide text block, 3 one big photo with small ones over its corner beside the text.
  PROOF_STYLES = %w[1 2 3].freeze

  # Slashed-price tag styles on the prizes (?tag=1..3, 1 the default), for comparing: 1 one white pill, 2 a two-tier tag, 3 hand-marked.
  TAG_STYLES = %w[1 2 3].freeze
  MODAL_STYLES = %w[1 2 3].freeze # ?modal=1..3: the prize pop-up in three looks, for comparing (development and test only)

  # Calm hero versions for comparing (?hero=flat, soft, voyage or haven; no param keeps the busy hero): both hold only the logo, the three lines, the button, the stickers, the
  # eligibility line and the boss, and move the four hero prizes into More loot. flat: flat sky and his hills as the ground. soft: his painting washed far back. voyage and haven keep the painting at full strength, darkened (the layouts of voyage.hackclub.com and haven.hackclub.com).
  HERO_STYLES = %w[flat soft voyage haven].freeze
  DEFAULT_HERO = "voyage".freeze # ?hero=current keeps the earlier busy hero with the prizes

  def show
    return redirect_to dashboard_path if signed_in? && current_user.onboarded?

    track_event(:landing_viewed, once_per_visit: true)
    @referral = Referral.find(session[:referral_source])
    @prizes = Prize.paid
    # The style previews (?hill= ?bg= ?tag= ?hero= ?proof= ?loot=) are for comparing designs while building: development and test only. Production always shows the defaults,
    # and ?loot=11..13 use a dev placeholder project, so they must never be reachable there.
    preview = Rails.env.development? || Rails.env.test?
    @hill = preview && HILLS.include?(params[:hill]) ? params[:hill] : DEFAULT_HILL
    @bg = preview && BG_STYLES.include?(params[:bg]) ? params[:bg] : BG_STYLES.first
    @tag_style = preview && TAG_STYLES.include?(params[:tag]) ? params[:tag] : TAG_STYLES.first
    @hero = if preview && params[:hero] == "current" then nil else preview && HERO_STYLES.include?(params[:hero]) ? params[:hero] : DEFAULT_HERO end
    @loot = params[:loot].to_i if preview && (11..13).cover?(params[:loot].to_i) # ?loot=11..13: three replacements for the More loot grid, for comparing
    @modal = params[:modal] if preview && MODAL_STYLES.include?(params[:modal])
    @proof = preview && PROOF_STYLES.include?(params[:proof]) ? params[:proof] : PROOF_STYLES.first
    onboarded = onboarded_count
    @onboarded_fighters = onboarded if onboarded > FIGHTERS_LINE_MIN
  end

  private

  # The same number for every visitor and it only needs to be roughly right, so each process counts at most once a minute.
  def onboarded_count = ProcessCache.fetch("landing/onboarded_count/v1", expires_in: 1.minute) { User.onboarded.count }
end
