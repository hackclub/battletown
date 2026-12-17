require "test_helper"
require_relative "../support/ysws_import_helper"
require_relative "../support/coins_helper"
require_relative "../support/ships_test_support"

# The Terra path is dark until the `terra_path` flag is on (the production default): no landing, no /terra/* screens, no sign-in match, no dashboard card, no Terra line.
# Crescent is never touched, and what a person already imported stays in the database. The flag-on behavior is covered by ysws_import_test and terra_bonus_screens_test.
class TerraPathOffTest < ActionDispatch::IntegrationTest
  include YswsImportHelper
  include CoinsHelper
  include ShipsTestSupport

  HOUR = 3600
  TERRA_ROUTES = [
    [ :get, "/terra/projects" ], [ :get, "/terra/pick" ], [ :post, "/terra/ships/1" ], [ :post, "/terra/new" ], [ :get, "/terra/rules" ], [ :post, "/terra/rules" ],
    [ :post, "/terra/import" ], [ :post, "/terra/import/dismiss" ], [ :get, "/terra/welcome" ], [ :get, "/terra/screenshots/1" ]
  ].freeze

  setup do
    Flipper.disable(:terra_path)
    OmniAuth.config.test_mode = true
    @new = users(:new_user)
    @old = users(:onboarded)
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def sign_in_as(user, params: {})
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: { "email" => user.email, "name" => "Mira K" } })
    post "/auth/hack_club", params: params, headers: browser_headers
    follow_redirect!
  end

  test "the flag is known and ships off" do
    assert_includes Features::NAMES, :terra_path
    assert_not Features.enabled?(:terra_path)
    assert_not YswsImport.live?("terra")
    assert YswsImport.live?("crescent")
    assert_nil YswsImport::Program.find("terra")
    assert_equal %w[crescent], YswsImport::Program.all.map(&:key)
    assert_equal %w[crescent terra], YswsImport::Program.every.map(&:key)
  end

  test "GET /terra goes to the normal landing with no Terra name, referral source, visit tags or event" do
    get "/terra", headers: browser_headers
    assert_redirected_to "/"
    assert_nil session[:referral_source]
    follow_redirect!
    assert_response :success
    assert_no_match(/terra/i, response.body)
    assert_equal 0, AnalyticsEvent.where(name: "referral_link_hit").count if defined?(AnalyticsEvent)
    assert_not_equal "terra", AnalyticsVisit.last&.utm_source
    assert_not_equal "terra", AnalyticsVisit.last&.referral_slug
  end

  test "GET /terra for a signed-in onboarded player is just the normal root behavior" do
    sign_in_as(@old)
    get "/terra", headers: browser_headers
    assert_redirected_to "/"
    follow_redirect!
    assert_redirected_to "/dashboard"
  end

  test "every /terra/* player route is a 404, signed in or not" do
    TERRA_ROUTES.each do |verb, path|
      public_send(verb, path, headers: browser_headers)
      assert_response :not_found, "#{verb} #{path} signed out"
    end
    sign_in_as(@old)
    TERRA_ROUTES.each do |verb, path|
      public_send(verb, path, headers: browser_headers)
      assert_response :not_found, "#{verb} #{path} signed in"
    end
  end

  test "signing in with an email that has Terra ships matches nothing and lands on normal onboarding" do
    terra_ships_for("new@example.com", terra_ship("recT1"), terra_ship("recT2", title: "Two"))
    sign_in_as(@new, params: { via: "terra" })
    assert_equal 0, @new.imported_ships.count
    assert_no_match %r{/terra}, request.path
    assert_nil YswsImport::Choice.for(@new)
    get "/onboarding"
    assert_redirected_to %r{/onboarding/}
    get "/onboarding/prize"
    assert_no_match(/terra/i, response.body)
  end

  test "a player part-way through the Terra flow is not stuck: normal onboarding, and their stored ships stay" do
    terra_ships_for("new@example.com", terra_ship("recT1"), terra_ship("recT2", title: "Two"))
    Flipper.enable(:terra_path)
    sign_in_as(@new)
    assert_equal :projects, YswsImport::Choice.for(@new).step
    ship = @new.imported_ships.for_program("terra").first
    ship.pick!
    assert_equal :pledge, YswsImport::Choice.for(@new).step
    Flipper.disable(:terra_path)
    assert_nil YswsImport::Choice.for(@new)
    get "/onboarding"
    assert_response :redirect
    assert_no_match %r{terra}, response.location
    get "/onboarding/prize"
    assert_response :success
    assert_no_match(/terra/i, response.body)
    assert_equal 2, @new.imported_ships.count, "nothing is deleted"
    assert @new.imported_ships.picked.exists?
    Flipper.enable(:terra_path)
    assert_equal :pledge, YswsImport::Choice.for(@new).step, "turning the flag on picks the flow up where it was"
  end

  test "no Terra offer card on the dashboard, old or v2, and a stored offer is untouched" do
    terra_ships_for("done@example.com", terra_ship("recT1"))
    Flipper.enable(:terra_path)
    sign_in_as(@old)
    get "/dashboard"
    assert_select ".ysws-offer .next-step__note", /Terra/
    Flipper.disable(:terra_path)
    [ false, true ].each do |v2|
      v2 ? Flipper.enable(:dashboard_v2) : Flipper.disable(:dashboard_v2)
      get "/dashboard"
      assert_response :success
      assert_select ".ysws-offer", 0
      assert_no_match(/terra/i, response.body)
    end
    assert_equal 1, @old.imported_ships.for_program("terra").count
  ensure
    Flipper.disable(:dashboard_v2)
  end

  test "the Terra milestone line and the ship-result Terra line are hidden even with terra_bonus on" do
    Flipper.enable(:terra_bonus)
    YswsParticipant.create!(ysws: "terra", email_digest: YswsParticipant.digest(@old.email))
    project = make_project(@old)
    name = project.hackatime_links.first.hackatime_project
    2.times { |i| code(@old, Date.new(2026, 11, 1 + i), 5 * HOUR, hackatime: name) }
    ship = submit_ship(project)
    Ships::Approve.call(ship: ship, reviewer: @new, approved_seconds: ship.coded_seconds, reduction_reason: "Fewer hours", now: Time.utc(2026, 11, 10, 12))
    Coins::Ledger.credit(user: @old, amount: 15, kind: "ysws_milestone", idempotency_key: YswsImport::Milestone.key(@old), reference: ship, note: "From Terra: 10 hours shipped", created_by: "ysws_milestone")
    sign_in_as(@old)
    get "/projects"
    assert_select "p.ov-hint", text: /From Terra/, count: 0
    get "/ships/#{ship.id}"
    assert_response :success
    assert_no_match(/from Terra/, response.body)
    Flipper.enable(:terra_path)
    get "/ships/#{ship.id}"
    assert_match(/from Terra/, response.body)
  end

  test "the milestone payer needs both flags" do
    Flipper.enable(:terra_bonus)
    assert_not YswsImport::Milestone.live?
    assert_equal :disabled, YswsImport::Milestone::Pay.call(@old).status
    result = YswsImport::Milestone::PayPending.scan
    assert_equal [ 0, 0 ], [ result.scanned, result.paid ]
    Flipper.enable(:terra_path)
    assert YswsImport::Milestone.live?
  end

  test "the staff pages keep working with the flag off" do
    ENV["ADMIN_HCA_UIDS"] = @old.hca_uid
    sign_in_as(@old)
    get "/admin/terra"
    assert_response :success
  ensure
    ENV.delete("ADMIN_HCA_UIDS")
  end

  test "Crescent is unaffected: landing, sign-in match, screens and dashboard card" do
    get "/crescent", headers: browser_headers
    assert_response :success
    assert_equal "crescent", session[:referral_source]
    crescent_ships_for("new@example.com", crescent_ship("rec1"), crescent_ship("rec2", title: "Two"))
    sign_in_as(@new)
    assert_redirected_to "/crescent/projects"
    follow_redirect!
    assert_select "h1", /coming from Crescent/
    get "/crescent/pick"
    assert_response :success
    crescent_ships_for("done@example.com", crescent_ship("rec3"))
    delete "/auth/logout" rescue nil
    sign_in_as(@old)
    get "/dashboard"
    assert_select ".ysws-offer .next-step__note", /Crescent/
  end
end
