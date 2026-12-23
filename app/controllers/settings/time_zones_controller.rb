module Settings
  # The browser reports its own time zone (controllers/time_zone_detect_controller.js, on every page of an onboarded player whose zone was not
  # chosen by hand). PATCH /settings/time_zone with an IANA name; answers 204 whatever happens (nothing to show).
  # For a zone chosen by hand, controllers/time_zone_offer_controller.js asks GET /settings/time_zone?time_zone=<IANA name> whether to offer
  # the browser's zone (JSON, or 204 when there is nothing to offer), and POST /settings/time_zone/switch makes it the chosen one.
  class TimeZonesController < ApplicationController
    before_action :require_login, :require_onboarded
    # Sent in the background while the page is in use: it must never write the session cookie, or it could put back an older one and lose the
    # message ("Saved") the person's own click just set.
    before_action { request.session_options[:skip] = true }

    def show
      name = TimeZoneName.from_browser(params[:time_zone])
      user = current_user
      return head :no_content unless name && user.time_zone_source == "chosen" && user.time_zone != name

      render json: { zone: name, current: user.time_zone }
    end

    def update
      name = TimeZoneName.from_browser(params[:time_zone])
      if name && current_user.detect_time_zone(name)
        Notifications::Scheduler.refresh(current_user)
      end
      head :no_content
    end

    def switch
      name = TimeZoneName.from_browser(params[:time_zone])
      return head :unprocessable_entity unless name

      current_user.choose_time_zone(name)
      if current_user.save
        Notifications::Scheduler.refresh(current_user)
        render json: { zone: name }
      else
        head :unprocessable_entity
      end
    end
  end
end
