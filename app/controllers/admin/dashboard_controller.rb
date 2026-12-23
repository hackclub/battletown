module Admin
  # The admin home. What is waiting on staff is read live and renders at once (AdminWaiting); everything else is a section that loads on its own as a
  # lazy Turbo Frame from `section`, read through AdminCache (stale-while-revalidate, kept warm by `admin:warm`), so a slow query never holds up
  # the waiting counts or another section. Aggregates only: the one place a person is named is the "stuck" list, linked to their admin page.
  class DashboardController < BaseController
    def show
      @waiting = AdminWaiting.call
      @nps = AdminOverview.nps # live too: one indexed read, and nil while the survey is off
      @nps_recent = (Nps::Stats.recent if @nps) # every answer in the last 10 days, the same figure as /admin/nps?view=10d
    end

    # The old metrics and funnel pages moved into the dashboard's People and Onboarding sections.
    def metrics = redirect_to(admin_root_path(anchor: "people"), status: :moved_permanently)

    def funnel = redirect_to(admin_root_path(anchor: "pipeline"), status: :moved_permanently)

    SECTIONS = { "hours" => "hours", "people" => "people", "pipeline" => "pipeline", "program" => "program" }.freeze

    # One section of numbers, as the frame's content (a bare frame for Turbo, the page around it when opened on its own).
    def section
      @section = SECTIONS.fetch(params[:section]) # the route allows only these four; a lookup keeps the partial name out of user input
      today = AdminClock.today
      week = (OnboardingFunnel.week_for(params[:week], today: today)&.starts_on&.iso8601 if @section == "pipeline")
      entry = AdminCache.fetch(:"overview_#{@section}", today: today.iso8601, week: week)
      @data = entry.value
      @computed_at = entry.computed_at
      @week = week
      render :section, layout: !turbo_frame_request?
    end
  end
end
