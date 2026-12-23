class ApplicationController < ActionController::Base
  include FeatureFlags
  include Analytics::Controller
  include NpsCadence
  include BackgroundRequests
  include AutoSwitchNotice

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  # A controller can opt a request out (`skip_browser_check?`): the email unsubscribe POST comes from mail providers
  # whose user agents are not browsers at all.
  allow_browser versions: :modern, unless: :skip_browser_check?

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  # A Turbo Frame request (the add-a-project modal) never shows the page's flash message, so it must not use it up: the full visit that
  # follows a successful save is what shows it.
  before_action { flash.keep if turbo_frame_request? }

  helper_method :current_user, :signed_in?

  private

  def skip_browser_check? = false

  def current_user
    return @current_user if defined?(@current_user)

    @current_user = User.find_by(id: session[:user_id]) if session[:user_id]
    reset_session if session[:user_id] && @current_user.nil?
    @current_user
  end

  def signed_in? = current_user.present?

  # Fixation-safe: always start a fresh session before attaching the user.
  # The analytics visit token survives the reset (and is stamped with the person), so the trail before sign-up is theirs.
  def sign_in(user)
    previous_token = analytics_token
    quiz = session[Onboarding::Answers::SESSION_KEY] # the quiz answers outlive the sign-in (the editor answer prefills the Hackatime step)
    invite = session[TeamInviteReturn::SESSION_KEY] # so does a team invite link opened before signing in
    reset_session
    session[Onboarding::Answers::SESSION_KEY] = quiz if quiz
    session[TeamInviteReturn::SESSION_KEY] = invite if invite
    session[:user_id] = user.id
    @current_user = user
    user.record_sign_in! # last_signed_in_at, and due for the Loops sync
    analytics_link_visit(user, previous_token)
  end

  # Where an unfinished person with ships from another YSWS (YswsImport) goes next, or nil when there is nothing to offer them: the choice
  # between continuing a project and starting something new, or, once they picked, the normal prize, coding-time and daily-goal screens and then the rules.
  def import_destination(user, standing = YswsImport::Choice.for(user))
    return unless standing

    key = standing.program.key
    if standing.step == :projects then public_send("#{key}_projects_path")
    elsif (missing = import_missing_step(user)) then onboarding_step_path(missing)
    else public_send("#{key}_rules_path")
    end
  end

  # The first normal onboarding screen a player who picked a project from another YSWS has not answered yet: the prize, what motivates them, then when they code
  # (coding_when, which sets the reminder time), then how long (schedule, which sets the daily goal). nil once all three are answered, and the
  # rules come next. The pledge must not finish onboarding before the daily goal is set.
  def import_missing_step(user)
    return "prize" if user.prize_key.blank?
    return "motivation" if user.motivation.blank? && user.pace_minutes.nil?
    return unless user.pace_minutes.nil?

    Onboarding::Answers.new(session, user)["coding_when"].present? ? "schedule" : "coding_when"
  end

  # The dashboard's one-time "import your projects" card (YswsImport::Offer), for someone who finished onboarding already. A local query.
  def ysws_offer = (@ysws_offer ||= [ YswsImport::Offer.for(current_user) ]).first
  helper_method :ysws_offer

  # The Terra bonus a screen may speak of for this program (YswsImport::Milestone::Promise): nil for any other program, for someone not on Terra's list,
  # and while the flag is off. So Crescent's screens never see it.
  def terra_promise(program, unpaid: false)
    return unless program&.key == YswsImport::Milestone::PROGRAM && current_user

    unpaid ? YswsImport::Milestone::Promise.unpaid_for(current_user) : YswsImport::Milestone::Promise.for(current_user)
  end
  helper_method :terra_promise

  def require_login
    redirect_to root_path, alert: "Sign up with Hack Club to continue." unless signed_in?
  end

  def require_onboarded
    redirect_to onboarding_path unless current_user.onboarded?
  end
end
