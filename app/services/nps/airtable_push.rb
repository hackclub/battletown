require "zlib"

module Nps
  # Pushes survey answers to the NPS table of the Unified YSWS Projects DB in Airtable (feature flags `nps` and `nps_airtable`).
  #
  # CREATE ONLY. The base is shared with other programs and is not ours to change, so the only thing ever sent is a new row in the NPS table
  # (Airtable::Client has no other write; test/services/airtable/create_only_test.rb keeps it that way). No update, upsert, delete or schema
  # call, and no field is added: the rows use fields that already exist (config/airtable.yml).
  #
  # How it runs. A submit only leaves an outbox row (NpsAirtablePush; `enqueue`, after the answer is committed) and nudges
  # Nps::AirtablePushJob; the rake task `nps:push_airtable` (cron, every 5 minutes) is the backstop. A run drains due rows ten at a time, at
  # most four requests a second, and ends early on anything that says "stop": a rate limit, a bad token, a changed table, a dead network.
  #
  # Never a second row. A create that timed out or got a 5xx may still have landed, so the row keeps `in_flight_at` and is NOT created again
  # blindly: after `settle_seconds` the run looks it up by its marker (a tag written into the row, read back with a read-only filter) and
  # adopts what it finds. If it cannot look (no marker field, the lookup fails, too many attempts) the row becomes `needs_review` and a person
  # settles it. Only a failure that cannot have created anything (refused, no connection, a 4xx) is retried straight away.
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
    TALLIES = %i[sent adopted failed needs_review released requests halted skipped].freeze

    Health = Data.define(:reason, :since) # reason: no_token, unauthorized, schema_drift or not_found (symbols)
    Backfill = Data.define(:applied, :to_create, :created, :excluded)

    class << self
      def enabled? = Features.enabled?(:nps) && Features.enabled?(:nps_airtable)

      def run(**) = new(**).run

      # Called after an answer is committed. Writes the outbox row for a person who counts (never staff, simulated players or listed
      # testers) while the flag is on, and nudges the job. Never raises: a failure here must not touch the answer that was just saved, and
      # the backfill picks up any row that was missed.
      def enqueue(response)
        return unless enabled? && !response.user.analytics_excluded?

        NpsAirtablePush.create_or_find_by!(nps_response_id: response.id)
        Nps::AirtablePushJob.set(wait: NUDGE_DELAY).perform_later
        nil
      rescue StandardError => error
        Rails.logger.warn("nps.airtable enqueue failed (#{error.class})")
        nil
      end

      # Outbox rows for answers that have none (answers given before the push existed, or while the flag was off). A dry run unless
      # `apply`: it counts and writes nothing. Safe to repeat (one outbox row per answer).
      def backfill(apply: false, since: nil)
        scope = NpsResponse.where.missing(:airtable_push)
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

      # Puts every refused answer back in the queue (a person decided it is worth another go). Returns how many.
      def retry_failed(now: Time.current)
        NpsAirtablePush.where(status: "failed").update_all(status: "pending", attempts: 0, next_attempt_at: now, in_flight_at: nil,
                                                           last_error_code: nil, updated_at: now)
      end

      # Counts by status, plus how many pending rows are maybe-created, for the admin page. No person, no text.
      def counts
        NpsAirtablePush.counts.symbolize_keys.merge(in_flight: NpsAirtablePush.in_flight.count)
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

    def log_run
      Rails.logger.info("nps.airtable run #{@tally.map { |name, count| "#{name}=#{count}" }.join(' ')}") if @tally.values.any?(&:positive?)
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

    def drain
      until @stop || @handled >= @config.run_cap
        ambiguous = lookup_candidates
        if ambiguous.any?
          ambiguous.each { |push| break if @stop; resolve(push) }
        else
          rows = claim
          break if rows.empty?

          deliver(rows)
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
        rows.zip(ids) { |push, id| push.update!(status: "sent", airtable_record_id: id, sent_at: now, in_flight_at: nil, last_error_code: nil) }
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
        push.update!(status: "sent", airtable_record_id: id, sent_at: now, in_flight_at: nil, last_error_code: nil)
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
