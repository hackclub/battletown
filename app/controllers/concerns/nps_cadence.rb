# Included in ApplicationController. The survey's per-request half (flag `nps`; with it off this reads nothing):
#
# `nps_state` / `nps_verdict` for a view or helper (Orpheus): the signed-in person's NpsState row, loaded at most once per request (one
# query on the unique user index), and what Nps::Cadence says about it. nil when the flag is off, nobody is signed in, or the person is
# not a participant (not onboarded, staff, simulated players, testers). Nothing is written here: the survey is in-app only, so nothing
# records when someone was on the site.
module NpsCadence
  extend ActiveSupport::Concern

  included do
    helper_method :nps_state, :nps_verdict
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
end
