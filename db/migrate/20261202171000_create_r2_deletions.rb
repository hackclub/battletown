# The outbox for objects in Cloudflare R2 that must be deleted (see app/services/image_store/deletions.rb). A row's image can live in R2, and
# Postgres cannot delete an object when it deletes the row (ON DELETE CASCADE, a replaced picture, a pruned ship), so the app writes the object's
# key here IN THE SAME TRANSACTION that removes or replaces the row, and a job (and the r2:drain rake task) deletes the object afterwards and
# retries a failed delete: a deletion is never lost, however it ends.
#
# The key is a random UUID path (images/<kind>/<uuid>.webp) that only the image tables can tie to a person. This table holds no user id, ship id,
# table name, file name or any other personal data, and a finished row keeps nothing more than the key (pruned after 14 days).
# Expand only: a new table nothing else reads yet.
class CreateR2Deletions < ActiveRecord::Migration[8.1]
  # Keep in step with ImageStore::Keys::FORMAT (a test asserts both agree).
  KEY_FORMAT = '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.webp$'.freeze

  def change
    create_table :r2_deletions do |t|
      t.string :object_key, limit: 120, null: false
      t.datetime :enqueued_at, null: false, default: -> { "now()" }
      t.integer :attempts, null: false, default: 0
      t.datetime :last_attempt_at
      # A Symbol name such as "timeout" or "cancelled", never an error message (an SDK message can carry a host or a key).
      t.string :last_error_code, limit: 40
      t.datetime :deleted_at

      # One pending row per object, so enqueueing twice (a retry, a callback and a sweep) is harmless.
      t.index :object_key, unique: true, where: "deleted_at IS NULL", name: "index_r2_deletions_pending_on_object_key"
      # The drain's order.
      t.index [ :enqueued_at, :id ], where: "deleted_at IS NULL", name: "index_r2_deletions_pending_order"
      # The prune of finished rows.
      t.index :deleted_at, where: "deleted_at IS NOT NULL", name: "index_r2_deletions_finished_on_deleted_at"

      t.check_constraint "attempts >= 0", name: "r2_deletions_attempts_check"
      t.check_constraint "object_key ~ '#{KEY_FORMAT}'", name: "r2_deletions_object_key_check"
    end
  end
end
