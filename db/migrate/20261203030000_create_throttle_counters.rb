# Rack::Attack's counters (PostgresCounterStore, config/initializers/postgres_counter_store.rb): one row per throttle key, bumped by a single
# INSERT ... ON CONFLICT statement. They lived in Solid Cache, which takes four round trips and a row lock per count. Additive only: an older pod
# keeps counting in Solid Cache until it is replaced, and nothing here is ever worth keeping (the rows are deleted soon after their window ends).
class CreateThrottleCounters < ActiveRecord::Migration[8.1]
  def change
    create_table :throttle_counters, id: false do |t|
      t.string :key, limit: 255, null: false, primary_key: true
      t.integer :count, null: false
      t.datetime :expires_at, null: false
    end
    add_index :throttle_counters, :expires_at
  end
end
