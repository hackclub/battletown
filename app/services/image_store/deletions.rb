module ImageStore
  # The deletion outbox (the r2_deletions table). A row's object cannot be deleted by Postgres, so whenever a row that points at an object goes away
  # or stops pointing at it, the object's key is written here IN THE SAME TRANSACTION (so it can never be lost, and a rollback takes it back), and
  # the object is deleted afterwards: by a job queued for right after the commit, by `r2:drain` on a schedule (the guarantee), and a failed delete
  # stays pending and is retried with a growing pause. `r2:sweep` finds whatever still slipped through.
  module Deletions
    Drain = Data.define(:done, :failed, :cancelled, :skipped)

    # Minutes of the pause before a retry: 1, 2, 4 ... minutes, at most an hour.
    BACKOFF_CAP_MINUTES = 60
    # The exponent stops growing here (2^10 is already past the cap). POWER(2, n) is a double that overflows at n = 1024, and Postgres evaluates it for
    # every pending row, so an unbounded attempts count would make the whole query raise and stop the entire outbox.
    BACKOFF_MAX_EXPONENT = 10

    module_function

    # Writes the keys to the outbox, in the caller's transaction. Idempotent (a key already pending is left alone). Returns how many rows it wrote.
    # `defer: true` stamps the rows as just tried, so the drain waits out the first back-off pause (a minute) before touching them: for a put whose
    # outcome the client never saw, so a delete cannot overtake a store that is still landing.
    def enqueue(keys, defer: false)
      keys = Array(keys).compact.uniq
      return 0 if keys.empty?

      bad = keys.reject { |key| Keys.valid?(key) }
      raise ArgumentError, "#{bad.size} object key(s) do not have the image key format" if bad.any?

      stamp = defer ? Time.current : nil
      keys.sum { |key| insert_one(key, stamp) }
    end

    # One INSERT per key with the key as a BIND: insert_all writes its values into the SQL text, which the debug SQL log (and an error that carries
    # the statement) would print, while a bind named object_key is filtered (config/initializers/filter_parameter_logging.rb).
    def insert_one(key, stamp)
      attribute = ->(name, value, type) { ActiveRecord::Relation::QueryAttribute.new(name, value, type) }
      binds = [ attribute.call("object_key", key, ActiveModel::Type::String.new), attribute.call("last_attempt_at", stamp, ActiveRecord::Type::DateTime.new) ]
      result = R2Deletion.lease_connection.exec_query(
        "INSERT INTO r2_deletions (object_key, last_attempt_at) VALUES ($1, $2) ON CONFLICT DO NOTHING RETURNING id", "R2Deletion Enqueue", binds
      )
      result.rows.length
    end
    private_class_method :insert_one

    # Writes every key of these users' rows (ship screenshots, Slack pictures), BEFORE the rows cascade away with the user. Returns how many rows it wrote; run it inside the deletion's
    # transaction so a dry run, which rolls back, writes nothing.
    def enqueue_for_users(user_ids)
      enqueue(keys_for_users(user_ids))
    end

    # How many keys `enqueue_for_users` would write, without writing (the dry run's number and the real run's agree).
    def count_for_users(user_ids) = keys_for_users(user_ids).size

    # The rows that disappear when these users do, per image table: the ones whose owner column names them, and a ship's screenshots through the
    # ship (ship_images has no composite foreign key tying its user_id to the ship's owner, so a row that names someone else still cascades with the
    # ship, and its object must not be left behind). The caller locks them.
    def scopes_for_users(user_ids)
      user_ids = Array(user_ids).compact.uniq
      return [] if user_ids.empty?

      Slots.owned.map { |slot| slot.model.where(slot.owner => user_ids) } + [ ShipImage.where(ship_id: Ship.where(user_id: user_ids).select(:id)) ]
    end

    def keys_for_users(user_ids)
      scopes_for_users(user_ids).flat_map do |scope|
        key = Slots.for_model(scope.klass).key
        scope.where.not(key => nil).pluck(key)
      end.uniq
    end
    private_class_method :keys_for_users

    # Deletes pending objects, oldest first, until `limit` or `budget_seconds`. A key some row still points at is NEVER deleted (seat belt against a
    # bug that enqueued a live object): it is stamped cancelled and logged as an error. Not configured: nothing is touched (they stay pending).
    def drain(limit: 200, now: Time.current, budget_seconds: 25)
      due = due_scope(now).order(:enqueued_at, :id).limit(limit).to_a
      return Drain.new(done: 0, failed: 0, cancelled: 0, skipped: 0) if due.empty?
      return Drain.new(done: 0, failed: 0, cancelled: 0, skipped: due.size) unless ImageStore.configured?

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      done = failed = cancelled = 0
      due.each do |row|
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > budget_seconds

        outcome = drain_one(row, now)
        done += 1 if outcome == :done
        failed += 1 if outcome == :failed
        cancelled += 1 if outcome == :cancelled
      end
      Drain.new(done: done, failed: failed, cancelled: cancelled, skipped: 0)
    end

    # Queues the drain job for right after the outermost transaction commits (immediately when there is none). Never when the transaction rolls back.
    def drain_later
      ActiveRecord.after_all_transactions_commit { DrainJob.perform_later }
    end

    # Removes finished rows older than 14 days. Returns how many.
    def prune(now: Time.current)
      R2Deletion.finished.where(deleted_at: ...(now - R2Deletion::KEEP_FINISHED_DAYS.days)).delete_all
    end

    # Counts for the admin page and the status task: pending, stuck, and the age in minutes of the oldest pending one (nil when none).
    def pending_stats(now: Time.current)
      oldest = R2Deletion.pending.minimum(:enqueued_at)
      { pending: R2Deletion.pending.count, stuck: R2Deletion.stuck.count, oldest_minutes: (oldest && ((now - oldest) / 60).floor) }
    end

    # Pending rows that may be tried now: never tried, or last tried longer ago than the back-off for their number of attempts.
    def due_scope(now)
      R2Deletion.pending.where(
        "last_attempt_at IS NULL OR last_attempt_at <= ?::timestamp - (LEAST(POWER(2, LEAST(attempts, #{BACKOFF_MAX_EXPONENT})), #{BACKOFF_CAP_MINUTES}) * INTERVAL '1 minute')", now
      )
    end

    def drain_one(row, now)
      if Slots.referenced?(row.object_key)
        Rails.logger.error("ImageStore: refused to delete an object that a row still uses (deletion #{row.id} cancelled)")
        row.update_columns(deleted_at: now, last_attempt_at: now, last_error_code: "cancelled")
        return :cancelled
      end

      ImageStore.delete(row.object_key, profile: :batch)
      row.update_columns(deleted_at: now, last_attempt_at: now, last_error_code: nil, attempts: row.attempts + 1)
      :done
    rescue Error => error
      Rails.logger.warn("ImageStore: delete failed code=#{error.code} attempts=#{row.attempts + 1}")
      row.update_columns(attempts: row.attempts + 1, last_attempt_at: now, last_error_code: error.code.to_s.first(40))
      :failed
    end
    private_class_method :drain_one
  end
end
