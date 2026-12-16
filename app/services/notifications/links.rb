module Notifications
  # Absolute links for Slack messages, built on the app's public URL (APP_URL). Every notification that points at a page
  # sends it as a Slack button (Message.buttons_for), never as an address pasted in the text.
  module Links
    module_function

    def base = ENV.fetch("APP_URL", "http://localhost:3000").to_s.strip.chomp("/")

    # The "Link Hackatime projects" pop-up on the dashboard (GET /projects/link sends signed-in players there with the pop-up open, and signed-out ones through sign-in first).
    def projects = absolute(routes.link_projects_path)

    def dashboard = absolute(routes.dashboard_path)

    # The dashboard with the commit pop-up already open (/dashboard?commit=1).
    def dashboard_commit = absolute(routes.dashboard_path(commit: 1))

    def ship_form(project_id) = absolute(routes.new_project_ship_path(project_id))

    # The ship form pre-filled from a rejected ship, so a fix is one click away.
    def fix_ship(ship) = absolute(routes.new_project_ship_path(ship.project_id, from: ship.id))

    def ship(ship) = absolute(routes.ship_path(ship))

    # The buyer's own order page (the only place a tracking number is shown; it never goes in a message).
    def order(order) = absolute(routes.order_path(order))

    # A team join request is answered in the team pop-up on the dashboard (/dashboard?crew=1 opens it): it lists who asked with Accept and Decline.
    def crew_request(_request) = absolute(routes.dashboard_path(crew: 1)) # the dashboard with the team pop-up open: the request is answered there

    # Email only: the notification settings (a section of the Settings page) and the signed unsubscribe page (GET shows it, POST acts).
    def settings = absolute(routes.settings_path(anchor: "notifications"))

    def email_unsubscribe(token) = absolute(routes.email_unsubscribe_path(token: token))

    # Engine DMs (Dms): a button's tracked address (counts the click, then redirects to the button's real address). The token is the credential.
    def dm_click(token, position) = absolute(routes.dm_link_path(token: token, b: position))

    # The same for the n-th button with a url inside a variant's pasted Block Kit (Dms::BlockKit.wire), counted from 0 in document order.
    def dm_block_click(token, position) = absolute(routes.dm_link_path(token: token, k: position))

    def absolute(path) = "#{base}#{path}"
    def routes = Rails.application.routes.url_helpers
    private_class_method :absolute, :routes
  end
end
