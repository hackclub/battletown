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

  # Hero layouts for comparing (?hero=1..3, 1 the default): 1 tagline-led split, 2 centered, 3 text panel.
  HERO_STYLES = %w[1 2 3].freeze

  def show
    return redirect_to dashboard_path if signed_in? && current_user.onboarded?

    track_event(:landing_viewed, once_per_visit: true)
    @referral = Referral.find(session[:referral_source])
    @prizes = Prize.paid
    @hill = HILLS.include?(params[:hill]) ? params[:hill] : DEFAULT_HILL
    @bg = BG_STYLES.include?(params[:bg]) ? params[:bg] : BG_STYLES.first
    @tag_style = TAG_STYLES.include?(params[:tag]) ? params[:tag] : TAG_STYLES.first
    @hero = HERO_STYLES.include?(params[:hero]) ? params[:hero] : HERO_STYLES.first
    @proof = PROOF_STYLES.include?(params[:proof]) ? params[:proof] : PROOF_STYLES.first
    onboarded = onboarded_count
    @onboarded_fighters = onboarded if onboarded > FIGHTERS_LINE_MIN
  end

  private

  # The same number for every visitor and it only needs to be roughly right, so each process counts at most once a minute.
  def onboarded_count = ProcessCache.fetch("landing/onboarded_count/v1", expires_in: 1.minute) { User.onboarded.count }
end
