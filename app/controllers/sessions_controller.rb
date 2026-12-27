class SessionsController < ApplicationController
  # Dev login exists only in development (the action 404s anywhere else) and logs in a fixed fake user, so a stale CSRF
  # token (a cached page, or a session cookie overwritten by another local server) must not block it. Real sign-in
  # keeps OmniAuth's CSRF check.
  skip_before_action :verify_authenticity_token, only: :dev_login if Rails.env.development?

  # OmniAuth's failure messages for a stale form token (config/initializers/omniauth_csrf_failure.rb turns Rails' InvalidAuthenticityToken
  # into the first) and for a returning sign-in whose state does not match this session.
  EXPIRED_FORM_FAILURES = %w[authenticity_error csrf_detected].freeze

  # A program's landing (/crescent, /terra) sends this param, with the program's key, through the sign-in; it only decides whether to show "Shipped
  # to Crescent with another email?" when nothing matched. Matching itself never reads it.
  IMPORT_VIA_PARAM = "via".freeze

  # Signup and login are the same flow: the first Hack Club Auth callback creates the user.
  def create
    claims = hca_claims(request.env["omniauth.auth"])
    return failure unless claims

    draft = OnboardingDraft.new(session)
    user = User.from_hca_claims!(claims, referral_source: session[:referral_source], draft: draft)
    new_user = user.previously_new_record?
    if user.saved_change_to_slack_id?
      Notifications::Scheduler.refresh(user)
      Dms::Intro.offer(user) # the intro DM, once a Slack id first appears (nothing if they are not onboarded yet: finishing onboarding offers it)
    end
    typed_email = session[:signup_email] # read before sign_in, which resets the session
    sign_in(user)
    SignupLead.mark_converted(user, typed_email) # the landing email box's lead, now a player
    keep_hca_credential(user, request.env["omniauth.auth"]&.credentials)
    SlackCommunityInviteJob.enqueue_for(user) if user.saved_change_to_slack_id? # joins #battletown in the background; never fails the sign-in
    SlackProfiles.refresh_later(user) # a background fetch when one is due; never waits, never fails the sign-in
    track_sign_in(new_user, had_draft: draft.started?)
    matched = YswsImport::Matcher.call(user) # their ships from another YSWS, by email in the local copy (no Airtable call), whatever page they signed in from; never raises
    YswsImport::Sync.kick_if_stale # starts the background copy from Airtable when it is empty or old; never waits, never raises
    remember_import_help(user, request.env["omniauth.params"].to_h[IMPORT_VIA_PARAM]) unless matched
    redirect_after_sign_in(user)
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.error("Sign-in failed to save user: #{e.record.errors.full_messages.to_sentence}")
    failure
  end

  def failure
    return hackatime_failure if params[:strategy].to_s == "hackatime"
    return github_failure if params[:strategy].to_s == "github"

    Rails.logger.warn("Auth failure: #{params[:message].to_s.truncate(60).inspect}")
    track_event(:auth_failed, strategy: "hack_club", reason: failure_reason)
    if params[:message].to_s == "access_denied"
      # They pressed Deny on the Hack Club Auth consent screen: that is a choice, not an error.
      redirect_to root_path, notice: "No problem, you didn't sign in. You can join whenever you're ready."
    elsif EXPIRED_FORM_FAILURES.include?(params[:message].to_s)
      # A stale page (its form token no longer matches the session) or a sign-in that came back to a different browser
      # session: nothing is wrong with their account, so say so and let them start again.
      redirect_to root_path, alert: "That sign-in link expired. Please try again."
    else
      redirect_to root_path, alert: "We couldn't sign you in. Please try again."
    end
  end

  # The page between the two sign-ins. It exists only straight after a Hack Club sign-in (the session flag is used up
  # here), so a reload or a link goes on to where the person belongs instead. Its form posts itself to Hackatime's OAuth.
  def hackatime_step
    chained = session.delete(:hackatime_step)
    return redirect_to root_path unless signed_in?
    return redirect_to(current_user.onboarded? ? dashboard_path : onboarding_path) unless chained

    # The callback reads this to carry on to the right place (HackatimeConnectionsController).
    session[:hackatime_chain] = true
  end

  def destroy
    user = current_user
    reset_session
    Hca::Credentials.sign_out(user) # the stored Hack Club Auth token: marked unusable, revoked, and deleted once revoked (best effort, short, never blocks)
    redirect_to root_path, notice: "Signed out.", status: :see_other
  end

  # Development only, so the app is usable without Hack Club Auth credentials.
  def dev_login
    return head :not_found unless Rails.env.development?

    # ?email=one@example.com (or none@..., or anything at example.com) is another fake person, so the YSWS imports' paths can each be clicked.
    email = params[:email].to_s.strip.downcase.presence_in([ "one@example.com", "none@example.com", "mira@example.com", "terra@example.com", "terra-one@example.com", "terra-none@example.com", "terra-paid@example.com", "empty@example.com" ]) || "dev@example.com"
    sub = email == "dev@example.com" ? "dev-user" : "dev-#{email.split('@').first}"
    claims = { "sub" => sub, "name" => (email == "dev@example.com" ? "Dev User" : "Mira K"), "email" => email, "verification_status" => "verified", "ysws_eligible" => true }
    user = User.from_hca_claims!(claims, referral_source: session[:referral_source], draft: OnboardingDraft.new(session))
    sign_in(user)
    Hca::DevFake.connect!(user) # a fake token, so the checkout's address dropdown works without Hack Club Auth (development only)
    Hca::DevFake.connect_hackatime!(user) # a fake Hackatime link, so sign-in never chains to the real Hackatime OAuth (development only)
    matched = YswsImport::Matcher.call(user)
    remember_import_help(user, params[IMPORT_VIA_PARAM]) unless matched
    return redirect_to(dev_login_target) unless request.post?

    redirect_after_sign_in(user)
  end

  private

  # After a program's landing sign-in that found nothing: the onboarding page says, once, who to ask (the value is the program's key; anything else is ignored).
  def remember_import_help(user, via)
    program = YswsImport::Program.find(via)
    session[:import_help] = program.key if program && !user.onboarded?
  end

  # The GET dev login's ?to=: a local path only (one leading "/", never "//" or "/\"), else the dashboard.
  def dev_login_target
    to = params[:to].to_s
    to.start_with?("/") && !to.start_with?("//", "/\\") ? to : dashboard_path
  end

  # Keeps the sign-in access token for the checkout's address lookup and the YSWS submission push (HcaCredential). It is a convenience:
  # whatever goes wrong here (no token, no address scope, the database) is logged as a class name only, never the token, and sign-in carries on.
  # A fresh token makes the player's approved ships that were waiting for a sign-in due now (UnifiedYsws::Push.signed_in never raises).
  def keep_hca_credential(user, credentials)
    UnifiedYsws::Push.signed_in(user) if HcaCredential.capture!(user, credentials)
  rescue StandardError => error
    Rails.logger.warn("Sign-in could not keep the Hack Club Auth credential: #{error.class.name}")
  end

  # A failed Hackatime link (bad state, denied consent, ...) is not a sign-in failure: send them back, never to the landing page,
  # and never touch their session. The onboarding account step for someone still onboarding, the dashboard for someone who is in.
  def hackatime_return_path
    return onboarding_step_path("account") unless current_user.onboarded?

    dashboard_path
  end

  def hackatime_failure
    session.delete(:hackatime_chain)
    message = params[:message].to_s
    Rails.logger.warn("Hackatime link failure: #{message.truncate(40).inspect}")
    return redirect_to root_path, alert: "Sign in to connect Hackatime." unless signed_in?

    track_event(:hackatime_link_failed, reason: failure_reason)
    if message == "access_denied"
      notice = if current_user.onboarded?
        "No problem, Hackatime wasn't connected. You can connect whenever you're ready."
      elsif Rails.configuration.x.hackatime.required
        "Hackatime wasn't connected. You need it to finish signing up, so connect when you're ready."
      else
        "Hackatime wasn't connected. You can connect it later from your dashboard."
      end
      redirect_to hackatime_return_path, notice: notice
    else
      redirect_to hackatime_return_path, alert: "We couldn't connect to Hackatime. Please try again."
    end
  end

  # A denied or failed GitHub link (the commit pop-up's connect step) is not a sign-in failure either: back to the dashboard with the commit pop-up open,
  # a quiet line, and nothing touched in their session. Never the sign-in failure page.
  def github_failure
    Rails.logger.warn("GitHub link failure: #{params[:message].to_s.truncate(40).inspect}")
    return redirect_to root_path, alert: "Sign in to connect GitHub." unless signed_in?

    track_event(:github_link_failed, reason: failure_reason)
    redirect_to (current_user.onboarded? ? dashboard_path(commit: 1) : onboarding_path), notice: "GitHub wasn't connected. You can try again any time."
  end

  # The only two reasons analytics keeps: they pressed Deny, or anything else (the message itself is never stored).
  def failure_reason = params[:message].to_s == "access_denied" ? "access_denied" : "other"

  # signed_up the first time an account is made (had_draft: they answered onboarding questions first), signed_in once per visit afterwards.
  def track_sign_in(new_user, had_draft:)
    return track_event(:signed_up, had_draft: had_draft) if new_user

    visit = analytics_visit
    track_event(:signed_in, once: visit && "visit:#{visit.id}")
  end

  def hca_claims(auth)
    return unless auth && auth.provider.to_s == "hack_club" && auth.uid.present?

    auth.extra&.raw_info.to_h.stringify_keys.merge("sub" => auth.uid)
  end

  def redirect_after_sign_in(user)
    if hackatime_chain?(user)
      session[:hackatime_step] = true # the Hackatime callback sends a matched person on to their Crescent choice (HackatimeConnectionsController)
      redirect_to sign_in_hackatime_path
    elsif (destination = import_destination(user))
      redirect_to destination
    else
      redirect_to user.onboarded? ? (returned_to || dashboard_path) : onboarding_path
    end
  end

  # "I've verified, refresh" signs in again and comes back to the page it was pressed on. The page name came through the
  # sign-in as a param (OmniAuth keeps it for the callback), so SignInReturn only lets a plain same-site path through.
  def returned_to
    SignInReturn.path(request.env["omniauth.params"].to_h[SignInReturn::PARAM])
  end

  # Someone with no working Hackatime link goes on to Hackatime straight after signing in (config.x.hackatime.sign_in_chain).
  def hackatime_chain?(user)
    return false unless Rails.configuration.x.hackatime.sign_in_chain

    connection = user.hackatime_connection
    connection.nil? || connection.needs_reconnect?
  end
end
