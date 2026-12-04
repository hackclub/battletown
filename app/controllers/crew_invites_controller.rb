# The crew invite pop-up (flag `team`): `new` is the pop-up's content (the Turbo Frame "crew_invite", also a plain page without JavaScript) and `link`
# gives the crew's link (starting the crew when there is none). JSON for the fetch. Signed in and onboarded only; while the flag is off every route is a 404.
class CrewInvitesController < ApplicationController
  before_action { require_feature!(:team) }
  before_action :require_login, :require_onboarded
  before_action :set_no_store

  def new
    @config = Teams::Config.current
    @team = Teams::Invites.crew_of(current_user)
    @slots = Teams::Invites.open_slots(current_user)
    @cooldown = TeamCooldown.find_by(user_id: current_user.id) unless @team
    @cooldown = nil if @cooldown && @cooldown.ends_at(@config) <= Time.current
    @general_link = team_join_url(@team.invite_token) if @team&.invite_active?
  end

  def link
    team = Teams::Invites.general_link_team!(current_user)
    render json: { url: team_join_url(team.invite_token) }
  rescue Teams::Crew::Error => error
    render json: { error: error.message }, status: :unprocessable_content
  end

  private

  def set_no_store
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Robots-Tag"] = "noindex"
  end
end
