module Nps
  # Which pages may carry the in-app prompt (Orpheus), and which page views count as "on the platform". One list, in one place, so the
  # rule is the same for the helper that renders it and for the tests that walk every route.
  #
  # Orpheus shows on every signed-in HTML page EXCEPT the places where someone is entering something that matters or is not on the
  # main site: onboarding, sign-in and the OAuth hops, the Slack survey page itself, the shop confirm page and its address step,
  # orders (money and an address), the free sticker address form, the ship form and review pages, the staff area and the dev tools.
  # A view can also opt out with `content_for :no_nps_orpheus`. Never in a Turbo Frame, never for a non-HTML response.
  module Surfaces
    # Controllers (as `controller_path`) that never show Orpheus.
    EXCLUDED_CONTROLLERS = %w[
      onboardings feedback sessions hackatime_connections landing referrals short_links email_unsubscribes
      orders shop_addresses sticker_claims ships
    ].freeze
    # Single actions ("controller#action") that never show Orpheus: the shop confirmation page (the price, the balance, "Get this").
    EXCLUDED_ACTIONS = %w[shop#show].freeze
    # Whole areas by path prefix of the controller: staff pages, development tools and the data-deletion API.
    EXCLUDED_AREAS = %w[admin/ dev/ api/].freeze
    # Page views that do not mean "the person is using the site": the Slack survey page (reached from outside) and the same areas.
    NOT_PRESENCE_CONTROLLERS = %w[feedback].freeze

    module_function

    # A plain page navigation: a GET for HTML, not a Turbo Frame, not a background request.
    def navigation?(request)
      request.get? && !request.xhr? && request.headers["Turbo-Frame"].blank? && request.format.html?
    end

    def page_allowed?(controller_path, action_name, request)
      navigation?(request) && !excluded?(controller_path, action_name)
    end

    def excluded?(controller_path, action_name)
      path = controller_path.to_s
      EXCLUDED_CONTROLLERS.include?(path) || EXCLUDED_ACTIONS.include?("#{path}##{action_name}") || EXCLUDED_AREAS.any? { |area| path.start_with?(area) }
    end

    # A page view that updates "last seen": any navigation, on an excluded page too (checking out is being on the platform), except
    # the survey page and the staff, dev and API areas.
    def presence_page?(controller_path, request)
      path = controller_path.to_s
      navigation?(request) && !NOT_PRESENCE_CONTROLLERS.include?(path) && EXCLUDED_AREAS.none? { |area| path.start_with?(area) }
    end
  end
end
