module Admin
  # The one onboarding funnel (OnboardingFunnel): from the landing page to the first purchase, filtered to a sign-up week. Read-only aggregates;
  # same 404 as every admin page for anyone who is not staff (BaseController).
  class FunnelController < BaseController
    def show
      @today = Time.current.utc.to_date
      @week = OnboardingFunnel.week_for(params[:week], today: @today)
      @funnel = OnboardingFunnel.call(week: @week, today: @today)
    end
  end
end
