# Orpheus, the in-app NPS prompt: the one place that decides whether a page carries it. The layout calls `nps_orpheus` once, after the page.
module NpsHelper
  # The prompt, or nil. All of these must hold, checked cheapest first:
  # - flag `nps_prompt` is on for the person (and `nps`, `nps_verdict` is nil without it, and for anyone who is not a participant),
  # - the cadence says a prompt is due now (with staged timing, flag `nps_stages`: an ask is open and its gap has passed, and the page is not the first of
  #   the visit),
  # - the page is one where Orpheus may show (Nps::Surfaces: a plain page navigation, not onboarding, checkout, ship form, staff, ...),
  # - the page did not opt out with `content_for :no_nps_orpheus`, and it is a normal 200 page (not an error),
  # - it has not been placed already on this page (one Orpheus, even if a layout and a view both ask).
  # `content_for :nps_orpheus_lift` (the dashboard) is a CSS selector for the page's own controls: Orpheus moves above them if they would be under it.
  def nps_orpheus
    return if @nps_orpheus_placed
    return unless nps_orpheus_allowed?

    verdict = nps_verdict
    @nps_orpheus_placed = true
    nps_orpheus_shown(verdict)
    render "nps/orpheus", verdict: verdict, copy: Nps::Copy.current, script_copy: Nps::Copy.for_script, window: Nps::WindowToken.generate(current_user, verdict.window_date),
                          avoid: content_for(:nps_orpheus_lift).to_s.strip
  end

  private

  # The verdict (which reads the database) comes last, so a page that could never carry Orpheus costs nothing.
  def nps_orpheus_allowed?
    signed_in? && !content_for?(:no_nps_orpheus) && response.status == 200 && Nps::Surfaces.page_allowed?(controller_path, action_name, request) &&
      Features.enabled?(:nps_prompt, current_user) && nps_verdict&.due?
  end

  # Said once per person and prompt window however many pages show it (Analytics deduplicates), never for a browser's background prefetch.
  def nps_orpheus_shown(verdict)
    return if Analytics::RequestInfo.new(request).prefetch?

    Analytics::Product.nps_prompt_shown(current_user, channel: "orpheus", window_date: verdict.window_date, nth: Nps::Cadence.ignored_in_a_row(nps_state) + 1,
                                      stage: verdict.stage)
  end
end
