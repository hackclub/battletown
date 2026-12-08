# The ship form's automatic checks, as JSON, while the player fills in the two links (Ships::LinkChecks). The owner's project only: anyone else's id is the
# plain 404. Guidance for the form: the answers never decide anything on the server.
class ShipChecksController < ApplicationController
  before_action :require_login, :require_onboarded

  def show
    project = current_user.projects.find(params[:project_id])
    items = Ships::LinkChecks.call(repo_url: params[:repo_url], demo_url: params[:demo_url], since: since(project))
    response.headers["Cache-Control"] = "private, no-store"
    render json: { items: items }
  end

  private

  # The moment the project's last ship's window closed, in the player's own days; nil for a first ship.
  def since(project)
    last = project.ships.window_taken.order(:window_end_date).last
    return unless last

    zone = ActiveSupport::TimeZone[current_user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
    zone.local(last.window_end_date.year, last.window_end_date.month, last.window_end_date.day).end_of_day
  end
end
