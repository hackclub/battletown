require "test_helper"

# Which pages may carry Orpheus. The route walk fails for a new route that is neither
# on the excluded list nor plainly a normal page, so a new checkout-like page has to be decided on purpose.
class Nps::SurfacesTest < ActiveSupport::TestCase
  def request(verb: "GET", format: "html", xhr: false, frame: nil)
    env = Rack::MockRequest.env_for("/x.#{format}", method: verb)
    env["HTTP_X_REQUESTED_WITH"] = "XMLHttpRequest" if xhr
    env["HTTP_TURBO_FRAME"] = frame if frame
    ActionDispatch::Request.new(env)
  end

  def allowed?(controller, action = "index", **options) = Nps::Surfaces.page_allowed?(controller, action, request(**options))

  # What must never show Orpheus: onboarding, sign-in and OAuth, the shop confirm page and its address step, orders, the
  # free sticker form, the ship form and review, the staff area and the dev tools, and the feedback page (it asks the question itself).
  NEVER = %w[onboardings sessions hackatime_connections landing referrals short_links email_unsubscribes orders shop_addresses sticker_claims ships feedback
             admin/nps admin/orders admin/dashboard admin/users dev/hours dev/simulator api/privacy].freeze
  # Ordinary signed-in pages.
  NORMAL = %w[dashboard projects settings profiles merch plinko teams settings/notifications hackatime_links link_suggestions].freeze

  test "pages that must not show Orpheus never do, whatever the action" do
    NEVER.each { |controller| %w[index show new create edit].each { |action| assert_not allowed?(controller, action), "#{controller}##{action}" } }
  end

  test "the Armoury (the prize grid) and the shop confirm page are out; the dashboard is in" do
    assert_not allowed?("shop", "show")
    assert_not allowed?("shop", "index")
    assert allowed?("dashboard", "show")
  end

  test "ordinary signed-in pages show it" do
    NORMAL.each { |controller| assert allowed?(controller, "index"), controller }
  end

  test "only plain HTML page navigations: not a Turbo Frame, not JSON, not a background request, not a write" do
    assert allowed?("dashboard", "show")
    assert_not allowed?("dashboard", "show", frame: "add_project")
    assert_not allowed?("dashboard", "show", format: "json")
    assert_not allowed?("dashboard", "show", xhr: true)
    assert_not allowed?("dashboard", "show", verb: "POST")
  end

  test "every real route is either excluded on purpose or an ordinary page: the walk covers new routes" do
    walked = Rails.application.routes.routes.filter_map do |route|
      controller = route.defaults[:controller]
      [ controller, route.defaults[:action] ] if controller.present? && route.verb.to_s.include?("GET")
    end.uniq
    assert_operator walked.size, :>=, 40
    excluded, shown = walked.partition { |controller, action| Nps::Surfaces.excluded?(controller, action) }
    shown_controllers = shown.map(&:first).uniq
    assert_empty %w[onboardings orders shop_addresses sticker_claims ships sessions] & shown_controllers
    assert_empty shown_controllers.grep(%r{\A(admin|dev|api)/})
    assert_includes shown, %w[dashboard show]
    assert_includes excluded, %w[shop index]
    assert_includes excluded, %w[shop show]
  end
end
