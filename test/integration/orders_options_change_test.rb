require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# The buyer's own pages for the choices on an order (plans/shop-options.md, 8.7): the order page and the list show them, "Change choices" opens the
# same fieldsets with what the order holds, and saving settles the price difference through Orders::ChangeOptions. Item "tshirt" costs 50: Colour
# Black +0 / Red +5, Size S +0 / M +0 / L +10.
class OrdersOptionsChangeTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include AdminSignIn
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 300)
    [ @buyer, @other ].each { |user| user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4) }
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown do
    teardown_orders_world
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = false
  end

  def place(picks = { "colour" => "black", "size" => "m" }, user: @buyer)
    Shop::Purchase.call(user: user, prize_key: "tshirt", idempotency_key: "k#{SecureRandom.hex(6)}", options: picks)
  end

  def text_of_page = CGI.unescapeHTML(response.body)

  def save(order, picks, revision: order.reload.options_revision, coins: nil, **extra)
    patch update_options_order_path(order), params: { options: picks, expected_revision: revision.to_s, expected_coins: (coins || order.coins).to_s }.merge(extra)
  end

  # ---- the order page and the list ----

  test "the order page lists the choices as the order remembers them, the price says how much they added, and the availability promise is there" do
    order = place({ "colour" => "red", "size" => "l" })
    sign_in_as @buyer
    get order_path(order)
    assert_response :success
    assert_select ".shop-choices li", 2
    assert_select ".shop-choices li", text: "Colour: Red"
    assert_select ".shop-choices li", text: "Size: L"
    assert_select ".shop-sums", text: /65 coins \(includes 15 coins for choices\)/
    assert_select "p#availability-notice", text: Shop::Options::Disclaimer::TEXT
    assert_select "a[href='#{options_order_path(order)}']", text: "Change choices"
  end

  test "an order without choices shows no Choices row and no 'includes' words" do
    order = place({})
    sign_in_as @buyer
    get order_path(order)
    assert_select ".shop-choices", 0
    assert_select ".shop-sums", text: /includes/, count: 0
  end

  test "renaming or archiving a choice later never rewrites the order's page" do
    order = place({ "colour" => "red", "size" => "l" })
    @shop.red.update!(label: "Crimson", coins_delta: 99)
    @shop.colour.update!(label: "Shade")
    @shop.large.update!(active: false)
    sign_in_as @buyer
    get order_path(order)
    assert_select ".shop-choices li", text: "Colour: Red"
    assert_select ".shop-choices li", text: "Size: L"
    assert_select ".shop-sums", text: /65 coins \(includes 15 coins for choices\)/
  end

  test "the list shows the choices under the name, with no extra queries per order" do
    first = place({ "colour" => "red", "size" => "l" })
    sign_in_as @buyer
    get_orders_list
    assert_select "#order-#{first.id} .shop-order__choices", text: "Red / L"
    one = queries_for { get_orders_list }

    3.times { place({ "colour" => "black", "size" => "s" }) }
    many = queries_for { get_orders_list }
    assert_equal one, many, "the choices are preloaded for the whole list"
  end

  test "an order from before choices existed (no rows, no base price) keeps working on every page" do
    order = order_for(@buyer)
    order.update_columns(base_coins: nil) # as it was stored before the feature
    assert_nil order.reload.base_coins
    sign_in_as @buyer
    get_orders_list
    assert_response :success
    assert_select "#order-#{order.id} .shop-order__choices", 0
    get order_path(order)
    assert_response :success
    assert_select ".shop-choices", 0
    assert_select "a", text: "Change choices", count: 1, message: "it can be given choices now: the item offers some"
  end

  # ---- who may open the change page ----

  test "Change choices is offered only while the order is requested, with the flag on" do
    order = place
    sign_in_as @buyer
    get order_path(order)
    assert_select "a", text: "Change choices"

    staff_do("Hold", order)
    get order_path(order)
    assert_select "a", text: "Change choices", count: 0
    get options_order_path(order)
    assert_redirected_to order_path(order)

    staff_do("Release", order)
    Flipper.disable(:shop_options)
    get order_path(order)
    assert_select "a", text: "Change choices", count: 0
    get options_order_path(order)
    assert_redirected_to order_path(order)
  end

  test "once sent, cancelled or refunded the page is refused with words, for the buyer" do
    sign_in_as @buyer
    %w[shipped fulfilled cancelled refunded].each do |status|
      order = place
      case status
      when "shipped" then staff_do("Ship", order, tracking: { carrier: "ups", number: "1Z999AA10123456784" })
      when "fulfilled" then staff_do("Fulfil", order)
      when "cancelled" then staff_do("Cancel", order, reason_code: "buyer_request")
      when "refunded" then (staff_do("Ship", order); staff_do("Refund", order, reason_code: "other"))
      end
      get options_order_path(order)
      assert_redirected_to order_path(order), status
      follow_redirect!
      assert_match(/can't be changed any more/, text_of_page)
      save(order, { "colour" => "red" })
      assert_redirected_to order_path(order)
      assert_equal 0, order.reload.options_revision
    end
  end

  test "someone else's order is a plain 404 for the page and the change" do
    order = place
    sign_in_as @other
    get options_order_path(order)
    assert_response :not_found
    save(order, { "colour" => "red" })
    assert_response :not_found
    assert_equal 0, order.reload.options_revision
  end

  test "the sticker order has no change page" do
    sticker = Order.create!(user: @buyer, prize_key: "signup_sticker", prize_name: "Sticker", coins: 0, kind: "signup_sticker", status: "requested", idempotency_key: "sticker-1")
    sign_in_as @buyer
    get options_order_path(sticker)
    assert_redirected_to order_path(sticker)
  end

  # ---- the change page ----

  test "the change page holds what the order has, the revision and the total it was made from, and it is never cached" do
    order = place({ "colour" => "red", "size" => "l" })
    sign_in_as @buyer
    get options_order_path(order)
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "input#shop-option-colour-red[checked][form=options-form]"
    assert_select "input#shop-option-size-l[checked]"
    assert_select "form#options-form[action='#{update_options_order_path(order)}']" do
      assert_select "input[name=_method][value=patch]"
      assert_select "input[name=expected_revision][value='0']"
      assert_select "input[name=expected_coins][value='65'][data-option-picker-target=expectedCoins]"
      assert_select "button", text: "Save choices"
    end
    assert_select "[data-controller~=option-picker][data-option-picker-base-value='50'][data-option-picker-current-value='65']"
    assert_select ".shop-sums", text: /Now.*65 coins.*After this change.*65 coins.*Difference.*No change/m
    assert_select "output#option-total", text: "Total 65 coins"
    assert_select "p#availability-notice"
    assert_select "button[aria-describedby~=availability-notice]", text: "Save choices"
  end

  test "a pick the order holds that staff archived is shown as no longer offered, kept, and not offered to anyone else" do
    order = place({ "colour" => "red", "size" => "l" })
    @shop.red.update!(active: false)
    sign_in_as @buyer
    get options_order_path(order)
    assert_select "input#shop-option-colour-red[checked]"
    assert_select "label[for=shop-option-colour-red]", text: /no longer offered/
    assert_select "output#option-total", text: "Total 65 coins"

    other = place({ "colour" => "black", "size" => "s" })
    get options_order_path(other)
    assert_select "input#shop-option-colour-red", 0
  end

  test "picks left by a refused change preselect on the change page once; the address bar preselects nothing, and a malformed value is ignored" do
    order = place
    sign_in_as @buyer
    save(order, { "colour" => "red" }, coins: 1) # a stale total: refused, the picks ride in the session
    assert_redirected_to options_order_path(order)
    follow_redirect!
    assert_select "input#shop-option-colour-red[checked]"
    assert_select "[data-option-picker-current-value='50']"
    assert_select ".shop-sums", text: /Difference.*5 coins more/m
    get options_order_path(order)
    assert_select "input#shop-option-colour-black[checked]", 1, "read once: a refresh shows what the order holds"

    get options_order_path(order, options: { colour: "red" })
    assert_select "input#shop-option-colour-black[checked]", 1, "a query string preselects nothing"
    get "/shop/orders/#{order.id}/options?options[colour][]=red"
    assert_response :success
    assert_select "input#shop-option-colour-black[checked]"

    save(order, { "colour" => [ "red" ] }, coins: 1) # malformed picks are not carried
    follow_redirect!
    assert_select "input#shop-option-colour-black[checked]"
  end

  test "picks left for one order are not shown on another order's change page" do
    mine = place
    theirs = place({ "colour" => "black", "size" => "s" })
    sign_in_as @buyer
    save(mine, { "colour" => "red" }, coins: 1)
    get options_order_path(theirs)
    assert_select "input#shop-option-colour-black[checked]"
    assert_select "input#shop-option-colour-red[checked]", 0
  end

  # ---- saving ----

  test "a dearer choice costs the difference, says so, and the order and the timeline follow" do
    order = place
    sign_in_as @buyer
    assert_difference -> { Coins::Balance.total(@buyer) }, -15 do
      save(order, { "colour" => "red", "size" => "l" }, coins: 65)
    end
    assert_redirected_to order_path(order)
    follow_redirect!
    assert_match(/Choices updated\. The extra 15 coins came out of your coins\./, text_of_page)
    assert_select ".shop-choices li", text: "Colour: Red"
    assert_select ".shop-timeline li", text: /Options changed \(\+15 coins\)/
    order.reload
    assert_equal [ 65, 50, 1 ], [ order.coins, order.base_coins, order.options_revision ]
  end

  test "a cheaper choice gives the difference back, and a later cancel returns the new total once" do
    order = place({ "colour" => "red", "size" => "l" })
    sign_in_as @buyer
    assert_difference -> { Coins::Balance.total(@buyer) }, 15 do
      save(order, { "colour" => "black", "size" => "s" }, coins: 50)
    end
    follow_redirect!
    assert_match(/15 coins came back to you/, text_of_page)
    assert_select ".shop-timeline li", text: /Options changed \(15 coins back\)/

    patch cancel_order_path(order)
    assert_equal 300, Coins::Balance.total(@buyer)
  end

  test "saving what the order already holds is not an error and changes nothing, even from a stale form" do
    order = place
    sign_in_as @buyer
    assert_no_difference [ -> { OrderEvent.count }, -> { CoinTransaction.count } ] do
      save(order, { "colour" => "black", "size" => "m" }, revision: 9)
    end
    follow_redirect!
    assert_match(/Nothing changed/, text_of_page)
  end

  test "a form made before someone else changed the order is refused, with the current choices shown, and nothing is written" do
    order = place
    sign_in_as @buyer
    stale = order.options_revision
    staff = Orders::ChangeOptions.call(order: order, by: @staff, as: :staff, options: { "size" => "s" }, expected_revision: stale)
    assert_predicate staff, :changed?

    assert_no_difference -> { CoinTransaction.count } do
      save(order, { "colour" => "red" }, revision: stale, coins: 55)
    end
    assert_redirected_to options_order_path(order)
    follow_redirect!
    assert_match(/changed while you were looking/, text_of_page)
    assert_select "input#shop-option-size-s[checked]"
    assert_select "input[name=expected_revision][value='1']"
  end

  test "a price that moved sends the buyer back to the page with their picks and the new total, nothing charged" do
    order = place
    sign_in_as @buyer
    @shop.red.update!(coins_delta: 9)
    assert_no_difference -> { CoinTransaction.count } do
      save(order, { "colour" => "red", "size" => "m" }, coins: 55)
    end
    assert_redirected_to options_order_path(order)
    follow_redirect!
    assert_match(/The price of these choices changed\. Check the new total and try again\./, text_of_page)
    assert_no_match(/place the order again/, text_of_page, "a change to an order is not a purchase")
    assert_select "input#shop-option-colour-red[checked]"
    assert_select "input[name=expected_coins][value='59']"
  end

  test "not enough coins for the extra says how many more, changes nothing, and a cheaper change still works with no coins" do
    order = place
    CoinTransaction.where(user_id: @buyer.id).delete_all
    give_coins(@buyer, 3)
    sign_in_as @buyer
    save(order, { "colour" => "red", "size" => "l" }, coins: 65)
    follow_redirect!
    assert_match(/You don't have enough coins for that change\. You need 12 more\./, text_of_page)
    assert_equal 0, order.reload.options_revision

    save(order, { "colour" => "black", "size" => "m" }, coins: 50) # nothing to change: still fine with no coins
    assert_redirected_to order_path(order)
  end

  test "malformed picks or a malformed form are refused in words, never a 500" do
    order = place
    sign_in_as @buyer
    [ { options: [ "red" ] }, { options: { colour: [ "red" ] } }, { options: "red" }, { options: { "Colour!" => "red" } },
      { options: { colour: "red" }, expected_revision: [ "0" ] }, { options: { colour: "red" }, expected_revision: "zero" },
      { options: { colour: "red" }, expected_revision: "0", expected_coins: "lots" }, { options: { colour: "nope" }, expected_revision: "0" },
      { options: { shape: "round" }, expected_revision: "0" } ].each do |params|
      patch update_options_order_path(order), params: { expected_revision: "0", expected_coins: "55" }.merge(params)
      assert_response :redirect, params.inspect
      follow_redirect!
      assert_response :success, params.inspect
    end
    order.reload
    assert_equal [ 0, 50 ], [ order.options_revision, order.coins ]
    assert_equal 1, CoinTransaction.where(reference_type: "Order", reference_id: order.id).count
  end

  test "an unverified buyer can take a choice back but is told to verify before paying more" do
    order = place({ "colour" => "red", "size" => "l" })
    @buyer.update_columns(verification_status: "needs_submission")
    sign_in_as @buyer
    save(order, { "colour" => "black", "size" => "l" }, coins: 60)
    assert_redirected_to order_path(order)
    assert_equal 60, order.reload.coins

    save(order, { "colour" => "red", "size" => "l" }, coins: 65)
    assert_redirected_to order_path(order)
    follow_redirect!
    assert_match(/verif/i, text_of_page)
    assert_equal 60, order.reload.coins
  end

  test "the buyer cannot change an order that staff have put on hold, even with a form made before the hold" do
    order = place
    sign_in_as @buyer
    form_revision = order.options_revision
    staff_do("Hold", order)
    save(order, { "colour" => "red" }, revision: form_revision, coins: 55)
    assert_redirected_to order_path(order)
    assert_equal 0, order.reload.options_revision
  end

  # ---- timeline words ----

  test "a change by the team reads 'by the team' on the buyer's timeline, with no staff note" do
    order = place
    Orders::ChangeOptions.call(order: order, by: @staff, as: :staff, options: { "colour" => "red" }, expected_revision: 0, confirm_extra: true, note: "swapped, red was in stock")
    sign_in_as @buyer
    get order_path(order)
    assert_select ".shop-timeline li", text: /Options changed by the team \(\+5 coins\)/
    assert_not_includes response.body, "swapped, red was in stock"
  end

  test "a change that did not move the price carries no amount" do
    order = place({ "colour" => "black", "size" => "m" })
    sign_in_as @buyer
    save(order, { "colour" => "black", "size" => "s" }, coins: 50)
    get order_path(order)
    assert_select ".shop-timeline li", text: /\AOptions changed\s*(?:\w{1,2} \w{3} \d{4})?\s*\z/
  end

  # ---- escaping ----

  test "a label with markup is escaped on the order page, the list, the change page and the notice" do
    order = place({ "colour" => "red", "size" => "l" })
    @shop.red.update!(label: %(<img src=x onerror=alert(1)>))
    @shop.size.update!(label: %("><script>alert(2)</script>))
    order2 = place({ "colour" => "black", "size" => "s" })
    sign_in_as @buyer
    [ order_path(order), orders_path, options_order_path(order2) ].each do |path|
      get path, headers: (path == orders_path ? OrdersList::FRAME_HEADERS : {})
      assert_response :success
      assert_not_includes response.body, "<img src=x", path
      assert_not_includes response.body, "<script>alert(2)", path
    end
    get options_order_path(order)
    assert_includes response.body, "&lt;img src=x onerror=alert(1)&gt;"
  end

  # ---- the throttle ----

  test "changes are limited per person per hour, by configuration, and the limit does not touch placing orders" do
    order = place
    freeze_throttle_window
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    assert_equal 30, Orders::Config.current.option_changes_per_hour
    with_orders_config(option_changes_per_hour: 3) do
      sign_in_as @buyer
      3.times { save(order, { "colour" => "black", "size" => "m" }) }
      assert_response :redirect
      save(order, { "colour" => "black", "size" => "m" })
      assert_response :too_many_requests

      get options_order_path(order)
      assert_not_equal 429, response.status, "reading the page is not limited"
      sign_in_as @other
      give_coins(@other, 300)
      other_order = place({ "colour" => "black" }, user: @other)
      save(other_order, { "colour" => "black" })
      assert_not_equal 429, response.status, "another person is unaffected"
    end
  end

  def queries_for
    count = 0
    counter = ->(event) { count += 1 unless event.payload[:name] == "SCHEMA" } # cached ones too: the query cache may already hold the earlier request's rows
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end
end
