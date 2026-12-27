require "test_helper"
require_relative "../support/hca_address_helper"
require_relative "../support/orders_helper"
require_relative "../support/hackatime_helper"

# GET /shop/addresses: the address card the checkout pages load into a lazy turbo-frame. Every state of Orders::AddressOffers with its
# minimal copy, who may ask, what is never kept or logged, and the per-person limit. Against a fake Hack Club Auth over a real local socket;
# the service's own rules (token lifetime, 401 handling, offer reuse) are in test/services/orders/address_offers_test.rb.
class ShopAddressesTest < ActionDispatch::IntegrationTest
  include HcaAddressHelper
  include OrdersTestHelper # with_orders_config
  include HackatimeHelper # capture_logs

  setup do
    @user = users(:onboarded)
    log_in_checkout_user!(@user)
    start_fake_hca(@user)
    @fake_hca.me_with(FakeHca.address("addr_home", primary: true), FakeHca.address("addr_school", "country" => "GB"))
    sign_in_for_address(@user)
    @params = checkout_params
  end

  teardown do
    stop_fake_hca
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rack::Attack.enabled = false
  end

  def me_requests = @fake_hca.requests_for("GET", "/api/v1/me")

  # --- the dropdown ---

  test "a signed-in person with a stored token gets the dropdown: label, primary marked and selected, its preview shown and the other hidden, tied to the order form" do
    get_address_card(@params)

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_no_match(/<html|<body/, response.body, "the frame's content only, never a page")
    assert_select "turbo-frame#address-card" do
      assert_select "label[for=address-choice]", "Choose an address"
      assert_select "select#address-choice[name=address_id][form=order-form][required][data-ship-to-picker-target=select]" do
        assert_select "option[value='']"
        assert_select "option[value=addr_home]", text: "Home Example Street, Exampleville, US (primary)"
        assert_select "option[value=addr_school]", text: "School Example Street, Exampleville, GB"
        assert_select "option[selected]", 1
        assert_select "option[selected][value=addr_home]", 1
      end
      assert_select ".address-preview", 2
      assert_select ".address-preview[hidden]", 1
      assert_select ".address-preview[data-address-id=addr_home]:not([hidden])", 1
      assert_select ".address-preview[data-address-id=addr_school][hidden]", 1
      assert_select "[data-address-id=addr_school] address", /Pat Example/
      assert_select "[data-address-id=addr_school] address", /Phone ends in 0123/
      assert_select "a.address-step__again[data-turbo-prefetch=false]", text: "Check again"
      assert_select "a.btn", 0, "under the dropdown it is a plain link flush with the select, not a button"
    end
    assert_equal "Bearer #{FakeHca::ACCESS_TOKEN}", me_requests.first.headers["authorization"]
    assert_equal %w[addr_home addr_school], AddressOffer.live_for(@user, @params[:draft]).addresses.map(&:id)
  end

  test "the same checkout again reuses the stored list and makes no new call; check again asks again" do
    get_address_card(@params)
    get_address_card(@params)
    assert_equal 1, me_requests.size

    @fake_hca.me_with(FakeHca.address("addr_new", primary: true))
    get_address_card(@params, refresh: 1)
    assert_equal 2, me_requests.size
    assert_select "option[value=addr_new]"
    assert_select "option[value=addr_home]", 0, "the old list is gone, not merged"
  end

  test "addresses that cannot be posted are left out and counted in one short line" do
    @fake_hca.me_with(FakeHca.address("addr_ok"), FakeHca.address("addr_nostreet", "line_1" => nil))
    get_address_card(@params)
    assert_select "select#address-choice option", 2
    assert_select "#address-skipped", /1 address in Hack Club Auth can't be posted to/
  end

  test "the dropdown is the same for a sticker (sticker-form) and for changing an order (address-form)" do
    unlock_sticker!(@user)
    get_address_card(purpose: "sticker")
    assert_select "select#address-choice[form=sticker-form] option[value=addr_home]"
    assert_equal %w[addr_home addr_school], AddressOffer.live_for(@user, "sticker").addresses.map(&:id)

    order = buy(@user, "tshirt", address: true)
    get_address_card(purpose: "change", order_id: order.id)
    assert_select "select#address-choice[form=address-form] option[value=addr_school]"
    assert_equal %w[addr_home addr_school], AddressOffer.live_for(@user, "order-#{order.id}").addresses.map(&:id)
    assert_select "a[href*='order_id=#{order.id}'][href*='refresh=1']", text: "Check again"
  end

  # --- the starting choice: the primary address, else the only one ---

  def selected_options = css_select("select#address-choice option[selected]").map { |option| option["value"] }

  def shown_previews = css_select(".address-preview:not([hidden])").map { |preview| preview["data-address-id"] }

  test "the primary address is preselected among several, wherever it sits in Hack Club Auth's list, and only its preview is shown" do
    @fake_hca.me_with(FakeHca.address("addr_a"), FakeHca.address("addr_b"), FakeHca.address("addr_c", primary: true))
    get_address_card(@params)
    assert_equal %w[addr_c], selected_options
    assert_equal %w[addr_c], shown_previews
    assert_select "select#address-choice option[value='']:not([selected])", 1, "the blank option stays, unselected, so the player can still go back to it"
    assert_select "select#address-choice option", 4
  end

  test "one address that is not marked primary is preselected, and so is a lone primary one" do
    @fake_hca.me_with(FakeHca.address("addr_only"))
    get_address_card(@params)
    assert_equal %w[addr_only], selected_options
    assert_equal %w[addr_only], shown_previews

    @fake_hca.me_with(FakeHca.address("addr_main", primary: true))
    get_address_card(@params, refresh: 1)
    assert_equal %w[addr_main], selected_options
    assert_equal %w[addr_main], shown_previews
  end

  test "several addresses and none primary: nothing is preselected and no preview is shown" do
    @fake_hca.me_with(FakeHca.address("addr_a"), FakeHca.address("addr_b"))
    get_address_card(@params)
    assert_select "select#address-choice option", 3
    assert_empty selected_options
    assert_empty shown_previews
    assert_select ".address-preview[hidden]", 2
  end

  test "an address skipped as unpostable does not count: a lone postable one is still the only one" do
    @fake_hca.me_with(FakeHca.address("addr_ok"), FakeHca.address("addr_nostreet", "line_1" => nil))
    get_address_card(@params)
    assert_equal %w[addr_ok], selected_options
  end

  test "check again re-renders and preselects again, from the fresh list and from a reused one" do
    get_address_card(@params)
    assert_equal %w[addr_home], selected_options

    @fake_hca.me_with(FakeHca.address("addr_new", primary: true), FakeHca.address("addr_home"))
    get_address_card(@params) # the stored list is reused: the same answer
    assert_equal %w[addr_home], selected_options
    get_address_card(@params, refresh: 1)
    assert_equal %w[addr_new], selected_options
    assert_equal %w[addr_new], shown_previews
  end

  test "the sticker pop-up's card belongs to the pop-up's own form and frame and starts on the first address" do
    unlock_sticker!(@user)
    get_address_card(purpose: "sticker", form: "shop-redeem-sticker", frame: "address-card-sticker")
    assert_select "turbo-frame#address-card-sticker"
    assert_select "select#address-choice-sticker[form=shop-redeem-sticker] option[selected][value=addr_home]", 1
    assert_select ".address-step__again", 0
  end

  test "the preselection is the same for the sticker and the change-address card" do
    unlock_sticker!(@user)
    get_address_card(purpose: "sticker")
    assert_select "select#address-choice[form=sticker-form] option[selected][value=addr_home]", 1

    order = buy(@user, "tshirt", address: true)
    get_address_card(purpose: "change", order_id: order.id)
    assert_select "select#address-choice[form=address-form] option[selected][value=addr_home]", 1
  end

  test "states with no dropdown preselect nothing and show no preview" do
    @fake_hca.me_with
    get_address_card(@params)
    assert_select "select, option, .address-preview", 0

    @fake_hca.me = [ 503, "" ]
    get_address_card(@params, refresh: 1)
    assert_select "select, option, .address-preview", 0
  end

  test "the preselected id is only a starting point: the server still takes an order only for an address of the player's own offer" do
    verified!(@user)
    give_coins(@user, 500)
    get_address_card(@params)
    assert_equal %w[addr_home], selected_options

    post orders_path, params: { prize_key: "tshirt", idempotency_key: @params[:draft], address_id: "addr_not_offered" }
    assert_equal 0, Order.where(user: @user).count, "an id outside the offer places nothing"

    post orders_path, params: { prize_key: "tshirt", idempotency_key: @params[:draft], address_id: "addr_home" }
    assert_equal "addr_home", Order.find_by!(user: @user, idempotency_key: @params[:draft]).address.hca_address_id
  end

  # --- the other states, each with its minimal copy ---

  test "no address saved: one line, the link to Hack Club Auth and a check again control" do
    @fake_hca.me_with
    get_address_card(@params)
    assert_response :success
    assert_select "#address-empty", "No address saved. Add one in Hack Club Auth, then check again."
    assert_select "a[href='#{Rails.configuration.x.hca.address_portal_url}'][target=_blank][rel~=noopener]", text: "Open Hack Club Auth (opens in a new tab)"
    assert_select "a[href='#{shop_addresses_path(@params.merge(refresh: 1))}'][data-turbo-prefetch=false]", text: "Check again"
    assert_select "select", 0
  end

  test "saved addresses that all lack something say so besides the empty line" do
    @fake_hca.me_with(FakeHca.address("addr_nostreet", "line_1" => nil), FakeHca.address("addr_nocity", "city" => nil))
    get_address_card(@params)
    assert_select "#address-empty"
    assert_select "#address-skipped", /2 addresses in Hack Club Auth can't be posted to/
  end

  test "Hack Club Auth down: one line and a retry control, and no dropdown" do
    @fake_hca.me = [ 503, "" ]
    get_address_card(@params)
    assert_response :success
    assert_select "#address-unavailable", "We couldn't reach Hack Club Auth. Try again in a minute."
    assert_select "a[href*='refresh=1']", text: "Try again"
    assert_select "select", 0
    assert_equal 0, AddressOffer.count
  end

  test "Hack Club Auth refusing addresses to this app: one line, nothing to retry" do
    @fake_hca.me = [ 403, { "error" => "not_authorized" } ]
    get_address_card(@params)
    assert_select "#address-not-available", "Addresses aren't available yet. Please message the team on Slack."
    assert_select "a", 0
    assert_select "button", 0
  end

  test "no stored token: one line and a Sign in again button that starts the normal sign-in, with the CSRF token, and brings them back" do
    sign_in_for_address(@user, token: nil)
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    begin
      get_address_card(@params)
    ensure
      ActionController::Base.allow_forgery_protection = original
    end

    assert_select "#address-reauth", "Sign in again to load your addresses."
    assert_select "form[action='/auth/hack_club'][method=post][data-turbo=false]", 1 do
      assert_select "input[name=authenticity_token]:not([value=''])", 1
      assert_select "input[name=return_to][value='/shop/items/tshirt']", 1
      assert_select "button[type=submit]", text: "Sign in again"
    end
    assert_empty me_requests, "no token, so no call"
  end

  test "sticker and change pages send the player back to themselves after signing in again" do
    unlock_sticker!(@user)
    sign_in_for_address(@user, token: nil)
    get_address_card(purpose: "sticker")
    assert_select "input[name=return_to][value='/shop/sticker']"

    order = buy(@user, "tshirt", address: true)
    get_address_card(purpose: "change", order_id: order.id)
    assert_select "input[name=return_to][value='/shop/orders/#{order.id}/address']"
    assert_equal "/shop/orders/#{order.id}/address", SignInReturn.path("/shop/orders/#{order.id}/address"), "SignInReturn lets that path through"
  end

  test "a token Hack Club Auth no longer accepts becomes the sign in again state and is forgotten" do
    HcaCredential.capture!(@user, { token: "idntk.revoked-by-the-player-0123", scope: "openid address", expires_in: 3600 })
    get_address_card(@params)
    assert_select "#address-reauth"
    assert_not HcaCredential.exists?(user_id: @user.id)
  end

  # --- who may ask ---

  test "a request that is not a checkout this person may make is a plain 404 and never reaches Hack Club Auth" do
    other_order = buy(users(:new_user).tap { |u| give_coins(verified!(u), 100) }, "tshirt", address: true)
    bad = [ {}, { purpose: "nope" }, checkout_params("nope"), checkout_params("signup_sticker"), checkout_params("tshirt", draft: "short"),
            { purpose: "checkout", item: "tshirt" }, { purpose: "change", order_id: "999999999" }, { purpose: "change", order_id: other_order.id },
            { purpose: [ "checkout" ], item: "tshirt", draft: SecureRandom.hex(16) } ]
    bad.each do |params|
      get shop_addresses_path(params)
      assert_response :not_found, params.inspect
    end
    assert_empty me_requests
  end

  test "signed out goes to the landing page; someone not onboarded goes to onboarding; neither reaches Hack Club Auth" do
    delete logout_path
    get shop_addresses_path(@params)
    assert_redirected_to root_path

    sign_in_for_address(@user)
    @user.update_columns(onboarded_at: nil, onboarding_step: 1)
    get shop_addresses_path(@params)
    assert_redirected_to onboarding_path
    assert_empty me_requests
  end

  test "another person's stored list is never shown, even for the same draft key" do
    offer_addresses!(users(:new_user), @params[:draft], [ hca_address("addr_theirs") ])
    get_address_card(@params)
    assert_select "option[value=addr_theirs]", 0
    assert_no_match(/Theirs Example/, response.body)
  end

  # --- what is never kept or sent ---

  test "the token and the addresses are never in the log, the page's headers or the stored rows in the clear" do
    page = nil
    logs = capture_logs do
      get_address_card(@params)
      page = response
    end
    assert_includes logs, "Address load: outcome=ok count=2"
    [ FakeHca::ACCESS_TOKEN, FakeHca::REFRESH_TOKEN, "Example Street", "+15555550123", "Pat Example" ].each do |secret|
      assert_not_includes logs, secret
      assert_not_includes page.headers.to_h.to_json, secret
    end
    assert_not_includes page.body, FakeHca::ACCESS_TOKEN
    assert_not_includes cookies.to_hash.values.join(" "), FakeHca::ACCESS_TOKEN
    assert_not_includes session.to_h.to_json, FakeHca::ACCESS_TOKEN
    assert_not_includes AnalyticsEvent.pluck(:props).to_json, "Example"
  end

  test "an error answer never puts the provider's words, the token or an address into the log or the page" do
    @fake_hca.me = [ 500, "Internal error for #{FakeHca::ACCESS_TOKEN} at +15555550123 Example Street" ]
    page = nil
    logs = capture_logs do
      get_address_card(@params)
      page = response.body
    end
    [ FakeHca::ACCESS_TOKEN, "Example Street", "+15555550123" ].each do |secret|
      assert_not_includes logs, secret
      assert_not_includes page, secret
    end
  end

  test "one read is counted as an event with an outcome and nothing else" do
    get_address_card(@params)
    event = AnalyticsEvent.where(name: "address_loaded").last
    assert_equal({ "outcome" => "ok" }, event.props)
  end

  # --- the limit ---

  test "loading is limited per person (config address_loads_per_10_minutes): the next one is a 429, and someone else is not held up" do
    freeze_throttle_window
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    with_orders_config(address_loads_per_10_minutes: 3) do
      3.times { get_address_card(@params) }
      assert_response :success
      get_address_card(@params)
      assert_response :too_many_requests

      delete logout_path
      other = users(:new_user)
      log_in_checkout_user!(other)
      sign_in_for_address(other, token: nil)
      get_address_card(@params)
      assert_not_equal 429, response.status
    end
  end

  test "the limit holds in any spelling of the path" do
    freeze_throttle_window
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    with_orders_config(address_loads_per_10_minutes: 4) do
      paths = %w[/shop/addresses /Shop/Addresses //shop/addresses/ /shop/addresses.json]
      4.times { |i| get paths[i], params: @params }
      get "/shop/addresses", params: @params
      assert_response :too_many_requests
    end
  end

  # --- an independent check of the edges: any Accept, a limit the frame can show, keyboard focus, a frame that gets nothing ---

  test "any Accept header gets the same HTML fragment, never a missing-template 500" do
    %w[application/json */* text/vnd.turbo-stream.html image/png].each do |accept|
      get shop_addresses_path(@params), headers: { "Accept" => accept }
      assert_response :success, accept
      assert_equal "no-store", response.headers["Cache-Control"], accept
      assert_equal "text/html", response.media_type, accept
      assert_select "turbo-frame#address-card select#address-choice"
    end
  end

  test "only GET reaches it: a POST has no route, so nothing can write through it" do
    post "/shop/addresses", params: @params
    assert_response :not_found
    assert_empty me_requests
  end

  test "the limit answers a frame the lazy card can show, not the full page that Turbo would call content missing" do
    freeze_throttle_window
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    with_orders_config(address_loads_per_10_minutes: 1) do
      get_address_card(@params)
      get_address_card(@params)
      assert_response :too_many_requests
      assert_equal "no-store", response.headers["Cache-Control"]
      assert response.headers["Retry-After"].to_i.positive?
      assert_select "turbo-frame#address-card #address-throttled", /Too many tries. Please wait/
      assert_no_match(/<html|<body/, response.body)

      get shop_addresses_path(@params), headers: { "Accept" => "application/json" }
      assert_response :too_many_requests
      assert_equal "rate_limited", response.parsed_body["error"], "a script that asked for JSON still gets JSON"
    end
  end

  test "a limited Ship to load answers its own frame with a short line and a try again link, not Content missing" do
    freeze_throttle_window
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    with_orders_config(address_loads_per_10_minutes: 1) do
      get shop_addresses_path(purpose: "browse")
      get shop_addresses_path(purpose: "browse")
      assert_response :too_many_requests
      assert_select "turbo-frame#ship-to-card.ship-to__card p#ship-to-throttled.small", /Too many tries. Please wait/
      assert_equal "/shop/addresses?purpose=browse", css_select("turbo-frame#ship-to-card a").first["href"]
      assert_select "turbo-frame#ship-to-card a", "try again"
      assert_select "turbo-frame#address-card", 0
      assert_no_match(/<html|<body/, response.body)
    end
  end

  test "after check again or try again focus goes to the answer; the first load takes no focus" do
    get_address_card(@params)
    assert_select "[autofocus]", 0
    get_address_card(@params, refresh: 1)
    assert_select "select#address-choice[autofocus]", 1

    {
      "#address-empty" => -> { @fake_hca.me_with },
      "#address-unavailable" => -> { @fake_hca.me = [ 503, "" ] }
    }.each do |selector, arrange|
      arrange.call
      get_address_card(@params, refresh: 1)
      assert_select "#{selector}[autofocus][tabindex='-1']", 1, selector
      get_address_card(@params)
      assert_select "#{selector}[autofocus]", 0, "#{selector} without refresh"
    end
  end

  test "an address removed in Hack Club Auth is gone from the next check, and the stored offer with it" do
    get_address_card(@params)
    assert_select "option[value=addr_school]"

    @fake_hca.me_with(FakeHca.address("addr_home", primary: true))
    get_address_card(@params, refresh: 1)
    assert_select "option[value=addr_school]", 0
    assert_equal %w[addr_home], AddressOffer.live_for(@user, @params[:draft]).addresses.map(&:id)

    @fake_hca.me_with
    get_address_card(@params, refresh: 1)
    assert_select "#address-empty"
    assert_nil AddressOffer.live_for(@user, @params[:draft]), "an address that no longer exists must not stay pickable"
  end

  test "the pages around the card say what happens with no JavaScript and when the frame gets nothing" do
    get shop_item_path("tshirt")
    assert_response :success
    %w[turbo:frame-missing->address-card#frameMissing turbo:fetch-request-error->address-card#fetchError
       turbo:before-fetch-request->address-card#started turbo:frame-load->address-card#loaded].each do |wiring|
      assert_select "#address-step[data-controller=address-card][data-action~='#{wiring}']", 1, wiring
    end
    assert_select "turbo-frame#address-card[loading=lazy][aria-live=polite] noscript", /need JavaScript/
    assert_select "turbo-frame#address-card[src^='/shop/addresses?']"
    assert_no_match(/addr_home|Example Street/, response.body, "the page itself holds no address")
  end

  test "the placeholder is a tab stop that starts the load, and the frame stays lazy" do
    get shop_item_path("tshirt")
    assert_response :success
    # Eager would ask Hack Club Auth on every item page view; reaching the card by keyboard must not need that.
    assert_select "turbo-frame#address-card[loading=lazy]"
    assert_select "turbo-frame#address-card [data-address-card-loading][tabindex='0'][aria-label='Addresses, loading'][data-action='focus->address-card#load']", 1
    assert_select "turbo-frame#address-card [tabindex]:not([tabindex='0'])", 0, "no positive or -1 tabindex ahead of the card's own stops"
  end

  test "a failed or slow load shows one short message with a Try again button, in a template the card controller fills the frame with" do
    get shop_item_path("tshirt")
    assert_select "#address-step template[data-address-card-target=failure]", 1
    template = css_select("#address-step template[data-address-card-target=failure]").first
    fragment = Nokogiri::HTML5.fragment(template.inner_html)
    assert_equal "We couldn't load your addresses. Reload the page.", fragment.css("p").first.text.squish
    assert_equal 1, fragment.css("button[type=button][data-action='address-card#retry']").size
    assert_equal "Try again", fragment.css("button").first.text.strip
    assert_select "#address-step[data-address-card-timeout-value]", 0, "the 12 s default lives in the controller"
  end

  test "the controller handles a fetch that rejects, an answer with no card, and a timeout of about 12 s" do
    source = Rails.root.join("app/javascript/controllers/address_card_controller.js").read
    assert_match(/fetchError\(event\)/, source)
    assert_match(/frameMissing\(event\)[^}]*preventDefault\(\)[^}]*this\.fail\(\)/m, source)
    assert_match(/timeout: \{ type: Number, default: 12000 \}/, source)
  end

  test "Try again asks for the addresses again even when Turbo moved the frame's src to where a redirect ended" do
    source = Rails.root.join("app/javascript/controllers/address_card_controller.js").read
    # A session that ended redirects the frame's request to the home page and Turbo then keeps that URL as the frame's src; reloading it would
    # load the home page again for good. Checked in a real browser with a redirecting fixture; this only guards the wiring.
    assert_match(/this\.src = this\.frame\.getAttribute\("src"\)/, source)
    assert_match(/retry\(\) \{.*frame\.src = this\.src/m, source)
  end

  test "the Check again under the dropdown is a plain link after the select, not a button" do
    get_address_card(@params)
    assert_select "a.address-step__again[href*='refresh=1']", text: "Check again"
    assert_select "a.btn", 0, "the dropdown state has no button-styled link"
    body = response.body
    assert_operator body.index("<select"), :<, body.index("address-step__again"), "the select comes first in the Tab order"
    assert_includes Rails.root.join("app/assets/stylesheets/shop.css").read, ".address-step__again { display: inline-block;"
  end
end
