# Requests the page makes by itself (the dashboard's polls, Turbo's hover prefetch) must never write the session cookie.
#
# The session is a cookie store with a sliding expiry, so any response that loaded the session re-sends the whole cookie as that request saw
# it. A poll that left before POST /auth/github stored the OAuth state, and lands after it, overwrites the new cookie with the old one: the
# callback then finds no state and OmniAuth ends in csrf_detected ("GitHub wasn't connected"). Hack Club sign-in and Hackatime share this.
# The session can still be read, so these requests still authenticate; they just never refresh the cookie (real page loads do, so the
# 30-day idle timeout still slides) and never sweep the flash a real page is about to show.
module BackgroundRequests
  extend ActiveSupport::Concern

  # The page's own fetches of a full page (Hackatime and commit watchers) send this, since a plain fetch looks like a visit to the server.
  HEADER = "X-Background-Request".freeze

  included do
    before_action :skip_session_write_for_background_request
  end

  class_methods do
    # JSON endpoints that exist only to be polled: always background. They render no form token, so there is nothing to store.
    def background_endpoint(*actions)
      before_action(only: actions) { request.session_options[:skip] = true }
    end
  end

  private

  def skip_session_write_for_background_request
    return unless background_request?
    # A page rendered during a first request carries a CSRF token that only exists once it is stored in the session, so a session that does
    # not hold one yet still has to be written.
    return unless session.key?(:_csrf_token)

    request.session_options[:skip] = true
  end

  def background_request?
    request.headers["X-Sec-Purpose"] == "prefetch" || request.headers[HEADER].present?
  end
end
