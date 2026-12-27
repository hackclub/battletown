# The ship form's automatic checks, as JSON, while the player fills in the two links (Ships::LinkChecks). The owner's project only: anyone else's id is the
# plain 404. Guidance for the form: the answers never decide anything on the server.
class ShipChecksController < ApplicationController
  before_action :require_login, :require_onboarded

  def show
    project = current_user.projects.find(params[:project_id])
    items = Ships::LinkChecks.call(repo_url: params[:repo_url], demo_url: params[:demo_url], since: since(project), **demo_answers)
    response.headers["Cache-Control"] = "private, no-store"
    render json: { items: items }
  end

  private

  # Development only, for looking at the form with every check passing (SHIP_CHECKS_DEMO=pass) or the usual failing ones (fail): GitHub and the play link are not asked.
  def demo_answers
    return {} unless Rails.env.development? && ENV["SHIP_CHECKS_DEMO"].present?

    pass = ENV["SHIP_CHECKS_DEMO"] == "pass"
    demo = params[:demo_url].to_s
    { github: lambda { |path|
        if path.include?("/commits") then [ 200, (pass ? [ { sha: "a" } ] : []).to_json ]
        elsif path.end_with?("/readme") then [ 200, { encoding: "base64", content: Base64.strict_encode64(pass ? "Play it at #{demo}" : "Nothing here") }.to_json ]
        else [ 200, { private: false }.to_json ]
        end
      }, probe: ->(_url) { pass ? :ok : :fail } }
  end

  # The moment the project's last ship's window closed, in the player's own days (or when it was sent, if that was earlier); nil for a first ship.
  def since(project)
    last = project.ships.window_taken.order(:window_end_date).last
    return unless last

    zone = ActiveSupport::TimeZone[current_user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
    day_end = zone.local(last.window_end_date.year, last.window_end_date.month, last.window_end_date.day).end_of_day
    # A ship sent on its own last date (the same evening) closes at that moment, so work after it counts as new (Ships::Window).
    [ day_end, last.submitted_at ].compact.min
  end
end
