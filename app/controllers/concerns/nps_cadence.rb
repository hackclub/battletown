# Included in ApplicationController. The survey's per-request half (flag `nps`; with it off this reads nothing and writes nothing):
#
# - `nps_state` / `nps_verdict` for a view or helper (Orpheus): the signed-in person's NpsState row, loaded at most once per request
#   (one query on the unique user index), and what Nps::Cadence says about it. nil when the flag is off, nobody is signed in, or the
#   person is not a participant (not onboarded, staff, simulated players, testers).
# - the presence stamp: after the response is built, a signed-in page view writes `nps_states.last_seen_at`, at most once every
#   `nps.presence_write_minutes` per person (a compare against the row already loaded; the common page view writes nothing). It is what
#   "on the platform" means for the Slack DM rule. HTML page navigations only: never an asset, a JSON poll, a Turbo Frame, the survey
#   page or the staff areas (Nps::Surfaces), and never for a prefetch. A failure here never breaks the page.
module NpsCadence
  extend ActiveSupport::Concern

  included do
    helper_method :nps_state, :nps_verdict
    after_action :nps_note_presence
  end

  private

  def nps_participant?
    return @nps_participant if defined?(@nps_participant)

    @nps_participant = session[:user_id].present? && Features.enabled?(:nps, current_user) && Nps::Eligibility.participant?(current_user)
  end

  # The person's row, or nil (no row yet, or not a participant).
  def nps_state
    return nil unless nps_participant?

    @nps_state = NpsState.find_by(user_id: current_user.id) unless defined?(@nps_state)
    @nps_state
  end

  def nps_verdict
    return nil unless nps_participant?

    @nps_verdict ||= Nps::Cadence.verdict(current_user, state: nps_state, now: Time.current)
  end

  def nps_note_presence
    return unless response.status == 200 && response.media_type == "text/html" && nps_participant?
    return unless Nps::Surfaces.presence_page?(controller_path, request) && !analytics_request.prefetch?

    now = Time.current
    return unless Nps::Presence.stale?(nps_state, now: now)

    state = nps_state
    return unless Nps::Presence.stamp!(current_user, now: now)

    state ? state.last_seen_at = now : remove_instance_variable(:@nps_state)
  end
end
