# GitHub account linking for the dashboard's commit marks. Additive to Hack Club Auth like HackatimeConnectionsController: the visitor must already be
# signed in and onboarded, and nothing here creates a user or a session. Both ends go back to the dashboard with the commit pop-up open; Disconnect lives in Settings and goes back there.
class GithubConnectionsController < ApplicationController
  include SettingsPage

  ALREADY_LINKED = "That GitHub account is already used by another Battletown account.".freeze

  before_action :require_login
  before_action :require_onboarded
  before_action :no_store

  # GET /auth/github/callback. OmniAuth has already checked the state and exchanged the code by now.
  def create
    auth = request.env["omniauth.auth"]
    uid = auth&.provider.to_s == "github" ? auth.uid.to_s : nil
    login = auth&.info&.nickname.to_s
    token = auth&.credentials&.token.to_s
    unless uid&.match?(GithubConnection::UID_FORMAT) && login.match?(GithubConnection::LOGIN_FORMAT) && token.present?
      return redirect_to dashboard_path(commit: 1), alert: "We couldn't reach GitHub. Please try again."
    end
    return redirect_to dashboard_path(commit: 1), alert: ALREADY_LINKED if GithubConnection.where(github_uid: uid).where.not(user_id: current_user.id).exists?

    connection = current_user.github_connection || current_user.build_github_connection
    connection.update!(github_uid: uid, login: login, access_token: token, scopes: auth.credentials.scope.to_s.first(100), connected_at: Time.current, needs_reconnect: false)
    redirect_to dashboard_path(commit: 1)
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    redirect_to dashboard_path(commit: 1), alert: ALREADY_LINKED
  end

  # POST /auth/github in development with no GitHub app: connects at once to the fake GitHub (Github::DevFake). The route only exists then.
  def fake
    return head :not_found unless Github::Config.dev_fake?

    Github::DevFake.connect!(current_user)
    redirect_to dashboard_path(commit: 1), status: :see_other
  end

  # DELETE /auth/github: the player disconnects their GitHub account. Only their own connection row goes: commit marks, hours, ships and projects (the project's
  # repository link included) stay as they are, and the dashboard treats them like a player who never connected (Github::Commits answers :no_connection, so the
  # pop-up asks to connect again). The token is revoked at GitHub on a best effort basis (Github::Api.revoke_grant): a failure there never blocks the disconnect.
  def destroy
    connection = current_user.github_connection
    if connection
      token = connection.access_token
      connection.destroy!
      current_user.association(:github_connection).reset
      Github::Api.revoke_grant(token: token) unless Github::DevFake.token?(token)
    end
    return redirect_to dashboard_path(commit: 1), status: :see_other unless params[:from] == "settings"

    # From Settings: stay in Settings (the pop-up draws its sections again with a note; the page goes back to its GitHub section).
    message = "GitHub disconnected."
    return render_settings_frame(saved: "github", message: message) if settings_frame?

    redirect_to settings_path(anchor: "github"), notice: message, status: :see_other
  end

  private

  def no_store
    response.headers["Cache-Control"] = "no-store"
  end
end
