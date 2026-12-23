# The signed-in person's own crew (the "team bonus", flag `team`). There is no team page any more: everything about the team (its people, who asked to join,
# the invite link, leaving) is in the invite pop-up on the dashboard (CrewInvitesController, crew_invites/new). /team itself redirects to
# the dashboard with that pop-up open, and the changes made from inside the pop-up (leave) answer by showing the pop-up again with a
# message. Signed in and onboarded only, and there is no id in any route: it is always the current user's crew. While the flag is off every route here is a 404.
class TeamsController < ApplicationController
  before_action { require_feature!(:team) }
  before_action :require_login, :require_onboarded

  def show
    redirect_to dashboard_path(crew: 1)
  end

  def leave
    Teams::Crew.leave!(user: current_user)
    flash[:changed] = true # the dashboard behind the pop-up shows the team's places: it is loaded again when the pop-up closes
    back notice: "You left the team. Coins you already earned stay yours."
  rescue Teams::Crew::Error => error
    back alert: error.message
  end

  private

  # The pop-up again (inside its Turbo Frame it replaces the frame; as a plain page it is the pop-up's own page).
  def back(**message)
    redirect_to new_crew_invite_path, **message, status: :see_other
  end
end
