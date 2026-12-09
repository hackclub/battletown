# Orpheus, the in-app NPS prompt: the one place that decides whether a page carries it. The layout calls `nps_orpheus` once, after the page.
module NpsHelper
  # The prompt, or nil. All of these must hold, checked cheapest first:
  # - flag `nps_prompt` is on for the person (and `nps`, `nps_verdict` is nil without it, and for anyone who is not a participant),
  # - the cadence says a prompt is due now,
  # - the page is one where Orpheus may show (Nps::Surfaces: a plain page navigation, not onboarding, checkout, ship form, staff, ...),
  # - the page did not opt out with `content_for :no_nps_orpheus`, and it is a normal 200 page (not an error),
  # - it has not been placed already on this page (one Orpheus, even if a layout and a view both ask).
  # `content_for :nps_orpheus_lift` (the dashboard) is a CSS selector for the page's own controls: Orpheus moves above them if they would be under it.
  # Someone who wrote feedback in the last few days (Nps::Feedback.wrote_recently?) gets the brief Orpheus: picking a number sends it at once,
  # with no pop-up of questions, and the thanks carries a small link to the feedback page instead.
  def nps_orpheus
    return if @nps_orpheus_placed
    return unless nps_orpheus_allowed?

    verdict = nps_verdict
    @nps_orpheus_placed = true
    nps_orpheus_shown(verdict)
    render "nps/orpheus", verdict: verdict, copy: Nps::Copy.current, script_copy: Nps::Copy.for_script, window: Nps::WindowToken.generate(current_user, verdict.window_date),
                          avoid: content_for(:nps_orpheus_lift).to_s.strip, brief: Nps::Feedback.wrote_recently?(current_user)
  end

  private

  def nps_orpheus_allowed?
    signed_in? && nps_verdict&.due? && Features.enabled?(:nps_prompt, current_user) && !content_for?(:no_nps_orpheus) &&
      response.status == 200 && Nps::Surfaces.page_allowed?(controller_path, action_name, request)
  end

  # Said once per person and prompt window however many pages show it (Analytics deduplicates), never for a browser's background prefetch.
  def nps_orpheus_shown(verdict)
    return if Analytics::RequestInfo.new(request).prefetch?

    Analytics::Product.nps_prompt_shown(current_user, channel: "orpheus", window_date: verdict.window_date, nth: Nps::Cadence.ignored_in_a_row(nps_state) + 1)
  end
end
