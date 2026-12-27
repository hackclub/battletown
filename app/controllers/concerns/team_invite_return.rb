# Keeps a team invite link through sign-in and onboarding (flag `team`). Someone who opens /team/join/<token> before they are signed in
# and onboarded has the token kept in the session; it outlives the sign-in (ApplicationController#sign_in), and the first dashboard visit
# sends them back to the link, once. Nothing is joined or asked for by itself: they still press "Ask to join" there.
module TeamInviteReturn
  SESSION_KEY = :team_invite

  private

  def keep_team_invite
    session[SESSION_KEY] = params[:token] unless signed_in? && current_user.onboarded?
  end

  # The invite they came in with is still one that works (an expired one changes nothing in onboarding).
  def team_invite_waiting?
    session[SESSION_KEY].present? && Teams::Crew.find_by_token(session[SESSION_KEY])&.invite_active? == true
  end

  def resume_team_invite
    return unless session[SESSION_KEY] && feature?(:team, current_user)

    flash.keep
    redirect_to team_join_path(session.delete(SESSION_KEY))
  end
end
