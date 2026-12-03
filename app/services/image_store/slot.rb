module ImageStore
  # One image column of one table, described once so models, controllers, the backfill, the sweeper, the privacy deletion and the guard tests all
  # agree. See ImageStore::Slots for the five that exist. Every method takes a record that was loaded WITHOUT its bytes (the `without_content`
  # scopes) unless it writes; none of them loads a column the caller did not ask for.
  #
  # `read` is the one way to get a picture's bytes; `stage`, `attributes_for`, `attach` and `detach` are how a writer stores one. Where the bytes go
  # is decided once per picture by `ImageStore.write_mode` and carried in the Staged, so a flag flip in the middle of a save cannot split it.
  class Slot < Data.define(:table, :model_name, :kind, :content, :key, :content_type, :byte_size, :sha256, :owner)
    # The result of `stage`: the object that was put, or nil when the picture goes to Postgres.
    Staged = Data.define(:stored)

    def model = model_name.constantize

    def stored_in_r2?(record) = record[key].present?

    def sha(record) = record[sha256]

    def size(record) = record[byte_size]

    # The picture's bytes: from R2 when the row has a key (a row with both, i.e. a backfilled one, reads R2), else from the bytea as it always was.
    # Raises Unavailable (R2 is down, the object is missing or its size is wrong) or NotConfigured; returns nil only when the row is gone.
    def read(record)
      return ImageStore.get(record[key], expected_size: size(record)) if stored_in_r2?(record)

      model.where(id: record.id).pick(content)
    end

    # Puts a processed picture where it belongs: R2 (the one network call of any write path, always made OUTSIDE a database transaction) or nowhere
    # (Postgres, the bytes go on the row). Raises NotConfigured when the flag is on and R2 is not set up, Unavailable, or Refused.
    def stage(processed, actor: nil)
      return Staged.new(stored: nil) if ImageStore.write_mode(actor) == :postgres

      Staged.new(stored: ImageStore.put(kind: kind, bytes: processed.content))
    end

    # Every storage column of the slot for these bytes. The key columns are ALWAYS written (nil for a Postgres picture), so replacing a picture can
    # never leave a stale key next to new bytes (a backfill may have set the key between the writer's read and its UPDATE).
    def attributes_for(processed, staged)
      stored = staged.stored
      {
        content => (stored ? nil : processed.content),
        key => stored&.key,
        content_type => (stored ? stored.content_type : nil),
        byte_size => processed.byte_size,
        sha256 => processed.sha256
      }.except(nil)
    end

    # Stages the picture and assigns every storage column of the slot to `record`; the width and height stay with the model. Remembers a staged
    # key on the record (ImageStore::Backed) so a rollback can enqueue it for deletion. The record must have been loaded with its bytes.
    def attach(record, processed, actor: nil)
      staged = stage(processed, actor: actor)
      assign(record, attributes_for(processed, staged))
      record.r2_staged(staged.stored.key) if staged.stored
      staged
    end

    # Clears the picture: bytes, key, content type, size and hash. (The old key is enqueued for deletion when the record is saved.)
    def detach(record)
      assign(record, columns.index_with(nil))
    end

    # The columns this slot writes (the legacy one has no content type).
    def columns = [ content, key, content_type, byte_size, sha256 ].compact

    private

    # assign_attributes only marks a column as changed when its value differs, and an UPDATE then leaves the rest alone: so every storage column is
    # marked, and a "nil over nil" still reaches the database (see attributes_for).
    def assign(record, attributes)
      attributes.each do |column, value|
        record[column] = value
        record.public_send("#{column}_will_change!") unless record.attribute_changed?(column)
      end
    end
  end
end
