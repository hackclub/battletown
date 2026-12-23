# POST /dashboard/timing: the dashboard's JavaScript reports how long that page took (dashboard_timing_controller.js). One log line of
# milliseconds, nothing stored, no person or page address in it (docs/dashboard-measurement.md).
#
# Not an ApplicationController on purpose: this is the page talking by itself, so it must not count as a visit (analytics, the survey's
# page clock) and must never write the session cookie (concerns/background_requests.rb). The forgery check still applies.
class DashboardTimingsController < ActionController::Base
  KINDS = %w[load turbo].freeze
  FIELDS = %w[ttfb dom load complete].freeze
  MAX_MS = 10.minutes.in_milliseconds

  before_action { request.session_options[:skip] = true }

  def create
    return head :unauthorized unless session[:user_id]

    times = FIELDS.filter_map { |field| [ field, params[field] ] if milliseconds?(params[field]) }
    return head :unprocessable_entity unless KINDS.include?(params[:kind]) && times.any?

    logger.info("dashboard_timing kind=#{params[:kind]} #{times.map { |field, ms| "#{field}=#{ms}" }.join(" ")}")
    head :no_content
  end

  private

  def milliseconds?(value) = value.is_a?(Integer) && value.between?(0, MAX_MS)
end
