# A team join request's address (/team/requests/<token>, flag `team`). Accept and Decline are in the team pop-up on the dashboard now (crew_invites/new lists the
# requests with both buttons), so GET only sends a member there, and PATCH is what those two buttons send. The token is random and expires with the request;
# it works only for people in that crew: anyone else gets the same plain 404 as a bad link. Any member can answer; the first answer wins.
class TeamRequestsController < ApplicationController
  before_action { require_feature!(:team) }
  before_action :require_login, :require_onboarded
  before_action :set_no_store
  before_action :set_request

  def show
    redirect_to dashboard_path(crew: 1)
  end

  def update
    accept = params[:decision] == "accept"
    Teams::Invites.decide!(request: @request, by: current_user, accept: accept)
    name = helpers.crew_member_name(@request.user)
    flash[:changed] = true if accept # a new crewmate: the dashboard's empty places change
    redirect_to new_crew_invite_path, notice: accept ? "#{name} joined your team." : "You declined #{name}.", status: :see_other
  rescue Teams::Crew::Error => error
    redirect_to new_crew_invite_path, alert: error.message, status: :see_other
  end

  private

  def set_request
    @request = TeamJoinRequest.find_by_decision_token(params[:token])
    member = @request && TeamMembership.exists?(user_id: current_user.id, team_id: @request.team_id)
    render "team_joins/invalid", status: :not_found unless member
  end

  def set_no_store
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Robots-Tag"] = "noindex"
  end
end
