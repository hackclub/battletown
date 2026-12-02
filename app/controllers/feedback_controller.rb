# /feedback/:token: the one-click NPS survey that the Slack DM links to (flag `nps`: no route exists while it is off).
#
# PUBLIC BY DESIGN: it works without logging in, so a click from Slack just works. The signed token in the path (Nps::Token:
# purpose-scoped, tamper-proof, expires after `nps.token_ttl_days`) is the only credential, and it can do exactly one thing:
# answer the survey once for its prompt window. Nothing personal is ever rendered here (no name, email, score or comment of
# anyone: a repeat visit says only "you already answered"), and a bad, tampered, expired or unknown token all get the same
# page, so it reveals nothing about who exists. Writes keep CSRF protection (the form carries the authenticity token).
class FeedbackController < ApplicationController
  before_action :private_page
  before_action :load_claims

  def show
    return render(:thanks, locals: { again: true }) if answered?

    @score = nil
  end

  def create
    return render(:thanks, locals: { again: true }) if answered?

    answer = params[:nps].is_a?(ActionController::Parameters) ? params[:nps].permit(:score, :doing_well, :improve) : {}
    result = Nps::Submit.call(user: @user, score: answer[:score], doing_well: answer[:doing_well], improve: answer[:improve], source: "slack_dm",
                              window_date: @claims.window_date)
    return render(:thanks, locals: { again: !result.created? }) unless result.invalid?

    @score = answer[:score].to_s
    @doing_well = NpsResponse.clean_text(answer[:doing_well])
    @improve = NpsResponse.clean_text(answer[:improve])
    @errors = result.errors
    render :show, status: :unprocessable_content
  end

  private

  # Opening the survey from a Slack link is not using the platform: it leaves no day of presence (which the daily active people number reads).
  def analytics_presence? = false

  # The link can sit in chat history, so keep the page and the link out of caches, search engines and Referer headers (same-origin, not no-referrer: with no-referrer a browser sends "Origin: null" on the form POST and Rails refuses it).
  def private_page
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "same-origin"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
  end

  def load_claims
    @claims = Nps::Token.parse(params[:token])
    @user = @claims && User.find_by(id: @claims.user_id)
    render(:invalid, status: :not_found) unless @user
  end

  # One answer per prompt: the same window, and any answer by any channel since this prompt opened (a link stays valid for several days,
  # and Orpheus may already have taken the answer).
  def answered? = Nps::Submit.answered?(@user, @claims.window_date)
end
