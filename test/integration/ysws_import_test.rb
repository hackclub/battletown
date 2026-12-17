require "test_helper"
require_relative "../support/ysws_import_helper"

class CrescentImportTest < ActionDispatch::IntegrationTest
  include YswsImportHelper

  setup do
    OmniAuth.config.test_mode = true
    @new = users(:new_user)
    @old = users(:onboarded)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user, params: {})
    sign_in_with(uid: user.hca_uid, email: user.email, params: params)
  end

  # The Hack Club identity carries the email, which is what Crescent ships are matched on.
  def sign_in_with(uid:, email:, params: {})
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: uid, extra: { raw_info: { "email" => email, "name" => "Mira K" } })
    post "/auth/hack_club", params: params, headers: browser_headers
    follow_redirect!
  end

  test "a bare GET /crescent stays on /crescent and records the Crescent campaign values and referral source" do
    get "/crescent", headers: browser_headers
    assert_response :success
    assert_equal "crescent", session[:referral_source]
    visit = AnalyticsVisit.sole
    assert_equal %w[crescent slack crescent_continuation], [ visit.utm_source, visit.utm_medium, visit.utm_campaign ]
    assert_equal "crescent", visit.referral_slug
    assert_select ".lc-hero__lockup-logo[alt=?]", "Crescent"
  end

  test "utm tags in the address win over the defaults" do
    get "/crescent?utm_source=email&utm_medium=email&utm_campaign=reminder", headers: browser_headers
    visit = AnalyticsVisit.sole
    assert_equal %w[email email reminder], [ visit.utm_source, visit.utm_medium, visit.utm_campaign ]
  end

  test "a /crescent visit then sign-in leaves the user with the crescent referral source" do
    get "/crescent", headers: browser_headers
    sign_in_with(uid: "ident!brand-new", email: "brand-new@example.com")
    assert_equal "crescent", User.find_by!(hca_uid: "ident!brand-new").referral_source
  end

  test "signing in with an email that has Crescent ships goes to the projects screen" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"), crescent_ship("rec2", title: "Two"))
    get "/crescent", headers: browser_headers
    sign_in_as(@new)
    assert_redirected_to "/crescent/projects"
    follow_redirect!
    assert_response :success
    assert_select "h1", /coming from Crescent/
  end

  test "signing in from the normal page matches too" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    sign_in_as(@new)
    assert_redirected_to "/crescent/projects"
  end

  test "no match after a /crescent sign-in carries on to normal onboarding with the help line, once" do
    sign_in_as(@new, params: { via: "crescent" })
    assert_no_match %r{/crescent}, request.path
    get "/onboarding/prize"
    assert_select ".ysws-help", "Shipped to Crescent with another email? Ask in #battletown."
    get "/onboarding/prize"
    assert_select ".ysws-help", 0
  end

  test "choosing a ship makes it the active project and leads to the prize screen, then rules and the welcome coins" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"), crescent_ship("rec2", title: "Two"))
    sign_in_as(@new)
    ship = @new.imported_ships.find_by!(title: "Two")
    post "/crescent/ships/#{ship.id}"
    assert_redirected_to "/onboarding/prize"
    assert_equal [ "Two" ], @new.projects.where(active: true).map(&:name)
  end

  test "starting something new declines the ships and pays nothing" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    sign_in_as(@new)
    post "/crescent/new"
    assert_redirected_to onboarding_path
    assert_nil YswsImport::Choice.for(@new)
    assert_equal 0, CoinTransaction.where(user: @new, kind: "ysws_import").count
  end

  test "an existing player with Crescent ships sees the card once, imports (no coins), and it is gone" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"), crescent_ship("rec2", title: "Two"))
    sign_in_as(@old)
    get "/dashboard"
    assert_response :success
    assert_select ".ysws-offer .next-step__note", "You shipped to Crescent. Import your projects for 5 coins."
    assert_select ".ysws-offer.card", 0, "a plain line, not a card"
    assert_select ".ysws-offer form[action=?] button.btn[data-variant=cream][data-size=sm]", "/crescent/import", text: "Import"
    assert_select ".ysws-offer form[action=?] button.btn[data-variant=ghost][data-size=sm]", "/crescent/import/dismiss", text: "Dismiss"

    post "/crescent/import"
    assert_redirected_to dashboard_path
    assert_equal 2, @old.projects.count
    assert_equal 1, CoinTransaction.where(user: @old, kind: "ysws_import").count
    get "/dashboard"
    assert_select ".ysws-offer", 0
    post "/crescent/import"
    assert_equal 1, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end

  test "dismissing the card hides it for good and imports nothing" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    sign_in_as(@old)
    get "/dashboard"
    assert_select ".ysws-offer"
    post "/crescent/import/dismiss"
    assert_redirected_to dashboard_path
    get "/dashboard"
    assert_select ".ysws-offer", 0
    assert_equal 0, @old.projects.count
    assert_equal 0, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end

  test "the card never shows without Crescent ships, and the import endpoints refuse someone with nothing on offer" do
    sign_in_as(@old)
    get "/dashboard"
    assert_select ".ysws-offer", 0
    post "/crescent/import"
    assert_redirected_to dashboard_path
    assert_equal 0, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end

  test "loading the dashboard does not ask the source again" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    sign_in_as(@old)
    YswsImport::Fake.error = true # any lookup from here on would fail loudly
    get "/dashboard"
    assert_select ".ysws-offer"
  end

  test "a bare GET /terra is Terra's own landing (above the referral catch-all) with the Terra campaign values and referral source" do
    get "/terra", headers: browser_headers
    assert_response :success
    assert_equal "terra", session[:referral_source]
    visit = AnalyticsVisit.sole
    assert_equal %w[terra slack terra_continuation], [ visit.utm_source, visit.utm_medium, visit.utm_campaign ]
    assert_equal "terra", visit.referral_slug
    assert_select ".lc-hero__lockup-logo[alt=?][width='1024'][height='524']", "Terra" # Terra's own logo, at its own proportions
    assert_select "input[name=via][value=terra]"
    assert_select "button", /Sign in with Hack Club/
  end

  test "signing in with an email that has Terra ships goes to Terra's projects screen, in Terra's words" do
    terra_ships_for("new@example.com", terra_ship("recT1"), terra_ship("recT2", title: "Two"))
    get "/terra", headers: browser_headers
    sign_in_as(@new)
    assert_redirected_to "/terra/projects"
    follow_redirect!
    assert_select "h1", /coming from Terra/
    assert_no_match(/Crescent/, response.body)
    assert_select "form[action=?]", "/terra/pick"
    assert_select "form[action=?]", "/terra/new"
    get "/terra/pick"
    assert_select "form[action^=?]", "/terra/ships/"
  end

  test "Crescent ships do not show up as Terra ships, and the other way round" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    sign_in_as(@new)
    assert_equal [ "crescent" ], @new.imported_ships.pluck(:ysws)
    assert_redirected_to "/crescent/projects"
  end

  test "picking a Terra ship, the prize screen and the rules pay no import bonus (Terra pays at 10 approved hours instead)" do
    terra_ships_for("new@example.com", terra_ship("recT1"), terra_ship("recT2", title: "Two"))
    sign_in_as(@new)
    ship = @new.imported_ships.for_program("terra").find_by!(title: "Two")
    post "/terra/ships/#{ship.id}"
    assert_redirected_to "/onboarding/prize"
    assert_equal [ "Two" ], @new.projects.where(active: true).map(&:name)
    @new.update_columns(prize_key: Prize.paid.first.key, pace_minutes: 30)
    get "/terra/rules"
    assert_response :success
    assert_select "form[action=?]", "/terra/rules"
    assert_nil YswsImport::Bonus.credit!(@new, terra)
    assert_equal 0, CoinTransaction.where(user: @new, kind: "ysws_import").count
    assert_not YswsImport::Bonus.credited?(@new, terra)
  end

  test "no Terra match after a /terra sign-in carries on to normal onboarding with the Terra help line, once" do
    sign_in_as(@new, params: { via: "terra" })
    assert_no_match %r{/terra}, request.path
    get "/onboarding/prize"
    assert_select ".ysws-help", "Shipped to Terra with another email? Ask in #battletown."
    get "/onboarding/prize"
    assert_select ".ysws-help", 0
  end

  test "an unknown via value is ignored" do
    sign_in_as(@new, params: { via: "nonsense" })
    get "/onboarding/prize"
    assert_select ".ysws-help", 0
  end

  test "an existing player with Terra ships sees the Terra card, imports (no coins), and it is gone" do
    terra_ships_for("done@example.com", terra_ship("recT1"), terra_ship("recT2", title: "Two"))
    sign_in_as(@old)
    get "/dashboard"
    assert_select ".ysws-offer .next-step__note", "You shipped to Terra. Import your projects."
    assert_select ".ysws-offer form[action=?]", "/terra/import"
    post "/terra/import"
    assert_redirected_to dashboard_path
    assert_equal 2, @old.projects.count
    assert_equal 0, CoinTransaction.where(user: @old, kind: "ysws_import").count, "Terra pays nothing for importing"
    get "/dashboard"
    assert_select ".ysws-offer", 0
    post "/terra/import"
    assert_equal 0, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end

  test "an existing player already flagged as checked (by the Crescent import) still gets the Terra card at sign-in" do
    @old.update_columns(ysws_import_checked_at: 1.day.ago)
    terra_ships_for("done@example.com", terra_ship("recT1"))
    sign_in_as(@old)
    get "/dashboard"
    assert_select ".ysws-offer .next-step__note", "You shipped to Terra. Import your projects."
  end

  test "someone with ships in both programs is offered each in turn and paid once per program" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    terra_ships_for("new@example.com", terra_ship("recT1"))
    sign_in_as(@new)
    assert_redirected_to "/crescent/projects"
    post "/crescent/new"
    assert_redirected_to onboarding_path
    follow_redirect!
    assert_redirected_to "/terra/projects"
  end

  test "dismissing the Terra card leaves a Crescent card alone" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    terra_ships_for("done@example.com", terra_ship("recT1"))
    sign_in_as(@old)
    get "/dashboard"
    assert_select ".ysws-offer .next-step__note", "You shipped to Crescent. Import your projects for 5 coins."
    post "/terra/import/dismiss"
    assert_equal 1, @old.imported_ships.for_program("crescent").where(declined_at: nil).count
    assert_equal 0, @old.imported_ships.for_program("terra").where(declined_at: nil).count
  end

  test "the Terra import endpoints refuse someone with nothing from Terra on offer" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    sign_in_as(@old)
    post "/terra/import"
    assert_redirected_to dashboard_path
    assert_equal 0, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end

  # The web never asks Airtable: with the local source in use, sign-in, the onboarding decision and the dashboard make no Airtable object call and no HTTP.
  module NoHttp
    def start(*, &) = Thread.current[:no_http] ? raise("HTTP during a request") : super
    def request(*, &) = Thread.current[:no_http] ? raise("HTTP during a request") : super
  end
  Net::HTTP.prepend(NoHttp)

  class Tripwire
    def method_missing(name, *) = raise("Airtable asked during a request: #{name}")
    def respond_to_missing?(*) = true
  end

  test "sign-in, the onboarding decision and the dashboard never ask Airtable" do
    YswsShip.create!(ysws: "crescent", record_id: "rec1", email: "new@example.com", title: "Local One", synced_at: Time.current)
    YswsShip.create!(ysws: "crescent", record_id: "rec2", email: "done@example.com", title: "Local Two", synced_at: Time.current)
    YswsImport.source = YswsImport::Source::Local.new
    YswsImport.instance_variable_set(:@remote, Tripwire.new)
    Thread.current[:no_http] = true
    begin
      sign_in_as(@new)
      get "/onboarding/prize"
      assert_equal 1, @new.reload.imported_ships.count
      delete "/logout" rescue nil
      sign_in_as(@old)
      get "/dashboard"
      assert_response :success
      assert_equal 1, @old.reload.imported_ships.count
    ensure
      Thread.current[:no_http] = false
      YswsImport.reset!
    end
  end
end
