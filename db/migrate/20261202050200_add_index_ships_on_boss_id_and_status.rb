# Boss damage is the sum over one boss's counting ships (Bosses::Damage). Partial, so it only holds the ships that count. Built concurrently,
# in its own migration: ships is a busy table in production.
class AddIndexShipsOnBossIdAndStatus < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :ships, %i[boss_id status], where: "status IN ('submitted', 'approved')", name: "index_ships_on_boss_id_and_status",
                                          algorithm: :concurrently
  end
end
