require "digest"

module ImageStore
  # The way back (rake r2:restore): copies the picture of every row that lives ONLY in R2 (a key and no bytes, which is what a flag-on upload leaves)
  # back into its bytea column, verifying size and hash first. The key stays on the row, so reads still follow it. This is what the runbook runs
  # before rolling the code back to a release that does not know about R2, and a repair if a row ever lost its bytes. A DRY RUN (the default) only counts.
  # Counts only.
  module Restore
    Result = Data.define(:table, :applied, :to_restore, :restored, :raced, :corrupt, :missing, :failed, :stopped)

    module_function

    def candidates(slot) = slot.model.where.not(slot.key => nil).where(slot.content => nil)

    def call(table, slot, apply: false, batch: 25)
      return Result.new(table: table, applied: false, to_restore: candidates(slot).count, restored: 0, raced: 0, corrupt: 0, missing: 0, failed: 0, stopped: false) unless apply

      tally = Hash.new(0)
      errors_in_a_row = 0
      stopped = false
      Maintenance.each_batch(candidates(slot), [ slot.key, slot.byte_size, slot.sha256 ], batch: batch) do |rows|
        rows.each do |id, key, size, sha|
          outcome = restore_one(slot, id, key, size, sha)
          tally[outcome] += 1
          errors_in_a_row = outcome == :failed ? errors_in_a_row + 1 : 0
          stopped = errors_in_a_row >= Backfill::MAX_CONSECUTIVE_ERRORS
          break if stopped
        end
        break if stopped
      end
      Result.new(table: table, applied: true, to_restore: candidates(slot).count, restored: tally[:restored], raced: tally[:raced], corrupt: tally[:corrupt],
                 missing: tally[:missing], failed: tally[:failed], stopped: stopped)
    end

    def restore_one(slot, id, key, size, sha)
      body = ImageStore.get(key, expected_size: size, profile: :batch)
      return :corrupt unless Digest::SHA256.hexdigest(body) == sha

      # Only while the row still has this key and no bytes: a writer that got there first wins.
      changed = slot.model.where(id: id, slot.key => key, slot.content => nil).update_all(slot.content => body)
      changed == 1 ? :restored : :raced
    rescue Unavailable => error
      { missing_object: :missing, size_mismatch: :corrupt }.fetch(error.code, :failed)
    rescue NotConfigured
      :failed
    end
    private_class_method :restore_one
  end
end
