class OnboardingsController < ApplicationController
  # Age, prize, project and schedule are answered before anyone has an account. Signing in with Hack Club is the
  # step after them; account (identity check, how you found us) and celebrate need the signed-in user.
  # The list itself lives in Onboarding::Flow (one ordered list read by this controller, the progress bar and the tests).
  STEPS = Onboarding::Flow::KEYS
  # Screens taken out of the flow (2026-12-08). An old tab or bookmark on one goes back to wherever the person's place is (set_step).
  REMOVED_STEPS = %w[made support stops stops_answer].freeze
  # The screens with a page of their own; every other step renders the generic choice, multi or info page.
  OWN_PAGE = %w[age prize schedule signup account found crew celebrate].freeze
  # The page each saved phase (users.onboarding_step, 0-6) stands for, for people who come back with no session.
  PHASE_PAGE = %w[age prize coding_when schedule signup account celebrate].freeze
  # Steps a signed-in user has no need for: the age gate is for visitors, and they are already signed up.
  SKIPPED_WHEN_SIGNED_IN = %w[age signup].freeze
  # Saving these plays a short "N others picked this too" transition over the next step (see OnboardingProof).
  PROOF_AFTER = [].freeze # the "others like you" splashes are off until the new answer screens replace them

  PERMITTED = {
    "age" => [],
    "prize" => [ :prize_key ],
    "schedule" => [ :coding_time, :time_zone, :pace_minutes, { coding_day_names: [], coding_times: User::DAYS } ],
    "found" => %i[heard_about heard_about_other]
  }.freeze

  REQUIRED = {
    "prize" => %i[prize_key],
    "schedule" => %i[coding_time time_zone],
    "found" => %i[heard_about]
  }.freeze

  include TeamInviteReturn

  helper_method :subject, :answers, :hackatime_required?, :pace_frame?

  # The dashboard's "Change goal" pop-up (dashboard/_pace_dialog) loads the schedule step into this Turbo Frame.
  PACE_FRAME = "pace".freeze

  # Back must ask the server every time, so someone who has finished can never land on an old onboarding page (below).
  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :set_step, only: %i[step update]
  before_action :enforce_progress, only: %i[step update]

  # Sends the user to the furthest step they have unlocked.
  def show
    return redirect_to dashboard_path if current_user&.onboarded?
    return redirect_to(import_destination(current_user)) if signed_in? && import_destination(current_user) # ships from another YSWS to choose from first

    redirect_to onboarding_step_path(STEPS.fetch(unlocked_index))
  end

  def step
    @transition = transition_for_step
    return pass_step if passed_without_a_screen?

    @import_help = YswsImport::Program.find(session.delete(:import_help)) if signed_in? # "Shipped to Crescent with another email?", once, after a /crescent (or /terra) sign-in that matched nothing
    track_event(:onboarding_step_viewed, once_per_visit: true, step: @step) unless current_user&.onboarded?
    OWN_PAGE.include?(@step) ? render(@step) : render("generic")
  end

  def update
    return complete if @step == "celebrate"
    return update_generic unless OWN_PAGE.include?(@step)
    return redirect_to onboarding_step_path(@step) if @step == "signup"
    return answer_age if @step == "age"
    return redirect_to onboarding_step_path("account") if @step == "account"
    return update_crew if @step == "crew"

    if save_step
      track_step_saved
      Notifications::Scheduler.refresh(current_user) if @step == "schedule" && signed_in?
      return render_pace_frame if pace_frame?

      redirect_to after_save_path, notice: (current_user&.onboarded? ? "Saved." : nil)
    else
      render @step, status: :unprocessable_content
    end
  end

  private

  # An onboarded player changing their pace (their daily goal) from the dashboard's pop-up: the request comes from its Turbo Frame.
  def pace_frame? = @step == "schedule" && current_user&.onboarded? && turbo_frame_request_id.to_s == PACE_FRAME

  # The pop-up stays open: the frame is drawn again with a "Saved" line (no flash, so nothing turns up on the next full page).
  def render_pace_frame
    @saved_message = "Saved. Your daily goal is #{helpers.pace_text(current_user.pace)} a day."
    render "schedule"
  end

  # Hackatime is how coding time counts, so the account step is finished only with a working connection. Someone who is
  # already in (editing their plan later) is not stopped by it. HACKATIME_REQUIRED=0 (config.x.hackatime.required) makes the
  # step optional for everyone: the escape hatch if Hackatime or its OAuth app is down.
  def hackatime_ready?
    return true unless hackatime_required?
    return true if current_user&.onboarded?

    connection = current_user&.hackatime_connection
    connection.present? && !connection.needs_reconnect?
  end

  def hackatime_required? = Rails.configuration.x.hackatime.required

  def hackatime_required
    redirect_to onboarding_step_path("account")
  end

  # The Hackatime step is done the moment Hackatime works (it usually does by the time they land here, through the sign-in chain),
  # and "How did you find us?" is pointless when a referral link already told us. Neither shows a screen then.
  def passed_without_a_screen?
    return false unless signed_in? && !current_user.onboarded?

    (@step == "account" && hackatime_ready?) || (@step == "found" && (current_user.referral_source.present? || current_user.heard_about.present?)) ||
      (@step == "crew" && params[:invite].blank? && (TeamMembership.exists?(user_id: current_user.id) || team_invite_waiting?)) # already in a crew, or came by a friend's link (asked there after onboarding): nothing to ask (unless they just started it and are inviting)
  end

  # The optional crew step (flag `team`, so the step is only ever visible with it on): start a team or skip. Every answer
  # moves on. A team that could not be made (cooling down, say) says so on the same step, and skip stays open.
  def update_crew
    return redirect_to onboarding_step_path("celebrate") unless signed_in?

    case params[:crew_action].to_s
    when "create"
      # Starting a team keeps them here to invite people: the same link and Copy button as the dashboard's team pop-up, then Continue (Armand, 2026-12-08).
      Teams::Invites.general_link_team!(current_user)
      return redirect_to(onboarding_step_path("crew", invite: 1))
    when "join"
      link = params[:crew_link].to_s.strip
      @crew_join = true
      return render("crew") if link.empty? # the "I have a team link" row: show the box for the link
      Teams::Invites.request_join!(user: current_user, token: link[Team::TOKEN_FORMAT_PATH].to_s)
      flash[:notice] = "Asked to join. A teammate lets you in from their dashboard."
    end
    advance
    subject.save
    track_event(:onboarding_step_completed, step: "crew")
    redirect_to onboarding_step_path(STEPS.fetch(next_index))
  rescue Teams::Crew::Error => error
    # A bad link is said once, under its box; anything else (no team made) in the page's banner.
    @crew_join ? (@crew_error = error.message) : (flash.now[:alert] = error.message)
    render "crew", status: :unprocessable_content
  end

  def pass_step
    advance
    subject.save
    redirect_to onboarding_step_path(STEPS.fetch(next_index))
  end

  # Whoever the answers belong to: the signed-in user, or the session-backed draft of a visitor who hasn't signed in.
  def subject
    @subject ||= current_user || OnboardingDraft.new(session)
  end

  def answers = @answers ||= Onboarding::Answers.new(session, subject)

  def signed_in_flow? = signed_in?

  def set_step
    return redirect_to(onboarding_path) if REMOVED_STEPS.include?(params[:step])

    @step = STEPS.find { |step| step == params[:step] } || (return head :not_found)
    @index = STEPS.index(@step)
  end

  # Order is enforced here, never by the client: a step is only reachable once the previous ones were saved.
  def enforce_progress
    if current_user&.onboarded? && !editing_plan?
      redirect_to dashboard_path # finished: onboarding is closed, Back included (Armand, 2026-11-30)
    elsif signed_in? && SKIPPED_WHEN_SIGNED_IN.include?(@step)
      redirect_to onboarding_step_path(STEPS.fetch(current_user.onboarded? ? first_index : unlocked_index))
    elsif !Onboarding::Flow.visible?(Onboarding::Flow.find(@step), answers, signed_in: signed_in?)
      redirect_to onboarding_step_path(Onboarding::Flow.from(@index, answers, signed_in: signed_in?)) # a screen these answers make pointless
    elsif @step == "schedule" && !current_user&.onboarded? && prize_cannot_be_earned?
      redirect_to onboarding_step_path("prize")
    elsif @index > unlocked_index
      redirect_to onboarding_step_path(STEPS.fetch(unlocked_index))
    elsif @step == "celebrate" && signed_in? && !hackatime_ready?
      hackatime_required # a connection that lapsed after the account step was saved counts as missing
    end
  end

  # The one onboarding page someone who has finished may still open: the schedule, from "Change pace" or Settings (?edit=1),
  # and the save it sends. Anything else, an old page reached with Back included, goes to the dashboard.
  def editing_plan? = @step == "schedule" && (params[:edit].present? || !request.get?)

  # A saved prize the biggest daily goal cannot earn by the end of the program (it was picked before the picker left such prizes out, or the days
  # ran out since): the pace slider would have nothing to offer, so the person goes back to pick again.
  def prize_cannot_be_earned?
    prize = subject.goal_in_database
    prize.present? && !Onboarding::DailyTime.pickable?(prize.hours)
  end

  def first_index = Onboarding::Flow.index(Onboarding::Flow.from(0, answers, signed_in: signed_in?))

  # The furthest step reachable: the step the person reached (kept in the session), or, with none (an account saved before the quiz, or a new
  # session), the step the saved phase names (the old column: age, prize, project, schedule, signup, account, celebrate). Past the quiz the saved
  # phase always counts. Moved on past the steps these answers or being signed in make pointless.
  def unlocked_index
    saved = subject.onboarding_step.to_i
    floor = Onboarding::Flow.index(PHASE_PAGE.fetch(saved, PHASE_PAGE.last))
    floor = 0 if answers.pos && saved == 2 # inside the project phase the session knows better than the column
    reached = answers.pos ? Onboarding::Flow.index(answers.pos).to_i : 0
    reached = [ reached, Onboarding::Flow.index("prize") ].min if subject.prize_key.blank? # a prize that is gone sends them back to pick another
    Onboarding::Flow.index(Onboarding::Flow.from([ floor, reached ].max, answers, signed_in: signed_in?))
  end

  def next_index = Onboarding::Flow.index(Onboarding::Flow.next_key(@step, answers, signed_in: signed_in?))

  # Moves the person's place on to the step after this one: the saved phase (so the old column keeps its meaning) and the session's furthest step.
  def advance
    following = STEPS.fetch(next_index)
    answers.pos = following if next_index > (answers.pos ? Onboarding::Flow.index(answers.pos).to_i : 0)
    subject.onboarding_step = [ subject.onboarding_step.to_i, Onboarding::Flow.phase(following) ].max
  end

  # A step on the generic page: a pick (:choice), several picks (:multi) or a plain Continue (:info). Only values the screen offered are kept.
  def update_generic
    step = Onboarding::Flow.find(@step)
    raw = params[:answer].is_a?(ActionController::Parameters) ? params[:answer] : ActionController::Parameters.new
    allowed = Onboarding::Questions.for(@step, answers)&.options&.map { |option| option[:value] } || []
    case step.kind
    when :choice
      value = raw[:value].to_s
      return render("generic", status: :unprocessable_content) unless allowed.include?(value)

      answers[@step] = value
    when :multi
      values = Array(raw[:values]).map(&:to_s) & allowed
      values = %w[none] if values.include?("none")
      return render("generic", status: :unprocessable_content) if values.empty?

      answers[@step] = values
    end
    advance
    subject.save
    track_event(:onboarding_step_completed, step: @step) unless current_user&.onboarded?
    redirect_to onboarding_step_path(STEPS.fetch(next_index))
  end

  def step_params
    # A scalar `user=...` param would otherwise raise NoMethodError (500) on permit.
    raw = params[:user]
    attrs = (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new).permit(*PERMITTED.fetch(@step))
    attrs[:referral_source] = attrs[:referral_source].presence if attrs.key?(:referral_source)
    if attrs.key?(:heard_about) || attrs.key?(:heard_about_other)
      # A chip's label is the answer; "Other" (or no chip at all, without scripts) takes the typed words instead.
      picked = attrs[:heard_about].to_s.squish
      typed = attrs.delete(:heard_about_other).to_s.squish
      picked = typed if picked.empty? || picked.casecmp?(OnboardingsHelper::HEARD_ABOUT_OTHER)
      attrs[:heard_about] = picked.presence
    end
    attrs.delete(:referral_source) if subject.try(:referral_source_in_database).present?
    attrs
  end

  # Self-attested and deliberately simple: a teen carries on, anyone else gets a kind explanation and no progress.
  # Nothing here is checked against an ID: the Hack Club Auth verification status is stored at sign-in and only gates
  # spending (the shop and merch claims), not signing up or shipping.
  def answer_age
    raw = params[:user] # a scalar `user=...` is just a wrong answer, not an error
    if raw.is_a?(ActionController::Parameters) && raw[:age_group] == "teen" && subject.valid?
      advance
      subject.save
      track_event(:onboarding_step_completed, step: "age")
      redirect_to onboarding_step_path(STEPS.fetch(next_index))
    else
      track_event(:onboarding_ineligible)
      # Turbo only shows a form response that is a redirect or an error status, so this is a 422 like the other steps.
      render :ineligible, status: :unprocessable_content
    end
  end

  def save_step
    user = subject
    user.assign_attributes(step_attributes)
    user.valid?
    REQUIRED.fetch(@step, []).each { |attribute| user.errors.add(attribute, :blank) if user[attribute].blank? }
    user.errors.add(:prize_key, :blank) if @step == "prize" && user.prize_key.present? && Onboarding::DailyTime.pickable?(Prize.find(user.prize_key)&.hours) == false
    user.errors.add(:coding_days, :blank) if @step == "schedule" && user.coding_days.zero? # worded by OnboardingsHelper
    user.errors.add(:pace_minutes, :inclusion) if @step == "schedule" && pace_not_a_whole_number?(user) && !user.errors.of_kind?(:pace_minutes, :inclusion)
    user.errors.add(:referral_source, :inclusion) if user.referral_source && !ReferralSource.find(user.referral_source)
    return false if user.errors.any?

    advance
    user.save
  end

  # The schedule step sends the browser's own time zone (an IANA name such as America/New_York) and never asks. It is mapped to the zone
  # name the app stores, checked against the known list, and never trusted raw: missing or unknown falls back to the zone already saved, else UTC.
  def step_attributes
    attributes = step_params
    return attributes unless @step == "schedule" && attributes.key?(:time_zone)

    # The pace pop-up posts this form too: a zone chosen in Settings (or one kept from before detection) is not the browser's to replace.
    return attributes.except(:time_zone) if subject.onboarded? && !subject.time_zone_detectable?

    name = stored_time_zone_name(attributes[:time_zone])
    attributes.merge!(time_zone_source: "browser") if signed_in? && name == TimeZoneName.from_browser(attributes[:time_zone])
    attributes.merge(time_zone: name)
  end

  def stored_time_zone_name(raw)
    raw = raw.to_s.strip
    TimeZoneName.from_browser(raw) || (raw.blank? || raw.match?(TimeZoneName::IANA_LOOKING) ? subject.time_zone.presence || "UTC" : raw) # not a zone name at all: let validation refuse it
  end

  # Analytics for a saved step: the first run through is onboarding events (the answers reduced to enums, never the idea or the times); a
  # player who is already in and edits their plan records only the settings change.
  def track_step_saved
    editing = current_user&.onboarded?
    track_event(:onboarding_step_completed, step: @step, **Analytics::Journey.onboarding_props(@step, subject)) unless editing
    track_event(:settings_saved, section: "schedule") if editing && @step == "schedule"
  end

  # An integer column quietly turns "15.5" into 15 and "15abc" into 15; only a plain whole number is an answer.
  def pace_not_a_whole_number?(user)
    raw = user.pace_minutes_before_type_cast
    raw.is_a?(String) && raw.present? && !raw.match?(/\A\d+\z/)
  end

  def after_save_path
    return dashboard_path if current_user&.onboarded?
    # Someone who picked a project from another YSWS (Crescent, Terra) answers the prize, when they code and the daily goal like everyone, then goes
    # to that program's rules instead of the quiz's signup pledge.
    standing = YswsImport::Choice.for(current_user) if @step == "schedule"
    return public_send("#{standing.program.key}_rules_path") if standing&.step == :pledge

    # The transition plays once, on the page that loads next (it is read and cleared there, so reloading or going back
    # never replays it).
    session[:onboarding_transition] = @step if PROOF_AFTER.include?(@step)
    onboarding_step_path(STEPS.fetch(next_index))
  end

  # Which transition plays over this step, if any: the one for the step just saved ("prize" or "project"), else the
  # welcome splash on a visitor's first look at the first step. Once per visit for the splash.
  def transition_for_step
    saved = session.delete(:onboarding_transition)
    return saved if PROOF_AFTER.include?(saved) && STEPS[STEPS.index(saved) + 1] == @step && !current_user&.onboarded?

    return unless @step == STEPS.first && !signed_in? && !session[:onboarding_intro_seen]

    session[:onboarding_intro_seen] = true
    "welcome"
  end

  # Idempotent: the lock makes a double submit set onboarded_at only once.
  def complete
    return redirect_to onboarding_step_path(STEPS.fetch(unlocked_index)) unless signed_in?
    return hackatime_required unless hackatime_ready?

    finished = current_user.with_lock { !current_user.onboarded? && current_user.update!(onboarded_at: Time.current) }
    track_event(:onboarding_completed) if finished
    Notifications::Scheduler.refresh(current_user)
    Dms::Intro.offer(current_user) if finished # the intro DM, once, at sign-up (nothing without a Slack id: SessionsController offers it when one appears)
    redirect_to dashboard_path
  end
end
