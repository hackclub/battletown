# A personal crew invite (/team/invite/<token>, flag `team`): made for one person, so only that person can open it and join. Anyone else
# who is signed in sees one plain "this invite is for someone else" page (it names nobody) and the invite stays unused. An unknown,
# expired or used token is the same plain 404 as a bad general link, so the page never says which invites exist. Joining is immediate.
class TeamInvitesController < ApplicationController
  before_action { require_feature!(:team) }
  before_action :require_login, :require_onboarded
  before_action :set_no_store
  before_action :set_invite

  def show
    return redirect_to(team_path, notice: "You are already in this crew.") if own_crew?

    load_state
  end

  def create
    Teams::Invites.accept_personal!(user: current_user, token: params[:token])
    redirect_to team_path, notice: "You joined the crew."
  rescue Teams::Invites::NotForYou
    render :not_for_you, status: :forbidden
  rescue Teams::Crew::InviteInvalid
    render "team_joins/invalid", status: :not_found
  rescue Teams::Crew::Error => error
    load_state
    @error = error.message
    render :show, status: :unprocessable_content
  end

  private

  def set_invite
    @invite = Teams::Invites.find_invite(params[:token])
    return render("team_joins/invalid", status: :not_found) unless @invite&.active?

    render :not_for_you, status: :forbidden unless @invite.invitee_id == current_user.id
  end

  def set_no_store
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Robots-Tag"] = "noindex"
  end

  def own_crew? = TeamMembership.exists?(user_id: current_user.id, team_id: @invite.team_id)

  def load_state
    @inviter = @invite.inviter
    @member_count = @invite.team.memberships.count
    @current_crew = TeamMembership.exists?(user_id: current_user.id)
    @cooldown = TeamCooldown.find_by(user_id: current_user.id)
    @cooldown = nil if @cooldown && @cooldown.ends_at <= Time.current
  end
end
