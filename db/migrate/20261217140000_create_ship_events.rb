# The ship event (a limited sticker for shipping a set number of hours inside a window): the event itself (`ship_events`, one row per event, staff
# write it at /admin/ship_event so starting one needs no deploy), a staff grant for the odd person the rules miss (`ship_event_grants`), and the
# pieces the claim needs.
#
# - The claim is an order of the new kind `event_sticker` (0 coins, like the free signup sticker), so `orders_kind_check` and `orders_kind_coins_check`
#   take it. Its idempotency key is `event_sticker:<event key>`, which the existing unique index on (user_id, idempotency_key) makes once per person
#   per event.
# - The prize is a shop item of the new kind `event` (0 coins, never bought, never listed in the Armoury, no options), so `shop_items_kind_check` and
#   `shop_items_kind_coins_check` take it. One placeholder row is added here, with no picture (the claim page then shows the sticker artwork it shows
#   for the free sticker); staff replace its picture at /admin/shop/event_sticker/edit.
# Lists are written out literally so the migration keeps working if a model constant changes later.
class CreateShipEvents < ActiveRecord::Migration[8.1]
  def up
    replace_check :shop_items, "shop_items_kind_check", "kind IN ('regular', 'free_signup', 'event')"
    replace_check :shop_items, "shop_items_kind_coins_check", "(kind IN ('free_signup', 'event') AND coins = 0) OR (kind = 'regular' AND coins > 0)"
    replace_check :orders, "orders_kind_check", "kind IN ('purchase', 'signup_sticker', 'event_sticker')"
    replace_check :orders, "orders_kind_coins_check", "(kind IN ('signup_sticker', 'event_sticker') AND coins = 0) OR (kind = 'purchase' AND coins > 0)"

    create_table :ship_events do |t|
      t.string :key, limit: 40, null: false
      t.string :name, limit: 80, null: false
      t.datetime :starts_at, null: false
      t.datetime :ends_at, null: false
      t.integer :goal_seconds, null: false, default: 18_000
      t.string :prize_key, limit: 60, null: false
      t.timestamps
      t.index :key, unique: true
      t.check_constraint "key ~ '^[a-z0-9_]{1,40}$'", name: "ship_events_key_check"
      t.check_constraint "ends_at > starts_at", name: "ship_events_window_check"
      t.check_constraint "goal_seconds > 0 AND goal_seconds <= 3600000", name: "ship_events_goal_check"
    end

    create_table :ship_event_grants do |t|
      t.references :ship_event, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :granted_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :note, limit: 200
      t.timestamps
      t.index %i[ship_event_id user_id], unique: true
    end

    execute <<~SQL
      INSERT INTO shop_items (key, name, description, emoji, coins, tier, kind, position, active, requires_shipping, created_at, updated_at)
      SELECT 'event_sticker', 'Limited edition Battletown sticker', 'A limited edition sticker, earned during a Battletown event. One per person.',
             NULL, 0, 'shop', 'event', COALESCE(MAX(position), 0) + 1, true, true, now(), now()
      FROM shop_items
      WHERE NOT EXISTS (SELECT 1 FROM shop_items WHERE key = 'event_sticker')
    SQL
  end

  def down
    execute "DELETE FROM orders WHERE kind = 'event_sticker'"
    execute "DELETE FROM shop_items WHERE kind = 'event'"
    drop_table :ship_event_grants
    drop_table :ship_events
    replace_check :orders, "orders_kind_coins_check", "(kind = 'signup_sticker' AND coins = 0) OR (kind = 'purchase' AND coins > 0)"
    replace_check :orders, "orders_kind_check", "kind IN ('purchase', 'signup_sticker')"
    replace_check :shop_items, "shop_items_kind_coins_check", "(kind = 'free_signup' AND coins = 0) OR (kind = 'regular' AND coins > 0)"
    replace_check :shop_items, "shop_items_kind_check", "kind IN ('regular', 'free_signup')"
  end

  private

  # One transaction, so there is no moment without the rule. The old row set is checked by the new rule when it is added.
  def replace_check(table, name, expression)
    remove_check_constraint table, name: name
    add_check_constraint table, expression, name: name
  end
end
