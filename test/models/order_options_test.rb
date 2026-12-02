require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# How an Order and its history read the options it chose, and that an order from before the feature keeps working.
class OrderOptionsTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @user = build_user
    @shop = make_options_shop!
  end

  def place(coins: 50, **attributes)
    Order.create!({ user: @user, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: coins, kind: "purchase", idempotency_key: "k-#{SecureRandom.hex(4)}" }.merge(attributes))
  end

  def db_refuses(&block) = assert_raises(ActiveRecord::StatementInvalid) { Order.transaction(requires_new: true, &block) }

  def reload_order(order) = Order.find(order.id)

  test "an order from before options exists has none, and everything reads as nothing chosen" do
    order = place
    Order.connection.execute("UPDATE orders SET base_coins = NULL WHERE id = #{order.id}")
    order = reload_order(order)
    assert_nil order.base_coins
    assert_equal 0, order.options_revision
    assert_equal [], order.option_lines
    assert_not order.options?
    assert_nil order.options_text
    assert_nil order.options_labeled
    assert_equal 50, order.base_price
    assert_equal 0, order.options_total
    assert_equal [], order.original_signature
    assert_equal [], order.current_signature
    assert_equal "8BitDo Pro 2", order.display_name, "the name is never touched"
  end

  test "the choices are composed from the copy, in the order the buyer saw the groups, and prize_name is left alone" do
    order = place(coins: 65, base_coins: 50)
    select!(order, @shop.large)
    select!(order, @shop.red)
    assert_equal [ %w[colour red], %w[size l] ], order.current_signature
    assert_equal [ "Red", "L" ], order.option_lines.map(&:option_label), "Colour (position 0) before Size (position 1) whatever the insert order"
    assert_equal "Red / L", order.options_text
    assert_equal "Red, L", order.options_text(separator: ", ")
    assert_equal "Colour: Red; Size: L", order.options_labeled
    assert_equal 50, order.base_price
    assert_equal 15, order.options_total
    assert_equal "8BitDo Pro 2", order.prize_name
  end

  test "a change made through the services shows straight away on the same object" do
    order = place(coins: 55, base_coins: 50)
    assert_nil order.options_text
    first = select!(order, @shop.red)
    assert_equal "Red", order.options_text
    OrderOptionSelection.supersede!([ first.id ], 1)
    select!(order, @shop.black, revision: 1)
    assert_equal "Black", order.options_text
  end

  test "preloading the picks avoids a query per order" do
    orders = Array.new(3) { |index| place(coins: 55, base_coins: 50, idempotency_key: "p-#{index}-#{SecureRandom.hex(3)}").tap { |order| select!(order, @shop.red) } }
    loaded = Order.where(id: orders.map(&:id)).includes(:current_option_selections).to_a
    queries = 0
    callback = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { loaded.each(&:options_text) }
    assert_equal 0, queries
  end

  test "the signature of what was ordered survives later changes, the current one follows them" do
    order = place(coins: 55, base_coins: 50)
    first = select!(order, @shop.red)
    OrderOptionSelection.supersede!([ first.id ], 1)
    select!(order, @shop.black, revision: 1)
    select!(order, @shop.m, revision: 1)
    assert_equal [ %w[colour red] ], order.original_signature
    assert_equal [ %w[colour black], %w[size m] ], order.current_signature
  end

  test "base_coins is positive and no more than the coins held, in the model and in the database" do
    assert_not Order.new(user: @user, prize_key: "tshirt", prize_name: "x", coins: 50, base_coins: 51, kind: "purchase", idempotency_key: "a").valid?
    assert_not Order.new(user: @user, prize_key: "tshirt", prize_name: "x", coins: 50, base_coins: 0, kind: "purchase", idempotency_key: "a").valid?
    assert Order.new(user: @user, prize_key: "tshirt", prize_name: "x", coins: 50, base_coins: 50, kind: "purchase", idempotency_key: "a").valid?
    order = place
    db_refuses { Order.connection.execute("UPDATE orders SET base_coins = 51 WHERE id = #{order.id}") }
    db_refuses { Order.connection.execute("UPDATE orders SET base_coins = 0 WHERE id = #{order.id}") }
    db_refuses { Order.connection.execute("UPDATE orders SET options_revision = -1 WHERE id = #{order.id}") }
  end

  test "the free sticker order has no base price to speak of and no options" do
    sticker = Order.create!(user: @user, prize_key: "signup_sticker", prize_name: "Sticker", coins: 0, kind: "signup_sticker", idempotency_key: "sticker")
    assert_equal 0, sticker.base_price
    assert_equal [], sticker.option_lines
    assert_not sticker.options_changeable_by?("staff")
    assert_not Order.new(user: @user, prize_key: "signup_sticker", prize_name: "Sticker", coins: 0, base_coins: 1, kind: "signup_sticker", idempotency_key: "s2").valid?
  end

  test "who may change the choices is the state machine's say; until it exists nobody can" do
    order = place
    if Orders::StateMachine.respond_to?(:options_changeable?)
      assert_equal Orders::StateMachine.options_changeable?("requested", "buyer"), order.options_changeable_by?("buyer")
    else
      assert_not order.options_changeable_by?("buyer")
      assert_not order.options_changeable_by?("staff")
    end
  end

  test "an order and its person keep working when an item has been renamed away or archived" do
    order = place(coins: 55, base_coins: 50)
    select!(order, @shop.red)
    ShopItem.find_by!(key: "tshirt").update!(active: false)
    assert_equal "Red", reload_order(order).options_text
  end

  # --- the history ---

  def event(**attributes)
    OrderEvent.new({ order: place, actor_kind: "buyer", action: "options_changed", from_status: "requested", to_status: "requested", options_revision: 1, coins_change: 5 }.merge(attributes))
  end

  test "an options change is a history entry the buyer sees, with its revision and the coins settled" do
    assert_includes OrderEvent::ACTIONS, "options_changed"
    assert_includes OrderEvent::BUYER_ACTIONS, "options_changed"
    saved = event.tap(&:save!)
    assert_equal [ 1, 5 ], [ saved.options_revision, saved.coins_change ]
    assert_includes OrderEvent.for_buyer, saved
    assert_not saved.status_change?
  end

  test "a change that settles nothing, or gives coins back, is still a change" do
    assert event(coins_change: 0).valid?
    assert event(coins_change: -5).valid?
    assert event(coins_change: nil).valid?
  end

  test "an options change must name the revision it made, and no other entry may carry the options fields" do
    assert_not event(options_revision: nil).valid?
    assert_not event(options_revision: 0).valid?
    assert_not event(action: "held", options_revision: 1, coins_change: nil).valid?
    assert_not event(action: "held", options_revision: nil, coins_change: 5).valid?
    assert event(action: "held", options_revision: nil, coins_change: nil, actor_kind: "staff").valid?
  end

  test "the database holds the same rules for the history" do
    order = place
    insert = lambda do |action, revision, change|
      OrderEvent.transaction(requires_new: true) do
        OrderEvent.connection.execute("INSERT INTO order_events (order_id, actor_kind, action, options_revision, coins_change, created_at) VALUES " \
                                      "(#{order.id}, 'buyer', '#{action}', #{revision || 'NULL'}, #{change || 'NULL'}, now())")
      end
    end
    insert.call("options_changed", 1, 5)
    insert.call("held", nil, nil)
    assert_raises(ActiveRecord::StatementInvalid) { insert.call("options_changed", nil, nil) }
    assert_raises(ActiveRecord::StatementInvalid) { insert.call("options_changed", 0, nil) }
    assert_raises(ActiveRecord::StatementInvalid) { insert.call("held", 1, nil) }
    assert_raises(ActiveRecord::StatementInvalid) { insert.call("held", nil, 5) }
    assert_raises(ActiveRecord::StatementInvalid) { insert.call("teleported", nil, nil) }
  end

  test "audit actions for the option editor and an order's choices are known" do
    assert_equal %w[shop_option_archived shop_option_created shop_option_deleted shop_option_group_archived shop_option_group_created shop_option_group_deleted
                    shop_option_group_restored shop_option_group_updated shop_option_restored shop_option_updated], AdminAudit::SHOP_ACTIONS.grep(/\Ashop_option/).sort
    assert_includes AdminAudit::ORDER_ACTIONS, "order_options_changed"
    assert_equal AdminAudit::ACTIONS.uniq, AdminAudit::ACTIONS
    assert AdminAudit::ACTIONS.all? { |action| action.length <= 60 }, "admin_audit_events.action is varchar(60)"
  end

  test "an audit row for an option edit carries ids and keys only; a name or a text under a personal key is refused" do
    admin = admin_user
    metadata = { shop_item_key: "tshirt", group_key: "colour", option_key: "red", changed: "label coins_delta", coins_before: 5, coins_after: 8 }
    assert_empty AdminAudit::Metadata.problems(metadata.stringify_keys)
    event = AdminAudit.record!(actor: admin, action: "shop_option_updated", subject: @shop.red, metadata: metadata)
    assert_equal "ShopOption", event.subject_type
    assert_raises(ActiveRecord::RecordInvalid) { AdminAudit.record!(actor: admin, action: "shop_option_updated", subject: @shop.red, metadata: { name: "Black" }) }
    assert_raises(ActiveRecord::RecordInvalid) { AdminAudit.record!(actor: admin, action: "order_options_changed", subject: place, metadata: { comment: "Pat wants red" }) }
  end
end
