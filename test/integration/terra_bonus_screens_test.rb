require "test_helper"
require_relative "../support/ysws_import_helper"
require_relative "../support/coins_helper"
require_relative "../support/ships_test_support"

# What a player is told about Terra's milestone bonus (15 coins at 10 approved hours, flag `terra_bonus`, people on Terra's list only), in the four states:
# flag off; flag on and not listed; listed and unpaid with part of the hours; listed and paid. Crescent's screens must not change at all, and no state may
# promise coins to someone who is not listed or while the flag is off. Words only: nothing is sent to anyone.
class TerraBonusScreensTest < ActionDispatch::IntegrationTest
  include YswsImportHelper
  include CoinsHelper
  include ShipsTestSupport

  N = "\u00A0".freeze
  PROMISE = /15 coins|15 coin/
  HOUR = 3600

  setup do
    OmniAuth.config.test_mode = true
    @new = users(:new_user)
    @old = users(:onboarded)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Flipper.disable(:terra_bonus)
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: { "email" => user.email, "name" => "Mira K" } })
    post "/auth/hack_club", headers: browser_headers
    follow_redirect!
  end

  def milestone_rows = CoinTransaction.where(kind: "ysws_milestone")

  def list!(user) = YswsParticipant.create!(ysws: "terra", email_digest: YswsParticipant.digest(user.email))

  def with_partial_hours(hours, &block) = stub_method(YswsImport::Milestone, :approved_seconds, ->(_user) { (hours * HOUR).to_i }, &block)

  # The page's text with the per-response form tokens taken out, so two renders can be compared byte for byte.
  def stable_body = response.body.gsub(/name="authenticity_token" value="[^"]*"/, "").gsub(/<meta name="csrf-token"[^>]*>/, "").gsub(/nonce="[^"]*"/, "").gsub(/<meta name="csp-nonce"[^>]*>/, "")

  def terra_screens(user)
    terra_ships_for(user.email, terra_ship("recT1"), terra_ship("recT2", title: "Two"))
    sign_in_as(user)
    get "/terra/projects"
    first = response.body
    get "/terra/pick"
    { projects: first, pick: response.body }
  end

  test "flag off: a listed person with approved Terra projects is promised nothing on any screen" do
    list!(@new)
    screens = terra_screens(@new)
    screens.each_value { |body| assert_no_match(/coin|bonus/i, Nokogiri::HTML(body).css("main, .onboarding").text) }
    assert_includes screens[:pick], "Nevermind, I want to start something new"
    assert_not_includes screens[:pick], "(no bonus)"
  end

  test "flag on but not on the list: no screen promises coins, and the pick screen does not say 'no bonus' either" do
    Flipper.enable(:terra_bonus)
    screens = terra_screens(@new)
    screens.each_value { |body| assert_no_match(/coin|bonus/i, Nokogiri::HTML(body).css("main, .onboarding").text) }
    assert_not_includes screens[:pick], "(no bonus)"
  end

  test "flag on, listed, no hours yet: the first screen and the pick screen say it in plain words, from the config numbers" do
    Flipper.enable(:terra_bonus)
    list!(@new)
    screens = terra_screens(@new)
    assert_includes screens[:projects], "You can continue a project you started in Terra, or start something new. Either way, ship 10#{N}hours on Battletown and you#{N}get#{N}15#{N}coins."
    assert_includes Nokogiri::HTML(screens[:pick]).css(".onboarding__encouragement").text, "Your Terra hours don't carry over: coding time counts from today."
    assert_includes screens[:pick], "Nevermind, I want to start something new"
    assert_not_includes screens[:pick], "(no bonus)"
  end

  test "the words follow the config, not typed numbers" do
    Flipper.enable(:terra_bonus)
    list!(@new)
    config = YswsImport::Milestone::Config.new(coins: 20, hours: 12)
    stub_method(YswsImport::Milestone::Config, :current, -> { config }) do
      screens = terra_screens(@new)
      assert_includes screens[:projects], "Either way, ship 12#{N}hours on Battletown and you#{N}get#{N}20#{N}coins."
      assert_not_includes screens[:pick], "Whichever you pick"
    end
  end

  test "a listed person who starts something new, or never had a Terra project, is still told on the dashboard, with the same bonus" do
    Flipper.enable(:terra_bonus)
    list!(@old)
    sign_in_as(@old)
    get "/projects"
    assert_select "p.ov-hint", "From Terra: 0 of 10 hours approved, then 15#{N}coins."
    get "/dashboard"
    assert_no_match PROMISE, response.body, "the dashboard no longer carries the line"
  end

  test "dashboard, listed and unpaid with part of the hours: the line shows the progress" do
    Flipper.enable(:terra_bonus)
    list!(@old)
    sign_in_as(@old)
    with_partial_hours(4.5) do
      get "/projects"
      assert_select "p.ov-hint", "From Terra: 4.5 of 10 hours approved, then 15#{N}coins."
      assert_select "p.ov-hint", text: /From Terra/, count: 1
    end
  end

  test "flag off or not listed: no line on the projects page or the dashboard" do
    list!(@old)
    sign_in_as(@old)
    get "/projects"
    assert_select "p.ov-hint", text: /From Terra/, count: 0
    Flipper.enable(:terra_bonus)
    YswsParticipant.delete_all
    get "/projects"
    assert_select "p.ov-hint", text: /From Terra/, count: 0
    get "/dashboard"
    assert_no_match PROMISE, response.body
  end

  test "listed and paid: the line is gone" do
    Flipper.enable(:terra_bonus)
    list!(@old)
    sign_in_as(@old)
    Coins::Ledger.credit(user: @old, amount: 15, kind: "ysws_milestone", idempotency_key: YswsImport::Milestone.key(@old), note: "From Terra: 10 hours shipped", created_by: "ysws_milestone")
    get "/projects"
    assert_select "p.ov-hint", text: /From Terra/, count: 0
  end

  test "dashboard v2 does not carry the line either: it lives on the projects page" do
    Flipper.enable(:terra_bonus)
    Flipper.enable(:dashboard_v2)
    list!(@old)
    sign_in_as(@old)
    get "/dashboard"
    assert_select ".stage--v2"
    assert_no_match PROMISE, response.body
  ensure
    Flipper.disable(:dashboard_v2)
  end

  test "the ship that crossed the line says so on its result page, and other ships do not" do
    Flipper.enable(:terra_bonus)
    list!(@old)
    project = make_project(@old)
    name = project.hackatime_links.first.hackatime_project
    2.times { |i| code(@old, Date.new(2026, 11, 1 + i), 4 * HOUR, hackatime: name) }
    ship = submit_ship(project)
    Ships::Approve.call(ship: ship, reviewer: @new, approved_seconds: ship.coded_seconds, reduction_reason: "Fewer hours", now: Time.utc(2026, 11, 10, 12))
    sign_in_as(@old)
    get "/ships/#{ship.id}"
    assert_response :success
    assert_no_match(/from Terra/, response.body)
    assert_equal 0, milestone_rows.count, "8 approved hours is below the line"
    Coins::Ledger.credit(user: @old, amount: 15, kind: "ysws_milestone", idempotency_key: YswsImport::Milestone.key(@old), reference: ship, note: "From Terra: 10 hours shipped", created_by: "ysws_milestone")
    get "/ships/#{ship.id}"
    assert_select ".ship-result__line", text: "Plus 15#{N}coins from Terra, for reaching 10#{N}approved#{N}hours."
    assert_equal 15, ship.reload.milestone_coins
    assert_not ship.coin_lines.key?(:milestone), "the approval message's lines do not include it"
  end

  test "Crescent's screens are byte for byte the same with the bonus on and the person on Terra's list" do
    crescent_ships_for(@new.email, crescent_ship("rec1"), crescent_ship("rec2", title: "Two"))
    sign_in_as(@new)
    before = {}
    %w[projects pick].each { |name| get "/crescent/#{name}"; before[name] = stable_body }
    assert_match "for a bonus", before["projects"]
    assert_includes before["pick"], "(no bonus)"
    Flipper.enable(:terra_bonus)
    list!(@new)
    %w[projects pick].each do |name|
      get "/crescent/#{name}"
      assert_equal before[name], stable_body, "/crescent/#{name} changed"
      assert_no_match(/Either way|Whichever you pick/, response.body)
    end
  end

  test "Crescent's dashboard card, and the whole dashboard, is byte for byte the same when the person is not on Terra's list, flag on or off" do
    crescent_ships_for(@old.email, crescent_ship("rec1"))
    sign_in_as(@old)
    get "/dashboard"
    before = stable_body
    assert_select ".ysws-offer .next-step__note", "You shipped to Crescent. Import your projects for 5 coins."
    Flipper.enable(:terra_bonus)
    get "/dashboard"
    assert_equal before, stable_body
  end
end
