# Included in ApplicationController. The survey's per-request half (flag `nps`; with it off this reads nothing):
#
# `nps_state` / `nps_verdict` for a view or helper (Orpheus): the signed-in person's NpsState row, loaded at most once per request (one
# query on the unique user index), and what Nps::Cadence says about it. nil when the flag is off, nobody is signed in, or the person is
# not a participant (not onboarded, staff, simulated players, testers). The survey is in-app only, so nothing records when someone was on the site.
#
# With the flag `nps_stages` (staged timing, Nps::Asks) the verdict comes from the person's oldest open ask (one indexed query, memoized, and only when
# the page is not the first of the visit), and Orpheus never appears on the first page of a visit: a visit is the run of pages with no gap of
# FIRST_PAGE_IDLE_SECONDS, tracked by one integer in the session (`nps_seen_at`, written only for participants with that flag on). It is not the analytics
# visit on purpose: that one is started on the landing page and carried through sign-in (so the first page after signing in would already have it), and
# it does not exist at all for a request that sends Do Not Track or for an excluded person. Signing in resets the session, so the page you land on after
# it is a first page.
module NpsCadence
  extend ActiveSupport::Concern

  # Idle time after which the next page counts as the first of a new visit (the same 30 minutes as Analytics::Visitor), and how often the time is rewritten.
  FIRST_PAGE_IDLE_SECONDS = 30.minutes.to_i
  FIRST_PAGE_TOUCH_SECONDS = 60
  FIRST_PAGE_KEY = :nps_seen_at

  included do
    helper_method :nps_state, :nps_verdict
    after_action :nps_note_page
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

    @nps_verdict ||= nps_staged? ? nps_staged_verdict : Nps::Cadence.verdict(current_user, state: nps_state, now: Time.current)
  end

  def nps_staged?
    return @nps_staged if defined?(@nps_staged)

    @nps_staged = nps_participant? && Features.enabled?(:nps_stages, current_user)
  end

  # The first page of a visit is held back before anything is read from the database.
  def nps_staged_verdict
    return Nps::Cadence.held(:first_page) if nps_first_page?

    now = Time.current
    ask = nps_ask(now)
    Nps::Cadence.verdict(current_user, state: (nps_state if ask), now: now, staged: true, ask: ask)
  end

  # The person's oldest open ask, loaded once per request.
  def nps_ask(now = Time.current)
    @nps_ask = Nps::Asks.oldest_open(current_user, now: now) unless defined?(@nps_ask)
    @nps_ask
  end

  # True when this request starts a visit: the session has no page time, or its last page was FIRST_PAGE_IDLE_SECONDS or more ago.
  def nps_first_page?
    seen = session[FIRST_PAGE_KEY]
    !(seen.is_a?(Integer) && Time.current.to_i - seen < FIRST_PAGE_IDLE_SECONDS)
  end

  # After a page was served (a 200 that is a page navigation, not a redirect or a background prefetch): the visit has had a page, so the next one is not
  # its first. Every such page counts, including those Orpheus never shows on.
  def nps_note_page
    return unless response.status == 200 && Nps::Surfaces.navigation?(request) && nps_staged?
    return if Analytics::RequestInfo.new(request).prefetch?

    seen = session[FIRST_PAGE_KEY]
    now = Time.current.to_i
    session[FIRST_PAGE_KEY] = now unless seen.is_a?(Integer) && now - seen < FIRST_PAGE_TOUCH_SECONDS
  end
end
