module ImageStore
  # The orphan sweeper (rake r2:sweep): lists the bucket under images/ and finds objects that no row points at and no pending deletion names, and
  # that are older than 24 hours. A DRY RUN (the default) only counts; `apply: true` deletes them. Counts only.
  #
  # What it can find: a staged upload whose cleanup failed, an object whose row was deleted by hand in SQL, the object of a row a writer rewrote
  # while a backfill held it. Why 24 hours: an object a live upload or a backfill has just put has no row for a moment, so it must not be touched;
  # a clock difference between R2 and this server is minutes. Anything outside images/ (the _check/ probe, other tenants of the bucket) is never
  # listed, and a key that is not an image key of ours is counted `unrecognised` and left alone.
  #
  # The safety brake: if it would delete more than max(25, 10% of what it listed) it deletes NOTHING and says so (`braked`), because that many
  # orphans means a bug or a wrong bucket, not leftovers. `force: true` overrides it after a human has looked.
  module Sweep
    MIN_AGE_HOURS = 24
    BRAKE_FLOOR = 25
    BRAKE_SHARE = 0.10
    CHUNK = 500

    Result = Data.define(:applied, :listed, :young, :unrecognised, :referenced, :pending, :orphans, :deleted, :failed, :braked)

    module_function

    def call(apply: false, force: false, min_age_hours: MIN_AGE_HOURS, max_pages: nil, now: Time.current)
      cutoff = now - [ min_age_hours.to_f, MIN_AGE_HOURS ].max.hours # never younger than a day, whatever is asked
      tally = Hash.new(0)
      orphans = []
      chunk = []

      ImageStore.each_entry(prefix: "images/", max_pages: max_pages) do |entry|
        tally[:listed] += 1
        if !Keys.valid?(entry.key) then tally[:unrecognised] += 1
        elsif entry.last_modified > cutoff then tally[:young] += 1
        else chunk << entry.key
        end
        next if chunk.size < CHUNK

        orphans.concat(classify(chunk, tally))
        chunk = []
      end
      orphans.concat(classify(chunk, tally))

      braked = apply && !force && orphans.size > [ BRAKE_FLOOR, (tally[:listed] * BRAKE_SHARE).floor ].max
      deleted, failed = apply && !braked ? delete(orphans, tally) : [ 0, 0 ]
      Result.new(applied: apply, listed: tally[:listed], young: tally[:young], unrecognised: tally[:unrecognised], referenced: tally[:referenced],
                 pending: tally[:pending], orphans: orphans.size, deleted: deleted, failed: failed, braked: braked)
    end

    # The keys of this chunk that nothing refers to (rows of any slot, or a pending deletion); counts the others.
    def classify(keys, tally)
      return [] if keys.empty?

      referenced = Slots.referenced(keys)
      pending = R2Deletion.pending.where(object_key: keys - referenced).pluck(:object_key)
      tally[:referenced] += referenced.size
      tally[:pending] += pending.size
      keys - referenced - pending
    end
    private_class_method :classify

    # Deletes each orphan after asking the database once more (a row could have started to use one while the listing ran). Returns [deleted, failed].
    def delete(orphans, tally)
      deleted = failed = 0
      orphans.each do |key|
        if Slots.referenced?(key) || R2Deletion.pending.exists?(object_key: key)
          tally[:spared] += 1
          next
        end
        ImageStore.delete(key, profile: :batch)
        deleted += 1
      rescue NotConfigured, Unavailable
        failed += 1
      end
      [ deleted, failed ]
    end
    private_class_method :delete
  end
end
