require "digest"

module ImageStore
  # Moves the pictures that are in Postgres into R2, one table at a time (rake r2:backfill). A DRY RUN (the default) only counts, without a
  # request to R2. With `apply: true`, per row: read the bytes, check them against the row's own size and hash (a row that disagrees with itself is
  # counted `corrupt` and never copied), put the object, HEAD it and compare size and hash, and only then set the key with a conditional UPDATE.
  # The bytea is NEVER touched: this release keeps the Postgres copy as the safety net (a later contract release removes it).
  #
  # Resumable and idempotent by construction: the cursor is the predicate itself (a key still NULL and bytes still there), nothing is stored, so
  # an interrupted run is simply run again, and a second run finds nothing to do. A row the app rewrites while we hold its object loses the race
  # on purpose: the conditional UPDATE matches nothing, the object we put is thrown away and the row serves its new bytes from Postgres.
  #
  # Counts only: no key, id, name, bucket or account in anything it returns.
  module Backfill
    # Five R2 errors in a row mean R2 (or the credentials) is down: stop and let the operator rerun later, instead of grinding through every row.
    MAX_CONSECUTIVE_ERRORS = 5
    DEFAULT_BATCH = 25

    Result = Data.define(:table, :applied, :to_move, :bytes, :already_in_r2, :corrupt, :moved, :raced, :failed, :verify_failed, :remaining,
                         :duplicates_of_library, :stopped)

    module_function

    # `hooks` is a test seam: { after_put: ->(id) {}, before_update: ->(id) {} } runs between the steps so a concurrency test is deterministic.
    def call(table, slot, apply: false, limit: nil, batch: DEFAULT_BATCH, pause_ms: 0, hooks: {})
      apply ? run(table, slot, limit: limit, batch: [ batch.to_i, 1 ].max, pause_ms: pause_ms.to_i, hooks: hooks) : dry_run(table, slot)
    end

    # Rows that still have to move: bytes present, no key.
    def candidates(slot) = slot.model.where(slot.key => nil).where.not(slot.content => nil)

    # Counts without a request to R2 and without reading a picture. `corrupt` here is only the rows whose stored size disagrees with the bytes
    # (checked inside Postgres); the hash check needs every picture read, which the apply run does.
    def dry_run(table, slot)
      scope = candidates(slot)
      connection = slot.model.connection
      content = connection.quote_column_name(slot.content)
      size = connection.quote_column_name(slot.byte_size)
      Result.new(table: table, applied: false, to_move: scope.count, bytes: scope.sum(slot.byte_size).to_i,
                 already_in_r2: slot.model.where.not(slot.key => nil).count,
                 corrupt: scope.where("octet_length(#{content}) <> #{size}").count,
                 moved: 0, raced: 0, failed: 0, verify_failed: 0, remaining: scope.count, duplicates_of_library: duplicates_of_library(slot), stopped: false)
    end

    def run(table, slot, limit:, batch:, pause_ms:, hooks:)
      tally = Hash.new(0)
      errors_in_a_row = 0
      stopped = false

      Maintenance.each_batch(candidates(slot), [ slot.byte_size, slot.sha256 ], batch: batch) do |rows|
        rows.each do |id, size, sha|
          break if limit && tally[:moved] >= limit.to_i

          outcome = move(slot, id, size, sha, hooks)
          tally[outcome] += 1
          errors_in_a_row = outcome == :failed ? errors_in_a_row + 1 : 0
          stopped = errors_in_a_row >= MAX_CONSECUTIVE_ERRORS
          break if stopped

          sleep(pause_ms / 1000.0) if pause_ms.positive?
        end
        break if stopped || (limit && tally[:moved] >= limit.to_i)
      end

      Result.new(table: table, applied: true, to_move: 0, bytes: 0, already_in_r2: slot.model.where.not(slot.key => nil).count, corrupt: tally[:corrupt],
                 moved: tally[:moved], raced: tally[:raced], failed: tally[:failed], verify_failed: tally[:verify_failed],
                 remaining: candidates(slot).count, duplicates_of_library: duplicates_of_library(slot), stopped: stopped)
    end

    # One row: :moved, :raced (the row changed or went away under us), :corrupt, :verify_failed or :failed (R2 said no).
    def move(slot, id, size, sha, hooks)
      bytes = slot.model.where(id: id).pick(slot.content)
      return :raced if bytes.nil?

      bytes = bytes.b
      return :corrupt unless bytes.bytesize == size && Digest::SHA256.hexdigest(bytes) == sha

      stored = nil
      begin
        stored = ImageStore.put(kind: slot.kind, bytes: bytes, profile: :batch)
      rescue Refused
        return :corrupt # not a WebP of an allowed size: the same rules put enforces for every new picture
      end
      hooks[:after_put]&.call(id)

      head = ImageStore.head(stored.key, profile: :batch)
      unless head && head.byte_size == size && head.sha256 == sha
        Maintenance.discard(stored.key)
        return :verify_failed
      end

      hooks[:before_update]&.call(id)
      return :moved if set_key(slot, id, sha, stored.key) == 1

      Maintenance.discard(stored.key)
      :raced
    rescue NotConfigured, Unavailable
      Maintenance.discard(stored.key) if stored
      :failed
    end

    # The conditional UPDATE: only while the row still has the bytes we verified and no key. No updated_at and no lock_version, so an admin's open
    # edit form is not invalidated by a move that changes nothing they can see. (update_all adds `lock_version = lock_version + 1` to a model with
    # optimistic locking unless the column is in the changes, so it is named and set to itself.)
    def set_key(slot, id, sha, key)
      changes = { slot.key => key }
      changes[slot.content_type] = ImageStore::CONTENT_TYPE if slot.content_type
      locking = slot.model.locking_column if slot.model.locking_enabled?
      changes[locking] = Arel.sql(slot.model.connection.quote_column_name(locking)) if locking
      slot.model.where(id: id, slot.key => nil, slot.sha256 => sha).where.not(slot.content => nil).update_all(changes)
    end

    # How many of the dead bosses.art_* pictures are already in the boss picture library (same hash). Only asked for that table.
    def duplicates_of_library(slot)
      return nil unless slot == Slots::LEGACY

      slot.model.where.not(slot.sha256 => nil).where(slot.sha256 => BossImage.select(:sha256)).count
    end
  end
end
