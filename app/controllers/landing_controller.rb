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

  # Calm hero versions for comparing (?hero=flat, soft, voyage or haven; no param keeps the busy hero): both hold only the logo, the three lines, the button, the stickers, the
  # eligibility line and the boss, and move the four hero prizes into More loot. flat: flat sky and his hills as the ground. soft: his painting washed far back. voyage and haven keep the painting at full strength, darkened (the layouts of voyage.hackclub.com and haven.hackclub.com).
  HERO_STYLES = %w[flat soft voyage haven].freeze
  DEFAULT_HERO = "voyage".freeze # ?hero=current keeps the earlier busy hero with the prizes

  # How much the voyage hero's painting is dimmed (?dim=1 light, 2 medium, 3 dark; 2 the default), for comparing.
  DIM_LEVELS = %w[1 2 3].freeze
  DEFAULT_DIM = "2".freeze

  def show
    return redirect_to dashboard_path if signed_in? && current_user.onboarded?

    track_event(:landing_viewed, once_per_visit: true)
    @referral = Referral.find(session[:referral_source])
    @prizes = Prize.paid
    @hill = HILLS.include?(params[:hill]) ? params[:hill] : DEFAULT_HILL
    @bg = BG_STYLES.include?(params[:bg]) ? params[:bg] : BG_STYLES.first
    @tag_style = TAG_STYLES.include?(params[:tag]) ? params[:tag] : TAG_STYLES.first
    @hero = if params[:hero] == "current" then nil else HERO_STYLES.include?(params[:hero]) ? params[:hero] : DEFAULT_HERO end
    @dim = DIM_LEVELS.include?(params[:dim]) ? params[:dim] : DEFAULT_DIM
    @proof = PROOF_STYLES.include?(params[:proof]) ? params[:proof] : PROOF_STYLES.first
    onboarded = onboarded_count
    @onboarded_fighters = onboarded if onboarded > FIGHTERS_LINE_MIN
  end

  private

  # The same number for every visitor and it only needs to be roughly right, so each process counts at most once a minute.
  def onboarded_count = ProcessCache.fetch("landing/onboarded_count/v1", expires_in: 1.minute) { User.onboarded.count }
end
