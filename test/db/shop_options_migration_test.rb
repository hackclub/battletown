require "test_helper"
require Rails.root.join("db/migrate/20261202100000_create_shop_option_groups_and_options")
require Rails.root.join("db/migrate/20261202100100_create_order_option_selections_and_order_columns")
require Rails.root.join("db/migrate/20261202100200_expand_order_events_for_options")

# The three shop option migrations (plans/shop-options.md, 9): expand-only, so a pod still running the previous release keeps working against
# the new schema while a deploy rolls out. PostgreSQL DDL is transactional: the test goes back to the OLD schema with `down`, builds the
# legacy state with raw SQL (the models describe the new schema), runs `up`, and everything rolls back when the test ends.
class ShopOptionsMigrationTest < ActiveSupport::TestCase
  MIGRATIONS = [ CreateShopOptionGroupsAndOptions, CreateOrderOptionSelectionsAndOrderColumns, ExpandOrderEventsForOptions ].freeze
  OLD_ACTIONS = ExpandOrderEventsForOptions::OLD_ACTIONS

  setup do
    @user = users(:onboarded)
    migrate(:down)
    reset_models
  end

  # A statement prepared against a changed table must not fail the next test on this worker ("cached plan must not change result type").
  teardown do
    reset_models
    ActiveRecord::Base.connection_pool.connections.each(&:clear_cache!)
  end

  def connection = ActiveRecord::Base.connection

  # The newest first on the way down, the oldest first on the way up.
  def migrate(direction)
    ordered = direction == :down ? MIGRATIONS.reverse : MIGRATIONS
    ActiveRecord::Migration.suppress_messages { ordered.each { |migration| migration.new.migrate(direction) } }
  end

  def reset_models = [ Order, OrderEvent, ShopItem, ShopOptionGroup, ShopOption, OrderOptionSelection ].each(&:reset_column_information)

  def columns(table) = connection.columns(table).map(&:name)

  def insert(table, row)
    quoted = row.values.map { |value| connection.quote(value) }.join(", ")
    connection.execute("INSERT INTO #{table} (#{row.keys.join(', ')}) VALUES (#{quoted}) RETURNING id").getvalue(0, 0).to_i
  end

  # An order and its history written the way the previous release did: none of the new columns.
  def legacy_order(key: "legacy-#{SecureRandom.hex(4)}", coins: 50)
    insert("orders", { user_id: @user.id, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: coins, kind: "purchase", status: "requested", idempotency_key: key,
                       created_at: Time.current, updated_at: Time.current })
  end

  def legacy_event(order_id, action)
    insert("order_events", { order_id: order_id, actor_kind: "staff", action: action, from_status: "requested", to_status: "requested", created_at: Time.current })
  end

  test "down really restores the old schema, so what follows starts from production's shape" do
    assert_not connection.table_exists?(:shop_option_groups)
    assert_not connection.table_exists?(:shop_options)
    assert_not connection.table_exists?(:order_option_selections)
    assert_empty columns("orders") & %w[base_coins options_revision]
    assert_empty columns("order_events") & %w[options_revision coins_change]
    assert_not connection.index_exists?(:shop_items, %i[id kind])
    assert_raises(ActiveRecord::StatementInvalid) { ActiveRecord::Base.transaction(requires_new: true) { legacy_event(legacy_order, "options_changed") } }
  end

  test "up on a populated schema keeps every order, every event and every ledger row, and leaves old orders without options" do
    first = legacy_order(key: "one", coins: 50)
    second = legacy_order(key: "two", coins: 20)
    events = [ legacy_event(first, "held"), legacy_event(first, "note_added"), legacy_event(second, "address_changed") ]
    before = connection.select_rows("SELECT id, user_id, prize_key, prize_name, coins, kind, status, idempotency_key FROM orders ORDER BY id")

    migrate(:up)
    reset_models

    assert_equal before, connection.select_rows("SELECT id, user_id, prize_key, prize_name, coins, kind, status, idempotency_key FROM orders ORDER BY id")
    assert_equal events, connection.select_values("SELECT id FROM order_events ORDER BY id").map(&:to_i)
    assert_equal [ [ nil, 0 ], [ nil, 0 ] ], connection.select_rows("SELECT base_coins, options_revision FROM orders ORDER BY id").map { |base, revision| [ base, revision.to_i ] }
    assert_equal [ [ nil, nil ] ] * 3, connection.select_rows("SELECT options_revision, coins_change FROM order_events ORDER BY id")

    order = Order.find(first)
    assert_equal [], order.option_lines
    assert_nil order.options_text
    assert_equal 50, order.base_price
    assert_equal 0, order.options_total
  end

  test "the previous release keeps working against the new schema" do
    migrate(:up)
    reset_models

    # What the old code does: an order without the new columns, every old history action, no knowledge of options.
    order = legacy_order(coins: 35)
    OLD_ACTIONS.each { |action| legacy_event(order, action) }
    assert_equal [ nil, 0 ], connection.select_rows("SELECT base_coins, options_revision FROM orders WHERE id = #{order}").first.then { |base, revision| [ base, revision.to_i ] }

    # And the services of the current release run on it: a cancel refunds what the order holds.
    user = User.find(@user.id)
    Coins::Ledger.credit(user: user, amount: 100, kind: "adjustment", idempotency_key: "seed-migration-test")
    placed = Order.find(order)
    result = Orders::Cancel.call(order: placed, by: user)
    assert_equal "cancelled", result.order.status
    assert_equal 35, CoinTransaction.find_by!(user: user, idempotency_key: "shop:refund:#{placed.id}").amount
  end

  test "the action allowlist is the old list plus options_changed, nothing lost" do
    migrate(:up)
    OLD_ACTIONS.each { |action| legacy_event(legacy_order(key: "k-#{action}"), action) }
    legacy_event_with = ->(action) { ActiveRecord::Base.transaction(requires_new: true) { legacy_event(legacy_order(key: "x-#{action}"), action) } }
    assert_raises(ActiveRecord::StatementInvalid) { legacy_event_with.call("teleported") }
    assert_raises(ActiveRecord::StatementInvalid, "an options change must name its revision") { legacy_event_with.call("options_changed") }
    assert_equal OLD_ACTIONS + [ "options_changed" ], ExpandOrderEventsForOptions::NEW_ACTIONS
    assert_equal OrderEvent::ACTIONS.sort, ExpandOrderEventsForOptions::NEW_ACTIONS.sort, "the model and the database agree on the list"
    assert_equal 1, connection.check_constraints("order_events").count { |constraint| constraint.name == "order_events_action_check" }
    assert_not connection.check_constraints("order_events").any? { |constraint| constraint.name == "order_events_action_check_next" }
  end

  test "down after real use removes options_changed history and restores the old list" do
    migrate(:up)
    reset_models
    order = legacy_order
    legacy_event(order, "held")
    connection.execute("INSERT INTO order_events (order_id, actor_kind, action, options_revision, coins_change, created_at) VALUES (#{order}, 'buyer', 'options_changed', 1, 5, now())")

    migrate(:down)
    reset_models

    assert_equal [ "held" ], connection.select_values("SELECT action FROM order_events WHERE order_id = #{order}")
    assert_raises(ActiveRecord::StatementInvalid) { ActiveRecord::Base.transaction(requires_new: true) { legacy_event(order, "options_changed") } }
  end

  test "up is reversible and repeatable" do
    migrate(:up)
    migrate(:down)
    migrate(:up)
    assert connection.table_exists?(:order_option_selections)
  end

  test "the keys that make the rules a database fact are in place" do
    migrate(:up)

    group_key = connection.foreign_keys("shop_option_groups").find { |key| key.to_table == "shop_items" }
    assert_equal %w[shop_item_id shop_item_kind], Array(group_key.column)
    assert_equal %w[id kind], Array(group_key.primary_key)
    assert_equal :restrict, group_key.on_delete

    selection_keys = connection.foreign_keys("order_option_selections").to_h { |key| [ key.to_table, key ] }
    assert_equal :cascade, selection_keys.fetch("orders").on_delete
    assert_equal :restrict, selection_keys.fetch("shop_option_groups").on_delete
    assert_equal %w[shop_option_id shop_option_group_id], Array(selection_keys.fetch("shop_options").column)
    assert_equal %w[id shop_option_group_id], Array(selection_keys.fetch("shop_options").primary_key)
    assert_equal :restrict, selection_keys.fetch("shop_options").on_delete

    assert_equal :restrict, connection.foreign_keys("shop_options").find { |key| key.to_table == "shop_option_groups" }.on_delete
  end

  test "the schema file carries the composite keys, so a schema load (the test database) has them too" do
    schema = Rails.root.join("db/schema.rb").read
    assert_includes schema, 'add_foreign_key "shop_option_groups", "shop_items", column: ["shop_item_id", "shop_item_kind"], primary_key: ["id", "kind"], on_delete: :restrict'
    assert_includes schema, 'column: ["shop_option_id", "shop_option_group_id"], primary_key: ["id", "shop_option_group_id"], on_delete: :restrict'
    assert_includes schema, "index_order_option_selections_one_current_per_group"
  end
end
