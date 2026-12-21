require "test_helper"
require_relative "../support/profiles_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/sticker_helper"

# "Your orders" is a pop-up on the dashboard (and the Armoury), not a page: the gear menu's link and the empty <dialog>, GET /shop/orders answered with
# the list only for the pop-up's Turbo Frame request, every old address of the list page redirecting to /dashboard?orders=1 (where the pop-up opens by
# itself), and only ever the signed-in person's own orders. The list's own behaviour (statuses, cancel, choices) is pinned in shop_test.rb,
# order_page_test.rb and orders_options_change_test.rb; the real-browser opening and closing in test/system/orders_modal_test.rb.
class OrdersModalTest < ActionDispatch::IntegrationTest
  include ProfilesHelper
  include HackatimeHelper
  include StickerTestHelper

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
  end

  teardown do
    stop_fake_hackatime
    reset_omniauth
  end

  def order_for(user, name: "T-shirt")
    Order.create!(user: user, prize_key: "tshirt", prize_name: name, coins: 50, kind: "purchase", idempotency_key: SecureRandom.hex(8))
  end

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  # --- the way in ---

  test "the gear menu's Your orders item opens the pop-up (data-turbo-frame) and loads the list's frame, on the dashboard and the Armoury" do
    order_for(@user)
    sign_in_as @user
    [ dashboard_path, shop_path ].each do |path|
      get path
      assert_response :success
      assert_select ".account-menu a.account-menu__item[href='#{orders_path}'][data-turbo-frame=orders][role=menuitem]", text: "Your orders", count: 1, message: path
      assert_select ".account-menu a.account-menu__item[aria-current]", { text: "Your orders", count: 0 }, "the menu item never says it is the current page"
    end
  end

  test "the pop-up is a dialog labelled by its title, with a named close button and one empty frame that is only filled when it is opened" do
    order_for(@user)
    sign_in_as @user
    [ dashboard_path, shop_path ].each do |path|
      get path
      assert_select "dialog.modal--orders[aria-labelledby=orders-title][closedby=any][data-controller=modal][data-modal-frame-value=orders]", 1, path
      assert_select "dialog.modal--orders[data-modal-open-param-value=orders][data-modal-src-value='#{orders_path}'][data-modal-return-focus-value=summary]", 1
      assert_select "dialog.modal--orders h2#orders-title", text: "Your orders"
      assert_select "dialog.modal--orders button[type=button][aria-label='Close your orders'][data-action='modal#close']", 1
      assert_select "dialog.modal--orders .settings-sheet > header.settings-sheet__head + .settings-sheet__body > turbo-frame#orders", 1, "the Settings pop-up's sheet"
      assert_select "dialog.modal--orders turbo-frame#orders[src]", 0, "nothing is fetched until it is opened"
      assert_select "dialog.modal--orders turbo-frame#orders .dialog__loading[role=status]", text: "Loading..."
      assert_select "dialog.modal--orders .shop-order", 0, "no order is in the page itself"
      assert_select "dialog.modal--orders [style], dialog.modal--orders script, dialog.modal--orders [onclick]", 0
    end
  end

  test "with no order yet there is no menu item, but the pop-up is there for /dashboard?orders=1" do
    sign_in_as @user
    get dashboard_path(orders: 1)
    assert_response :success
    assert_select ".account-menu a", { text: "Your orders", count: 0 }
    assert_select "dialog.modal--orders turbo-frame#orders", 1
  end

  test "the dashboard with ?orders=1 holds back the pop-ups that open by themselves, and costs no more queries than without" do
    order_for(@user)
    unlock_sticker!(@user) # an unclaimed sticker opens its own pop-up over the dashboard
    sign_in_as @user
    get dashboard_path
    assert_select "dialog#sticker-offer-dialog", 1
    plain = count_queries { get dashboard_path }
    get your_orders_path
    assert_response :success
    assert_equal "/dashboard?orders=1", your_orders_path
    assert_select "dialog#sticker-offer-dialog", 0, "the orders pop-up asked for by the address opens alone"
    assert_select "dialog.modal--orders", 1
    asked = count_queries { get your_orders_path }
    assert_operator asked, :<=, plain, "the pop-up adds no query to the dashboard (#{asked} with it, #{plain} without)"
  end

  test "someone who has not finished onboarding gets no pop-up" do
    sign_in_as @other
    get dashboard_path(orders: 1)
    assert_redirected_to onboarding_path
  end

  # --- old addresses ---

  test "every old address of the list page redirects to the pop-up on the dashboard" do
    sign_in_as @user
    [ "/shop/orders", "/shop/orders/", "/shop/orders.json", "/orders", "/orders/", "/orders/all", "/orders/x/y" ].each do |path|
      get path
      assert_redirected_to your_orders_path, path
      assert_equal 302, response.status, "#{path}: a temporary redirect, so a browser does not remember it"
    end
    get "/shop/orders", headers: { "Turbo-Frame" => "settings" }
    assert_redirected_to your_orders_path, "only the pop-up's own frame gets the list"
    follow_redirect!
    assert_response :success
    assert_select "dialog.modal--orders", 1
  end

  test "an old /orders/:id address goes to that order's own page, and another person's id is still a 404 there" do
    mine = order_for(@user)
    theirs = order_for(@other, name: "Their secret thing")
    sign_in_as @user
    get "/orders/#{mine.id}"
    assert_redirected_to order_path(mine)
    get "/orders/#{mine.id}/address"
    assert_redirected_to order_path(mine)
    get "/orders/#{theirs.id}"
    assert_redirected_to order_path(theirs)
    follow_redirect!
    assert_response :not_found
  end

  test "signed-out visitors are sent to sign in from every address of the list, the frame and the pop-up" do
    order_for(@user)
    [ -> { get "/shop/orders" }, -> { get_orders_list }, -> { get "/orders" }, -> { get "/orders/1" }, -> { get your_orders_path },
      -> { patch cancel_order_path(Order.last), headers: OrdersList::FRAME_HEADERS } ].each do |request|
      request.call
      assert_redirected_to root_path
      assert_equal "Sign up with Hack Club to continue.", flash[:alert]
    end
    assert_predicate Order.last, :requested?
  end

  test "someone still onboarding is sent to onboarding from the list's addresses" do
    sign_in_as @other
    [ -> { get "/shop/orders" }, -> { get_orders_list }, -> { get "/orders" } ].each do |request|
      request.call
      assert_redirected_to onboarding_path
    end
  end

  test "an order's own page goes back to the pop-up" do
    order = order_for(@user)
    sign_in_as @user
    get order_path(order)
    assert_select "a[href='#{your_orders_path}']", text: "Back to your orders"
  end

  # --- the frame ---

  test "the pop-up's frame request gets the list and nothing else: no layout, no-store, links that leave the frame" do
    order = order_for(@user, name: "My sticker")
    sign_in_as @user
    get_orders_list
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "turbo-frame#orders.orders-frame", 1
    assert_select "a.skip-link, footer, main, h1, nav, .account-menu", 0
    assert_select "turbo-frame#orders .orders-frame__coins", /You have/
    assert_select "#order-#{order.id} .shop-order__name a[href='#{order_path(order)}'][data-turbo-frame=_top]", text: "My sticker"
    assert_select "#order-#{order.id} a.btn[href='#{order_path(order)}'][data-turbo-frame=_top]", text: "See order"
    assert_select "#order-#{order.id} .shop-status", text: "Requested"
    assert_select "dialog", 0, "the frame never carries a pop-up of its own"
    assert_select "[data-modal-target=changed]", 0, "opening the list changes nothing behind it"
  end

  test "a cancel inside the pop-up refunds the coins and asks for the page behind to be refreshed on close, which then shows the new balance" do
    give = ->(amount) { Coins::Ledger.credit(user: @user, amount: amount, kind: "adjustment", idempotency_key: SecureRandom.hex(6)) }
    @user.update_columns(verification_status: "verified")
    give.call(80)
    order = Shop::Purchase.call(user: @user, prize_key: "keychain", idempotency_key: SecureRandom.hex(8))
    left = Coins::Balance.total(@user)
    sign_in_as @user
    get dashboard_path
    assert_select ".stage__coins", /#{left}/
    patch cancel_order_path(order), headers: OrdersList::FRAME_HEADERS
    assert_response :success
    assert_select "turbo-frame#orders .orders-frame__result[data-modal-target=changed]", /Your coins are back/
    assert_equal left + order.coins, Coins::Balance.total(@user)
    get dashboard_path # what modal_controller's refresh on close loads
    assert_select ".stage__coins", /#{left + order.coins}/
  end

  test "the pop-up's controller refreshes the page behind after a change, and clears the toasts when it opens from the address" do
    js = Rails.root.join("app/javascript/controllers/modal_controller.js").read
    branch = js[/if \(this\.askedForByAddress\(\).*?\n    \}/m]
    assert branch, "the address-open branch of connect()"
    assert_includes branch, %(window.dispatchEvent(new CustomEvent("toasts:dismiss"))), "a redirect's toast must not sit behind the pop-up"
    closed = js[/^  closed\(\) \{.*?^  \}/m]
    assert_match(/const refresh = this\.stale && !this\.leaving/, closed, "decided by what the controller remembers, not by what the frame shows right now")
    assert_no_match(/hasChangedTarget/, closed)
    assert_match(/refreshBehind\(\)/, closed)
    assert_match(/if \(!refresh\) this\.returnFocus\(\)/, closed, "no focus on the old page's gear (it would scroll it to the top before the refresh)")
    assert_match(/^  changedTargetConnected\(\) \{\n    this\.stale = true\n  \}/m, js, "a cancel that went through is remembered the moment its line arrives")
    assert_match(/^  disconnect\(\) \{\n    this\.stale = false\n  \}/m, js)
    loaded = js[/^  loaded\(event\) \{.*?^  \}/m]
    assert_match(/if \(!this\.element\.open\) \{\n      this\.empty\(\)\n      if \(this\.stale && !this\.leaving\) this\.refreshBehind\(\)/, loaded,
                 "an answer that arrives after the pop-up closed refreshes the page behind then")
    refresh = js[/^  refreshBehind\(\) \{.*?^  \}/m]
    assert_match(/this\.stale = false/, refresh, "cleared only when the refresh runs")
    assert_includes refresh, "target.focus({ preventScroll: true })", "the new page's gear gets focus without moving the kept scroll"
    assert_match(/Turbo\.visit\(url, \{ action: "replace", shouldCacheSnapshot: false, refresh: \{ scroll: "preserve" \} \}\)/, refresh)
    assert_match(/addEventListener\("turbo:visit", onVisit\)/, refresh, "another visit starting first disarms it")
    assert_match(/if \(event\.detail\.url !== url\) stop\(\)/, refresh)
    assert_match(/if \(event\.detail\.url !== url\) return/, refresh, "never focuses anything on another page")
    assert_match(/setTimeout\(stop, \d+\)/, refresh, "nothing stays armed if the visit never finishes")
    assert_no_match(/\{ once: true \}/, refresh, "no listener left for whatever page loads next")
  end

  test "a refused cancel after one that went through draws the list without the marker (the controller has to remember the first)" do
    @user.update_columns(verification_status: "verified")
    Coins::Ledger.credit(user: @user, amount: 200, kind: "adjustment", idempotency_key: SecureRandom.hex(6))
    first = Shop::Purchase.call(user: @user, prize_key: "keychain", idempotency_key: SecureRandom.hex(8))
    second = Shop::Purchase.call(user: @user, prize_key: "keychain", idempotency_key: SecureRandom.hex(8))
    sign_in_as @user
    patch cancel_order_path(first), headers: OrdersList::FRAME_HEADERS
    assert_select "[data-modal-target=changed]", 1
    second.update_columns(status: "shipped", shipped_at: Time.current)
    patch cancel_order_path(second), headers: OrdersList::FRAME_HEADERS
    assert_response :unprocessable_content
    assert_select "turbo-frame#orders", 1
    assert_select "[data-modal-target=changed]", 0
    assert_predicate first.reload, :cancelled?
  end

  # --- a message the redirect brought ---

  test "the sticker page's already-claimed message lands in the pop-up, focused, not only as a toast behind it" do
    order_for(@user)
    Order.create!(user: @user, prize_key: "signup_sticker", prize_name: "Sticker", coins: 0, kind: "signup_sticker", idempotency_key: SecureRandom.hex(8))
    unlock_sticker!(@user)
    sign_in_as @user
    get new_shop_sticker_path
    assert_redirected_to your_orders_path
    follow_redirect!
    assert_response :success
    assert_select "dialog.modal--orders .settings-sheet__body > p.orders-dialog__note[role=status][tabindex='-1'][autofocus][data-modal-target=note]",
                  { text: "You already claimed your sticker.", count: 1 }
    assert_select "dialog.modal--orders p.orders-dialog__note + turbo-frame#orders", 1, "above the list, outside the frame (the frame's content is replaced when it loads)"
    assert_select ".toasts, .toast", 0, "not also a toast: it would sit behind the pop-up's backdrop"
    get your_orders_path
    assert_select ".orders-dialog__note", 0, "said once"
  end

  test "an alert brought by the redirect is shown as an alert, and a message on the plain dashboard stays out of the pop-up" do
    sign_in_as @user
    patch cancel_order_path(order_for(@user).tap { |o| o.update_columns(status: "fulfilled", fulfilled_at: Time.current) })
    assert_redirected_to your_orders_path
    follow_redirect!
    assert_select "dialog.modal--orders p.orders-dialog__note.alert[role=alert][autofocus]", /can't be canceled/
    assert_select ".toasts, .toast", 0
    unlock_sticker!(@user)
    ShopItem.find_by!(key: "signup_sticker").update!(requires_shipping: false) # claimed with no address step
    post shop_sticker_path
    assert_redirected_to dashboard_path
    follow_redirect!
    assert_select ".toast[data-category='notice']", /Sticker claimed/
    assert_select ".orders-dialog__note", 0, "no ?orders=1, so the message is only the page's toast"
  end

  test "other people's orders are never in the list" do
    mine = order_for(@user, name: "Mine")
    theirs = order_for(@other, name: "Someone else's thing")
    sign_in_as @user
    get_orders_list
    assert_select "#order-#{mine.id}", 1
    assert_select "#order-#{theirs.id}", 0
    assert_not_includes response.body, "Someone else&#39;s thing"
    assert_select ".shop-order", 1
  end

  test "the list never shows an address, only whether there is one" do
    order = order_for(@user)
    OrderAddress.create!(order: order, user: @user, recipient_name: "Pat Example", line_1: "1 Example Street", city: "Exampleville", state: "EX",
                         postal_code: "00000", country: "US", phone_number: "+15555550123", hca_address_id: "addr_test")
    sign_in_as @user
    get_orders_list
    assert_select "#order-#{order.id} .shop-note", /post it to the address you chose/
    assert_no_match(/Pat Example|Example Street|Exampleville|00000|\+1555/, response.body)
    get dashboard_path(orders: 1)
    assert_no_match(/Pat Example|Example Street|Exampleville|\+1555/, response.body, "nor does the dashboard behind it")
  end
end
