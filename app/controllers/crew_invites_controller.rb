# The team pop-up (flag `team`), the one place a team is managed: `new` is its content (the Turbo Frame "crew_invite", also a plain page without JavaScript):
# the people in the team, who asked to join (Accept and Decline), the team's link to share, the bonus earned, the name and leaving. Its forms go to TeamsController
# and TeamRequestsController, which answer by showing it again with a message. `link` gives the team's link (starting the team when there is none) and when it
# expires, as JSON for the fetch. Opening the pop-up never asks for it without a team: that takes the "Get link" button. Signed in and onboarded only; while the flag is off every route is a 404.
class CrewInvitesController < ApplicationController
  before_action { require_feature!(:team) }
  # `link` is also asked by the onboarding team step, where the player is not onboarded yet (it sends them back to /onboarding, which the fetch cannot read).
  before_action :require_login
  before_action :require_onboarded, except: :link
  before_action :set_no_store

  def new
    @config = Teams::Config.current
    @summary = Teams::Summary.for(current_user)
    @team = @summary.team
    @slots = Teams::Invites.open_slots(current_user)
    if @team
      @members = TeamMembership.where(team_id: @team.id).includes(:user).order(:joined_at, :id).map(&:user)
      @requests = Teams::Invites.pending_requests_for(current_user).to_a
    else
      @cooldown = TeamCooldown.find_by(user_id: current_user.id)
      @cooldown = nil if @cooldown && @cooldown.ends_at(@config) <= Time.current
    end
    return unless @team&.invite_active?

    @general_link = team_join_url(@team.invite_token)
    @general_link_expires_at = @team.invite_expires_at
  end

  def link
    team = Teams::Invites.general_link_team!(current_user)
    render json: { url: team_join_url(team.invite_token), expires: helpers.team_link_expiry_text(team.invite_expires_at) }
  rescue Teams::Crew::Error => error
    render json: { error: error.message }, status: :unprocessable_content
  end

  private

  def set_no_store
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Robots-Tag"] = "noindex"
  end
end
