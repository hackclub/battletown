# What someone who shipped in another YSWS (Crescent, Terra: the program is in the path) sees after signing in: their ships (found at sign-in, see YswsImport::Matcher), the choice between continuing
# one of them for a one-time coin bonus and starting something new, then the rules and the welcome coins.
#
#   projects  the choice (with one ship, that ship is the left card)           pick       which ship, when there are several
#   choose    POST: makes the Battletown project from the ship, then the normal prize, coding-time and daily-goal screens, then the rules
#   start_new POST: no bonus; the normal onboarding questions (already signed in, so no pledge and no second sign-in)
#   rules     the pledge, "Hold to agree"; agree (POST) finishes onboarding and credits the bonus once
#   welcome   "Welcome to Battletown" with the coins; the Continue button goes to the dashboard
class YswsImportsController < ApplicationController
  before_action :set_program # first: a program that is dark (Terra, flag off) is a 404 for everyone, signed in or not
  before_action :require_login
  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :require_unfinished, except: %i[welcome screenshot import dismiss_import]
  before_action :require_existing_offer, only: %i[import dismiss_import]
  before_action :require_offer, only: %i[projects pick choose start_new]
  before_action :require_picked, only: %i[rules agree]

  helper_method :subject, :answers, :program, :ships, :ship_name

  # The two big cards. With one ship the left card is that project itself, so there is no list to pick from.
  def projects
    @single = ships.one?
  end

  def pick
    redirect_to ysws_path(:projects) if ships.one?
  end

  def choose
    ship = current_user.imported_ships.for_program(@program.key).find_by(id: params[:id]) or return redirect_to(ysws_path(:projects))
    ship.pick!
    track_event(:ysws_import_picked)
    redirect_to import_destination(current_user)
  end

  def start_new
    ImportedShip.decline_all!(current_user, @program.key)
    redirect_to onboarding_path
  end

  def rules
    missing = import_missing_step(current_user) # the prize, when they code and the daily goal come first (the normal onboarding screens)
    redirect_to(onboarding_step_path(missing)) if missing
  end

  # Holding the button agrees to the rules, which is the pledge of the normal flow with no second sign-in: it finishes onboarding the way the
  # normal path does (same fields, same event) and pays the welcome coins, once.
  def agree
    missing = import_missing_step(current_user)
    return redirect_to(onboarding_step_path(missing)) if missing
    return redirect_to(onboarding_step_path("account")) unless hackatime_ready?

    finished = current_user.with_lock { !current_user.onboarded? && current_user.update!(onboarded_at: Time.current, onboarding_step: User::ONBOARDING_STEPS) }
    YswsImport::Bonus.credit!(current_user, @program)
    track_event(:onboarding_completed) if finished
    Notifications::Scheduler.refresh(current_user)
    Dms::Intro.offer(current_user) if finished # the intro DM, once, at sign-up
    redirect_to ysws_path(:welcome)
  end

  def welcome
    return redirect_to(dashboard_path) unless current_user.onboarded? && YswsImport::Bonus.credited?(current_user, @program)

    @coins = @program.bonus_coins
    @first_name = current_user.display_name.to_s.split.first # their own name for themselves; nobody else sees this page
  end

  # The dashboard card for someone who finished onboarding before this existed (YswsImport::Offer): Import makes their ships inactive projects and
  # pays the once-only bonus; dismiss hides the card for good.
  def import
    count = YswsImport::Offer.import!(current_user, @program)
    coins = YswsImport::Bonus.credited?(current_user, @program) ? @program.bonus_coins : 0
    track_event(:ysws_import_existing)
    redirect_to dashboard_path, notice: "Imported #{count} #{'project'.pluralize(count)}.#{" +#{coins} coins." if coins.positive?}", status: :see_other
  end

  def dismiss_import
    YswsImport::Offer.dismiss!(current_user, @program)
    redirect_to dashboard_path, status: :see_other
  end

  # One imported screenshot: the owner and staff only, like a ship's own screenshot; anyone else gets the plain 404.
  def screenshot
    ship = ImportedShip.find_by(id: params[:id])
    raise ActionController::RoutingError, "Not Found" unless ship && (ship.user_id == current_user.id || current_user.admin?)

    bytes = ship.screenshot or raise ActionController::RoutingError, "Not Found"
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "sandbox"
    send_data bytes, type: ImportedShip::CONTENT_TYPE, disposition: "inline"
  end

  private

  # Terra's screens do not exist while its flag is off (YswsImport::Program.find is nil): a plain 404.
  def set_program
    @program = YswsImport::Program.find(params[:program]) or raise ActionController::RoutingError, "Not Found"
  end

  # This program's route (ysws_path(:projects) is crescent_projects_path or terra_projects_path).
  def ysws_path(name, *args) = public_send("#{@program.key}_#{name}_path", *args)

  def program = @program

  # Newest first, without the pictures' bytes.
  def ships = @ships ||= current_user.imported_ships.for_program(@program.key).listed.newest_first.to_a

  def ship_name = program.ysws_name

  def subject = current_user

  def answers = @answers ||= Onboarding::Answers.new(session, subject)

  # Someone who has finished onboarding has nothing to choose (they may still open the welcome page).
  def require_unfinished
    redirect_to dashboard_path if current_user.onboarded?
  end

  # The choice is only for someone with ships who has not chosen yet.
  def require_offer
    standing = YswsImport::Choice.for(current_user)
    return if standing&.step == :projects && standing.program.key == @program.key

    redirect_to(standing ? import_destination(current_user, standing) : onboarding_path)
  end

  def require_existing_offer
    redirect_to dashboard_path unless YswsImport::Offer.offered?(current_user, @program)
  end

  def require_picked
    redirect_to ysws_path(:projects) unless current_user.imported_ships.for_program(@program.key).picked.exists?
  end

  def hackatime_ready?
    return true unless Rails.configuration.x.hackatime.required

    connection = current_user.hackatime_connection
    connection.present? && !connection.needs_reconnect?
  end
end
