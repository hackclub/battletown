require "zlib"

module Nps
  # Pushes survey entries to the NPS table of the Unified YSWS Projects DB in Airtable (feature flags `nps` and `nps_airtable`).
  #
  # ONLY SCORED ENTRIES GO. Unified's category formula counts a blank score as a detractor, so an entry with no 1 to 10 score (written feedback
  # only) is never queued; it is queued the moment the same day's entry gets a score.
  #
  # ONE ROW PER PERSON PER DAY, CREATED AND THEN ONLY UPDATED. The base is shared with other programs and is not ours to change. A person's entry
  # for a day (NpsResponse) becomes one new row in the NPS table; when they add to it later that day (more text, a new score), that same row is
  # updated by its record id, sending only the answer's fields (Airtable::Client::UPDATE_FIELDS: score, the two answers and answered_at). Nothing
  # else is ever changed: no other row or table, no delete, upsert or schema call, and no field is added: the rows use fields that already exist
  # (config/airtable.yml). test/services/airtable/create_only_test.rb keeps Airtable::Client that narrow.
  #
  # How it runs. A submit only leaves an outbox row (NpsAirtablePush; `enqueue`, after the answer is committed, or `entry_changed`, inside the
  # transaction that merged an answer) and nudges Nps::AirtablePushJob; the rake task `nps:push_airtable` (cron, every 5 minutes) is the
  # backstop. A run sends due creates first and then due updates, ten at a time, at most four requests a second, and ends early on anything
  # that says "stop": a rate limit, a bad token, a changed table, a dead network.
  #
  # Never a second row. A create that timed out or got a 5xx may still have landed, so the row keeps `in_flight_at` and is NOT created again
  # blindly: after `settle_seconds` the run looks it up by its marker (a tag written into the row, read back with a read-only filter) and
  # adopts what it finds. If it cannot look (no marker field, the lookup fails, too many attempts) the row becomes `needs_review` and a person
  # settles it. Only a failure that cannot have created anything (refused, no connection, a 4xx) is retried straight away.
  #
  # Updates. An update is safe to send twice (it sets the same values), so one that may or may not have landed is simply sent again after a
  # backoff. A row created before its record id was known (a person settled it by hand) is found by its marker first; when it cannot be found,
  # a person settles it. An update carries the values at push time, and the request is cleared only if the entry did not change meanwhile.
  #
  # With no token the run does nothing and says so (`health`): rows stay pending. It never raises into a submit.
  class AirtablePush
    HEALTH_KEY = "nps_airtable:health".freeze
    LOCK_KEY = Zlib.crc32("nps_airtable_push")
    HALT_REASONS = %w[unauthorized schema_drift not_found no_token].freeze
    COOLDOWN_REASONS = %w[schema_drift not_found].freeze
    HALT_ALERT_EVERY = 1.hour
    NUDGE_DELAY = 10.seconds # lets answers that arrive together share one request
    HALT_CODES = { unauthorized: "unauthorized", not_found: "not_found", no_token: nil }.freeze
    TALLIES = %i[sent adopted updated failed needs_review released requests halted skipped].freeze

    Health = Data.define(:reason, :since) # reason: no_token, unauthorized, schema_drift or not_found (symbols)
    Backfill = Data.define(:applied, :to_create, :created, :excluded)

    class << self
      def enabled? = Features.enabled?(:nps) && Features.enabled?(:nps_airtable)

      def run(**) = new(**).run

      # Called after an answer is committed. Writes the outbox row for a person who counts (never staff, simulated players or listed
      # testers) while the flag is on, and nudges the job. Never raises: a failure here must not touch the answer that was just saved, and
      # the backfill picks up any row that was missed.
      #
      # Only an entry with a score is ever queued: Unified's NPS formulas read a blank score as 0, so a row without one would count as a
      # detractor. Written feedback with no score stays in Battletown; when the same day's entry later gets a score (Nps::DayEntry), it is
      # queued then.
      def enqueue(response)
        return unless enabled? && response.scored? && !response.user.analytics_excluded?

        NpsAirtablePush.create_or_find_by!(nps_response_id: response.id)
        Nps::AirtablePushJob.set(wait: NUDGE_DELAY).perform_later
        nil
      rescue StandardError => error
        Rails.logger.warn("nps.airtable enqueue failed (#{error.class})")
        nil
      end

      # Called inside the transaction that changed an entry (Nps::DayEntry merged an answer into it). Locks the entry's outbox row, so a run that
      # is claiming it for a create either has its values already (and the row is marked for an update) or waits for this to commit, and marks
      # the row for an update when Airtable's copy may now be behind (NpsAirtablePush#entry_changed!). Nudges the job after the commit. Never
      # raises: a savepoint keeps a failure here from touching the answer.
      def entry_changed(response, now: Time.current)
        marked = NpsAirtablePush.transaction(requires_new: true) do
          push = NpsAirtablePush.lock.find_by(nps_response_id: response.id)
          push&.entry_changed!(now: now)
          push&.update_requested_at.present?
        end
        ActiveRecord.after_all_transactions_commit { nudge } if marked && enabled?
        nil
      rescue StandardError => error
        Rails.logger.warn("nps.airtable entry_changed failed (#{error.class})")
        nil
      end

      def nudge
        Nps::AirtablePushJob.set(wait: NUDGE_DELAY).perform_later
      rescue StandardError => error
        Rails.logger.warn("nps.airtable nudge failed (#{error.class})")
      end

      # Outbox rows for answers that have none (answers given before the push existed, or while the flag was off). A dry run unless
      # `apply`: it counts and writes nothing. Safe to repeat (one outbox row per answer).
      def backfill(apply: false, since: nil)
        scope = NpsResponse.scored.where.missing(:airtable_push)
        scope = scope.where(answered_at: since..) if since
        included = scope.joins(:user).merge(User.analytics_included)
        to_create = included.count
        excluded = scope.count - to_create
        return Backfill.new(applied: false, to_create: to_create, created: 0, excluded: excluded) unless apply

        created = 0
        # find_each goes by id, which is the order the answers were given in.
        included.find_each do |response|
          created += 1 if NpsAirtablePush.create_or_find_by!(nps_response_id: response.id).previously_new_record?
        end
        Backfill.new(applied: true, to_create: to_create, created: created, excluded: excluded)
      end

      # Puts every refused entry back in the queue (a person decided it is worth another go): a refused create is created again, a refused
      # update of a row that exists (it has a record id) is sent again. Returns how many.
      def retry_failed(now: Time.current)
        failed = NpsAirtablePush.where(status: "failed")
        creates = failed.where(airtable_record_id: nil).update_all(status: "pending", attempts: 0, next_attempt_at: now, in_flight_at: nil,
                                                                  last_error_code: nil, updated_at: now)
        creates + failed.where.not(airtable_record_id: nil).update_all(status: "sent", attempts: 0, next_attempt_at: now, in_flight_at: nil,
                                                                       last_error_code: nil, updated_at: now)
      end

      # Counts by status, plus how many pending rows are maybe-created and how many created rows wait for an update, for the admin page. No
      # person, no text.
      def counts
        NpsAirtablePush.counts.symbolize_keys.merge(in_flight: NpsAirtablePush.in_flight.count,
                                                    updates: NpsAirtablePush.where(status: "sent").where.not(update_requested_at: nil).count)
      end

      # Why the push is not working right now, or nil when it is (or has nothing to do). The token check is live; the other reasons are the
      # last halt, which the next successful request clears.
      def health
        return Health.new(reason: :no_token, since: nil) if enabled? && !Airtable::Client.token?

        halt = read_halt
        # A remembered no_token is not news once there is a token (or the flags are off): that reason is checked live above.
        halt && halt[:reason] != "no_token" ? Health.new(reason: halt[:reason].to_sym, since: halt[:since]) : nil
      end

      def read_halt
        halt = Rails.cache.read(HEALTH_KEY)
        halt.is_a?(Hash) && HALT_REASONS.include?(halt[:reason].to_s) ? halt : nil
      end

      # Remembers that the push is halted: when it began (`since`), when it last tried (`at`, which the cooldown counts from) and when it was
      # last announced in the log. Returns true when this one is worth a log line (a new reason, or an hour since the last).
      def write_halt(reason, digest, now)
        previous = read_halt
        same = previous && previous[:reason] == reason.to_s
        announce = !same || previous[:alerted_at] < now - HALT_ALERT_EVERY
        Rails.cache.write(HEALTH_KEY, { reason: reason.to_s, since: same ? previous[:since] : now, at: now, digest: digest,
                                        alerted_at: announce ? now : previous[:alerted_at] }, expires_in: 1.day)
        announce
      end

      def clear_halt = Rails.cache.delete(HEALTH_KEY)
    end

    def initialize(client: nil, config: Airtable::Config.current, now: nil)
      @config = config
      @client = client
      @fixed_now = now
      @tally = TALLIES.index_with(0)
      @stop = false
      @handled = 0
    end

    def run
      return skip!(nil) unless self.class.enabled?
      return no_token! unless Airtable::Client.token?
      return cool_down! if cooling_down?

      with_lock { drain } || skip!(:locked)
      log_run
      @tally
    rescue StandardError => error
      Rails.logger.warn("nps.airtable run stopped (#{error.class})")
      raise
    end

    private

    def now = @fixed_now || Time.current

    def client = @client ||= Airtable::Client.new(config: @config)

    # Nothing to push with: say so (the admin reads `health`) and leave every row pending.
    def no_token!
      skip!(:no_token)
      halt!(:no_token)
    end

    # Quiet on purpose after a schema or table problem; still a halt as far as the monitor goes.
    def cool_down!
      @tally[:halted] = 1
      skip!(:cooldown)
    end

    def skip!(reason)
      @tally[:skipped] = 1
      Rails.logger.info("nps.airtable skipped reason=#{reason}") if reason
      @tally
    end

    # Orchard sorts log lines into levels by their words, and a line holding "failed=0" lands in its ERROR list although it is logged at
    # info. So a clean run prints only the counts above zero (no "failed=0"), at info; a run with failures keeps the word, at warn.
    def log_run
      if @tally.values.any?(&:positive?)
        failed = @tally[:failed].to_i.positive?
        shown = failed ? @tally : @tally.select { |_name, count| count.positive? }
        Rails.logger.public_send(failed ? :warn : :info, "nps.airtable run #{shown.map { |name, count| "#{name}=#{count}" }.join(' ')}")
      end
      Rails.logger.info("nps.airtable mapping_gap=#{@config.gaps.join(',')}") if @config.gaps.any?
    end

    # One run at a time, across processes (the cron task and the nudged job): a session advisory lock on the database.
    def with_lock
      NpsAirtablePush.connection_pool.with_connection do |connection|
        return false unless connection.select_value("SELECT pg_try_advisory_lock(#{LOCK_KEY})")

        begin
          yield
        ensure
          connection.execute("SELECT pg_advisory_unlock(#{LOCK_KEY})")
        end
        true
      end
    end

    # Maybe-created rows are asked about first, then waiting creates go, then waiting updates.
    def drain
      until @stop || @handled >= @config.run_cap
        ambiguous = lookup_candidates
        if ambiguous.any?
          ambiguous.each { |push| break if @stop; resolve(push) }
        elsif (rows = claim).any?
          deliver(rows)
        elsif (rows = update_candidates).any?
          update(rows)
        else
          break
        end
      end
    end

    # How many more rows this run may handle: a batch, or what is left of the run's cap.
    def room = [ @config.batch_size, @config.run_cap - @handled ].min

    # Rows a create may have reached, whose wait is over: asked about, one by one, before anything is created again.
    def lookup_candidates
      NpsAirtablePush.due(now).in_flight.where(in_flight_at: ..(now - @config.settle_seconds)).order(:id).limit(room).to_a
    end

    # Takes up to a batch of due rows and marks them in flight, committed before the request goes out: if this process dies mid-request the
    # mark is what tells the next run the row may exist.
    def claim
      NpsAirtablePush.transaction do
        rows = NpsAirtablePush.due(now).where(in_flight_at: nil).order(:id).limit(room)
                              .lock("FOR UPDATE SKIP LOCKED").includes(nps_response: :user).to_a
        rows.each { |push| push.update_columns(in_flight_at: now, updated_at: now) }
        rows
      end
    end

    def deliver(rows, recount: true)
      @handled += rows.size if recount
      @tally[:requests] += 1
      ids = client.create_records(rows.map { |push| AirtableRow.fields(push, config: @config) })
      NpsAirtablePush.transaction do
        rows.zip(ids) do |push, id|
          # A fresh count of attempts: an update asked for while the create was out starts from nothing.
          push.update!(status: "sent", airtable_record_id: id, sent_at: now, in_flight_at: nil, last_error_code: nil, attempts: 0)
        end
      end
      @tally[:sent] += rows.size
      self.class.clear_halt
    rescue Airtable::Error => error
      refused(rows, error)
    end

    def refused(rows, error)
      case error
      when Airtable::Error::RateLimited then slow_down(rows, error)
      when Airtable::Error::Unauthorized then stop_for(rows, :unauthorized)
      when Airtable::Error::NotFound then stop_for(rows, :not_found)
      when Airtable::Error::NoToken then stop_for(rows, :no_token)
      when Airtable::Error::InvalidRequest then invalid(rows, error)
      else error.ambiguous? ? maybe_created(rows, error) : not_created(rows, error)
      end
    end

    def slow_down(rows, error)
      wait = error.retry_after || @config.default_retry_after
      release(rows, code: "rate_limited", next_attempt_at: now + wait)
      @tally[:released] += rows.size
      @stop = true
    end

    def stop_for(rows, reason)
      release(rows, code: HALT_CODES[reason])
      @tally[:released] += rows.size
      halt!(reason)
    end

    # Airtable refused the request as a whole and created nothing. An unknown field means the table changed under us: stop, keep the rows.
    # Anything else may be one bad answer, so the batch is tried one by one to find it.
    def invalid(rows, error)
      if error.unknown_field?
        release(rows, code: "unknown_field")
        @tally[:released] += rows.size
        halt!(:schema_drift)
      elsif rows.size > 1
        rows.each { |push| break if @stop; deliver([ push ], recount: false) }
      else
        rows.first.update!(status: "failed", attempts: rows.first.attempts + 1, in_flight_at: nil, last_error_code: error.code)
        @tally[:failed] += 1
      end
    end

    # Nothing was created (we never connected): back off and try again, and stop the run, since the next batch would meet the same wall.
    def not_created(rows, error)
      rows.each do |push|
        attempts = push.attempts + 1
        if attempts >= @config.max_attempts
          push.update!(status: "failed", attempts: attempts, in_flight_at: nil, last_error_code: "exhausted")
          @tally[:failed] += 1
        else
          push.update!(attempts: attempts, in_flight_at: nil, next_attempt_at: now + backoff(attempts), last_error_code: error.code)
          @tally[:released] += 1
        end
      end
      @stop = true
    end

    # The request may have landed. The rows keep their in-flight mark and wait for the lookup, or go to a person when it cannot happen.
    def maybe_created(rows, error)
      rows.each do |push|
        attempts = push.attempts + 1
        if !@config.marker?
          review(push, attempts, "ambiguous_no_lookup")
        elsif attempts >= @config.max_attempts
          review(push, attempts, "exhausted")
        else
          push.update!(attempts: attempts, next_attempt_at: now + backoff(attempts), last_error_code: error.code)
          @tally[:released] += 1
        end
      end
      @stop = true
    end

    def review(push, attempts, code)
      push.update!(status: "needs_review", attempts: attempts, in_flight_at: nil, last_error_code: code)
      @tally[:needs_review] += 1
    end

    # Asks Airtable (a read) whether this row's earlier create landed. Found: it is sent. Not found: it is safe to create. Cannot ask: a person.
    def resolve(push)
      @handled += 1
      @tally[:requests] += 1
      id = client.find_by_marker(push.marker(@config))
      self.class.clear_halt
      if id
        push.update!(status: "sent", airtable_record_id: id, sent_at: now, in_flight_at: nil, last_error_code: nil, attempts: 0)
        @tally[:adopted] += 1
      else
        push.update!(in_flight_at: nil) # looked and found nothing: the next pass may create it, once
      end
    rescue Airtable::Error::RateLimited => error
      push.update!(next_attempt_at: now + (error.retry_after || @config.default_retry_after), last_error_code: "rate_limited")
      @tally[:released] += 1
      @stop = true
    rescue Airtable::Error
      review(push, push.attempts, "ambiguous_no_lookup")
    end

    # Created rows whose entry changed since, whose time has come.
    def update_candidates
      NpsAirtablePush.update_due(now).order(:id).limit(room).includes(nps_response: :user).to_a
    end

    # Rows with no record id (settled by hand) are looked up by their marker first; then everything that has one goes in one update request.
    def update(rows)
      @handled += rows.size
      rows.select { |push| push.airtable_record_id.nil? }.each { |push| break if @stop; find_row(push) }
      ready = rows.select { |push| push.status == "sent" && push.airtable_record_id.present? && push.next_attempt_at <= now }
      patch(ready) if ready.any? && !@stop
    end

    # A read: which row in Airtable is this entry's. Not found, no marker to look with, or a lookup Airtable refuses: a person settles it
    # (needs_review). Never `failed`: that, with no record id, reads as a refused create, and `retry_failed` would create a second row. A rate
    # limit or a halt keeps the row as it is; a lookup that may go through next time (a timeout, a 5xx) is tried again (update_later).
    def find_row(push)
      return review(push, push.attempts, "update_no_lookup") unless @config.marker?

      @tally[:requests] += 1
      id = client.find_by_marker(push.marker(@config))
      self.class.clear_halt
      id ? push.update!(airtable_record_id: id) : review(push, push.attempts, "update_row_missing")
    rescue Airtable::Error::InvalidRequest => error
      error.unknown_field? ? update_refused([ push ], error) : review(push, push.attempts, "update_no_lookup")
    rescue Airtable::Error => error
      update_refused([ push ], error)
    end

    def patch(rows, recount: false)
      @handled += rows.size if recount
      changes = rows.to_h { |push| [ push, AirtableRow.update_fields(push, config: @config) ] }
      empty, sending = changes.partition { |_, fields| fields.empty? }.map(&:to_h)
      empty.each_key { |push| synced(push) } # nothing mapped to send: Airtable already has all it can
      return if sending.empty?

      @tally[:requests] += 1
      client.update_records(sending.to_h { |push, fields| [ push.airtable_record_id, fields ] })
      sending.each_key { |push| synced(push) }
      @tally[:updated] += sending.size
      self.class.clear_halt
    rescue Airtable::Error => error
      update_refused(sending.keys, error)
    end

    # The update carried the entry as it was when the run read it. The request is cleared only if the entry has not changed since (its
    # update_requested_at is the one read): otherwise it stays, and the next pass sends the newer values.
    def synced(push)
      NpsAirtablePush.where(id: push.id).update_all(synced_at: now, attempts: 0, last_error_code: nil, updated_at: now)
      NpsAirtablePush.where(id: push.id, update_requested_at: push.update_requested_at).update_all(update_requested_at: nil)
    end

    def update_refused(rows, error)
      case error
      when Airtable::Error::RateLimited then slow_down(rows, error)
      when Airtable::Error::Unauthorized then stop_for(rows, :unauthorized)
      when Airtable::Error::NotFound then stop_for(rows, :not_found)
      when Airtable::Error::NoToken then stop_for(rows, :no_token)
      when Airtable::Error::InvalidRequest then update_invalid(rows, error)
      else update_later(rows, error)
      end
    end

    # Airtable refused the update as a whole and changed nothing. An unknown field means the table changed under us: stop, keep the rows. A row
    # that is not in the table goes to a person. Anything else may be one bad entry, so the batch is tried one by one to find it. A row with no
    # record id is never `failed` here (`retry_failed` would create it again): it goes to a person.
    def update_invalid(rows, error)
      if error.unknown_field?
        release(rows, code: "unknown_field")
        @tally[:released] += rows.size
        halt!(:schema_drift)
      elsif rows.size > 1
        rows.each { |push| break if @stop; patch([ push ]) }
      elsif error.code == "row_missing"
        review(rows.first, rows.first.attempts, "row_missing")
      elsif rows.first.airtable_record_id.nil?
        review(rows.first, rows.first.attempts, "update_no_lookup")
      else
        rows.first.update!(status: "failed", attempts: rows.first.attempts + 1, last_error_code: error.code)
        @tally[:failed] += 1
      end
    end

    # A dead network, a timeout or a 5xx: the update (or the look-up) is safe to send again, so it waits and goes again. After max_attempts an
    # update is refused for good (failed, kept with its record id, so `retry_failed` sends the update again and never a second create), and a
    # look-up that never got through goes to a person.
    def update_later(rows, error)
      rows.each do |push|
        attempts = push.attempts + 1
        if attempts < @config.max_attempts
          push.update!(attempts: attempts, next_attempt_at: now + backoff(attempts), last_error_code: error.code)
          @tally[:released] += 1
        elsif push.airtable_record_id
          push.update!(status: "failed", attempts: attempts, last_error_code: "exhausted")
          @tally[:failed] += 1
        else
          review(push, attempts, "update_no_lookup")
        end
      end
      @stop = true
    end

    def release(rows, code:, next_attempt_at: nil)
      rows.each { |push| push.update!(in_flight_at: nil, last_error_code: code || push.last_error_code, next_attempt_at: next_attempt_at || push.next_attempt_at) }
    end

    def backoff(attempts) = [ 2**attempts, @config.backoff_cap_minutes ].min.minutes

    def halt!(reason)
      @tally[:halted] = 1
      @stop = true
      # Said once an hour, not every minute the cron comes round. Not an analytics event: those need a person or a visit to belong to.
      Rails.logger.warn("nps.airtable halted reason=#{reason}") if self.class.write_halt(reason, config_digest, now)
      @tally
    end

    # After a schema or table problem, stay quiet for a while unless the config changed (the fix for those is a config change).
    def cooling_down?
      halt = self.class.read_halt
      halt && COOLDOWN_REASONS.include?(halt[:reason]) && halt[:digest] == config_digest && halt[:at] > now - @config.halt_cooldown_minutes.minutes
    end

    def config_digest = Digest::SHA256.hexdigest(@config.to_h.to_a.inspect).first(12)
  end
end
