# GET /feedback and POST /feedback: the feedback page, a direct link a player can open any time (flag `nps` only; it does not need
# `nps_prompt`, so it works while Orpheus is off). A plain form, no JavaScript needed.
#
# The 1 to 10 question and the two boxes ("What are we doing well?", "How can we improve?") are always there, and a send needs a score AND
# text in at least one box (Amber, 2026-12-14), so no entry is ever without a score.
# Everything goes through Nps::Feedback: one entry per person per local day, a later answer the same day is added to it (the newest score
# wins), and the score restarts the 3-day clock.
#
# - Signed out: home with the "sign in to continue" alert, whose Sign in button comes back here (SignInReturn).
# - Not onboarded: onboarding, like every other player page.
# - Staff, simulated players and testers (not Nps::Eligibility.participant?) see the page with a note that what they send is not recorded,
#   and sending records nothing.
# After a send the player goes straight back to the dashboard with a thank-you toast (a redirect, so a reload never sends twice). The free
# text is never logged (the `nps` params are filtered) and never put back in a flash or a URL.
class FeedbackController < ApplicationController
  THANKS = "Thanks for your feedback!".freeze
  THANKS_NOT_RECORDED = "Thanks for trying it out. Nothing was recorded, because this is a staff or test account.".freeze

  before_action { require_feature!(:nps) }
  before_action :require_sign_in_here, :require_onboarded
  before_action :no_store

  def show
    load_form
  end

  def create
    answer = params[:nps].is_a?(ActionController::Parameters) ? params[:nps].permit(:score, :doing_well, :improve) : {}
    result = Nps::Feedback.call(user: current_user, score: answer[:score], doing_well: answer[:doing_well], improve: answer[:improve], visit: analytics_visit_if_any)
    if result.invalid?
      @values = { doing_well: answer[:doing_well].to_s, improve: answer[:improve].to_s, score: answer[:score].to_s }
      @errors = errors_by_field(result.errors.first, answer)
      load_form
      return render(:show, status: :unprocessable_content)
    end

    redirect_to dashboard_path, notice: (result.not_recorded? ? THANKS_NOT_RECORDED : THANKS), status: :see_other
  end

  private

  def require_sign_in_here
    return if signed_in?

    flash[SignInReturn::FLASH] = feedback_path
    redirect_to root_path, alert: "Sign up with Hack Club to continue."
  end

  def load_form
    @participant = Nps::Eligibility.participant?(current_user)
    @copy = Nps::Copy.current
    @values ||= {}
    @errors ||= {}
  end

  # The one message Nps::Feedback refused with, put next to the field it is about: { score:, doing_well:, improve:, form: }.
  def errors_by_field(message, answer)
    texts = Nps::Submit.clean_texts(answer[:doing_well], answer[:improve])
    case message
    when Nps::Submit::SCORE_MESSAGE then { score: message }
    when Nps::Submit::TEXT_MESSAGE then texts.select { |_column, text| text.to_s.length > NpsResponse::TEXT_MAX }.transform_values { message }
    when Nps::DayEntry::FULL_MESSAGE
      full = Nps::DayEntry.full_columns(current_user, texts, now: Time.current)
      full.any? ? full.index_with { message } : { form: message }
    when Nps::Feedback::TEXT_REQUIRED_MESSAGE then { doing_well: message }
    else { form: message }
    end
  end

  def no_store
    response.headers["Cache-Control"] = "no-store"
  end
end
