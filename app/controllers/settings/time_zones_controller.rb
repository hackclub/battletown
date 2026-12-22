module Settings
  # The browser reports its own time zone (controllers/time_zone_detect_controller.js, on every page of an onboarded player whose zone was not
  # chosen by hand). PATCH /settings/time_zone with an IANA name; answers 204 whatever happens (nothing to show).
  class TimeZonesController < ApplicationController
    before_action :require_login, :require_onboarded

    def update
      name = TimeZoneName.from_browser(params[:time_zone])
      if name && current_user.detect_time_zone(name)
        Notifications::Scheduler.refresh(current_user)
      end
      head :no_content
    end
  end
end
