# The signed-in home page. All the numbers and sentences come from Dashboard::Presenter; this only settles the user's
# finished days first (lazily, the same call `rake game:settle` makes for everyone) and hands the presenter to the view.
class DashboardController < ApplicationController
  before_action :require_login, :require_onboarded

  def show
    settle_finished_days
    SlackProfiles.refresh_later(current_user) # their own Slack name and picture, in the background, at most daily
    link_the_only_hackatime_project
    @dashboard = Dashboard::Presenter.new(user: current_user, new_coder: new_coder?)
    offer_sticker
  end

  # The new coder's pop-up: "Yes, guide me" (the guide opens) or "No, I'll do it myself" (also what closing it means). Either puts it away for good.
  def guide
    choice = params[:choice].to_s == "guide" ? "guide" : "own"
    current_user.update_columns(guide_choice: choice)
    redirect_to(choice == "guide" ? DashboardHelper::GUIDES_URL : dashboard_path, allow_other_host: true, status: :see_other)
  end

  private

  # The free signup sticker is earned by the first 15 minutes of coding (Shop::StickerUnlock): from then it is offered in a pop-up until it is
  # claimed (never over the new coder's guide question). Before that it is only a small goal line in the next-step slot.
  def offer_sticker
    sticker = Prize.free_signup
    return if sticker.nil? || @dashboard.guide_offer? || current_user.orders.exists?(kind: "signup_sticker")

    if Shop::StickerUnlock.earned?(current_user) then @sticker = sticker
    else @sticker_goal_minutes = Shop::StickerUnlock.remaining_minutes(current_user)
    end
  end

  # Nothing for the player to do when there is nothing to choose: someone with no project at all whose Hackatime has seen exactly one project
  # gets it linked (a project is made, named from it). With several they pick on the dashboard. Only ever for someone with no projects, so a
  # project they unlink later is never linked back behind their back.
  def link_the_only_hackatime_project
    return if current_user.projects.exists?

    options = Hackatime::ProjectNames.for(current_user, timeout: 2)
    return unless options.ok? && options.names.one?

    made = Projects::Create.call(user: current_user, attributes: {}, hackatime_names: options.names)
    return unless made.ok?

    track_event(:project_created, source: "hackatime_auto_link", project_kind: made.project.kind, nth: Analytics::Buckets.nth(current_user.projects.count))
    flash.now[:notice] = "Linked #{options.names.first}."
  rescue StandardError => error
    Rails.logger.error("dashboard auto-link failed error=#{error.class}")
  end

  # Said "never" or "once or twice" to "Have you coded a project before?" (kept on the account, so another device knows too).
  def new_coder? = %w[never little].include?(current_user.coding_experience)

  # A settle that fails (a lock timeout, a bad row) must never take the page down: the presenter reads the live hours
  # for any day that is not settled yet. Only the error class is logged, never a message that could carry user data.
  def settle_finished_days
    Game::Settle.call(current_user)
  rescue StandardError => error
    Rails.logger.error("dashboard settle failed error=#{error.class}")
  end
end
