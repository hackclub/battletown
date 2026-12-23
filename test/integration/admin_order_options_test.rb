require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# Staff see the choices on an order and change them while it is unsent (plans/shop-options.md, 7.5, 4 and 9 of the owner's decisions). "tshirt" costs 50:
# Colour Black +0 / Red +5, Size S +0 / M +0 / L +10. Changing the choices settles the price difference through the coin ledger.
class AdminOrderOptionsTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 500)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    @order = place({ "colour" => "black", "size" => "m" })
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  def place(picks, user: @buyer) = Shop::Purchase.call(user: user, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: picks)

  def balance(user = @buyer) = CoinTransaction.where(user_id: user.id).sum(:amount)

  def change(order = @order, picks = { "colour" => "red" }, **rest)
    params = { options: picks, expected_revision: order.reload.options_revision.to_s }.merge(rest)
    patch options_admin_order_path(order), params: params
  end

  def audit_rows = AdminAuditEvent.where(action: "order_options_changed")

  # --- what staff see ---

  test "the order page lists the choices as ordered, the total with its breakdown, and the history shows what the order was placed with" do
    get admin_order_path(@order)
    assert_response :success
    assert_select "section[aria-labelledby=order-options] h2", text: "Choices"
    assert_select "section#{'[aria-labelledby=order-options]'} tbody tr", 2
    assert_select "tbody tr:first-child th", text: "Colour"
    assert_select "tbody tr:first-child td", text: "Black"
    assert_select "dt", text: "Choices"
    assert_select "dd", text: "Colour: Black; Size: M"
    assert_select ".admin-history li", text: /Choices when ordered: Colour: Black; Size: M/
    assert_no_match(/\(item 50 \+ choices/, response.body, "no breakdown while the choices cost nothing")
  end

  test "a dearer order shows the breakdown, and an order with no choices and no options on its item shows no panel at all" do
    dear = place({ "colour" => "red", "size" => "l" })
    get admin_order_path(dear)
    assert_select "dd", text: "65 (item 50 + choices 15)"
    plain = order_for(@buyer, prize: "custom_sticker")
    get admin_order_path(plain)
    assert_select "section[aria-labelledby=order-options]", 0
  end

  test "an order placed before options existed has no choices yet but can be given some while it is unsent" do
    legacy = Order.create!(user: @buyer, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: 50, kind: "purchase", idempotency_key: "legacy-order")
    get admin_order_path(legacy)
    assert_select "section[aria-labelledby=order-options] p", text: /No choices on this order/
    assert_select "section[aria-labelledby=order-options] p", text: /Total 50 coins \(item 50\)/
    assert_select "form[action='#{options_admin_order_path(legacy)}']"
    ledger_before = CoinTransaction.count
    patch options_admin_order_path(legacy), params: { options: { colour: "red" }, expected_revision: "0", confirm_extra: "1" }
    assert_redirected_to admin_order_path(legacy)
    assert_equal [ 55, 50 ], [ legacy.reload.coins, legacy.base_price ]
    assert_equal ledger_before + 1, CoinTransaction.count
  end

  test "the change form is the buyer's fieldset per group: radios, a No choice radio on optional groups, prices in the label, a live total, and the tick" do
    get admin_order_path(@order)
    form = "form[action='#{options_admin_order_path(@order)}']"
    assert_select "#{form}[data-controller=option-picker][data-option-picker-current-value='50'][novalidate]"
    assert_select "#{form} fieldset legend", 2
    assert_select "#{form} fieldset legend", text: /Colour\s*\(optional\)/
    assert_select "#{form} input[type=radio][name='options[colour]']", 3 # No choice, Black, Red
    assert_select "#{form} input[type=radio][name='options[colour]'][value='']"
    assert_select "#{form} input[type=radio][name='options[colour]'][value=black][checked]"
    assert_select "#{form} label[for=shop-option-colour-red]", text: /Red, \+5 coins/
    assert_select "#{form} label[for=shop-option-size-l]", text: /L, \+10 coins/
    assert_select "#{form} input[type=radio][data-delta='10']"
    assert_select "#{form} input[name=expected_revision][value='0']"
    assert_select "#{form} input[name=expected_coins][value='50'][data-option-picker-target=expectedCoins]"
    assert_select "#{form} p[role=status][aria-live=polite] output", text: "Total 50 coins"
    assert_select "#{form} [data-option-picker-target=confirm][hidden] input[type=checkbox][name=confirm_extra]", 1, "the tick shows only once the total goes up"
    assert_select "#{form} input[name=note][maxlength]"
    assert_select "#{form} button", text: "Save choices"
    # every radio has a label, and none of the markup uses inline script or style
    css_select("#{form} input[type=radio]").each { |input| assert_select "#{form} label[for=#{input['id']}]" }
    assert_no_match(/ style=| onclick=|<script/, css_select(form).to_s)
  end

  test "an archived pick the order holds is shown as no longer offered and can be kept; new orders can't pick it" do
    @shop.black.update!(active: false)
    get admin_order_path(@order)
    assert_select "input[value=black][checked]"
    assert_select "label[for=shop-option-colour-black]", text: /\(no longer offered\)/
    change(@order, { "colour" => "black", "size" => "l" }, confirm_extra: "1")
    assert_equal [ "Black", "L" ], @order.reload.option_lines.map(&:option_label)
  end

  test "the form is hidden once the order is sent, cancelled or refunded, shown while on hold, and the page says why when the flag is off" do
    staff_do("Hold", @order)
    get admin_order_path(@order)
    assert_select "form[action='#{options_admin_order_path(@order)}']", 1

    %w[shipped fulfilled cancelled].each do |status|
      order = place({ "colour" => "black" })
      case status
      when "shipped" then staff_do("Ship", order, tracking: { carrier: "ups", number: "1Z999AA10123456784" })
      when "fulfilled" then staff_do("Fulfil", order)
      else staff_do("Cancel", order, reason_code: "buyer_request")
      end
      get admin_order_path(order)
      assert_select "section[aria-labelledby=order-options] td", text: "Black", count: 1
      assert_select "form[action='#{options_admin_order_path(order)}']", 0, status
    end

    Flipper.disable(:shop_options)
    get admin_order_path(@order)
    assert_select "form[action='#{options_admin_order_path(@order)}']", 0
    assert_select "section[aria-labelledby=order-options] p", text: /shop_options.*flag is off/
  end

  test "a staff member who is not an admin, and a visitor, get a 404 and nothing changes" do
    reset!
    patch options_admin_order_path(@order), params: { options: { colour: "red" }, expected_revision: "0", confirm_extra: "1" }
    assert_response :not_found
    sign_in_as @buyer
    patch options_admin_order_path(@order), params: { options: { colour: "red" }, expected_revision: "0", confirm_extra: "1" }
    assert_response :not_found
    assert_equal [ 0, 50 ], [ @order.reload.options_revision, @order.coins ]
  end

  # --- changing them ---

  test "a dearer choice with the tick charges the buyer the difference, shows in the history and the audit trail, and says so" do
    before = balance
    change(@order, { "colour" => "red", "size" => "l" }, confirm_extra: "1", note: "Asked on Slack", expected_coins: "65")
    assert_redirected_to admin_order_path(@order)
    assert_equal "Choices saved.", flash[:notice]
    @order.reload
    assert_equal [ 65, 1, 50 ], [ @order.coins, @order.options_revision, @order.base_price ]
    assert_equal [ "Red", "L" ], @order.option_lines.map(&:option_label)
    assert_equal before - 15, balance
    row = audit_rows.sole
    assert_equal [ @staff.id, "Order", @order.id ], [ row.actor_id, row.subject_type, row.subject_id ]
    assert_equal({ "order_id" => @order.id, "options_revision" => 1, "coins_before" => 50, "coins_after" => 65, "coins_change" => 15, "groups_changed" => "colour size", "groups_changed_count" => 2 }, row.metadata)

    follow_redirect!
    assert_select ".admin-history li", text: /Options changed.*Colour: Black to Red.*Size: M to L.*\+15 coins/m
    assert_select ".admin-history li", text: /Asked on Slack/
    assert_select ".admin-history li", text: /Choices when ordered: Colour: Black; Size: M/
    assert_select "dd", text: "65 (item 50 + choices 15)"
    assert_select "dd", text: "Colour: Red; Size: L"
  end

  test "a dearer choice without the tick is refused with the amount, and nothing is written" do
    before = balance
    change(@order, { "colour" => "red" })
    assert_redirected_to admin_order_path(@order)
    assert_equal "Tick the box to confirm the extra charge of 5 coins.", flash[:alert]
    assert_equal [ 0, 50, before ], [ @order.reload.options_revision, @order.coins, balance ]
    assert_equal 0, audit_rows.count
    assert_equal 0, @order.events.where(action: "options_changed").count
  end

  test "a cheaper choice gives the difference back and later cancelling returns exactly what is held" do
    dear = place({ "colour" => "red", "size" => "l" })
    before = balance
    change(dear, { "colour" => "black", "size" => "s" })
    assert_equal "Choices saved.", flash[:notice]
    assert_equal [ 50, before + 15 ], [ dear.reload.coins, balance ]
    follow_redirect!
    assert_select ".admin-history li", text: /15 coins back/
    staff_do("Cancel", dear, reason_code: "buyer_request")
    assert_equal 0, CoinTransaction.where(reference_type: "Order", reference_id: dear.id).sum(:amount), "the ledger nets to zero after the cancel"
  end

  test "changing to a choice that costs the same keeps the coins and still records it" do
    change(@order, { "size" => "s" })
    assert_equal "Choices saved.", flash[:notice]
    assert_equal [ 50, 1, "S" ], [ @order.reload.coins, @order.options_revision, @order.option_lines.last.option_label ]
    assert_equal 0, @order.events.where(action: "options_changed").sole.coins_change
    assert_equal 1, audit_rows.count
  end

  test "clearing an optional group is a change; the history says no choice" do
    change(@order, { "colour" => "" })
    assert_equal [ "M" ], @order.reload.option_lines.map(&:option_label)
    follow_redirect!
    assert_select ".admin-history li", text: /Colour: Black to no choice/
  end

  test "sending the same thing twice, or asking for what the order already has, changes nothing the second time" do
    change(@order, { "colour" => "red" }, confirm_extra: "1")
    before = [ balance, CoinTransaction.count, AdminAuditEvent.count, OrderEvent.count ]
    patch options_admin_order_path(@order), params: { options: { colour: "red" }, expected_revision: "0", confirm_extra: "1" } # the same stale form again
    assert_match(/Nothing changed/, flash[:notice])
    assert_equal before, [ balance, CoinTransaction.count, AdminAuditEvent.count, OrderEvent.count ]
    assert_equal 1, @order.reload.options_revision
  end

  test "a form made before someone else's change is refused, and so is one whose price moved" do
    change(@order, { "colour" => "red" }, confirm_extra: "1") # someone else got there first
    patch options_admin_order_path(@order), params: { options: { size: "l" }, expected_revision: "0", confirm_extra: "1" }
    assert_match(/choices on this order changed/i, flash[:alert])
    assert_equal [ 55, 1 ], [ @order.reload.coins, @order.options_revision ]

    @shop.large.update!(coins_delta: 40) # staff re-priced the choice while the form was open
    patch options_admin_order_path(@order), params: { options: { size: "l" }, expected_revision: "1", expected_coins: "65", confirm_extra: "1" }
    assert_equal Orders::ChangeOptions::PRICE_MOVED, flash[:alert], "staff are not told to place an order again"
    assert_equal 55, @order.reload.coins
    patch options_admin_order_path(@order), params: { options: { size: "l" }, expected_revision: "1", expected_coins: "95", confirm_extra: "1" }
    assert_equal [ 95, 2 ], [ @order.reload.coins, @order.options_revision ]
  end

  test "a buyer without the coins is told in staff words and nothing is written" do
    CoinTransaction.where(user_id: @buyer.id).where("amount > 0").delete_all
    give_coins(@buyer, 52) # the order already took 50: this leaves 2 coins, and the change needs 15 more
    change(@order, { "colour" => "red", "size" => "l" }, confirm_extra: "1")
    assert_equal "The buyer doesn't have enough spendable coins for that change.", flash[:alert]
    assert_equal [ 0, 50 ], [ @order.reload.options_revision, @order.coins ]
  end

  test "a buyer who can't spend yet gets a staff message for a dearer choice, but a cheaper one still goes through" do
    dear = place({ "colour" => "red", "size" => "l" })
    @buyer.update_columns(verification_status: "pending")
    change(@order, { "colour" => "red" }, confirm_extra: "1")
    assert_match(/The buyer can't spend coins yet/, flash[:alert])
    assert_equal [ 0, 50 ], [ @order.reload.options_revision, @order.coins ]
    before = balance
    change(dear, { "colour" => "black", "size" => "s" })
    assert_equal "Choices saved.", flash[:notice]
    assert_equal [ 50, before + 15 ], [ dear.reload.coins, balance ]
  end

  test "an unknown, archived or foreign choice is refused with a message and writes nothing" do
    @shop.red.update!(active: false)
    [ { colour: "red" }, { colour: "nope" }, { nope: "red" }, { colour: "l" } ].each do |picks|
      change(@order, picks, confirm_extra: "1")
      assert_redirected_to admin_order_path(@order)
      assert flash[:alert].present?, picks.inspect
    end
    assert_equal [ 0, 50, 1 ], [ @order.reload.options_revision, @order.coins, CoinTransaction.where(reference_id: @order.id, reference_type: "Order").count ]
  end

  test "a malformed options value is a message, never a 500" do
    [ "red", [ "red" ], { colour: [ "red" ] }, { colour: { x: "y" } }, { "a" => "1", "b" => "1", "c" => "1", "d" => "1", "e" => "1", "f" => "1", "g" => "1" } ].each do |bad|
      patch options_admin_order_path(@order), params: { options: bad, expected_revision: "0", confirm_extra: "1" }
      assert_redirected_to admin_order_path(@order)
      assert flash[:alert].present?, bad.inspect
    end
    patch options_admin_order_path(@order), params: { expected_revision: [ "0" ], expected_coins: { a: 1 }, confirm_extra: [ "1" ], note: [ "x" ] }
    assert_redirected_to admin_order_path(@order)
    patch options_admin_order_path(@order), params: { options: { colour: "red" }, expected_revision: "abc", confirm_extra: "1" }
    assert_match(/changed/, flash[:alert])
    assert_equal [ 0, 50 ], [ @order.reload.options_revision, @order.coins ]
  end

  test "an order that has been sent can't be changed even by a stale form" do
    staff_do("Ship", @order, tracking: { carrier: "ups", number: "1Z999AA10123456784" })
    change(@order, { "colour" => "red" }, confirm_extra: "1")
    assert_match(/can't be changed any more/, flash[:alert])
    assert_equal [ 0, 50 ], [ @order.reload.options_revision, @order.coins ]
  end

  test "an order on hold can be changed by staff, and a note over the limit is refused" do
    staff_do("Hold", @order)
    change(@order, { "colour" => "red" }, confirm_extra: "1", note: "x" * 400)
    assert_match(/note to/i, flash[:alert])
    change(@order, { "colour" => "red" }, confirm_extra: "1")
    assert_equal "Choices saved.", flash[:notice]
    assert_equal "on_hold", @order.reload.status
  end

  test "changing choices is a staff write: it falls under the per-address staff limit" do
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    with_orders_config(staff_actions_per_minute: 3) do
      travel_to Time.utc(2030, 1, 1, 12, 0, 0) do
        3.times { patch options_admin_order_path(@order), params: { options: { colour: "black" }, expected_revision: "0" }, headers: { "REMOTE_ADDR" => "203.0.113.70" } }
        assert_not_equal 429, response.status
        patch options_admin_order_path(@order), params: { options: { colour: "black" }, expected_revision: "0" }, headers: { "REMOTE_ADDR" => "203.0.113.70" }
        assert_response :too_many_requests
      end
    end
  ensure
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = false
  end

  test "renaming, re-pricing or archiving a choice afterwards never changes what the order page shows" do
    @shop.black.update!(label: "Jet", coins_delta: 30, active: false)
    @shop.colour.update!(label: "Shade")
    get admin_order_path(@order)
    assert_select "dd", text: "Colour: Black; Size: M"
    assert_select "dd", text: "50"
    assert_select ".admin-history li", text: /Choices when ordered: Colour: Black; Size: M/
  end
end
