# Claims a week's reward (flag `merch_track`). POST only (CSRF-protected like every form), idempotent per person and
# event week: claiming twice shows the same claim, never a second one. The week is named by its Friday (an ISO date); anything that is not the
# first day of a week of the event, a stale tab's old numeric boss id included, is a 404 and claims nothing. Whether this person may claim it
# is MerchTrack::Claim's call, and a refusal comes back as a friendly message.
class MerchClaimsController < ApplicationController
  before_action :require_login, :require_onboarded
  before_action { require_feature!(:merch_track) }

  def create
    week = week_from(params[:starts_on]) or raise ActionController::RoutingError, "Not Found"
    result = MerchTrack::Claim.call(user: current_user, week: week)
    notice = result.created ? "Claimed: #{result.claim.item_name}. The team will message you on Slack to arrange delivery." : "You've already claimed this reward."
    redirect_to back_path, notice: notice
  rescue MerchTrack::Error => error
    redirect_to back_path, alert: error.message
  end

  private

  def week_from(value)
    Game::Weeks.starting(Date.iso8601(value.to_s))
  rescue Date::Error
    nil
  end

  # Back to the page the button was on (a fixed list, never a client-supplied URL).
  def back_path = params[:from] == "dashboard" ? dashboard_path : merch_path
end
