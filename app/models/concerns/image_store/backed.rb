module ImageStore
  # For a model whose picture can live in R2 (ShipImage, BossImage, ShopItem, ShopOption, SlackProfile): keeps the deletion outbox honest. Declare the slot,
  #
  #   include ImageStore::Backed
  #   stores_image_in ImageStore::Slots::SHIP
  #
  # and then, in the SAME transaction as the change:
  #   * a save that changes or clears the key enqueues the OLD key (the replaced or removed picture's object),
  #   * destroying the record enqueues its key,
  #   * a drain is queued for after the commit (never when it rolls back, because the outbox rows roll back with it),
  #   * a rollback of a transaction in which this record WAS saved enqueues the key it had staged (put to R2 before the transaction) when no row
  #     ended up using it. A save that itself fails (a validation, a constraint) never gets this far, because Rails only runs after_rollback for a
  #     record that was saved: the controller or service that staged the picture calls ImageStore::Staging.finish! in an `ensure` for that case.
  #
  # None of this runs for `delete_all`, `update_all` or `update_columns`. A removal through those must go through ImageStore.delete_rows, and they
  # must not touch a slot column (test/services/image_store/no_raw_deletes_test.rb greps for it).
  module Backed
    extend ActiveSupport::Concern

    included do
      class_attribute :image_slot, instance_writer: false

      before_update :lock_current_object_key
      after_update :enqueue_replaced_object
      after_destroy :enqueue_destroyed_object
      after_commit :forget_staged_objects, on: %i[create update]
      after_rollback :release_staged_objects
    end

    class_methods do
      def stores_image_in(slot)
        self.image_slot = slot
      end
    end

    # Whether this row's picture lives in R2 (it has an object key); otherwise it is in the bytea column.
    def stored_in_r2? = image_slot.stored_in_r2?(self)

    # The picture's bytes, from wherever the row keeps them (never loads them unasked: the record may have been read without its content).
    # Raises ImageStore::Unavailable when R2 cannot give them; nil when the row is gone.
    def image_bytes = image_slot.read(self)

    # Called by Slot#attach: this record put an object to R2 that no row uses yet.
    def r2_staged(key)
      (@r2_staged_keys ||= []) << key
    end

    # The keys this record staged and has not yet saved (for a caller's own cleanup).
    def r2_staged_keys = Array(@r2_staged_keys)

    private

    # A save that writes the key column (every writer does, even nil over nil: Slot#assign) is about to overwrite whatever key the row has IN THE
    # DATABASE, which may not be the one this record loaded: a backfill can have set it since (a Slack refresh holds its row for seconds while it
    # downloads a picture). Lock the row and read the real key now, so the object it names is queued instead of orphaned.
    def lock_current_object_key
      return unless will_save_change_to_attribute?(image_slot.key)

      @r2_key_in_database = self.class.unscoped.where(id: id).lock.pick(image_slot.key)
    end

    def enqueue_replaced_object
      key = image_slot.key
      stored = @r2_key_in_database
      @r2_key_in_database = nil
      replaced = [ (attribute_before_last_save(key) if saved_change_to_attribute?(key)), stored ].compact_blank.uniq - [ self[key] ]
      return if replaced.empty?

      ImageStore::Deletions.enqueue(replaced)
      ImageStore::Deletions.drain_later
    end

    def enqueue_destroyed_object
      key = self[image_slot.key]
      return if key.blank?

      ImageStore::Deletions.enqueue([ key ])
      ImageStore::Deletions.drain_later
    end

    def forget_staged_objects
      @r2_staged_keys = nil
    end

    # The save did not happen: whatever this record staged is an orphan unless a row (a retry, a concurrent save) points at it.
    def release_staged_objects
      keys = @r2_staged_keys
      @r2_staged_keys = nil
      ImageStore::Staging.finish!(keys) if keys.present?
    end
  end
end
