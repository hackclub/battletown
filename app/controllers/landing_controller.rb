class LandingController < ApplicationController
  # The hero only says "Join N other fighters" once N is over this many.
  FIGHTERS_LINE_MIN = 50

  # The hero painting comes in four hill colors (all exported from his art.psd, no characters): a the original teal, b the first
  # lightened green, c a lighter fresh green, d lighter and more yellow. ?hill=b etc. picks one for comparing; a is the default.
  HILLS = %w[a b c d].freeze
  DEFAULT_HILL = "a".freeze

  # Sale-tag styles on the prizes (?tag=1..4, 1 the default) and endings (?end=a|b, a the default), for comparing: 1 a round badge with the percent off, 2 a hang tag,
  # 3 a white pill with old and new hours, 4 a pink burst; end a is a white card on the sky, end b the painting again as a band.
  TAG_STYLES = %w[1 2 3 4].freeze
  END_STYLES = %w[a b].freeze

  def show
    return redirect_to dashboard_path if signed_in? && current_user.onboarded?

    track_event(:landing_viewed, once_per_visit: true)
    @referral = Referral.find(session[:referral_source])
    @prizes = Prize.paid
    @hill = HILLS.include?(params[:hill]) ? params[:hill] : DEFAULT_HILL
    @tag_style = TAG_STYLES.include?(params[:tag]) ? params[:tag] : TAG_STYLES.first
    @end_style = END_STYLES.include?(params[:end]) ? params[:end] : END_STYLES.first
    onboarded = onboarded_count
    @onboarded_fighters = onboarded if onboarded > FIGHTERS_LINE_MIN
  end

  private

  # The same number for every visitor and it only needs to be roughly right, so each process counts at most once a minute.
  def onboarded_count = ProcessCache.fetch("landing/onboarded_count/v1", expires_in: 1.minute) { User.onboarded.count }
end
