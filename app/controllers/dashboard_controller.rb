# The signed-in home page. All the numbers and sentences come from Dashboard::Presenter; this only settles the user's
# finished days first (lazily, the same call `rake game:settle` makes for everyone) and hands the presenter to the view.
class DashboardController < ApplicationController
  include TeamInviteReturn

  # The page asks about some twenty feature flags, each a query of its own the first time. Read them all in one, before anything asks
  # (the flags are already kept for the length of the request, config/initializers/flipper.rb, so this changes nothing about when they are read).
  prepend_before_action(only: :show) { Flipper.preload_all }
  before_action :require_login, :require_onboarded
  before_action :resume_team_invite, only: :show

  def show
    # Fresh hours within a minute of looking, in the background; the hourly cron is only the safety net. The time and kind of request are only for the job's log line.
    via = request.headers["X-Sec-Purpose"] == "prefetch" ? "prefetch" : (background_request? ? "background" : "page")
    Hackatime::SyncNow.later(current_user, requested_at: Time.current, via: via)
    settle_finished_days
    SlackProfiles.refresh_later(current_user) # their own Slack name and picture, in the background, at most daily
    hackatime_options = hackatime_options_for_picker
    @dashboard = Dashboard::Presenter.new(user: current_user, new_coder: new_coder?, hackatime_options: hackatime_options)
    # The free signup sticker: a progress bar on the stage until the player has coded the first 15 minutes (Shop::StickerUnlock), then a pop-up
    # until it is claimed (never over the new coder's guide question). Someone who already claimed it sees neither.
    @sticker_unlock = Shop::StickerUnlock.new(current_user)
    # /dashboard?orders=1 opens the "Your orders" pop-up (orders/_dialog): the pop-ups that open by themselves (the sticker offer, the guide
    # question) wait for the next visit instead of opening over it.
    @orders_requested = params[:orders] == "1"
    @sticker = Prize.free_signup if @sticker_unlock.state == :unlocked && !@dashboard.guide_offer? && !@orders_requested
    # The ship event (a limited sticker for shipping hours, flag `ship_event`): a line in the v2 Quests card and a pop-up. Nothing is read when the flag is off or no event is on.
    if feature?(:dashboard_v2, current_user) && (@ship_event = ShipEvents::Progress.for(current_user))
      # Its pop-up opens by itself (ShipEvents::ANNOUNCE_POPUP) only while nothing else does: not over the guide question, the free sticker's offer, the orders pop-up or the commit pop-up,
      # and not once the player has shipped something (they know about it).
      @ship_event_announce = ShipEvents::ANNOUNCE_POPUP && @ship_event.state == :open && @ship_event.shipped_seconds.zero? &&
                             !@dashboard.guide_offer? && @sticker.nil? && !@orders_requested
    end
    render "dashboard/v2/show" if feature?(:dashboard_v2, current_user) # the redesign (flag `dashboard_v2`); off, the page is dashboard/show exactly as before
  end

  # The new coder's pop-up: "Yes, guide me" (the guide opens) or "No, I'll do it myself" (also what closing it means). Either puts it away for good.
  def guide
    choice = params[:choice].to_s == "guide" ? "guide" : "own"
    current_user.update_columns(guide_choice: choice)
    redirect_to(choice == "guide" ? DashboardHelper::GUIDES_URL : dashboard_path, allow_other_host: true, status: :see_other)
  end

  # The tour reached its end or was skipped (Done and Skip both count): remember it, once, so it never starts by itself again, on any device.
  # Quiet on purpose: no body, and the time is only ever set, never moved, so a replay from the gear menu changes nothing.
  def tour
    current_user.update_columns(dashboard_tour_seen_at: Time.current) if current_user.dashboard_tour_seen_at.nil?
    head :no_content
  end

  private

  # Someone with no project at all is asked which Hackatime project to link: the dashboard shows the "Pick your project" card with what Hackatime has
  # seen, and even a single name is only ticked in it, never linked here. The player chooses, so nothing is linked without a tap (this used to
  # link the only project by itself, behind their back).
  #
  # Returns Hackatime's answer when it asked, so the presenter shows the same list without asking Hackatime a second time (each ask blocks this
  # request for up to 2 seconds); nil when they already have a project (nothing to ask).
  def hackatime_options_for_picker
    return if current_user.projects.exists?

    Hackatime::ProjectNames.for(current_user, timeout: 2)
  end

  # Who is offered the guide pop-up. The "Have you coded a project before?" question is gone from onboarding, so only older accounts have an answer:
  # "never" or "once or twice" is a yes. With no answer (every new player), it is offered until they have linked a Hackatime project.
  def new_coder?
    case current_user.coding_experience
    when "never", "little" then true
    when nil then current_user.hackatime_links.real.none?
    else false
    end
  end

  # A settle that fails (a lock timeout, a bad row) must never take the page down: the presenter reads the live hours
  # for any day that is not settled yet. Only the error class is logged, never a message that could carry user data.
  def settle_finished_days
    Game::Settle.call(current_user)
  rescue StandardError => error
    Rails.logger.error("dashboard settle failed error=#{error.class}")
  end
end
