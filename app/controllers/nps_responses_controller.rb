# POST /nps (answer) and POST /nps/dismiss (send Orpheus away): the in-app half of the NPS survey (flags `nps` and `nps_prompt`: the
# routes do not exist while `nps_prompt` is off, and this checks `nps` too). Signed-in, onboarded participants only; anyone else gets a
# 404, the same as an unknown path. Orpheus calls both with `fetch` and JSON; the same actions answer a plain form post (redirect back),
# so the prompt still works without JavaScript.
#
# Both go through Nps::Submit and Nps::Dismiss, the services the Slack page uses too: one answer per prompt, a double click or a second
# tab is a no-op, and the free text is never logged (the params are filtered, and nothing here writes them anywhere else).
class NpsResponsesController < ApplicationController
  CHANNELS = %w[orpheus strip].freeze
  STALE_FORM = "That form is out of date. Reload the page and try again.".freeze
  INVALID_CODES = { Nps::Submit::SCORE_MESSAGE => "score", Nps::Submit::FEEDBACK_MESSAGE => "feedback" }.freeze

  before_action { require_feature!(:nps) }
  before_action :require_player

  def create
    window = Nps::WindowToken.parse(current_user, params[:window].to_s)
    return reply_invalid(STALE_FORM, "window") unless window

    answer = params[:nps].is_a?(ActionController::Parameters) ? params[:nps].permit(:score, :doing_well, :improve) : {}
    result = Nps::Submit.call(user: current_user, score: answer[:score], doing_well: answer[:doing_well], improve: answer[:improve],
                              source: CHANNELS.include?(params[:source].to_s) ? params[:source].to_s : "orpheus", window_date: window, visit: analytics_visit_if_any)
    return reply_invalid(result.errors.first, INVALID_CODES.fetch(result.errors.first, "length")) if result.invalid?

    respond(result.saved? ? :created : :ok, result.saved? ? "created" : "already",
            result.saved? ? "Thanks! Your answer was sent." : "Thanks, you already answered.")
  end

  def dismiss
    result = Nps::Dismiss.call(user: current_user, via: params[:via].to_s)
    respond(:no_content, result.status.to_s, "Orpheus is gone until the next round.")
  end

  private

  # Not signed in: a script asking in JSON gets a 401, a browser goes to the front page. Staff, simulated players and testers are never
  # asked, so for them (and for someone who has not finished onboarding) the route simply does not exist.
  def require_player
    unless signed_in?
      return request.format.json? ? head(:unauthorized) : redirect_to(root_path, alert: "Sign up with Hack Club to continue.", status: :see_other)
    end
    raise ActionController::RoutingError, "Not Found" unless Nps::Eligibility.participant?(current_user)
  end

  def respond(status, code, notice)
    if request.format.json?
      status == :no_content ? head(status) : render(json: { status: code }, status: status)
    else
      redirect_back_or_to dashboard_path, notice: notice, status: :see_other
    end
  end

  def reply_invalid(message, code)
    if request.format.json?
      render json: { status: "invalid", error: code, message: message }, status: :unprocessable_content
    else
      redirect_back_or_to dashboard_path, alert: message, status: :see_other
    end
  end
end
