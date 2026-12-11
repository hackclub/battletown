# The signed-in home page. All the numbers and sentences come from Dashboard::Presenter; this only settles the user's
# finished days first (lazily, the same call `rake game:settle` makes for everyone) and hands the presenter to the view.
class DashboardController < ApplicationController
  before_action :require_login, :require_onboarded

  def show
    Hackatime::SyncNow.later(current_user) # fresh hours within a minute of looking, in the background; the hourly cron is only the safety net
    settle_finished_days
    SlackProfiles.refresh_later(current_user) # their own Slack name and picture, in the background, at most daily
    hackatime_options = link_the_only_hackatime_project
    @dashboard = Dashboard::Presenter.new(user: current_user, new_coder: new_coder?, hackatime_options: hackatime_options)
    # The free signup sticker: a progress bar on the stage until the player has coded the first 15 minutes (Shop::StickerUnlock), then a pop-up
    # until it is claimed (never over the new coder's guide question). Someone who already claimed it sees neither.
    @sticker_unlock = Shop::StickerUnlock.new(current_user)
    # /dashboard?orders=1 opens the "Your orders" pop-up (orders/_dialog): the pop-ups that open by themselves (the sticker offer, the guide
    # question) wait for the next visit instead of opening over it.
    @orders_requested = params[:orders] == "1"
    @sticker = Prize.free_signup if @sticker_unlock.state == :unlocked && !@dashboard.guide_offer? && !@orders_requested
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

  # Nothing for the player to do when there is nothing to choose: someone with no project at all whose Hackatime has seen exactly one project
  # gets it linked (a project is made, named from it). With several they pick on the dashboard. Only ever for someone with no projects, so a
  # project they unlink later is never linked back behind their back.
  #
  # Returns Hackatime's answer when it asked and linked nothing, so the presenter shows the same list without asking Hackatime a second time
  # (each ask blocks this request for up to 2 seconds); nil otherwise (nothing asked, or a project was just made and the list has changed).
  def link_the_only_hackatime_project
    return if current_user.projects.exists?

    options = Hackatime::ProjectNames.for(current_user, timeout: 2)
    return options unless options.ok? && options.names.one?

    made = Projects::Create.call(user: current_user, attributes: {}, hackatime_names: options.names)
    return options unless made.ok?

    track_event(:project_created, source: "hackatime_auto_link", project_kind: made.project.kind, nth: Analytics::Buckets.nth(current_user.projects.count))
    flash.now[:notice] = "Linked #{options.names.first}."
    nil
  rescue StandardError => error
    Rails.logger.error("dashboard auto-link failed error=#{error.class}")
    nil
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
