# A crew join request's confirm page (/team/requests/<signed id>, flag `team`): who asked, with Accept and Decline. The address is signed (it carries
# no row number and expires with the request), it is the link in the Slack DM and in the crew page's list, and it works only for people in that
# crew: anyone else gets the same plain 404 as a bad link. Any member can answer; the first answer wins. The Slack bot cannot send buttons
# (chat:write only), so this page is the confirmation the DM links to.
class TeamRequestsController < ApplicationController
  before_action { require_feature!(:team) }
  before_action :require_login, :require_onboarded
  before_action :set_no_store
  before_action :set_request

  def show
    @asker = @request.user
    @team = @request.team
    @member_count = @team.memberships.count
  end

  def update
    accept = params[:decision] == "accept"
    Teams::Invites.decide!(request: @request, by: current_user, accept: accept)
    name = helpers.crew_member_name(@request.user)
    redirect_to team_path, notice: accept ? "#{name} joined your crew." : "You declined #{name}.", status: :see_other
  rescue Teams::Crew::Error => error
    redirect_to team_path, alert: error.message, status: :see_other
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
