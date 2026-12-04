# The signed-in person's own crew (the "team bonus", flag `team`). There is no crew page any more: everything about the crew (its people, who asked to join,
# the invite link, the bonus, the name, leaving) is in the invite pop-up on the dashboard (CrewInvitesController, crew_invites/new). /team itself redirects to
# the dashboard with that pop-up open, and the changes made from inside the pop-up (rename, a new link, leave) answer by showing the pop-up again with a
# message. Signed in and onboarded only, and there is no id in any route: it is always the current user's crew. While the flag is off every route here is a 404.
class TeamsController < ApplicationController
  before_action { require_feature!(:team) }
  before_action :require_login, :require_onboarded

  def show
    redirect_to dashboard_path(crew: 1)
  end

  def update
    Teams::Crew.rename!(user: current_user, name: name_param)
    back notice: "Crew name saved."
  rescue Teams::Crew::Error, ActiveRecord::RecordInvalid => error
    back alert: friendly(error)
  end

  def invite
    Teams::Crew.regenerate_invite!(user: current_user)
    back notice: "Here is a new invite link. The old one does not work any more."
  rescue Teams::Crew::Error => error
    back alert: error.message
  end

  def leave
    Teams::Crew.leave!(user: current_user)
    flash[:changed] = true # the dashboard behind the pop-up shows the crew's places: it is loaded again when the pop-up closes
    back notice: "You left the crew. Coins you already earned stay yours."
  rescue Teams::Crew::Error => error
    back alert: error.message
  end

  private

  # The pop-up again (inside its Turbo Frame it replaces the frame; as a plain page it is the pop-up's own page).
  def back(**message)
    redirect_to new_crew_invite_path, **message, status: :see_other
  end

  def name_param = params.dig(:team, :name).to_s

  def friendly(error)
    return error.message if error.is_a?(Teams::Crew::Error)

    "The crew name can be up to #{Team::NAME_MAX} characters, with no special control characters."
  end
end
